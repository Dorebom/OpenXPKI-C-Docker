# SPK-GW-SEC｜OpenXPKI Community 開発PKI・mTLSセットアップ

版 1.0.0 · 2026-12-19（JST） · ECDSA P-256版

[資料一覧（MOC）](../MOC.md) · [WSL2で同梱キットを使う手順と実測結果](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md)

専用のオフライン開発ルートCAで中間CAに署名し、OpenXPKI Communityをオンラインの発行CAとして運用する。GWのサーバ証明書とデバイスのクライアント証明書をOpenXPKIで発行し、隔離LAN上でデバイスからGWへのmTLS接続を確認する。

ルートCA・中間CA・WebUI・GW・デバイスは **EC P-256（`prime256v1`）** の鍵を用いる。証明書署名は **`ecdsa-with-SHA256`**。RSA版を利用中の場合は専用のECDSA環境を作り、必要な端末へ新しいルート証明書と機器証明書を配布する。

## 0. 事前準備｜開発ルートCA証明書を発行する

**担当は開発ルートCA管理者（PKI担当者）**。OpenXPKIのインストール前に、ネットワークを切り離したLinux環境で実行する。ネットワークアダプターを無効化した専用VMでもよい。接続を切る前にBashとOpenSSL 3.xを用意し、日時が正しいことを確認する。OpenXPKI管理者を兼務する場合は、操作する環境を切り替える。

### 0.1 秘密鍵を生成し、自己署名する

開発ルートCAを新規に立ち上げるときに一度だけ実行する。秘密鍵生成時に独立したパスフレーズを入力する。証明書の発行時には同じパスフレーズで鍵を解錠する。作業ディレクトリが既に存在する場合、最初の `mkdir` で停止する。既存の開発ルートがある場合は発行済み証明書の指紋を照合し、そのルートを引き続き使う。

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
```

この例では有効期間を3650日とし、`pathlen:1` で配下の非自己発行中間CAを1段までに制限する。

### 0.2 自己署名・属性・指紋を確認する

```bash
cd "$HOME/spk-gw-sec-dev-root-ecdsa"
openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
  -CAfile root-ca.crt root-ca.crt
openssl x509 -in root-ca.crt -noout -subject -issuer -serial -dates \
  -ext basicConstraints,keyUsage
openssl x509 -in root-ca.crt -noout -fingerprint -sha256 | tee root-ca-fingerprint.txt
```

`root-ca.crt: OK`、SubjectとIssuerの一致、`CA:TRUE`、`pathlen:1`、証明書署名とCRL署名の鍵用途を確認する。シリアル番号・有効期間・SHA-256指紋を発行記録に残す。

### 0.3 保管と引き渡し

| ファイル | 保管・引き渡し |
| --- | --- |
| `root-ca.key` | 開発ルートCA管理者がオフライン環境で保管し、暗号化した鍵のバックアップとパスフレーズを別に管理する。§3.3の中間CA署名時に使う。 |
| `root-ca.crt` | 公開ルート証明書。CAホストを用意したらOpenXPKI管理者へ渡し、§4.1で受領時の指紋を照合して登録する。GW・デバイスへの配布は§5.2で行う。 |
| `root-ca-fingerprint.txt` | 照合用のSHA-256指紋。証明書の受け渡しとは別の、信頼できる経路でOpenXPKI管理者に伝える。 |

[OpenSSL genpkey](https://docs.openssl.org/3.0/man1/openssl-genpkey/) · [OpenSSL req](https://docs.openssl.org/3.0/man1/openssl-req/) · [OpenSSL verify](https://docs.openssl.org/3.0/man1/openssl-verify/)

## 1. 構成と前提

| 役割 | 実行場所・例 | 用途 |
| --- | --- | --- |
| 開発ルートCA | ネットワークを切ったLinux環境 | 暗号化したルート秘密鍵を保持し、中間CAのCSRに署名する。 |
| OpenXPKI Community | 新規 Debian 12 Bookworm / amd64 VM、`pki.spk-gw-sec.test` | MariaDB・Apache・OpenXPKIを同居させる。WebUIは管理端末のみに公開する。 |
| GW | `gw.spk-gw-sec.test`、TCP 8443 | GW上のOpenSSL試験サーバが証明書を提示し、デバイス証明書を必須にする。 |
| デバイス | シリアル番号 `DEV-0001` | 機器内で鍵とCSRを生成する。Linux相当の検証端末ならOpenSSLとcurlで確認できる。 |

```mermaid
flowchart TD
    R["開発ルートCA"] -->|"中間CAに署名"| CA["OpenXPKI 発行CA"]
    CA -->|"サーバ証明書を発行"| GW["GW"]
    CA -->|"クライアント証明書を発行"| D["デバイス"]
    D -->|"mTLSで接続"| GW
