# SPK-GW-SEC｜OpenXPKI Community 開発PKI・Docker Compose構築手順

版 1.0.0 · 2026-12-19（JST） · ECDSA P-256版

[資料一覧（MOC）](../MOC.md) · [WSL2で同梱キットを使う手順と実測結果](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md)

Docker Compose v2でOpenXPKI Community、管理WebUI、MariaDBを隔離する。専用の開発ルートCAはオフラインで運用する。中間CAをOpenXPKIに登録し、GWとデバイスの証明書を発行してmTLSを確認する。

ルートCA・中間CA・WebUI・GW・デバイスは **EC P-256（`prime256v1`）** の鍵を用いる。証明書署名は **`ecdsa-with-SHA256`**。RSA版を利用中の場合は専用のECDSA環境を作り、必要な端末へ新しいルート証明書と機器証明書を配布する。

## 1. 構成とホストに残るもの

| 場所 | 構成 |
| --- | --- |
| Dockerホスト | Linux x86_64の既存Docker EngineとCompose v2、Bash・Git・OpenSSL 3.xを使う。ホストにOpenXPKI、Apache、MariaDBのパッケージを追加しない。 |
| Compose | MariaDB、OpenXPKIバックエンド、フロントエンド、Apache。MariaDBは内部ネットワーク、管理WebUIの公開先は `127.0.0.1:9443`。 |
| オフライン環境 | 開発ルートCAの暗号化秘密鍵を保管し、中間CAに署名する。Docker側へ渡すのはルートの公開証明書。 |
| GW・デバイス | 各端末で秘密鍵とCSRを作る。試験用GWはTCP 8443。CAの管理用TCP 9443とは用途が別。 |
| 永続ファイル | 専用ディレクトリ `~/spk-gw-sec-pki-compose-ecdsa` とComposeの名前付きボリューム。Dockerイメージはキャッシュに残る。 |
| 信頼ストア | CLIは実行時にルートCAを明示する。ブラウザは検証専用プロファイルの信頼ストアを使う。ホストOS全体の信頼ストアは変更不要。 |

Linuxのファイルシステムで作業する。Windowsホストを使う場合は、シンボリックリンクを扱えるWSL2側のLinuxホーム領域を使う。この手順の基準はLinux上のDocker Engine 28.0以降。公開ポートをループバックに絞る際、旧版Dockerには同一L2から到達できる場合がある。

