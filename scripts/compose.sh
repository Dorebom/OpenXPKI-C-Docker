#!/usr/bin/env bash
set -euo pipefail
umask 077

base=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
cd -- "$base"
test -s runtime/compose.env || {
    printf '%s\n' 'Run ./scripts/prepare-compose.sh first.' >&2
    exit 1
}
if (( $# == 0 )); then
    printf 'Usage: %s up | register-ca | COMPOSE_COMMAND [ARGS...]\n' "$0" >&2
    exit 2
fi

# Use the recorded image digests, project name, and WebUI port.
unset OPENXPKI_IMAGE MARIADB_IMAGE PKI_WEB_PORT COMPOSE_PROJECT_NAME
compose=(docker compose --env-file runtime/compose.env -f compose.yaml)

if [[ $1 == up || $1 == register-ca ]]; then
    if ! grep -qxF 'SPK_PKI_PROFILE=ecdsa-p256-sha256' runtime/compose.env; then
        printf '%s\n' 'Use a fresh ECDSA kit directory; this runtime was prepared for a different PKI profile.' >&2
        exit 1
    fi
fi

case $1 in
    up)
        [[ $# == 1 ]] || { printf '%s\n' 'Use ./scripts/compose.sh up without extra options.' >&2; exit 2; }
        if [[ ! -s runtime/web/tls/endentity/openxpki.crt || ! -s runtime/web/tls/private/openxpki.pem ]]; then
            printf '%s\n' 'Run ./scripts/ca.sh prepare-web SIGNED_ISSUER_CERT first.' >&2
            exit 1
        fi
        "${compose[@]}" --profile setup config --quiet
        "${compose[@]}" run --rm --no-deps seed
        "${compose[@]}" up -d --wait --wait-timeout 240 web
        "${compose[@]}" exec -T --user pkiadm server oxi cli ping
        port=$(sed -n 's/^PKI_WEB_PORT=//p' runtime/compose.env)
        printf 'WebUI: https://127.0.0.1:%s/webui/democa/\n' "$port"
        ;;
    register-ca)
        [[ $# == 1 ]] || exit 2
        for f in runtime/issuer/root-ca.crt runtime/issuer/issuing-ca.key runtime/web/issuing-ca.crt; do
            test -s "$f"
        done
        tar -cf - \
            -C "$base/runtime/issuer" root-ca.crt issuing-ca.key \
            -C "$base/runtime/web" issuing-ca.crt \
            -C "$base/scripts" register-ca.sh |
            "${compose[@]}" exec -T --user pkiadm server /bin/bash -euo pipefail -c '
                umask 077
                exec 9>/tmp/spk-gw-sec-import.lock
                flock -x 9
                stage=$(mktemp -d /tmp/spk-gw-sec-ca.XXXXXX)
                trap "rm -rf -- \"$stage\"" EXIT
                tar -xf - -C "$stage" --no-same-owner --no-same-permissions
                cd -- "$stage"
                bash ./register-ca.sh
            '
        ;;
    *) exec "${compose[@]}" "$@" ;;
esac