```

- 証明書発行はWebUIへのCSR提出と承認で行う。最初に発行・信頼チェーン・通信を確認し、ESTの導入は独立して評価できるようにする。
- CA名、GW名、IPアドレスは例。管理端末でCA名、CAホストとデバイスでGW名を解決できるよう、ラボのDNSまたは各ホストの hosts を設定する。§7のcurlは `--resolve` でもGW名と実IPを対応づける。ドメイン名を変更する場合はCSR、SAN、URLをそろえる。
- コマンド例はBashとOpenSSL 3.xを前提にする。各ホストの時刻を同期し、GWのTCP 8443は試験デバイスから到達できるようにする。移送するのはCSRと公開証明書。ルート・GW・デバイスの秘密鍵はそれぞれの生成先で保持する。
- CAホストの手順は管理者が `sudo -i` で入ったBashで実行する。各節の実行場所に従い、失敗したコマンドを解消してから次へ進む。CAホストの作業ディレクトリは `/root/spk-gw-sec-dev-pki` とする。

[OpenXPKIのDebian導入手順](https://openxpki.readthedocs.io/en/master/getting-started/quickstart.html) · [3.34.4の同梱設定](https://github.com/openxpki/openxpki-config/tree/783005459749a629a4781b28d53363544e30f443)

## 2. OpenXPKI Communityをインストールする

### 2.1 パッケージとサービス

**CAホスト。** 本ノートは3.34.4のパッケージと同梱設定を基準にした。署名付きリポジトリの3.34.4以上の候補を使い、実際の `oxi --version` を記録する。同梱設定、DBスキーマ、プログラムを同じパッケージ系列でそろえる。新しい版で設定ファイルの構造が異なる場合は、同梱設定を確認して該当箇所を対応づける。

```bash
set -euo pipefail
umask 077
mkdir -m 0700 /root/spk-gw-sec-dev-pki
cd /root/spk-gw-sec-dev-pki

. /etc/os-release
test "$ID" = debian
test "$VERSION_CODENAME" = bookworm
test "$(dpkg --print-architecture)" = amd64

apt-get update
apt-get install ca-certificates curl gnupg locales openssl python3 \
  apache2 mariadb-server libdbd-mariadb-perl

sed -i 's/^# *en_US.UTF-8 UTF-8$/en_US.UTF-8 UTF-8/' /etc/locale.gen
grep -qxF 'en_US.UTF-8 UTF-8' /etc/locale.gen ||
  printf '%s\n' 'en_US.UTF-8 UTF-8' >> /etc/locale.gen
locale-gen
locale -a | grep -Fx 'en_US.utf8'

curl --proto '=https' --fail --silent --show-error \
  https://packages.openxpki.org/v3/bookworm/Release.key \
  --output openxpki-release.key
gpg --batch --with-colons --show-keys openxpki-release.key > openxpki-release-key.info
test "$(awk -F: '$1=="fpr" {print $10; exit}' openxpki-release-key.info)" = \
  0A857FC5DFA8C6BE2A85A8D668ACB0D02C23C909
gpg --batch --yes --dearmor --output /usr/share/keyrings/openxpki.pgp openxpki-release.key
chmod 0644 /usr/share/keyrings/openxpki.pgp

cat > /etc/apt/sources.list.d/openxpki.sources <<'EOF'
Types: deb
URIs: https://packages.openxpki.org/v3/bookworm/
Suites: bookworm
Components: release
Signed-By: /usr/share/keyrings/openxpki.pgp
EOF
chmod 0644 /etc/apt/sources.list.d/openxpki.sources

apt-get update
candidate=$(apt-cache policy libopenxpki-perl | awk '$1 == "Candidate:" {print $2}')
dpkg --compare-versions "$candidate" ge 3.34.4
systemctl stop apache2
apt-get install libopenxpki-perl openxpki-cgi-session-driver openxpki-i18n
oxi --version
systemctl enable --now mariadb
```

VMのネットワーク側で、管理端末からCAホストのTCP 443と管理用SSHへの到達に絞る。MariaDBへの接続は同一ホスト内で行う。サービス名は3.34.4のパッケージ定義に合わせ、`openxpki-serverd` と `openxpki-clientd` を使う。鍵指紋が異なる場合は、公式の鍵更新情報と照合してから導入する。

[パッケージの署名鍵と導入手順](https://openxpki.readthedocs.io/en/master/getting-started/quickstart.html#debian-builds) · [サーバーサービス定義](https://github.com/openxpki/openxpki/blob/v3.34.4/package/debian/core/libopenxpki-perl.openxpki-serverd.service) · [OpenXPKI公式サイトのリリース情報](https://www.openxpki.org/)

### 2.2 MariaDBとWebUIセッション

**CAホスト。** 新規DBで一度実行する。WebUI用アカウントの権限はセッションテーブルに限定する。3.34.4の同梱WebUI設定は `session.database` を使う。

```bash
cd /root/spk-gw-sec-dev-pki
umask 077
PKI_DB_PASS=$(openssl rand -hex 32)
PKI_SESSION_PASS=$(openssl rand -hex 32)
PKI_SESSION_KEY=$(openssl rand -hex 32)
PKI_COOKIE_KEY=$(openssl rand -hex 32)
export PKI_DB_PASS PKI_SESSION_PASS PKI_SESSION_KEY PKI_COOKIE_KEY

