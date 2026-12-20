# SPK-GW-SEC｜OpenXPKI開発PKI Docker Composeキット

版 1.0.0 · 2026-12-19（JST） · ECDSA P-256版

[資料一覧（MOC）](../MOC.md) · [WSL2の実行手順と検証結果](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md)

GMと参加ノードのDA用証明書は [共通DAプロファイルの発行・検証手順](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md) を使います。発行後は [送信用チェーンと信頼ルートの配布手順](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md) に沿って機器へ配置します。

専用の開発ルートCA、OpenXPKIの中間CA、GW・デバイス証明書によるmTLSを構築するキットです。DockerホストのOpenXPKI・MariaDB・Apacheはコンテナ内で動かします。公開するのは管理WebUIのループバックポートだけです。設定・鍵・DB・ログは専用ディレクトリとComposeプロジェクトにまとめます。

ルートCA、中間CA、管理WebUI、GW、デバイスは **EC P-256鍵（`prime256v1`）** を使用し、証明書署名はすべて **`ecdsa-with-SHA256`** です。OpenXPKIの `tls_server` と `tls_client` はP-256のCSRを受け付け、署名ハッシュにSHA-256を使用します。

**RSA版を利用中の場合は、このZIPを別ディレクトリに展開して新しい開発PKIを作成します。** 既存環境から移行する場合は、新ルート証明書の配布、中間CA・機器証明書の再発行、両端のmTLS検証を行います。従来のComposeプロジェクトと秘密鍵は旧環境の管理手順で扱います。

## 1. 実行する場所

| 場所 | 要件と役割 |
| --- | --- |
| Dockerホスト | Linux x86_64、Docker Engine 28以降、Docker Composeプラグイン（`docker compose`）、Bash、Git、OpenSSL 3.x。Linuxファイルシステムに展開して実行します。初回にイメージと固定コミットを取得します。 |
| オフラインのルートCA環境 | Linuxで `scripts/ca.sh` を実行するか、ローカルのDockerで `scripts/root-ca-docker.sh` を実行します。Dockerの場合は同梱の[オフラインDocker手順](Offline_Docker_Root_CA.md)を参照してください。 |
| GW・デバイス | Linuxの試験端末、または対応する実機。`scripts/mtls.sh` はBashとOpenSSL 3.xを使用し、デバイス側の疎通試験ではOpenSSLバックエンドのcurlも使用します。 |

キットには秘密鍵・パスワード・DBダンプは含まれません。Docker用の鍵と認証情報は実行時に `runtime/` 配下へ生成します。ルートCA秘密鍵はオフライン環境で生成し、そこに保管します。

## 2. 新規環境を構築する

### 2.1 開発ルートCA

**オフライン環境。** 既存のP-256開発ルートが自己署名に `ecdsa-with-SHA256` を使っている場合は、公開証明書と発行記録の指紋を照合して再利用できます。新規の場合は専用ディレクトリを初期化します。

**Dockerで作成する場合**は、[オフラインDocker手順](Offline_Docker_Root_CA.md)に従ってイメージを持ち込み、ネットワークを無効にした一時コンテナで生成します。秘密鍵はオフライン側の専用ディレクトリに保存します。

**Linux上で直接作成する場合**は、キットのトップディレクトリで次を実行します。

```bash
./scripts/ca.sh root-init "$HOME/spk-gw-sec-dev-root-ecdsa"
```

#### 入力する内容

**ルートCA秘密鍵 `root-ca.key` の暗号化専用パスフレーズを決め、同じ文字列を3回入力します。** オフラインで安全に参照できる、長くランダムな文字列を用意してください。各プロンプトで入力後に Enter を押します。入力中は画面に文字や `*` が表示されません。そのまま入力して Enter を押してください。

| 順番 | 表示例 | 入力する内容 |
| --- | --- | --- |
| 1 | `Enter PEM pass phrase:` | 今回決めた専用パスフレーズ。ルートCA秘密鍵を暗号化します。 |
| 2 | `Verifying - Enter PEM pass phrase:` | 1回目と同じパスフレーズ。入力の確認です。 |
| 3 | `Enter pass phrase for .../root-ca.key:` | 同じパスフレーズ。保存した秘密鍵を解錠してルートCA証明書を自己署名します。 |

