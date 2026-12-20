#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 || ! -d $1 ]]; then
    printf 'Usage: %s OPENXPKI_PROFILE_DIR\n' "$0" >&2
    exit 2
fi

profile_dir=$1
marker='# SPK-GW-SEC TLS profile: ECDSA P-256 and SHA-256'
for name in tls_server tls_client; do
    profile="$profile_dir/$name.yaml"
    test -f "$profile"
    if ! grep -qxF "$marker" "$profile" && grep -Eq '^(key|digest):' "$profile"; then
        printf 'Review the existing key or digest settings in %s before changing this profile.\n' "$profile" >&2
        exit 1
    fi
done

stage=$(mktemp -d -- "$profile_dir/.spk-ecdsa-profile.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
for name in tls_server tls_client; do
    profile="$profile_dir/$name.yaml"
    if grep -qxF "$marker" "$profile"; then
        continue
    fi
    cp -p -- "$profile" "$stage/$name.yaml"
    # RFC 8813 disallows these key-usage bits for an id-ecPublicKey SPKI.
    sed -i -E '/^[[:space:]]+(key_encipherment|data_encipherment)[[:space:]]*:/d' "$stage/$name.yaml"
    {
        printf '\n%s\n' "$marker"
        cat <<'EOF'
key:
    alg: [ec]
    ec:
        curve_name: [prime256v1]
digest: sha256
EOF
    } >> "$stage/$name.yaml"
    mv -T -- "$stage/$name.yaml" "$profile"
done