mariadb <<SQL
CREATE DATABASE openxpki CHARACTER SET utf8;
CREATE USER 'openxpki'@'localhost' IDENTIFIED BY '$PKI_DB_PASS';
CREATE USER 'openxpki_session'@'localhost' IDENTIFIED BY '$PKI_SESSION_PASS';
GRANT ALL ON openxpki.* TO 'openxpki'@'localhost';
SQL

schema=/usr/share/doc/libopenxpki-perl/examples
mariadb openxpki < "$schema/mariadb-backend-schema.sql"
mariadb openxpki < "$schema/mariadb-frontend-schema.sql"
mariadb <<'SQL'
GRANT SELECT, INSERT, UPDATE, DELETE
  ON openxpki.frontend_session TO 'openxpki_session'@'localhost';
SQL

python3 - <<'PY'
import os
from pathlib import Path

changes = {
    Path("/etc/openxpki/config.d/system/database.yaml"): {
        "passwd: openxpki": "passwd: " + os.environ["PKI_DB_PASS"],
    },
    Path("/etc/openxpki/client.d/service/webui/default.yaml"): {
        "password: mysecret": "password: " + os.environ["PKI_SESSION_PASS"],
        "encrypt_key: SessionSecret": "encrypt_key: " + os.environ["PKI_SESSION_KEY"],
        "cookey: TheCookieMonster": "cookey: " + os.environ["PKI_COOKIE_KEY"],
    },
}
pending = {}
for path, replacements in changes.items():
    content = path.read_text()
    lines = content.splitlines(keepends=True)
    for old, new in replacements.items():
        hits = [i for i, line in enumerate(lines) if line.strip() == old]
        if len(hits) != 1:
            raise SystemExit(f"{path}: 同梱設定と異なるため {old.split(':')[0]} を確認")
        i = hits[0]
        lines[i] = lines[i].replace(old, new, 1)
    pending[path] = "".join(lines)
for path, content in pending.items():
    path.write_text(content)
PY

chown root:openxpki /etc/openxpki/config.d/system/database.yaml
chmod 0640 /etc/openxpki/config.d/system/database.yaml
chown root:openxpkiclient /etc/openxpki/client.d/service/webui/default.yaml
chmod 0640 /etc/openxpki/client.d/service/webui/default.yaml
unset PKI_DB_PASS PKI_SESSION_PASS PKI_SESSION_KEY PKI_COOKIE_KEY
mariadb openxpki -e "SHOW TABLES LIKE 'frontend_session';"
```

[DB初期化とスキーマ](https://openxpki.readthedocs.io/en/master/getting-started/quickstart.html#database-setup) · [3.34.4同梱のWebUI設定](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/client.d/service/webui/default.yaml)

### 2.3 CLI認証、保管鍵、WebUIの運用者

**CAホスト。** CLI管理キー、データ保管用の対称鍵、中間CA秘密鍵の解錠用パスフレーズを生成する。OpenXPKIのデータ保管鍵（`svault`）は初回のトークン登録前に設定し、後の復元用にDBバックアップと対応づけて保管する。

```bash
cd /root/spk-gw-sec-dev-pki
umask 077
install -d -m 0700 /root/.oxi
test ! -e /root/.oxi/client.key
openssl ecparam -name prime256v1 -genkey -noout -out /root/.oxi/client.key
chmod 0600 /root/.oxi/client.key

{
  printf '%s\n' 'auth:' '  spk-dev-bootstrap:' '    role: System' '    key: |'
  openssl pkey -in /root/.oxi/client.key -pubout | sed 's/^/      /'
} > cli.yaml
install -m 0640 -o root -g openxpki cli.yaml /etc/openxpki/config.d/system/cli.yaml

openssl rand -hex 32 > issuing-key.pass
openssl rand -hex 32 > svault.key
python3 - <<'PY'
from pathlib import Path

