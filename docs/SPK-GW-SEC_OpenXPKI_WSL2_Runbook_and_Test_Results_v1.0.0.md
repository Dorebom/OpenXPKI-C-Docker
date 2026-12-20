# SPK-GW-SEC｜WSL2でのOpenXPKI構築・証明書発行・mTLS試験

2026-12-19（JST） · WSL2 Ubuntu · OpenXPKI Community 3.34.4

[資料一覧（MOC）](../MOC.md) · [エラーと復旧](#7-エラーと復旧) · [試験結果](#6-wsl2実行ログによる判定)

**実測結果は3件すべてPASS。** WSL2内でOpenXPKIを構築してGWとデバイスの証明書を発行し、mTLS接続でHTTP 200を確認した。証明書未提示とGW名不一致は、いずれも接続が拒否された。

## 1. 環境と配置

| 項目 | 今回の環境 |
| --- | --- |
| Dockerホスト | WSL2のUbuntu（`dog-9`）。作業ディレクトリは `~/ws/SPK-GW-SEC_OpenXPKI_Dev_PKI_Kit_v1.0.0`。 |
| Compose | 実行ログは `Docker Compose version v5.8.1`。キットはDocker Engine 28以降を確認する。 |
| イメージ | `whiterabbitsecurity/openxpki3:3.34` の実行版は3.34.4。DBは `mariadb:11.4`。取得したイメージは `runtime/compose.env` にダイジェストで記録する。 |
| 管理WebUI | [https://127.0.0.1:9443/webui/democa/](https://127.0.0.1:9443/webui/democa/) |
| GW／デバイス | 同じWSL2内の別ターミナルで動作。接続先は `127.0.0.1:8443`、TLSで照合するGW名は `gw.spk-gw-sec.test`、デバイスは `DEV-0001`。 |
| 証明書形式 | X.509 v3、公開鍵はEC P-256（`prime256v1`）、証明書署名は `ecdsa-with-SHA256`。 |

```mermaid
flowchart TD
    Root["開発ルートCA"] -->|中間CAに署名| Issuer["OpenXPKIの中間CA"]
    Issuer -->|サーバー証明書を発行| Gateway["GW"]
    Issuer -->|クライアント証明書を発行| Device["デバイス DEV-0001"]
    Device -->|TLS 1.3 mTLS| Gateway
```

| ファイル | WSL2上の保存先 |
| --- | --- |
| 開発ルートCAの暗号化秘密鍵と公開証明書 | `~/spk-gw-sec-dev-root-ecdsa/root-ca.key` と `root-ca.crt` |
| 中間CAの秘密鍵・CSR | キット内の `runtime/issuer/issuing-ca.key` と `issuing-ca.csr` |
| 署名済み中間CAの公開証明書 | 署名時はルートCA側の `docker-issuing-ca.crt`。WebUI準備後は `runtime/web/issuing-ca.crt` にも配置される。 |
| GWの秘密鍵・CSR・発行証明書 | `~/spk-gw/gw.key`、`gw.csr`、`gw.crt` |
| デバイスの秘密鍵・CSR・発行証明書 | `~/spk-device/device.key`、`device.csr`、`device.crt` |

今回はルートCA管理者がWSL2のシェルで直接ルートCAを作り、秘密鍵をキット外に保管した。OpenXPKIへ渡すルートCAの素材は公開証明書。ルートCAの作成と署名を独立したオフライン環境で行う場合は、同梱の[オフラインDocker手順](Offline_Docker_Root_CA.md)を使う。

### 作業を始める前に

WSL2のLinuxホーム領域にZIPを展開し、Ubuntuのターミナルで実行する。以下のコマンドは、別の場所を明示した場合を除き、キットのトップディレクトリで実行する。

```bash
cd "$HOME/ws/SPK-GW-SEC_OpenXPKI_Dev_PKI_Kit_v1.0.0"
docker version
docker compose version
openssl version
curl -V
```

mTLS試験はOpenSSL 3.xとOpenSSLバックエンドのcurlを使う。`runtime/` が既にある環境では、該当する復旧箇所または次の未実施工程から再開する。

## 2. ルートCAと中間CA

### 2.1 開発ルートCAを作る

開発ルートCAを新規に用意する場合は、キットのトップから一度実行する。

```bash
./scripts/ca.sh root-init "$HOME/spk-gw-sec-dev-root-ecdsa"
```

| 表示 | 入力 |
| --- | --- |
| `Enter PEM pass phrase:` | 新しく決めたルートCA秘密鍵専用のパスフレーズ |
| `Verifying - Enter PEM pass phrase:` | 同じパスフレーズ |
| `Enter pass phrase for .../root-ca.key:` | 同じパスフレーズ。暗号化した鍵を解錠して自己署名する。 |

入力は画面に表示されない。`Public root certificate: …/root-ca.crt` が出たら、公開証明書のSHA-256指紋を発行記録に残す。中間CAに署名するときも、このルートCA鍵のパスフレーズを使う。

### 2.2 Composeを準備し、中間CAのCSRを作る

```bash
./scripts/prepare-compose.sh 9443
```

このスクリプトが `docker pull` でイメージを取得し、OpenXPKIの版を確認して、固定コミットの設定とDB初期化ファイルを配置する。申請者 `dev-requester` と承認者 `dev-approver` には、それぞれWebUI用のパスワードを設定する。イメージの準備はここで完了し、Composeサービスを起動するのは§3の `up`。

実行ログに記録されたイメージと設定の固定値。

```text
whiterabbitsecurity/openxpki3@sha256:03c0495c8d874855e2d39f7df72e0c0b7b629c4c02b85aae116cca6eaf912ee8
mariadb@sha256:a106fece95d9c406df814614fb6c7922df0687a04b38810c794223e12758eca0
openxpki-config: 783005459749a629a4781b28d53363544e30f443
```

```bash
read -r -p '発行記録で照合済みのルートCA SHA-256指紋: ' root_fp
./scripts/ca.sh issuer-csr "$HOME/spk-gw-sec-dev-root-ecdsa/root-ca.crt" "$root_fp"
```

`Certificate request self-signature verify OK` の後に `runtime/issuer/issuing-ca.csr` が表示される。署名前に照合できるよう、CSRをDER形式にしてSHA-256を記録する。

```bash
(
  set -euo pipefail
  openssl req -in runtime/issuer/issuing-ca.csr -outform DER |
    openssl dgst -sha256
)
```

### 2.3 ルートCAで中間CAに署名し、WebUI証明書を用意する

以下は同じWSL2で署名した今回のコマンド。CSRのSHA-256には、上で記録した64桁の値を入力する。

```bash
(
  set -euo pipefail
  csr=runtime/issuer/issuing-ca.csr
  read -r -p '発行側で記録したCSRのSHA-256: ' expected
  actual=$(openssl req -in "$csr" -outform DER | openssl dgst -sha256 -r)
  if [[ ${actual%% *} != "$expected" ]]; then
    printf '%s\n' 'CSRのSHA-256が一致しません' >&2
    exit 1
  fi
  ./scripts/ca.sh root-sign "$HOME/spk-gw-sec-dev-root-ecdsa" "$csr"
)
```

署名時は `root-init` で設定したパスフレーズを入力する。`Signed issuing certificate: …/docker-issuing-ca.crt` を確認し、その中間CA証明書で管理WebUI用の証明書を準備する。

```bash
./scripts/ca.sh prepare-web "$HOME/spk-gw-sec-dev-root-ecdsa/docker-issuing-ca.crt"
```

成功時には `WebUI TLS materials prepared` が出る。`docker-issuing-ca.crt` または `runtime/web/` が既に準備済みの段階では、対応する生成処理を済ませたものとして次に進む。

## 3. OpenXPKIの起動とCA登録

```bash
./scripts/compose.sh up && ./scripts/compose.sh register-ca
./scripts/compose.sh ps -a
```

| 工程 | 成功の目印 |
| --- | --- |
| Compose起動 | `db`、`server`、`client`、`web` の4サービスが `healthy`。CLI疎通は `result: ok`。 |
| CA登録 | `issuing-ca.crt: OK`、`rootca: verified ca-signer-1`、`democa: verified ca-signer-1`。 |
| WebUIアクセス | [管理WebUI](https://127.0.0.1:9443/webui/democa/)が開く。`User Login` で申請者と承認者を切り替える。 |

`rootca` にルートの公開証明書、`democa` に中間CA証明書と署名鍵が登録される。登録確認の行はそれぞれのrealmを示す。既存の登録を再確認する場合は、`./scripts/compose.sh register-ca` を再実行すると証明書の指紋を照合する。

ブラウザの検証用プロファイルに開発ルートの公開証明書を信頼させて接続する。ターミナルから到達性を確認するときは、公開CA証明書を明示できる。

```bash
curl --noproxy '*' --fail --silent --show-error --location \
  --cacert runtime/issuer/root-ca.crt -o /dev/null -w 'HTTP %{http_code}\n' \
  https://127.0.0.1:9443/webui/democa/
```

## 4. WebUIでGWとデバイス証明書を発行

### 4.1 GWとデバイスのCSRを作る

新規作成時は、端末を模擬する同じWSL2内で実行する。作成済みの鍵とCSRは同じディレクトリから再利用する。

```bash
./scripts/mtls.sh device-csr "$HOME/spk-device" DEV-0001
./scripts/mtls.sh gw-csr "$HOME/spk-gw" gw.spk-gw-sec.test
```

デバイスの実行ログでは `Certificate request self-signature verify OK`、`subject=serialNumber = DEV-0001` を確認した。WebUIへ入力するときは、`cat "$HOME/spk-device/device.csr"` または `cat "$HOME/spk-gw/gw.csr"` で、PEMの開始行と終了行を含むCSRを取得する。

### 4.2 実際の画面ラベルで申請する

`dev-requester` で `democa` にログインし、**Request → Request certificate** を開く。`Certificate Profile` と `Subject Style` を選んで **Continue** を押す。次に **Upload CSR (PKCS10)** を選び、`PKCS10 Request` に対象のCSRを貼り付けるかファイルで指定する。

| 対象 | Certificate Profile | Subject Style | 入力・照合値 |
| --- | --- | --- | --- |
| デバイス | **TLS Client** | **IoT Device** | `Serial Number` に `DEV-0001`。 |
| GW | **TLS/Web Server** | **Default profile style** | `Hostname` に `gw.spk-gw-sec.test`。`Additional Hostnames` と `Application Name` は空欄。 |

`Additional Request Information` が表示されたら、申請者とメールアドレスを確認し、`System Environment` は **Development** を選ぶ。`Review Request` で入力内容を確認する。GWのDNS SANは `gw.spk-gw-sec.test`。`DC=Test Deployment,DC=OpenXPKI,DC=org` はテンプレートが追加するSubjectの項目。

### 4.3 GWのDNS例外を記録し、承認する

デバイスの申請は **Submit request** で提出する。今回のGW名はWSL2のループバック試験用で、DNSに登録していないため `Failed Policy Check DNS` が表示された。`Edit Subject` で `Hostname` の実際の入力値が `gw.spk-gw-sec.test` であることを確認した上で、**Submit with Policy Exception** を選んだ。

`Explanation for Policy Violation` に次の趣旨を記録し、**Continue** を押す。

> WSL2内の開発用mTLS試験。gw.spk-gw-sec.test はDNS未登録で、試験時は127.0.0.1に接続先を指定する。

`Policy Violation Pending` は、理由を記録した申請が承認待ちになった状態。**Home → My Tasks** を `dev-approver` で開き、GW名、DNS SAN、例外理由を照合して **Approve Request** を押す。デバイスも同じ画面から機器識別子を照合して承認する。

発行後、**Certificate Issued** 画面から **Download PEM (CRT) format** を使い、デバイスは `~/spk-device/device.crt`、GWは `~/spk-gw/gw.crt` に保存する。秘密鍵はCSRを作ったディレクトリに保持する。

[英語UIラベル](https://github.com/openxpki/openxpki/blob/v3.34.4/core/i18n/en_US/openxpki.po) · [OpenXPKIのCSR申請](https://openxpki.readthedocs.io/en/master/lifecycle/request.html) · [キットが使う承認ワークフロー](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/workflow/def/certificate_signing_request_v2.yaml)

## 5. WSL2内でmTLSを試験

### 端末1で公開CA証明書を配置してGWを起動

```bash
cd "$HOME/ws/SPK-GW-SEC_OpenXPKI_Dev_PKI_Kit_v1.0.0"

for dir in "$HOME/spk-gw" "$HOME/spk-device"; do
  cp runtime/issuer/root-ca.crt runtime/web/issuing-ca.crt "$dir/"
done

./scripts/mtls.sh gw-serve "$HOME/spk-gw" gw.spk-gw-sec.test 127.0.0.1 8443
```

`gw.crt: OK` と `ACCEPT` が出たら、端末1を待ち受けたままにする。GWはTLS 1.3で接続を受け、デバイス証明書の提示を要求する。

### 端末2で接続を試験

```bash
cd "$HOME/ws/SPK-GW-SEC_OpenXPKI_Dev_PKI_Kit_v1.0.0"
./scripts/mtls.sh device-test "$HOME/spk-device" gw.spk-gw-sec.test 127.0.0.1 8443
```

試験スクリプトは接続前に証明書の鍵と署名方式、チェーン、用途、秘密鍵との一致を確認する。GW側では名前も確認する。デバイス側のcurlは `--resolve` で名前を `127.0.0.1` に結び付けるため、接続先を指定したままGW証明書のDNS SANを検証できる。試験が済んだら端末1を **Ctrl+C** で停止する。

## 6. WSL2実行ログによる判定

OpenXPKIで発行した証明書を使用した最終再試験で、端末2に次の4行が出力された。

```text
device.crt: OK
PASS: mTLS with a valid device certificate returned HTTP 200.
PASS: the gateway rejected a missing client certificate.
PASS: the device rejected a mismatched server DNS name.
```

| 区分 | 試験 | 判定 | 根拠 |
| --- | --- | --- | --- |
| 正常系 | 有効なデバイス証明書を提示 | **PASS** | 端末2がHTTP 200を受信。端末1は `depth=2` のルートCA、`depth=1` の中間CA、`depth=0` の `DEV-0001` で `verify return:1`。 |
| 拒否系 | デバイス証明書を提示しない | **PASS** | 端末1に `peer did not return a certificate`。端末2の試験スクリプトも拒否理由を確認した。 |
| 拒否系 | GWのDNS SANと異なる名前を指定 | **PASS** | 端末2の試験スクリプトがcurlの終了コード60と名前不一致のメッセージを確認した。 |

端末1に残る `unexpected eof while reading` は接続途中の切断を示す。時刻がないため該当する試行の特定は保留とし、最終判定には端末2の3件の `PASS` と、端末1の証明書チェーン検証・証明書未提示拒否のログを使った。検証範囲は同じWSL2上のループバック接続。

## 7. エラーと復旧

| 発生箇所とログ | 原因・状態 | 今回の対処 |
| --- | --- | --- |
| CSRの確認・署名。`Can't open "/path/to/issuing-ca.csr"`、`./ca.sh: No such file or directory` | 手順のパス例が実行された。読み込みに失敗したパイプから、空入力のSHA-256 `e3b0c442…` が出力された。 | キット直下から `./scripts/ca.sh` を使い、CSRは `runtime/issuer/issuing-ca.csr` を指定。`pipefail` を有効にして記録済みのCSRハッシュと照合した。 |
| 中間CAへの署名。`bad decrypt`、`maybe wrong password` | 入力されたパスフレーズでルート秘密鍵を解錠できなかった。 | `openssl pkey -in "$HOME/spk-gw-sec-dev-root-ecdsa/root-ca.key" -noout` で解錠を確認。正しいパスフレーズで `root-sign`、続けて `prepare-web` を実行した。 |
| Compose起動前。`Run ./scripts/ca.sh prepare-web SIGNED_ISSUER_CERT first.` | 中間CAへの署名が止まり、WebUI用証明書の準備も未完了だった。 | 署名済みの中間CA証明書を `prepare-web` に渡し、完了後に `up` を再実行した。 |
| SSH例の実行。`Could not resolve hostname docker-host` | `docker-host` は別端末のDockerホストを示す例示名。 | 今回はWSL2で公開した `127.0.0.1:9443` のWebUIへ直接アクセスした。 |
| `server` の起動。`trying to set layout for AuditDBI`、`Can't locate …/JSON.pm` | 固定した設定が、イメージ内で読み込めない監査ログのJSONレイアウトを指定していた。 | 更新版の `compose.yaml`、`scripts/seed-config.sh`、`scripts/configure-audit-layout.sh` を配置。既存の設定ボリュームにOpenXPKI同梱の監査レイアウトを適用し、`./scripts/compose.sh up` で全サービスが `healthy` になった。DBとファイルの両方へパイプ区切りで監査ログを記録する。 |
| ルートCA登録直後。`No backend class set for token ca-signer-1`、`malformed JSON string` | 公開証明書のエイリアスが作成済みの状態で、旧スクリプトがオフラインルートの署名バックエンド情報を問い合わせ、後続のJSON解析も失敗した。 | 更新版の `scripts/register-ca.sh` が公開証明書のエイリアスと指紋を照合する。`register-ca` の再実行で `rootca` と `democa` の両方を確認した。 |
| GWのWebUI申請。`Failed Policy Check DNS`、`Policy Violation Pending` | 試験用GW名をDNSに登録していないため、名前解決チェックが失敗した。理由を記録して提出した後は承認待ちになった。 | 実際のHostnameと試験範囲を照合し、専用欄に例外理由を記録。`dev-approver` が承認して証明書を取得した。 |
| 初回のmTLS試験。`curl: (58)`、`PEM routines::bad end line` | 個別のデバイス証明書は検証できたが、curlが連結後のPEMを読み込めなかった。証明書末尾に改行がない場合、旧スクリプトの単純連結で同じエラーを再現した。 | 更新版の `scripts/mtls.sh` で各証明書をPEMに整形してからチェーンを連結する。既存の証明書・鍵を使用して `device-test` を再実行し、3件すべて `PASS` を確認した。 |

起動障害の調査には、停止済みコンテナも含めた状態一覧とサーバーログを使う。

```bash
./scripts/compose.sh ps -a
./scripts/compose.sh logs --no-color --timestamps --tail=100 server
```

既存環境の復旧には、同じキットディレクトリの `runtime/compose.env` と名前付きボリュームを使う。試験済み構成の停止・再開は [READMEの停止・片付け](../README.md#4-停止片付け) を参照する。

[資料一覧（MOC）](../MOC.md)