[OpenXPKI公式Docker構成](https://github.com/openxpki/openxpki-docker) · [Dockerのループバック公開](https://docs.docker.com/engine/network/port-publishing/)

## 2. 事前準備｜開発ルートCAを発行する

ZIPに同梱の[オフラインDocker手順](Offline_Docker_Root_CA.md)を使うと、ネットワークを無効にした一時コンテナで発行し、秘密鍵をオフライン保管先へ保存できる。以下はオフラインLinux上で直接実行するときの手順。

**オフラインのLinux環境。** 既存のP-256開発ルートを継続利用する場合は、自己署名が `ecdsa-with-SHA256` であることと指紋を確認する。新規発行する場合はPKI担当者が次を一度だけ実行する。時刻を確認してからネットワークを切り離し、鍵生成時に専用のパスフレーズを入力する。

```bash
set -euo pipefail
umask 077
openssl version
date -u
mkdir -m 0700 "$HOME/spk-gw-sec-dev-root-ecdsa"
cd "$HOME/spk-gw-sec-dev-root-ecdsa"

openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
  -aes-256-cbc -out root-ca.key
openssl req -new -x509 -config /dev/null -sha256 -days 3650 \
  -key root-ca.key -subj '/O=SPK-GW-SEC/CN=SPK-GW-SEC Dev ECDSA Root CA' \
  -addext 'basicConstraints=critical,CA:TRUE,pathlen:1' \
  -addext 'keyUsage=critical,keyCertSign,cRLSign' \
  -addext 'subjectKeyIdentifier=hash' \
  -out root-ca.crt
openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
  -CAfile root-ca.crt root-ca.crt
openssl x509 -in root-ca.crt -noout -subject -issuer -serial -dates
openssl x509 -in root-ca.crt -noout -fingerprint -sha256 | tee root-ca-fingerprint.txt
```

`root-ca.crt: OK` を確認する。CA秘密鍵とそのバックアップはオフライン側に保持し、パスフレーズは別に保管する。Dockerホストには `root-ca.crt` を渡し、SHA-256指紋を別の信頼できる経路で伝える。

[OpenSSL req](https://docs.openssl.org/3.0/man1/openssl-req/) · [OpenSSL verify](https://docs.openssl.org/3.0/man1/openssl-verify/)

## 3. Composeプロジェクトを準備する

### 3.1 イメージと設定の版を固定する

**Dockerホスト。** 以下のDockerホスト用コマンドは、同じBashセッションと専用ディレクトリで実行する。OpenXPKI **3.34.4** の設定コミットと、対応する2つのMariaDBスキーマを基準にした。公開タグ `3.34` の収録版を起動前に確認する。別の版の場合は、パッケージの更新に合わせて設定とスキーマをセットで見直す。既知の組み合わせが確認できるまでDBを初期化しない。

```bash
set -euo pipefail
umask 077
docker compose version
docker version --format '{{.Server.Version}}'
mkdir -m 0700 "$HOME/spk-gw-sec-pki-compose-ecdsa"
cd "$HOME/spk-gw-sec-pki-compose-ecdsa"

mkdir -m 0700 input secrets public
mkdir -m 0755 initdb web
install -d -m 0755 web/tls/endentity web/tls/chain
install -d -m 0700 web/tls/private

oxi_tag=whiterabbitsecurity/openxpki3:3.34
db_tag=mariadb:11.4
docker pull --platform linux/amd64 "$oxi_tag"
docker pull --platform linux/amd64 "$db_tag"
oxi_digest=$(docker image inspect --format '{{index .RepoDigests 0}}' "$oxi_tag")
db_digest=$(docker image inspect --format '{{index .RepoDigests 0}}' "$db_tag")
case "$oxi_digest" in *@sha256:*) ;; *) exit 1 ;; esac
case "$db_digest" in *@sha256:*) ;; *) exit 1 ;; esac

oxi_version=$(docker run --rm --platform linux/amd64 --network none \
  --entrypoint /usr/bin/oxi "$oxi_digest" --version)
printf '%s\n' "$oxi_version"
grep -Eq 'v3\.34\.4([[:space:]]|$)' <<< "$oxi_version" ||
  { printf '%s\n' 'イメージの収録版を確認してください。この手順の設定基準は3.34.4です。' >&2; exit 1; }

cat > .env <<EOF
OPENXPKI_IMAGE=$oxi_digest
MARIADB_IMAGE=$db_digest
PKI_WEB_PORT=9443
EOF

cfg_ref=783005459749a629a4781b28d53363544e30f443
git init upstream-config
git -C upstream-config fetch --depth=1 https://github.com/openxpki/openxpki-config.git "$cfg_ref"
git -C upstream-config checkout --detach FETCH_HEAD
test "$(git -C upstream-config rev-parse HEAD)" = "$cfg_ref"
test -L upstream-config/config.d/realm/democa
```

3.34.4同梱設定のコミットは、OpenXPKI本体の `v3.34.4` タグにある `config` サブモジュールを参照した。`PKI_WEB_PORT` を変更する場合は、以降のURL、SSHトンネル、疎通試験のポートを同じ値にする。

[公式イメージのタグ](https://hub.docker.com/r/whiterabbitsecurity/openxpki3/tags) · [3.34.4本体](https://github.com/openxpki/openxpki/tree/v3.34.4) · [対応する設定コミット](https://github.com/openxpki/openxpki-config/tree/783005459749a629a4781b28d53363544e30f443)

### 3.2 compose.yaml

次を `compose.yaml` として保存する。Unixソケット用の名前付きボリュームを経由して、Apacheとフロントエンド、フロントエンドとバックエンドを接続する。DB接続は内部ネットワークのサービス名 `db` を使う。`seed` は設定を配置する一回限りの補助サービス。

```yaml
name: spk-gw-sec-pki-ecdsa

x-openxpki: &openxpki
  image: ${OPENXPKI_IMAGE:?set OPENXPKI_IMAGE in .env}
  platform: linux/amd64
  pull_policy: never

services:
  db:
    image: ${MARIADB_IMAGE:?set MARIADB_IMAGE in .env}
    platform: linux/amd64
    pull_policy: never
    environment:
      MARIADB_DATABASE: openxpki
      MARIADB_USER: openxpki
      MARIADB_PASSWORD_FILE: /run/secrets/db_backend
      MARIADB_ROOT_PASSWORD_FILE: /run/secrets/db_root
      MARIADB_ROOT_HOST: localhost
    secrets:
      - db_backend
      - db_root
    volumes:
      - db_data:/var/lib/mysql
      - ./initdb:/docker-entrypoint-initdb.d:ro
    networks: [backend]
    healthcheck:
      test: ["CMD", "healthcheck.sh", "--connect", "--innodb_initialized"]
      interval: 5s
      timeout: 3s
      retries: 30

  server:
    <<: *openxpki
    user: openxpki:openxpki
    group_add: [openxpkiclient]
    command: ["/usr/bin/openxpkictl", "start", "server", "--nd"]
    networks: [backend]
    volumes:
      - backend_config:/etc/openxpki:ro
      - cli_key:/home/pkiadm/.oxi:ro
      - server_socket:/run/openxpkid
      - server_log:/var/log/openxpki-server
      - downloads:/var/www/download
    tmpfs:
      - /tmp
      - /run/openxpki-clientd
      - /var/log/openxpki-client
    healthcheck:
      test: ["CMD", "/usr/bin/openxpkictl", "status", "server"]
      interval: 5s
      timeout: 3s
      retries: 30
    depends_on:
      db:
        condition: service_healthy

  client:
    <<: *openxpki
    user: openxpkiclient:openxpkiclient
    group_add: [www-data]
    command: ["/usr/bin/openxpkictl", "start", "client", "--nd"]
    networks: [backend]
    volumes:
      - frontend_config:/etc/openxpki:ro
      - server_socket:/run/openxpkid
      - client_socket:/run/openxpki-clientd
      - client_log:/var/log/openxpki-client
    tmpfs:
      - /tmp
      - /var/log/openxpki-server
      - /var/www/download
    healthcheck:
      test: ["CMD", "/usr/bin/openxpkictl", "status", "client"]
      interval: 5s
      timeout: 3s
      retries: 30
    depends_on:
      server:
        condition: service_healthy

  web:
    <<: *openxpki
    command: ["/usr/bin/start-webserver", "apache"]
    networks: [edge]
    ports:
      - "127.0.0.1:${PKI_WEB_PORT:-9443}:443"
    volumes:
      - ./web:/etc/openxpki:ro
      - ./web/apache.conf:/etc/apache2/sites-enabled/openxpki.conf:ro
      - client_socket:/run/openxpki-clientd
      - downloads:/var/www/download:ro
    tmpfs:
      - /tmp
      - /run/openxpkid
      - /var/log/openxpki-server
      - /var/log/openxpki-client
    healthcheck:
      test: ["CMD", "wget", "-q", "-O", "/dev/null", "http://127.0.0.1/healthcheck/ping"]
      interval: 5s
      timeout: 3s
      retries: 20
    depends_on:
      client:
        condition: service_healthy

  seed:
    <<: *openxpki
    profiles: [setup]
    user: "0:0"
    network_mode: none
    entrypoint: ["/bin/bash", "/input/seed.sh"]
    command: []
    environment:
      PKI_WEB_PORT: ${PKI_WEB_PORT:-9443}
    secrets:
      - db_backend
      - db_session
    volumes:
      - ./input:/input:ro
      - ./upstream-config:/source:ro
      - backend_config:/target/backend
      - frontend_config:/target/frontend
      - cli_key:/target/cli

networks:
  backend:
    internal: true
  edge: {}

volumes:
  db_data: {}
  backend_config: {}
  frontend_config: {}
  cli_key: {}
  server_socket: {}
  client_socket: {}
  server_log: {}
  client_log: {}
  downloads: {}

secrets:
  db_root:
    file: ./secrets/db-root.pass
  db_backend:
    file: ./secrets/db-backend.pass
  db_session:
    file: ./secrets/db-session.pass
```

[Composeサービスと起動順序](https://docs.docker.com/reference/compose-file/services/) · [Compose volumes](https://docs.docker.com/reference/compose-file/volumes/) · [Compose secrets](https://docs.docker.com/compose/how-tos/use-secrets/)

## 4. 秘密情報・DBスキーマ・初期設定を作る

### 4.1 パスワードとDB初期化ファイル

**Dockerホスト。** 空のプロジェクトで一度だけ実行する。MariaDBのDBスキーマとセッションスキーマは別ファイルで、同梱設定と同じコミットから取り出す。DB用パスワードと保管鍵を同じプロジェクト配下に保存するため、ディレクトリの権限を `0700` に保つ。

```bash
umask 077
test ! -e secrets/db-root.pass
for file in secrets/db-root.pass secrets/db-backend.pass secrets/db-session.pass \
  input/issuing-key.pass input/svault.key input/session.key input/cookie.key; do
  openssl rand -hex 32 > "$file"
done
openssl ecparam -name prime256v1 -genkey -noout -out input/cli.key

install -m 0644 upstream-config/contrib/sql/mariadb-backend-schema.sql initdb/010-backend.sql
install -m 0644 upstream-config/contrib/sql/mariadb-frontend-schema.sql initdb/020-frontend.sql

db_session_pass=$(cat secrets/db-session.pass)
cat > initdb/030-session-user.sql <<EOF
CREATE USER 'openxpki_session'@'%' IDENTIFIED BY '$db_session_pass';
GRANT SELECT, INSERT, UPDATE, DELETE ON openxpki.frontend_session TO 'openxpki_session'@'%';
EOF
unset db_session_pass
chmod 0644 initdb/030-session-user.sql

printf '%s\n' 'Enter the dev-requester password:'
request_hash=$(openssl passwd -5)
printf '%s\n' 'Enter the dev-approver password:'
approver_hash=$(openssl passwd -5)
cat > input/userdb.yaml <<EOF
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
```

2つのWebUIパスワードは別に設定する。SQLの初期化は空のDBボリュームでのみ実行される。`initdb` 内のSQLはMariaDBコンテナ内の非rootユーザーが読めるモードにする。親のプロジェクトディレクトリを `0700` にして他のホストユーザーから隔離する。

[MariaDBの初期化と環境変数](https://mariadb.com/docs/server/server-management/automated-mariadb-deployment-and-administration/docker-and-mariadb/mariadb-server-docker-official-image-environment-variables) · [3.34.4同梱SQL](https://github.com/openxpki/openxpki-config/tree/783005459749a629a4781b28d53363544e30f443/contrib/sql)

### 4.2 設定を名前付きボリュームに配置する

同梱の設定スクリプトで、取得したテンプレートの `tls_server` と `tls_client` をP-256とSHA-256に絞る。鍵用途の `keyEncipherment` と `dataEncipherment` は外し、既存の `digitalSignature` と各EKUを使う。スクリプトのパスはZIPの展開先に置き換える。

```bash
bash /path/to/kit/scripts/configure-ecdsa-profiles.sh \
  upstream-config/config.d/realm.tpl/profile
bash /path/to/kit/scripts/configure-audit-layout.sh upstream-config/log.conf
```

`configure-audit-layout.sh` は、固定イメージで使えるOpenXPKI同梱の監査ログレイアウトを設定する。DBとファイルの両方に、パイプ区切りの監査メッセージを記録する。

次を `input/seed.sh` に保存する。バックエンドとフロントエンドへ各自に必要な設定を配置し、Dockerイメージ内のユーザー名で所有権を設定する。ホスト上でイメージのUID/GIDを調べて権限を変更する作業は不要。

```bash
#!/bin/bash
set -euo pipefail
umask 077

server=/target/backend
client=/target/frontend
cli=/target/cli
test ! -e "$server/config.d"
test ! -e "$client/client.d"
test ! -e "$cli/client.key"

cp -a /source/config.d /source/log.conf /source/template "$server/"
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

chown -hR openxpki:openxpki "$server"
chown -hR openxpkiclient:openxpkiclient "$client"
chmod 0700 "$server" "$client"
chmod 0600 "$crypto" "$db" "$ui" "$server/config.d/system/cli.yaml"
install -m 0600 -o pkiadm -g root /input/cli.key "$cli/client.key"
chown pkiadm:root "$cli"
chmod 0700 "$cli"
printf '%s\n' 'OpenXPKI config and CLI key copied to named volumes'
```

発行CAの設定にあるサンプルのCRL・AIA URLは、この試験では削除する。CRL取得や失効判定は本ノートのmTLS試験とは別に設計する。

```bash
docker compose --profile setup config --quiet
docker compose --profile setup config --services
docker compose run --rm --no-deps seed
```

最後のコマンドが成功すると、`backend_config`、`frontend_config`、`cli_key` が用意される。設定の初期化は一度だけ実行する。途中で失敗した新規プロジェクトは、DBの永続化が始まっていないことを確認してから§9の初期化手順で作り直す。運用済みのDBを残したまま設定を作り直す場合は、既存の `svault.key` と中間CA鍵のパスフレーズを維持する。

[CLI認証、保管鍵、CAトークンの運用](https://openxpki.readthedocs.io/en/master/operation/operations.html) · [同梱WebUI設定](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/client.d/service/webui/default.yaml)

## 5. 中間CAと管理WebUIの証明書を用意する

### 5.1 中間CAのCSRと署名

**Dockerホスト。** §2の公開ルート証明書を `public/root-ca.crt` として置き、独立した経路で受領した指紋と照合する。中間CAの秘密鍵は専用ディレクトリ内で暗号化して作る。

```bash
umask 077
openssl x509 -in public/root-ca.crt -noout -fingerprint -sha256
test ! -e input/issuing-ca.key
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
  -aes-256-cbc -pass file:input/issuing-key.pass -out input/issuing-ca.key
openssl req -new -sha256 -key input/issuing-ca.key -passin file:input/issuing-key.pass \
  -subj '/O=SPK-GW-SEC/CN=SPK-GW-SEC Dev Docker ECDSA Issuing CA 01' -out public/issuing-ca.csr
openssl req -in public/issuing-ca.csr -noout -verify -subject
```

**オフライン環境。** `issuing-ca.csr` を受領し、提出元とSubjectを確認してから、残存有効期間が825日を超える開発ルートで署名する。複数構成の発行CAを並行運用する場合は、それぞれ異なるCNと鍵ペアを使う。

```bash
cd "$HOME/spk-gw-sec-dev-root-ecdsa"
umask 077
test ! -e docker-issuing-ca.crt
openssl req -in issuing-ca.csr -noout -verify -subject

cat > docker-issuing-ca.ext <<'EOF'
[issuing_ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF

openssl x509 -req -in issuing-ca.csr -CA root-ca.crt -CAkey root-ca.key \
  -set_serial "0x$(openssl rand -hex 16)" -days 825 -sha256 \
  -extfile docker-issuing-ca.ext -extensions issuing_ca -out docker-issuing-ca.crt
openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
  -CAfile root-ca.crt docker-issuing-ca.crt
openssl x509 -in docker-issuing-ca.crt -noout -issuer -serial -dates -fingerprint -sha256
```

署名済みの `docker-issuing-ca.crt` をDockerホストへ返し、`public/issuing-ca.crt` として保存する。署名のシリアルと指紋をオフライン側で記録する。

### 5.2 ループバック用のWebUI証明書

**Dockerホスト。** OpenXPKIへの初回ログイン用として、中間CA鍵で管理WebUI証明書を一度署名する。アクセス先が `https://127.0.0.1:9443` のため、IP SANに `127.0.0.1` を含める。このブートストラップ証明書は別途シリアルを記録し、GW・デバイス証明書は§7でOpenXPKIから発行する。

```bash
umask 077
openssl verify -x509_strict -no-CApath -no-CAstore \
  -CAfile public/root-ca.crt public/issuing-ca.crt
cmp <(openssl x509 -in public/issuing-ca.crt -noout -pubkey) \
    <(openssl pkey -in input/issuing-ca.key -passin file:input/issuing-key.pass -pubout)

test ! -e web/tls/private/openxpki.pem
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
  -out web/tls/private/openxpki.pem
openssl req -new -sha256 -key web/tls/private/openxpki.pem \
  -subj '/CN=localhost' -out public/pki-web.csr
cat > public/pki-web.ext <<'EOF'
[web_tls]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
subjectAltName = DNS:localhost,IP:127.0.0.1
EOF

openssl x509 -req -in public/pki-web.csr -CA public/issuing-ca.crt -CAkey input/issuing-ca.key \
  -passin file:input/issuing-key.pass -set_serial "0x$(openssl rand -hex 16)" \
  -days 90 -sha256 -extfile public/pki-web.ext -extensions web_tls -out public/pki-web.crt

openssl verify -x509_strict -no-CApath -no-CAstore -CAfile public/root-ca.crt \
  -untrusted public/issuing-ca.crt -purpose sslserver -verify_ip 127.0.0.1 public/pki-web.crt
openssl x509 -in public/pki-web.crt -noout -serial -dates -fingerprint -sha256
cat public/pki-web.crt public/issuing-ca.crt > web/tls/endentity/openxpki.crt
install -m 0644 public/root-ca.crt web/tls/chain/spk-dev-root.crt
openssl rehash web/tls/chain

sed -E 's/^([[:space:]]*)SSLVerifyClient[[:space:]]+optional_no_ca/\1SSLVerifyClient none/' \
  upstream-config/contrib/apache2-openxpki-site.conf > web/apache.conf
grep -qE '^[[:space:]]*SSLVerifyClient none$' web/apache.conf
```

同梱の起動スクリプトが初回TLS証明書を自動生成しないよう、鍵・証明書チェーン・CAチェーンディレクトリを先に全て配置する。管理WebUIはローカルパスワード認証を使う。GWのmTLSは§8のサーバで個別に確認する。

[公式イメージのWeb起動スクリプト](https://github.com/openxpki/openxpki-docker/blob/master/bin/start-webserver.sh) · [OpenXPKIのTLSファイル配置](https://openxpki.readthedocs.io/en/master/frontend/webservice.html)

## 6. コンテナを起動し、発行CAを登録する

### 6.1 起動とWebUIの確認

```bash
docker compose up -d --wait --wait-timeout 240 web
docker compose ps
docker compose exec -T --user pkiadm server oxi cli ping

curl --noproxy '*' --fail --silent --show-error --location \
  --cacert public/root-ca.crt -o /dev/null -w 'HTTP %{http_code}\n' \
  https://127.0.0.1:9443/webui/democa/
```

`db`、`server`、`client`、`web` の4サービスが起動し、`oxi cli ping` は `result: ok`、WebUIはHTTP 200が目安。別の管理端末から開く場合は、同じローカルポートでSSH転送する。Dockerホスト上のSSHアカウントを置き換える。

```bash
ssh -N -L 127.0.0.1:9443:127.0.0.1:9443 operator@docker-host
```

検証用ブラウザプロファイルのCAストアに、照合済みの `root-ca.crt` を登録して [管理WebUI](https://127.0.0.1:9443/webui/democa/) を開く。**User Login** で申請者と承認者を切り替える。

### 6.2 ルート証明書と中間CAを登録する

**初回のみ。** PEMを `docker compose exec` の標準入力でバックエンドのtmpfsへ一時配置する。CLIキーは `pkiadm` 専用の名前付きボリュームにある。先にエイリアス一覧を確認し、各realmで未登録の場合にそのrealmの `token add` を実行する。オフラインの `rootca` は公開証明書のエイリアスを照会する。

```bash
docker compose exec -T --user pkiadm server \
  oxi api list_aliases --realm rootca -- group=ca-signer revoked=1
docker compose exec -T --user pkiadm server \
  oxi api list_aliases --realm democa -- group=ca-signer revoked=1
```

```bash
docker compose exec -T --user pkiadm server sh -ec \
  'umask 077; mkdir -m 0700 /tmp/spk-ca-import; cat > /tmp/spk-ca-import/root-ca.crt' \
  < public/root-ca.crt
docker compose exec -T --user pkiadm server sh -ec \
  'umask 077; cat > /tmp/spk-ca-import/issuing-ca.crt' \
  < public/issuing-ca.crt
docker compose exec -T --user pkiadm server sh -ec \
  'umask 077; cat > /tmp/spk-ca-import/issuing-ca.key' \
  < input/issuing-ca.key

docker compose exec -T --user pkiadm server sh -ec '
  cd /tmp/spk-ca-import
  trap "rm -f /tmp/spk-ca-import/root-ca.crt /tmp/spk-ca-import/issuing-ca.crt /tmp/spk-ca-import/issuing-ca.key; rmdir /tmp/spk-ca-import" EXIT
  oxi token add --realm rootca --type certsign --cert root-ca.crt
  oxi token add --realm democa --type certsign --cert issuing-ca.crt --key issuing-ca.key
'
docker compose exec -T --user pkiadm server oxi token list --realm democa
```

初回の `democa` では通常 `ca-signer-1` が表示される。署名鍵は暗号化されてDBに保持される。取り込み途中で中断した場合は一覧の `identifier` を `oxi certificate show --identifier ID --certonly` に渡し、入手した証明書のSHA-256指紋を手元の公開証明書と照合してから、未完の登録を再開する。同梱キットを使う場合は `./scripts/compose.sh register-ca` が照合と再開を行う。

[OpenXPKI公式操作手順](https://openxpki.readthedocs.io/en/master/operation/operations.html#setting-up-ca-tokens)

## 7. OpenXPKIでGW・デバイス証明書を発行する

### 7.1 各機器で鍵とCSRを作る

**GW上。**

```bash
set -euo pipefail
umask 077
mkdir -m 0700 "$HOME/spk-gw-sec-gw"
cd "$HOME/spk-gw-sec-gw"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve -out gw.key
openssl req -new -sha256 -key gw.key -subj '/CN=gw.spk-gw-sec.test' \
  -addext 'subjectAltName=DNS:gw.spk-gw-sec.test' -out gw.csr
```

**デバイス上。**

```bash
set -euo pipefail
umask 077
mkdir -m 0700 "$HOME/spk-gw-sec-device"
cd "$HOME/spk-gw-sec-device"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve -out device.key
openssl req -new -sha256 -key device.key -subj '/serialNumber=DEV-0001' -out device.csr
```

### 7.2 WebUIから申請して承認する

| 対象 | WebUIのプロファイル／スタイル | 証明書の確認値 |
| --- | --- | --- |
| GW | TLS/Web Server → Default profile style | DNS SAN `gw.spk-gw-sec.test`、EKU `serverAuth`。 |
| デバイス | TLS Client → IoT Device | Subjectの `serialNumber=DEV-0001`、EKU `clientAuth`。 |

1. `dev-requester` で **Request → Request certificate** を開く。プロファイルとスタイルの選択後、**Upload CSR (PKCS10)** で外部生成CSRを入力する。対象のHostnameまたはSerial Numberを確認して申請する。
2. `dev-approver` の **Home → My Tasks** で機器IDと申請者を照合し、承認する。
3. `SUCCESS` になったら各証明書をPEMで取得し、GWに `gw.crt`、デバイスに `device.crt` として置く。両機器の作業ディレクトリに照合済みの `root-ca.crt` と `issuing-ca.crt` を配布する。各機器の秘密鍵は生成した機器内で保持する。

GW名が内部DNSで解決できず、WebUIがポリシー違反を表示した場合は、まずラボのDNS登録を確認する。DNSを置かない隔離ラボでは、申請者が保留理由にDNS未登録と記録し、承認者が実機の管理記録からGW名・IP・CSRを照合したうえで、手動承認を記録する。同梱ワークフローは理由の入力と承認をサポートする。§8では `--resolve` でGWの実IPに接続しつつ証明書のSANを検証する。

[OpenXPKIのCSR申請と承認](https://openxpki.readthedocs.io/en/master/lifecycle/request.html) · [証明書プロファイル](https://openxpki.readthedocs.io/en/master/backend/profiles.html) · [同梱の承認ワークフロー](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/workflow/def/certificate_signing_request_v2.yaml)

## 8. GWとデバイス間のmTLSを確認する

**GW上。** `192.0.2.20` は例示IP。GWの隔離LAN側IPに置換する。TCP 8443は試験端末から到達できるようにする。

```bash
cd "$HOME/spk-gw-sec-gw"
openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt \
  -untrusted issuing-ca.crt -purpose sslserver -verify_hostname gw.spk-gw-sec.test gw.crt
cmp <(openssl x509 -in gw.crt -noout -pubkey) <(openssl pkey -in gw.key -pubout)

GW_IP=192.0.2.20
openssl s_server -accept "$GW_IP:8443" -tls1_3 -www \
  -sigalgs ecdsa_secp256r1_sha256 \
  -cert gw.crt -key gw.key -cert_chain issuing-ca.crt \
  -CAfile root-ca.crt -verifyCAfile root-ca.crt -no-CApath -no-CAstore \
  -Verify 2 -verify_return_error
```

**デバイス上。** OpenSSLバックエンドのcurlで、実際のGWアドレスへ接続する。

```bash
cd "$HOME/spk-gw-sec-device"
openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt \
  -untrusted issuing-ca.crt -purpose sslclient device.crt
cmp <(openssl x509 -in device.crt -noout -pubkey) <(openssl pkey -in device.key -pubout)
openssl x509 -in device.crt -outform PEM > device-chain.pem
openssl x509 -in issuing-ca.crt -outform PEM >> device-chain.pem

GW_IP=192.0.2.20
GW_NAME=gw.spk-gw-sec.test
opts=(--noproxy '*' --connect-timeout 5 --max-time 10 --fail --silent --show-error
      --tlsv1.3 --tls-max 1.3 --cacert root-ca.crt)
url="https://$GW_NAME:8443/"
resolve="$GW_NAME:8443:$GW_IP"

curl "${opts[@]}" --resolve "$resolve" --cert device-chain.pem --key device.key \
  -o mtls-ok.html -w 'HTTP %{http_code}\n' "$url"

if curl "${opts[@]}" --resolve "$resolve" -o /dev/null "$url"; then
  printf '%s\n' 'FAIL: client certificate was not required'
fi
if curl "${opts[@]}" --resolve "wrong.spk-gw-sec.test:8443:$GW_IP" \
  --cert device-chain.pem --key device.key \
  -o /dev/null https://wrong.spk-gw-sec.test:8443/; then
  printf '%s\n' 'FAIL: server hostname mismatch was accepted'
fi
```

正常系はHTTP 200とGWログのデバイス証明書検証成功の両方を確認する。負の試験では、証明書未提示とSAN不一致の理由を確認する。追加でGW上の別端末から `openssl verify -CAfile root-ca.crt -untrusted issuing-ca.crt -purpose sslclient gw.crt` が用途不一致を返すことを確認できる。試験後はGW側の `s_server` を Ctrl+C で停止する。

[OpenSSL s_server](https://docs.openssl.org/3.0/man1/openssl-s_server/) · [curlの証明書と名前の指定](https://curl.se/docs/manpage.html)

## 9. 停止・バックアップ・片付け

| 目的 | コマンドと対象 |
| --- | --- |
| 一時停止 | `docker compose stop`。再開は `docker compose up -d --wait web`。 |
| コンテナとネットワークを片付ける | `docker compose down --remove-orphans`。名前付きボリュームとプロジェクトディレクトリは残る。 |
| この試験環境を完全に初期化する | 必要なデータを退避した後、`docker compose down --volumes --remove-orphans`。DB・設定・CLIキー・ログ・ソケットのプロジェクト用ボリュームを削除する。 |
| ホストのファイルも片付ける | プロジェクトディレクトリには暗号化した中間CA鍵、秘密値、SQL、WebUI鍵が含まれる。必要なバックアップを保護したうえで、当該ディレクトリと検証用ブラウザプロファイルを片付ける。オフラインの開発ルートは別管理。 |

停止前にDBを退避する例。ダンプと `input/svault.key`、中間CA鍵と解錠用パスフレーズ、設定・イメージの版を対応づけ、秘密を含むバックアップとして管理する。

```bash
umask 077
install -d -m 0700 backup
docker compose exec -T db sh -ec '
  export MYSQL_PWD="$(cat /run/secrets/db_root)"
  exec mariadb-dump --user=root --single-transaction --databases openxpki
' > backup/openxpki.sql
test -s backup/openxpki.sql
```

削除後に対象だけを確認する例。別プロジェクトと共有されることがあるDockerイメージは、必要に応じて個別に管理する。

```bash
docker ps -a --filter label=com.docker.compose.project=spk-gw-sec-pki-ecdsa
docker volume ls --filter label=com.docker.compose.project=spk-gw-sec-pki-ecdsa
docker network ls --filter label=com.docker.compose.project=spk-gw-sec-pki-ecdsa
```

[Docker Compose downの削除対象](https://docs.docker.com/reference/cli/docker/compose/down/) · [MariaDBコンテナのバックアップ](https://mariadb.com/docs/server/server-management/automated-mariadb-deployment-and-administration/docker-and-mariadb/container-backup-and-restoration)

## 10. 起動時の切り分け

| 症状 | 確認する点 |
| --- | --- |
| `server` が `trying to set layout for AuditDBI` と `Can't locate .../JSON.pm` を出して終了 | 同梱キットの場合は[READMEの復旧手順](../README.md#auditdbi-のjsonレイアウトで起動に失敗した場合)を使う。手動構築済みの場合は、次の手順で既存のバックエンド設定を修正する。 |
| `server` がDBに接続できない | `docker compose logs db server`。古いDBボリュームを再利用していないか、`010-backend.sql` と `020-frontend.sql` が初期化対象だったか、内部ネットワークとDB認証設定を確認する。 |
| WebUIが502／ログインに失敗 | `docker compose logs client web`。Unixソケット用ボリュームが共有されているか、`frontend_session` と `openxpki_session` が作成されたかを確認する。 |
| Webコンテナが自己署名証明書を作ろうとする／読取専用エラー | §5.2の `web/tls/endentity/openxpki.crt`、`web/tls/private/openxpki.pem` と `web/tls/chain/` を起動前に置いたか確認する。 |
| `oxi token add` が署名鍵を取り込めない | `pkiadm` のCLI認証、登録先realm、証明書と鍵の一致、`svault`、中間CA鍵のパスフレーズとバックエンドの `secret.default` を確認する。 |
| WebUI証明書のIP照合が失敗 | URLが `127.0.0.1` か、WebUI証明書にIP SAN `127.0.0.1` があるか、検証用ブラウザが開発ルートを信頼しているかを確認する。 |

手動で構築した環境は、実際のキット展開先を指定して次を実行する。既存の設定ボリュームを、書き込み権限のある `seed` サービスから更新する。

```bash
docker compose run --rm --no-deps -T --entrypoint /bin/bash seed \
  -s -- /target/backend/log.conf < /path/to/kit/scripts/configure-audit-layout.sh
docker compose up -d --wait web
```

### 検証範囲

この手動構築手順は、Compose定義、起動コマンド、DBスキーマ、設定項目を公式資料と3.34.4の設定ソースに照合した。YAMLとシェルの構文、設定テンプレートの差し替え、OpenSSLによるCAチェーン生成とmTLSの正常・拒否試験をローカルで確認した。同梱キットを使ったCompose起動、OpenXPKIによる機器証明書発行、3件のmTLS試験の実測結果は [WSL2の実行記録](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#6-wsl2実行ログによる判定) を参照する。

署名方式の確認には `openssl x509 -in device.crt -noout -text` を使う。階層内の各証明書の `Signature Algorithm` が `ecdsa-with-SHA256`、`ASN1 OID` が `prime256v1` であることを確認する。