p = Path("/etc/openxpki/config.d/system/crypto.yaml")
s = p.read_text()
replacements = {
    "        value: root\n": "        value: '" + Path("issuing-key.pass").read_text().strip() + "'\n",
    "        value: you must put your own 64 characters key here ##SVAULTKEY##\n":
        "        value: '" + Path("svault.key").read_text().strip() + "'\n",
}
for old, new in replacements.items():
    if s.count(old) != 1:
        raise SystemExit("crypto.yaml を確認し、secret.default.value と secret.svault.value を設定")
    s = s.replace(old, new, 1)
p.write_text(s)
PY
chown root:openxpki /etc/openxpki/config.d/system/crypto.yaml
chmod 0640 /etc/openxpki/config.d/system/crypto.yaml
```

WebUIに、申請者 `dev-requester` と承認者 `dev-approver` を設定する。各 `openssl passwd -5` のプロンプトでは別のパスワードを入力し、パスワードマネージャーに保存する。

```bash
cd /root/spk-gw-sec-dev-pki
umask 077
install -d -m 0750 -o root -g openxpki /etc/openxpki/local

printf '%s\n' 'Enter the dev-requester password:'
request_hash=$(openssl passwd -5)
printf '%s\n' 'Enter the dev-approver password:'
approver_hash=$(openssl passwd -5)

cat > dev-userdb.yaml <<EOF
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
install -m 0640 -o root -g openxpki dev-userdb.yaml /etc/openxpki/local/dev-userdb.yaml

sed -i 's@LOCATION: /home/pkiadm/userdb.yaml@LOCATION: /etc/openxpki/local/dev-userdb.yaml@' \
  /etc/openxpki/config.d/realm.tpl/auth/connector.yaml
sed -i '/^Testing:/,/^$/d' /etc/openxpki/config.d/realm.tpl/auth/stack.yaml
sed -i 's@https://pki\.example\.com/webui/@https://pki.spk-gw-sec.test/webui/@g' \
  /etc/openxpki/config.d/system/realms.yaml

grep -F '/etc/openxpki/local/dev-userdb.yaml' /etc/openxpki/config.d/realm.tpl/auth/connector.yaml
```

`/etc/openxpki/config.d/realm.tpl/profile/default.yaml` の `extensions` から、配布先がサンプルの `crl_distribution_points` と `authority_info_access` の2ブロックを削除する。この疎通試験ではチェーンを明示して渡し、失効確認用の配布サービスは試験対象から外す。

ZIPに同梱の設定スクリプトで、`tls_server` と `tls_client` をP-256とSHA-256に絞る。EC鍵に適した `digitalSignature` と各EKUを使う。スクリプトのパスはZIPの展開先に置き換える。

```bash
bash /path/to/kit/scripts/configure-ecdsa-profiles.sh \
  /etc/openxpki/config.d/realm.tpl/profile
```

[CLI認証と対称鍵](https://openxpki.readthedocs.io/en/master/operation/operations.html) · [LocalPasswordのユーザーDB形式](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/auth/connector.yaml) · [証明書プロファイル](https://openxpki.readthedocs.io/en/master/backend/profiles.html)

## 3. 中間CAを発行する

### 3.1 発行済みの開発ルートCAを確認する

§0で発行した `root-ca.crt` の指紋を発行記録と照合し、ルートCAの残存有効期間が§3.3で発行する中間CAの有効期間をカバーすることを確認する。中間CAの署名時は、オフライン環境の `root-ca.key` とパスフレーズを使用する。

### 3.2 中間CAの鍵とCSRを生成する

**CAホスト。** §2.3の `issuing-key.pass` で中間CAの鍵を暗号化する。同じ値がOpenXPKIの `secret.default.value` に設定されていることが必要。

```bash
cd /root/spk-gw-sec-dev-pki
umask 077
test ! -e issuing-ca.key
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve \
  -aes-256-cbc -pass file:issuing-key.pass -out issuing-ca.key
openssl req -new -sha256 -key issuing-ca.key -passin file:issuing-key.pass \
  -subj '/O=SPK-GW-SEC/CN=SPK-GW-SEC Dev ECDSA Issuing CA 01' -out issuing-ca.csr
openssl req -in issuing-ca.csr -noout -verify -subject
```

`issuing-ca.csr` をオフライン環境へ渡す。秘密鍵とパスフレーズはCAホストに置く。

### 3.3 開発ルートCAで中間CAに署名する

**オフラインのルートCA環境。** CSRの提出元とSubjectを照合する。中間CAの拡張はルート側で指定する。`pathlen:0` により中間CAはエンドエンティティ証明書を発行する階層になる。

```bash
cd "$HOME/spk-gw-sec-dev-root-ecdsa"
umask 077
test ! -e issuing-ca.crt
openssl req -in issuing-ca.csr -noout -verify -subject

