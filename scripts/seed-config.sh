#!/bin/bash
set -euo pipefail
umask 077

server=/target/backend
client=/target/frontend
cli=/target/cli

install_da_profile() (
    local source=/kit/da_device.yaml
    local profile_dir="$server/config.d/realm.tpl/profile"
    local target="$profile_dir/da_device.yaml"
    local staged
    if cmp -s -- "$source" "$target"; then
        return
    fi
    staged=$(mktemp -- "$profile_dir/.da_device.XXXXXX")
    trap 'rm -f -- "$staged"' EXIT
    install -m 0644 -o openxpki -g openxpki -- "$source" "$staged"
    mv -T -- "$staged" "$target"
    printf '%s\n' 'Installed the ECHONET Lite DA Device certificate profile'
)

test -f /kit/da_device.yaml && test -s /kit/da_device.yaml || {
    printf '%s\n' 'Missing DA profile at /kit/da_device.yaml' >&2
    exit 1
}
exec 9>"$server/.seed.lock"
flock -x 9
if [[ -f "$server/.spk-configured-ecdsa-p256" ]]; then
    test -s "$server/config.d/system/cli.yaml"
    test -s "$client/client.d/service/webui/default.yaml"
    test -s "$cli/client.key"
    bash /kit/configure-audit-layout.sh "$server/log.conf"
    install_da_profile
    printf '%s\n' 'Initial configuration is already present'
    exit 0
fi
test ! -e "$server/config.d"
test ! -e "$client/client.d"
test ! -e "$cli/client.key"

cp -a /source/config.d /source/log.conf /source/template "$server/"
bash /kit/configure-audit-layout.sh "$server/log.conf"
cp -a /source/client.d "$client/"
mkdir -p "$server/local"
install -m 0600 /input/userdb.yaml "$server/local/dev-userdb.yaml"

{
  printf '%s\n' 'auth:' '  spk-dev-bootstrap:' '    role: System' '    key: |'
  openssl pkey -in /input/cli.key -pubout | sed 's/^/      /'
} > "$server/config.d/system/cli.yaml"

issued_pass=$(cat /input/issuing-key.pass)
vault=$(cat /input/svault.key)
backend_pass=$(cat /run/secrets/db_backend)
session_pass=$(cat /run/secrets/db_session)
session_key=$(cat /input/session.key)
cookie_key=$(cat /input/cookie.key)

crypto="$server/config.d/system/crypto.yaml"
sed -i -e "s/^        value: root$/        value: '$issued_pass'/" \
  -e "s/^        value: .*##SVAULTKEY##$/        value: '$vault'/" "$crypto"
grep -qFx "        value: '$issued_pass'" "$crypto"
grep -qFx "        value: '$vault'" "$crypto"

db="$server/config.d/system/database.yaml"
sed -i -e 's/^    #host: localhost$/    host: db/' \
  -e "s/^    passwd: openxpki$/    passwd: '$backend_pass'/" "$db"
grep -qFx '    host: db' "$db"
grep -qFx "    passwd: '$backend_pass'" "$db"

ui="$client/client.d/service/webui/default.yaml"
sed -i -e 's/^        #host: localhost$/        host: db/' \
  -e "s/^        password: mysecret$/        password: '$session_pass'/" \
  -e "s/^        encrypt_key: SessionSecret$/        encrypt_key: '$session_key'/" \
  -e "s/^    cookey: TheCookieMonster$/    cookey: '$cookie_key'/" "$ui"
grep -qFx '        host: db' "$ui"
grep -qFx "        password: '$session_pass'" "$ui"
grep -qFx "        encrypt_key: '$session_key'" "$ui"
grep -qFx "    cookey: '$cookie_key'" "$ui"

sed -i 's@LOCATION: /home/pkiadm/userdb.yaml@LOCATION: /etc/openxpki/local/dev-userdb.yaml@' \
  "$server/config.d/realm.tpl/auth/connector.yaml"
sed -i '/^Testing:/,/^$/d' "$server/config.d/realm.tpl/auth/stack.yaml"
sed -i "s@https://pki\.example\.com/webui/@https://127.0.0.1:$PKI_WEB_PORT/webui/@g" \
  "$server/config.d/system/realms.yaml"
perl -0pi -e 's/^    (?:crl_distribution_points|authority_info_access):\n(?:^ {8,}[^\n]*\n)*//mg' \
  "$server/config.d/realm.tpl/profile/default.yaml"
bash /kit/configure-ecdsa-profiles.sh "$server/config.d/realm.tpl/profile"
install_da_profile

chown -hR openxpki:openxpki "$server"
chown -hR openxpkiclient:openxpkiclient "$client"
chmod 0700 "$server" "$client"
chmod 0600 "$crypto" "$db" "$ui" "$server/config.d/system/cli.yaml"
install -m 0600 -o pkiadm -g root /input/cli.key "$cli/client.key"
chown pkiadm:root "$cli"
chmod 0700 "$cli"
touch "$server/.spk-configured-ecdsa-p256"
printf '%s\n' 'OpenXPKI config and CLI key copied to named volumes'