3回目には一時ディレクトリを含む `root-ca.key` のパスが表示されます。`Public root certificate: .../root-ca.crt` と表示されれば完了です。確認入力が一致せず中断した場合は、作成先ディレクトリができていないことを確認し、同じコマンドを再実行します。

このパスフレーズは後で中間CAに署名する際にも必要です。暗号化した `root-ca.key` と分けて、オフラインで参照できる安全な場所に保管してください。

`root-ca.crt` をDockerホストへ渡し、表示されたSHA-256指紋を、証明書のコピーとは別の信頼できる経路で伝えてください。

### 2.2 Dockerホストを準備し、中間CAのCSRを発行する

**Dockerホスト。** 展開したキットのトップディレクトリで実行します。WebUIの申請者 `dev-requester` と承認者 `dev-approver` のパスワードを設定します。例のパスと `FINGERPRINT_FROM_OFFLINE_CA` は実際の値に置き換えます。

```bash
./scripts/prepare-compose.sh 9443
./scripts/ca.sh issuer-csr /path/to/root-ca.crt 'FINGERPRINT_FROM_OFFLINE_CA'
```

Composeの初期化は、OpenXPKI **3.34.4** と対応する設定コミットを前提にしています。取得した公開タグに別のバージョンが入っている場合、初期化前に停止します。対応する公式イメージを指定する場合は `SPK_OPENXPKI_REF=イメージまたはダイジェスト` を付けて準備コマンドを実行します。

`runtime/issuer/issuing-ca.csr` をオフライン環境へ渡します。次のコマンドで得たCSRのSHA-256値も別の経路で共有します。中間CA秘密鍵とパスフレーズはDockerホストに保管します。

```bash
openssl req -in runtime/issuer/issuing-ca.csr -outform DER | openssl dgst -sha256
```

### 2.3 中間CAの署名とCompose起動

**オフライン環境。** 提出元を確認し、Dockerホストで記録したCSRのSHA-256値とSubjectを照合してから署名します。

```bash
openssl req -in /path/to/issuing-ca.csr -outform DER | openssl dgst -sha256
./ca.sh root-sign "$HOME/spk-gw-sec-dev-root-ecdsa" /path/to/issuing-ca.csr
```

ルートCAをDockerで作成した場合は、[オフラインDocker手順](Offline_Docker_Root_CA.md)の§4に沿って同じ構成で署名します。

`docker-issuing-ca.crt` をDockerホストへ返します。**Dockerホスト。** 返却された公開証明書を指定して、管理WebUIの証明書を用意し、起動・登録します。

```bash
./scripts/ca.sh prepare-web /path/to/docker-issuing-ca.crt
./scripts/compose.sh up
./scripts/compose.sh register-ca
./scripts/compose.sh ps
```

起動時に名前付きボリュームへ設定を配置します。同じ設定で再起動する場合は `./scripts/compose.sh up` を使います。登録は同じ証明書なら同じトークンを再利用し、別の証明書や複数世代を検出した場合は停止します。発行CAのロールオーバーは別手順で行います。

#### CA登録が `No backend class set for token` で止まった場合

旧スクリプトでルートCAの登録直後にこのエラーが出た場合は、更新ZIPの `scripts/register-ca.sh` を既存キットの同じ場所に配置し、キットのトップディレクトリで `./scripts/compose.sh register-ca` を実行します。既存のルートCA証明書の指紋を照合し、中間CAの登録と署名鍵の動作確認へ進みます。`rootca: verified …` と `democa: verified …` の両方が完了の目印です。