cat > issuing-ca.ext <<'EOF'
[issuing_ca]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF

openssl x509 -req -in issuing-ca.csr -CA root-ca.crt -CAkey root-ca.key \
  -set_serial "0x$(openssl rand -hex 16)" -days 825 -sha256 \
  -extfile issuing-ca.ext -extensions issuing_ca -out issuing-ca.crt

openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
  -CAfile root-ca.crt issuing-ca.crt
openssl x509 -in issuing-ca.crt -noout -subject -issuer -serial -dates -fingerprint -sha256
```

期待結果は `issuing-ca.crt: OK`。ルート側で証明書とシリアルを記録し、`root-ca.crt` と `issuing-ca.crt` をCAホストへ戻す。この手順は中間CAの署名に必要な最小構成であり、ルートCAの発行台帳・CRL運用が必要になった段階では `clca` または `openssl ca` の管理手順を用いる。

[OpenSSL x509](https://docs.openssl.org/3.0/man1/openssl-x509/) · [RFC 5280の基本制約と鍵用途](https://datatracker.ietf.org/doc/html/rfc5280) · [OpenXPKIプロジェクトのclca](https://github.com/openxpki/clca)

## 4. OpenXPKIに発行CAを登録する

### 4.1 証明書と署名鍵の登録

**CAホスト。** ルート証明書の指紋を§0.2の発行記録と照合する。中間CA証明書の公開鍵と、中間CA秘密鍵から導出した公開鍵が一致することを確認する。

```bash
cd /root/spk-gw-sec-dev-pki
umask 077
openssl x509 -in root-ca.crt -noout -fingerprint -sha256
openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt issuing-ca.crt
openssl x509 -in issuing-ca.crt -noout -pubkey > issuing-cert.pub
openssl pkey -in issuing-ca.key -passin file:issuing-key.pass -pubout > issuing-key.pub
cmp issuing-cert.pub issuing-key.pub

systemctl enable openxpki-serverd openxpki-clientd
systemctl restart openxpki-serverd
oxi cli ping

oxi token add --realm rootca --type certsign --cert root-ca.crt
oxi token add --realm democa --type certsign --cert issuing-ca.crt --key issuing-ca.key
oxi token list --realm democa
```

`oxi cli ping` で `result: ok` が返る。初回の `democa` の発行トークンは通常 `ca-signer-1`。`rootca` に渡すのは公開証明書のみ。`democa` の署名鍵は同梱設定のDATAPOOLに暗号化して保管される。登録を再開する場合は、先に `oxi api list_aliases --realm rootca -- group=ca-signer revoked=1` と `oxi api list_aliases --realm democa -- group=ca-signer revoked=1` で既存のエイリアスを照会する。公開証明書を照合し、未登録のrealmだけで `token add` を実行する。

[CAトークンの公式手順](https://openxpki.readthedocs.io/en/master/operation/operations.html#setting-up-ca-tokens) · [3.34.4のトークン登録実装](https://github.com/openxpki/openxpki/blob/v3.34.4/core/server/OpenXPKI/Client/API/Command/token/add.pm)

### 4.2 管理WebUIのHTTPS

**CAホスト。** WebUIに最初に入るための短期管理サーバ証明書だけを、中間CA鍵でローカル署名する。サーバ名は実際に管理端末が使う `pki.spk-gw-sec.test`。この証明書のシリアルは別途記録する。GW用・デバイス用の証明書は§5でOpenXPKIの発行履歴に残す。

```bash
cd /root/spk-gw-sec-dev-pki
umask 077
test ! -e pki-web.key
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve -out pki-web.key
openssl req -new -sha256 -key pki-web.key -subj '/CN=pki.spk-gw-sec.test' -out pki-web.csr

cat > pki-web.ext <<'EOF'
[web_tls]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
subjectAltName = DNS:pki.spk-gw-sec.test
EOF

openssl x509 -req -in pki-web.csr -CA issuing-ca.crt -CAkey issuing-ca.key \
  -passin file:issuing-key.pass -set_serial "0x$(openssl rand -hex 16)" \
  -days 90 -sha256 -extfile pki-web.ext -extensions web_tls -out pki-web.crt
openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt \
  -untrusted issuing-ca.crt -purpose sslserver -verify_hostname pki.spk-gw-sec.test pki-web.crt
openssl x509 -in pki-web.crt -noout -serial -dates -fingerprint -sha256

