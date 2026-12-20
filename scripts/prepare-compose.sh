#!/usr/bin/env bash
set -euo pipefail
umask 077

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

if (( $# > 1 )); then
    printf 'Usage: %s [WEB_PORT]\n' "$0" >&2
    exit 2
fi
port=${1:-9443}
if [[ ! $port =~ ^[1-9][0-9]{3,4}$ ]] || (( port < 1024 || port > 65535 )); then
    printf '%s\n' 'Specify a TCP port from 1024 through 65535.' >&2
    exit 2
fi
if [[ -e runtime ]]; then
    printf '%s\n' 'runtime already exists. Use the current project or extract into a new directory.' >&2
    exit 1
fi

docker compose version
engine_version=$(docker version --format '{{.Server.Version}}')
engine_major=${engine_version%%.*}
if [[ ! $engine_major =~ ^[0-9]+$ ]] || (( engine_major < 28 )); then
    printf 'Use Docker Engine 28 or later for the loopback publication. Found %s.\n' "$engine_version" >&2
    exit 1
fi

image_tag=${SPK_OPENXPKI_REF:-whiterabbitsecurity/openxpki3:3.34}
database_tag=${SPK_MARIADB_REF:-mariadb:11.4}
docker pull --platform linux/amd64 "$image_tag"
docker pull --platform linux/amd64 "$database_tag"
image=$(docker image inspect --format '{{index .RepoDigests 0}}' "$image_tag")
database=$(docker image inspect --format '{{index .RepoDigests 0}}' "$database_tag")
if [[ $image != *@sha256:* || $database != *@sha256:* ]]; then
    printf '%s\n' 'The image references could not be pinned by digest.' >&2
    exit 1
fi
version=$(docker run --rm --platform linux/amd64 --network none \
    --entrypoint /usr/bin/oxi "$image" --version)
printf '%s\n' "$version"
if ! grep -Eq 'v3\.34\.4([[:space:]]|$)' <<< "$version"; then
    printf '%s\n' 'The bundled configuration requires OpenXPKI 3.34.4. Set SPK_OPENXPKI_REF to a matching published image or digest.' >&2
    exit 1
fi

stage=$(mktemp -d runtime.new.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
install -d -m 0700 "$stage/input" "$stage/secrets"
install -d -m 0755 "$stage/initdb"

digest=$(printf '%s' "$(pwd -P)" | sha256sum)
project=spk-gw-sec-pki-ecdsa-${digest:0:12}
cat > "$stage/compose.env" <<EOF
COMPOSE_PROJECT_NAME=$project
OPENXPKI_IMAGE=$image
MARIADB_IMAGE=$database
PKI_WEB_PORT=$port
SPK_PKI_PROFILE=ecdsa-p256-sha256
EOF

config_revision=783005459749a629a4781b28d53363544e30f443
git init -q "$stage/upstream-config"
git -C "$stage/upstream-config" fetch --depth=1 https://github.com/openxpki/openxpki-config.git "$config_revision"
git -C "$stage/upstream-config" checkout -q --detach FETCH_HEAD
test "$(git -C "$stage/upstream-config" rev-parse HEAD)" = "$config_revision"
test -L "$stage/upstream-config/config.d/realm/democa"

for file in secrets/db-root.pass secrets/db-backend.pass secrets/db-session.pass \
    input/issuing-key.pass input/svault.key input/session.key input/cookie.key; do
    openssl rand -hex 32 > "$stage/$file"
done
openssl ecparam -name prime256v1 -genkey -noout -out "$stage/input/cli.key"

install -m 0644 "$stage/upstream-config/contrib/sql/mariadb-backend-schema.sql" "$stage/initdb/010-backend.sql"
install -m 0644 "$stage/upstream-config/contrib/sql/mariadb-frontend-schema.sql" "$stage/initdb/020-frontend.sql"
session_pass=$(cat "$stage/secrets/db-session.pass")
cat > "$stage/initdb/030-session-user.sql" <<EOF
CREATE USER 'openxpki_session'@'%' IDENTIFIED BY '$session_pass';
GRANT SELECT, INSERT, UPDATE, DELETE ON openxpki.frontend_session TO 'openxpki_session'@'%';
EOF
chmod 0644 "$stage/initdb/030-session-user.sql"
unset session_pass

printf '%s\n' 'Set the password for dev-requester:'
request_hash=$(openssl passwd -5)
printf '%s\n' 'Set a separate password for dev-approver:'
approver_hash=$(openssl passwd -5)
[[ $request_hash == '$5$'* && $approver_hash == '$5$'* ]]
cat > "$stage/input/userdb.yaml" <<EOF
dev-requester:
    digest: '$request_hash'
    role: User
    realname: SPK Dev Requester
    email: dev-requester@spk-gw-sec.test
dev-approver:
    digest: '$approver_hash'
    role: RA Operator
    realname: SPK Dev Approver
    email: dev-approver@spk-gw-sec.test
EOF
unset request_hash approver_hash

mv -T --no-clobber -- "$stage" runtime
test ! -e "$stage"
trap - EXIT
printf 'Local project prepared: %s. Next: create the issuing CA CSR.\n' "$project"