[OpenXPKI 3.34.4のエイリアス照会](https://github.com/openxpki/openxpki/blob/v3.34.4/core/server/OpenXPKI/Server/API2/Plugin/Token/list_aliases.pm)

#### `AuditDBI` のJSONレイアウトで起動に失敗した場合

`server` のログに `trying to set layout for AuditDBI` と `Can't locate .../JSON.pm` が出る場合は、このZIPの `compose.yaml`、`scripts/seed-config.sh`、`scripts/configure-audit-layout.sh` を既存キットの同じ位置に配置します。既存の `runtime/` とComposeプロジェクトを使って、作業中のキットのトップディレクトリで再開します。

```bash
./scripts/compose.sh up && ./scripts/compose.sh register-ca
./scripts/compose.sh ps -a
```

`up` の設定処理が既存ボリュームの `log.conf` にも適用されます。`AuditDBI` と `AuditFile` の両方がOpenXPKI同梱のレイアウトを使い、監査メッセージはパイプ区切りになります。DBやCAの作り直しは不要です。正常なら `db`、`server`、`client`、`web` がすべて `healthy` になります。

[3.34.4の監査ログレイアウト](https://github.com/openxpki/openxpki/blob/v3.34.4/core/server/OpenXPKI/Server/Log/Layout/Audit.pm) · [固定版のログ設定](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/log.conf)

管理WebUIは [https://127.0.0.1:9443/webui/democa/](https://127.0.0.1:9443/webui/democa/) です。検証用ブラウザプロファイルにルート証明書を登録し、**User Login** を使います。別の端末から操作する場合は、Dockerホストへ同じローカルポートでSSH転送できます。

```bash
ssh -N -L 127.0.0.1:9443:127.0.0.1:9443 operator@docker-host
```

ホストOS全体の信頼設定を変更せずにWebの到達性だけを確認する場合は、次のコマンドを実行します。

```bash
curl --noproxy '*' --fail --silent --show-error --location \
  --cacert runtime/issuer/root-ca.crt -o /dev/null -w 'HTTP %{http_code}\n' \
  https://127.0.0.1:9443/webui/democa/
```

## 3. GW・デバイス証明書を発行し、mTLSを確認する

### 3.1 鍵とCSRを作る

`scripts/mtls.sh` は単体で各試験端末にコピーできます。**GW側**と**デバイス側**でそれぞれ実行します。

```bash
# GW側
./mtls.sh gw-csr "$HOME/spk-gw" gw.spk-gw-sec.test

# デバイス側
./mtls.sh device-csr "$HOME/spk-device" DEV-0001
```

各端末から `gw.csr` または `device.csr` を管理者へ渡します。WebUIの **Request → Request certificate** から `dev-requester` が申請し、`dev-approver` が照合して承認します。

| 対象 | WebUIのプロファイル／スタイル | 確認する属性 |
| --- | --- | --- |
| GW | TLS/Web Server → Default profile style | DNS SAN `gw.spk-gw-sec.test`、EKU `serverAuth`。 |
| デバイス | TLS Client → IoT Device | Subjectの `serialNumber=DEV-0001`、EKU `clientAuth`。 |

証明書をPEMで取得し、対応する端末へ `gw.crt` または `device.crt` の名前で戻します。両端末に公開証明書 `runtime/issuer/root-ca.crt` と `runtime/web/issuing-ca.crt` を、それぞれ `root-ca.crt`、`issuing-ca.crt` として配置します。DNS未登録の隔離環境でポリシー確認が表示された場合の承認手順は、同梱のComposeノートの§7を参照してください。

### 3.2 双方向の認証確認

例の `192.0.2.20` はGWの隔離LAN側IPに置き換えます。

```bash
# GW側で先に起動する
./mtls.sh gw-serve "$HOME/spk-gw" gw.spk-gw-sec.test 192.0.2.20

# デバイス側で接続する
./mtls.sh device-test "$HOME/spk-device" gw.spk-gw-sec.test 192.0.2.20
```

正常時のHTTP 200、クライアント証明書なしの拒否、GWのDNS名不一致の拒否が、それぞれ `PASS` になることを確認します。試験後にGW側のサーバを Ctrl+C で停止します。

旧版の `device-test` で `curl: (58)` と `PEM routines::bad end line` が出る場合は、更新ZIPの `scripts/mtls.sh` を既存キットに配置し、`device-test` を再実行します。新しいスクリプトは各証明書をPEMへ整形してチェーンを組み立てるため、ダウンロードした証明書の末尾に改行がない場合もPEMの境界が保持されます。

試験スクリプトは、接続前にルートCA・中間CA・接続端末の証明書がP-256鍵と `ecdsa-with-SHA256` 署名を使っていることを確認します。手動確認する場合は、証明書ごとに次のコマンドで `Version: 3 (0x2)`、`Public Key Algorithm: id-ecPublicKey`、`ASN1 OID: prime256v1`、`Signature Algorithm: ecdsa-with-SHA256` を確認します。

```bash
openssl x509 -in device.crt -noout -text |
  grep -E 'Version:|Public Key Algorithm:|ASN1 OID:|Signature Algorithm:'
```

## 4. 停止・片付け

| 操作 | コマンド |
| --- | --- |
| 状態・ログ | `./scripts/compose.sh ps`、`./scripts/compose.sh logs db server client web`。バックエンドとフロントエンドの詳細は各コンテナの `/var/log/openxpki-server` と `/var/log/openxpki-client` を確認。 |
| 一時停止 | `./scripts/compose.sh stop`。再開は `./scripts/compose.sh up`。 |
| コンテナとネットワークを削除 | `./scripts/compose.sh down --remove-orphans`。名前付きボリュームと `runtime/` は保持。 |
| このプロジェクトのデータも削除 | 必要なバックアップを取った後に `./scripts/compose.sh down --volumes --remove-orphans`。このComposeプロジェクトのDB・設定・ログなどのボリュームも削除。 |

DBを退避する例です。ダンプと `runtime/input/svault.key`、中間CAの鍵とパスフレーズ、イメージダイジェストを対応づけて保護してください。

```bash
umask 077
install -d -m 0700 backups
./scripts/compose.sh exec -T db sh -ec '
  export MYSQL_PWD="$(cat /run/secrets/db_root)"
  exec mariadb-dump --user=root --single-transaction --databases openxpki
' > backups/openxpki.sql
test -s backups/openxpki.sql
```

プロジェクトを完全に廃棄するときは、必要なデータを退避して専用ディレクトリと検証用ブラウザプロファイルを片付けます。オフラインのルートCAは別管理です。イメージはDockerの共有キャッシュに残ります。

## 5. 同梱資料と検証範囲

- [資料一覧（MOC）](../MOC.md)
- [WSL2の実行手順と検証結果](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md)
- [GM・参加ノードのDA用証明書を発行・検証する手順](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md)
- [Docker Compose手順書](SPK-GW-SEC_OpenXPKI_Dev_PKI_Docker_Compose_Setup_v1.0.0.md)
- [ネットワークなしのDockerでルートCAを発行・保管する手順](Offline_Docker_Root_CA.md)
- [Debianへの直接インストール手順書](SPK-GW-SEC_OpenXPKI_Dev_PKI_mTLS_Setup_v1.0.0.md)
- [認証局OSS比較](SPK-GW-SEC_OSS_CA_Survey_2026-12-19.md)

キットで操作する場合はこのREADMEのパスとスクリプトを使用します。同梱のDocker Compose手順書は手動で構築するときの参照用です。

WSL2 Ubuntu（`dog-9`）で、Composeの4サービス起動、CA登録、OpenXPKIでのGW・デバイス証明書の発行を確認しました。HTTPSのmTLS試験では正常系1件と拒否系2件がすべて `PASS` でした。実測範囲は同じWSL2内のループバック接続です。エラーと復旧記録はWSL2ノート、DA用プロファイルの発行検証はDAノートに掲載しています。

[OpenXPKI公式Docker構成](https://github.com/openxpki/openxpki-docker) · [OpenXPKIのCAトークン運用](https://openxpki.readthedocs.io/en/master/operation/operations.html#setting-up-ca-tokens) · [Docker Composeの停止・削除](https://docs.docker.com/reference/cli/docker/compose/down/)

[RFC 5758 ECDSA署名](https://datatracker.ietf.org/doc/html/rfc5758#section-3.2) · [RFC 8813 EC公開鍵の鍵用途](https://datatracker.ietf.org/doc/html/rfc8813#section-3)