install -d -m 0755 /etc/openxpki/tls/endentity /etc/openxpki/tls/chain
install -d -m 0700 /etc/openxpki/tls/private
cat pki-web.crt issuing-ca.crt > pki-web-chain.pem
install -m 0644 pki-web-chain.pem /etc/openxpki/tls/endentity/openxpki.crt
install -m 0600 pki-web.key /etc/openxpki/tls/private/openxpki.pem
install -m 0644 root-ca.crt /etc/openxpki/tls/chain/spk-dev-root.crt
openssl rehash /etc/openxpki/tls/chain

site=/etc/apache2/sites-available/spk-gw-sec-dev.conf
sed -E 's/^([[:space:]]*)SSLVerifyClient[[:space:]]+optional_no_ca/\1SSLVerifyClient none/' \
  /usr/share/doc/libopenxpki-perl/examples/apache2-openxpki-site.conf > "$site"
chmod 0644 "$site"
a2enmod headers macro proxy proxy_http rewrite ssl
a2dissite openxpki 000-default
if test -L /etc/apache2/sites-enabled/default-ssl.conf; then
  a2dissite default-ssl
fi
a2ensite spk-gw-sec-dev
apache2ctl configtest
systemctl enable apache2
systemctl restart apache2
systemctl restart openxpki-clientd
systemctl is-active mariadb openxpki-serverd openxpki-clientd apache2
```

Apacheの `SSLVerifyClient none` は**管理WebUIのパスワード認証用**。§7ではGW側の試験サーバがクライアント証明書を必須にする。管理端末で指紋を確認した `root-ca.crt` を検証用ブラウザの信頼ストアに入れ、[WebUIの例](https://pki.spk-gw-sec.test/webui/democa/)を開く。ログイン方式 **User Login** で両アカウントが使えることを確認する。CLIだけ先に動作を切り分ける場合は、CAホスト上で次を使う。

```bash
curl --noproxy '*' --fail --silent --show-error --location \
  --cacert root-ca.crt --resolve pki.spk-gw-sec.test:443:127.0.0.1 \
  -o /dev/null -w 'HTTP %{http_code}\n' https://pki.spk-gw-sec.test/webui/democa/
```

WebUIを継続運用する場合は、OpenXPKIでWebUI用の次回サーバ証明書を発行し、Apacheを再読み込みする。Apacheに配備した鍵の元コピーとステージング用のパスフレーズ・保管鍵ファイルは、登録・復元用の保管を確認してから整理する。

[Webserviceの証明書配置](https://openxpki.readthedocs.io/en/master/frontend/webservice.html) · [同梱Apache設定](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/contrib/apache2-openxpki-site.conf)

## 5. GW・デバイス用証明書をOpenXPKIで発行する

### 5.1 鍵とCSRを各機器で生成する

**GW上。**

```bash
set -euo pipefail
umask 077
mkdir -m 0700 "$HOME/spk-gw-sec-gw"
cd "$HOME/spk-gw-sec-gw"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve -out gw.key
openssl req -new -sha256 -key gw.key -subj '/CN=gw.spk-gw-sec.test' \
  -addext 'subjectAltName=DNS:gw.spk-gw-sec.test' -out gw.csr
openssl req -in gw.csr -noout -verify -subject
```

**デバイス上。**

```bash
set -euo pipefail
umask 077
mkdir -m 0700 "$HOME/spk-gw-sec-device"
cd "$HOME/spk-gw-sec-device"
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 -pkeyopt ec_param_enc:named_curve -out device.key
openssl req -new -sha256 -key device.key -subj '/serialNumber=DEV-0001' -out device.csr
openssl req -in device.csr -noout -verify -subject
```

GWとデバイスから持ち出すのは `gw.csr` と `device.csr`。実機にTPMやセキュアエレメントを使う場合は、機器の鍵生成・CSR生成機能でこの工程を置き換える。

### 5.2 WebUIで申請・承認する

| 申請対象 | Community同梱プロファイル | 承認時に照合する値 |
| --- | --- | --- |
| GW | TLS/Web Server（`tls_server`）→ Default profile style | Hostnameが `gw.spk-gw-sec.test`。最終証明書のDNS SANが同じ値で、EKUが `serverAuth`。 |
| デバイス | TLS Client（`tls_client`）→ IoT Device | Serial Numberが `DEV-0001`。最終証明書のSubjectの `serialNumber` が同じ値で、EKUが `clientAuth`。 |

1. `democa` に `dev-requester` でログインし、**Request → Request certificate** を選ぶ。
2. 表にあるプロファイルとスタイルを選び、**Upload CSR (PKCS10)** で外部生成CSRを入力する。GWはHostname、デバイスはSerial Numberを明示的に確認する。所有者・申請理由など、画面の必須項目を入力して提出する。
3. `dev-approver` に切り替え、**Home → My Tasks** の保留申請を開く。機器台帳、申請者、CSR、プロファイルを照合して承認する。最終証明書のSubjectとSANはプロファイルから構成されるので、CSRに書いた値と発行結果の両方を確認する。
4. `SUCCESS` になったらエンドエンティティ証明書のPEMを取得し、それぞれ `gw.crt`、`device.crt` として機器へ戻す。両機器へ、照合済みの `root-ca.crt` と `issuing-ca.crt` も配布する。

[WebUIのCSR・承認フロー](https://openxpki.readthedocs.io/en/master/lifecycle/request.html) · [TLS Serverプロファイル](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/profile/tls_server.yaml) · [TLS Clientプロファイル](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/profile/tls_client.yaml)

## 6. 発行結果を検証する

**GW上。** 名前・証明書用途・チェーン・秘密鍵との対応を確認する。中間CAをチェーンとして送り、信頼ストアはルート証明書に分ける。

```bash
cd "$HOME/spk-gw-sec-gw"
openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt \
  -untrusted issuing-ca.crt -purpose sslserver -verify_hostname gw.spk-gw-sec.test gw.crt
