# OpenXPKI Community on Docker Compose

OpenXPKI CommunityをDocker Composeで起動し、WebUIから証明書の申請・承認・発行を試せる開発用キットです。OpenXPKIのバックエンド、WebUI、MariaDBをコンテナで実行し、専用の開発ルートCAと発行用中間CAでPKIを構成します。

[運用ガイド](docs/OpenXPKI_Docker_Operations.md) · [WSL2でのセットアップと試験結果](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md) · [資料一覧](MOC.md)

## 1. 動作環境

- LinuxまたはWSL2のLinux環境（x86_64）。キットはLinuxファイルシステム上で展開してください。
- Docker Engine 28以降、Docker Composeプラグイン（`docker compose`）、Bash、Git、OpenSSL 3.x。
- 初期セットアップにDockerイメージと上流の設定を取得できるネットワーク。

キットは **OpenXPKI Community 3.34.4** を対象にしています。データベースの既定イメージは **MariaDB 11.4** です。準備スクリプトは取得したイメージをダイジェストで記録します。WebUIの既定ポートは `127.0.0.1:9443` です。

## 2. 初回セットアップ

キットを展開し、各環境で `compose.yaml` があるキットのトップディレクトリから実行します。CA作業側とDockerホスト間では、公開証明書とCSRを受け渡します。以下は、受け渡しファイルを各環境の `$HOME/openxpki-ca-exchange/` に置く例です。

### 開発ルートCAを作る

ルートCAを管理する作業環境で実行します。秘密鍵を暗号化するパスフレーズを設定し、作成した公開証明書 `root-ca.crt` をDockerホストへ渡します。SHA-256指紋は別の信頼できる経路で照合できるようにします。`root-ca.key` はルートCAの保管側に置きます。

```bash
./scripts/ca.sh root-init "$HOME/openxpki-dev-root"
```

パスフレーズの入力例は[運用ガイド](docs/OpenXPKI_Docker_Operations.md#入力する内容)、ネットワークを無効にしたコンテナでの作成・署名は[オフラインDocker手順](docs/Offline_Docker_Root_CA.md)を参照してください。

### Dockerホストを準備し、中間CAのCSRを作る

準備時に、WebUIの申請者 `dev-requester` と承認者 `dev-approver` のパスワードを設定します。`issuer-csr` には、受け取ったルートCAの公開証明書と照合済みの指紋を指定します。

```bash
(
  set -euo pipefail
  ./scripts/prepare-compose.sh 9443
  read -r -p '照合済みのルートCA証明書のSHA-256指紋: ' root_fingerprint
  ./scripts/ca.sh issuer-csr \
    "$HOME/openxpki-ca-exchange/root-ca.crt" "$root_fingerprint"
  openssl req -in runtime/issuer/issuing-ca.csr -outform DER |
    openssl dgst -sha256 -r
)
```

`runtime/issuer/issuing-ca.csr` をCA作業側へ渡します。表示されたSHA-256値も照合用に別経路で伝えます。

### 中間CAに署名する

CA作業側で、受け取ったCSRの署名とSubjectを確認し、SHA-256値を照合してから署名します。

```bash
(
  set -euo pipefail
  csr="$HOME/openxpki-ca-exchange/issuing-ca.csr"
  openssl req -in "$csr" -noout -verify -subject
  actual=$(openssl req -in "$csr" -outform DER | openssl dgst -sha256 -r)
  read -r -p 'Dockerホストで記録したCSRのSHA-256値: ' expected
  if [[ ${actual%% *} != "$expected" ]]; then
    printf '%s\n' 'CSRのSHA-256値が一致しません' >&2
    exit 1
  fi
  ./scripts/ca.sh root-sign "$HOME/openxpki-dev-root" "$csr"
)
```

出力された `docker-issuing-ca.crt` をDockerホストへ戻します。

### OpenXPKIを起動する

DockerホストでWebUI用のTLS証明書を準備し、Composeを起動してCAを登録します。

```bash
./scripts/ca.sh prepare-web "$HOME/openxpki-ca-exchange/docker-issuing-ca.crt" &&
  ./scripts/compose.sh up &&
  ./scripts/compose.sh register-ca &&
  ./scripts/compose.sh ps
```

## 3. WebUIで確認する

`ps` で `db`、`server`、`client`、`web` が `healthy` になり、CA登録時に `rootca: verified` と `democa: verified` が表示されれば起動・登録完了です。

検証用ブラウザプロファイルに開発ルートCAの公開証明書を登録し、[管理WebUI](https://127.0.0.1:9443/webui/democa/) の **User Login** を開きます。証明書発行を試すには、申請者でCSRを提出し、承認者で承認します。[WebUIの操作手順](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#4-webuiでgwとデバイス証明書を発行)

## 4. 停止・片付け

| 操作 | コマンド |
| --- | --- |
| 状態を見る | `./scripts/compose.sh ps -a` |
| ログを見る | `./scripts/compose.sh logs --tail=100 server` |
| 一時停止する | `./scripts/compose.sh stop` |
| 再開する | `./scripts/compose.sh up` |

設定・鍵・認証情報の一部は `runtime/`、DBやコンテナ設定はComposeの名前付きボリュームに保持されます。停止後も既存のデータを使って再開できます。DBのバックアップやデータを含めた片付けは、[運用ガイドの停止・片付け](docs/OpenXPKI_Docker_Operations.md#4-停止片付け)を参照してください。

## 5. トラブルシューティング

### `AuditDBI` のJSONレイアウトで起動に失敗した場合

既存の開発環境でこのエラーが出た場合の差し替えファイルと再開コマンドは、[運用ガイドの復旧手順](docs/OpenXPKI_Docker_Operations.md#auditdbi-のjsonレイアウトで起動に失敗した場合)を参照してください。

CA登録、WebUI、証明書発行で発生したエラーと対処は[WSL2の復旧記録](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#7-エラーと復旧)にあります。