openssl x509 -in gw.crt -noout -subject -issuer -serial -dates -ext subjectAltName,extendedKeyUsage
cmp <(openssl x509 -in gw.crt -noout -pubkey) <(openssl pkey -in gw.key -pubout)
```

**デバイス上。**

```bash
cd "$HOME/spk-gw-sec-device"
openssl verify -x509_strict -no-CApath -no-CAstore -CAfile root-ca.crt \
  -untrusted issuing-ca.crt -purpose sslclient device.crt
openssl x509 -in device.crt -noout -subject -issuer -serial -dates \
  -nameopt RFC2253 -ext extendedKeyUsage
cmp <(openssl x509 -in device.crt -noout -pubkey) <(openssl pkey -in device.key -pubout)
openssl x509 -in device.crt -outform PEM > device-chain.pem
openssl x509 -in issuing-ca.crt -outform PEM >> device-chain.pem
```

`gw.crt: OK` と `device.crt: OK`、GWのDNS SAN、デバイスの `serialNumber=DEV-0001`、各EKUを確認してから接続試験に進む。

[OpenSSL verify](https://docs.openssl.org/3.0/man1/openssl-verify/) · [RFC 8446の証明書チェーン](https://datatracker.ietf.org/doc/html/rfc8446#section-4.4.2)

## 7. デバイスからGWへのmTLSを確認する

TLS 1.3を使う例。対象機がTLS 1.2を使う場合は、両端の試験設定を合わせて別途記録する。

### 7.1 GWでクライアント証明書必須の試験サーバを起動する

**GW上。** `192.0.2.20` は例示アドレスなのでGWの隔離LAN側IPに置換する。別端末から到達できる実IPにバインドする。コマンドはフォアグラウンドで起動し、試験終了後に Ctrl+C で停止する。

```bash
cd "$HOME/spk-gw-sec-gw"
GW_IP=192.0.2.20
openssl s_server -accept "$GW_IP:8443" -tls1_3 -www \
  -sigalgs ecdsa_secp256r1_sha256 \
  -cert gw.crt -key gw.key -cert_chain issuing-ca.crt \
  -CAfile root-ca.crt -verifyCAfile root-ca.crt -no-CApath -no-CAstore \
  -Verify 2 -verify_return_error
```

`-Verify` がクライアント証明書を必須にし、`-verify_return_error` で検証エラー時に接続を終了する。サーバ端末で提示されたデバイス証明書の検証ログが確認できる。

### 7.2 正常系と拒否系

**デバイス上。** curlがOpenSSLバックエンドの構成を前提に、PEMのクライアントチェーンを指定する。成功時は **HTTP 200** とGW側のクライアント証明書検証ログを両方記録する。

```bash
cd "$HOME/spk-gw-sec-device"
GW_IP=192.0.2.20
GW_NAME=gw.spk-gw-sec.test
opts=(--noproxy '*' --connect-timeout 5 --max-time 10 --fail --silent --show-error
      --tlsv1.3 --tls-max 1.3 --cacert root-ca.crt)
url="https://$GW_NAME:8443/"
resolve="$GW_NAME:8443:$GW_IP"

curl "${opts[@]}" --resolve "$resolve" --cert device-chain.pem --key device.key \
  -o mtls-ok.html -w 'HTTP %{http_code}\n' "$url"
```

証明書なしとホスト名不一致を試す。負の試験は非ゼロ終了だけで判定せず、TLSエラーの理由をログで確認する。前後で正常系が通ることも確認し、タイムアウトを証明書の拒否と取り違えない。

```bash
# クライアント証明書なし。GWログでクライアント証明書がないための拒否を確認
if curl "${opts[@]}" --resolve "$resolve" -o /dev/null "$url"; then
  printf '%s\n' 'FAIL: client certificate was not required'
fi

# 同じGWのIPに別の名前で接続。SANと一致しないため拒否
if curl "${opts[@]}" --resolve "wrong.spk-gw-sec.test:8443:$GW_IP" \
  --cert device-chain.pem --key device.key \
  -o /dev/null https://wrong.spk-gw-sec.test:8443/; then
  printf '%s\n' 'FAIL: server hostname mismatch was accepted'
fi
```

**GW上の別ターミナル。** 自分のサーバ証明書をクライアントに指定し、用途が異なるため拒否されることを試せる。この試験のためのGW秘密鍵の移送は不要。

```bash
cd "$HOME/spk-gw-sec-gw"
GW_IP=192.0.2.20
cat gw.crt issuing-ca.crt > gw-chain.pem
if curl --noproxy '*' --connect-timeout 5 --max-time 10 --fail --silent --show-error \
  --tlsv1.3 --tls-max 1.3 --cacert root-ca.crt \
  --resolve "gw.spk-gw-sec.test:8443:$GW_IP" --cert gw-chain.pem --key gw.key \
  -o /dev/null https://gw.spk-gw-sec.test:8443/; then
  printf '%s\n' 'FAIL: server-only certificate was accepted as a client'
fi
```

| 試験 | 合格条件 |
| --- | --- |
| 正常系 | HTTP 200。GW側ログで `DEV-0001` のクライアント証明書検証が成功。 |
| クライアント証明書なし | TLS接続を拒否。GW側ログにクライアント証明書未提示のエラー。 |
| サーバ名不一致 | デバイス側の名前検証が失敗。 |
| 用途不一致 | 接続を拒否。GW側で用途不一致のエラーを確認する。クライアントが用途違いの証明書を送らない実装では、証明書未提示による拒否も起きるため、併せて `openssl verify -purpose sslclient` がGW証明書を拒否することを確認する。 |

この試験で検証するのはTLSピア認証まで。GWの実アプリケーションでは、検証済みクライアント証明書の機器IDを台帳へ対応づけ、許可された操作に制限する。実アプリケーションが別のTLSスタックを使う場合は同じ4試験をそこで繰り返す。

[OpenSSL s_serverのクライアント検証](https://docs.openssl.org/3.0/man1/openssl-s_server/) · [curlの証明書・名前指定](https://curl.se/docs/manpage.html)

## 8. 切り分けと結果記録

| 症状 | 確認先 |
| --- | --- |
| `oxi cli ping` が失敗 | `systemctl status openxpki-serverd`、`journalctl -u openxpki-serverd -n 100`、`/var/log/openxpki-server/`。DBスキーマ、`en_US.utf8`、CLI公開鍵と秘密鍵、実行ユーザーを確認する。 |
| WebUIが502／ログイン画面に進まない | `apache2ctl -S`、`journalctl -u openxpki-clientd -u apache2 -n 100`、`/var/log/openxpki-client/`。ApacheのリバースプロキシとWebUIのDBセッション接続を確認する。 |
| 承認後に署名で失敗する | `oxi token list --realm democa`。発行CAの有効期間、署名鍵と公開鍵の一致、`secret.default.value`、`svault` を確認する。 |
| `unable to get local issuer certificate` | 通信相手が中間CAを提示しているか、検証側のCAファイルに所定の開発ルートがあるかを確認する。 |
| `hostname mismatch` / `unsuitable certificate purpose` | URLとGWのDNS SAN、選んだ発行プロファイルとEKUを確認する。 |
| 接続先に到達しない | GWの試験サーバのバインドIPとTCP 8443、デバイスの経路、ファイアウォールを確認する。 |

実施記録にはOpenXPKI・OpenSSLの版、ルートと中間CAのSHA-256指紋、GW・デバイス証明書のシリアル、試験日時、4ケースの結果を残す。DBとOpenXPKI設定をバックアップし、復元に必要な `svault` と中間鍵解錠用パスフレーズを対応づける。オフラインのルート秘密鍵とそのパスフレーズは別管理とする。

### 本ノートの検証範囲

OpenXPKIのパッケージ定義、同梱設定、CLI構文、WebUIの発行手順は3.34.4のソースと公式資料で照合。OpenSSLによるCAチェーン生成とmTLSの試験コマンドは、別途用意した試験用エンドエンティティ証明書でローカル検証した。OpenXPKI実サーバでのインストール・発行と、対象GW・デバイスでの接続は未実施。

署名方式の確認には `openssl x509 -in device.crt -noout -text` を使う。階層内の各証明書の `Signature Algorithm` が `ecdsa-with-SHA256`、`ASN1 OID` が `prime256v1` であることを確認する。
