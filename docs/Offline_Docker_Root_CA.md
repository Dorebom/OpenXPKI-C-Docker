# SPK-GW-SEC｜ネットワークなしのDockerで開発ルートCAを運用する

対象はLinux x86_64、Docker Engine 28以降、キットに同梱の `scripts/ca.sh` と `scripts/root-ca-docker.sh`。

オフライン側のDockerで、EC P-256（`prime256v1`）の暗号化秘密鍵を生成し、`ecdsa-with-SHA256` で自己署名したX.509 v3ルートCA証明書を作る。コンテナは `--network none --pull never` で実行し、コンテナを終了しても鍵はオフライン側の専用保管ディレクトリに残る。P-256中間CAのCSRへの署名も同じ方法で実施できる。

**オフライン保管の単位はホスト。** ルートCA用の専用Linuxホスト、またはネットワークアダプターを切り離した専用VMを用いる。VMでは専用仮想ディスクを鍵の保管先にする。Dockerはその環境に導入済みのローカルデーモンを使う。コンテナの `none` ネットワークにはループバックだけが残る。

[Docker noneネットワーク](https://docs.docker.com/engine/network/drivers/none/) · [Docker run](https://docs.docker.com/reference/cli/docker/container/run/)

## 1. オンライン端末でイメージを準備する

既存のキットで使う公式OpenXPKIイメージを、BashとOpenSSL 3.xを含む実行環境として使う。既にCompose用イメージを取得済みの場合は、`runtime/compose.env` に記録した `OPENXPKI_IMAGE` の値を `image_ref` に指定できる。

```bash
set -euo pipefail
umask 077
mkdir -m 0700 rootca-image-transfer
cd rootca-image-transfer

image_ref=whiterabbitsecurity/openxpki3:3.34
docker pull --platform linux/amd64 "$image_ref"
image_id=$(docker image inspect --format '{{.Id}}' "$image_ref")
docker run --rm --network none --pull never --entrypoint /usr/bin/openssl "$image_id" version

docker image save --platform linux/amd64 --output rootca-image.tar "$image_id"
sha256sum rootca-image.tar | tee rootca-image.tar.sha256
printf '%s\n' "$image_id" | tee rootca-image.id
```

OpenSSLの表示が3.xであることを確認し、`rootca-image-transfer/` の3ファイルとキットをオフライン側に持ち込む。**イメージIDとTARのSHA-256値は、持ち込み媒体とは別の信頼できる記録で照合できるようにする。** TARは公開イメージの配布用で、ルート秘密鍵を発行する前に作成する。

[Docker image save](https://docs.docker.com/reference/cli/docker/image/save/) · [Docker image load](https://docs.docker.com/reference/cli/docker/image/load/)

## 2. オフライン端末でイメージを読み込む

持ち込んだディレクトリで実行する。最初に、`sha256sum` の出力と `rootca-image.id` の内容を§1の独立した記録と照合する。

```bash
set -euo pipefail
cd /path/to/rootca-image-transfer
sha256sum rootca-image.tar
cat rootca-image.id
sha256sum -c rootca-image.tar.sha256
image_id=$(cat rootca-image.id)
```

標準のrootful Dockerでは次のローカルソケットを使う。rootless Dockerを使う場合は、コメントの設定例に切り替える。明示したローカルソケットをロードと実行でそろえる。

```bash
unset DOCKER_CONTEXT DOCKER_HOST
export SPK_OFFLINE_DOCKER_SOCKET=/var/run/docker.sock
# rootless Dockerの場合
# export SPK_OFFLINE_DOCKER_SOCKET="/run/user/$(id -u)/docker.sock"

docker --host "unix://$SPK_OFFLINE_DOCKER_SOCKET" image load \
  --platform linux/amd64 --input rootca-image.tar
test "$(docker --host "unix://$SPK_OFFLINE_DOCKER_SOCKET" image inspect \
  --format '{{.Id}}' "$image_id")" = "$image_id"
```

rootful Dockerは通常のUID直結構成、rootless Dockerはデーモンを操作する本人のアカウントを前提とする。実行スクリプトはオフライン保管ディレクトリを所有者のみアクセス可能な `0700` に限定し、ネットワークなし・イメージの自動取得なしで `ca.sh` を実行する。

[Docker rootlessモードとソケット](https://docs.docker.com/engine/security/rootless/)

## 3. ルートCA証明書と秘密鍵を作る

**オフライン端末。** 展開したキットのトップディレクトリに移動する。§2で確認した `image_id` を同じシェルで使う。保管先はオフライン端末のローカルディスク、専用VMの仮想ディスク、またはオフライン専用の暗号化媒体に設ける。

```bash
offline_store="$HOME/spk-gw-sec-offline-store-ecdsa"
install -d -m 0700 "$offline_store"
./scripts/root-ca-docker.sh root-init "$image_id" "$offline_store"
```

パスフレーズはコンテナの端末に入力する。既存の開発ルートCAを再利用する場合は、EC P-256、`ecdsa-with-SHA256`、公開証明書の指紋と鍵の対応を確認する。RSA版がある場合はECDSA用の専用保管先で新規作成する。新規作成コマンドは保管先の `ca/` が既に存在するときに停止する。

| 作成物 | この後の扱い |
| --- | --- |
| `$offline_store/ca/root-ca.key` | パスフレーズで暗号化したルート秘密鍵。オフライン保管先に保持する。 |
| `$offline_store/ca/root-ca.crt` | 公開ルート証明書。オンライン側のDockerホストへ渡す。 |
| `$offline_store/ca/root-ca-fingerprint.txt` | SHA-256指紋。公開証明書の受け渡しとは別の信頼できる経路で伝える。 |

移送用ディレクトリには公開証明書だけをコピーする。SHA-256指紋は発行記録から伝える。

```bash
public_transfer_dir=/path/to/public-transfer
install -m 0644 -- "$offline_store/ca/root-ca.crt" "$public_transfer_dir/root-ca.crt"
cat "$offline_store/ca/root-ca-fingerprint.txt"
```

Dockerホストではキットの `README.md` §2.2 に戻り、受け取った証明書と指紋を使って中間CAのCSRを作る。

## 4. 同じオフラインコンテナで中間CAに署名する

中間CAのCSRを受け取ったら、Dockerホストで記録したCSRのSHA-256値と照合し、提出元とSubjectを確認する。CSRはコンテナへ読み取り専用で渡す。

```bash
issuer_csr=/path/to/issuing-ca.csr
openssl req -in "$issuer_csr" -outform DER | openssl dgst -sha256
openssl req -in "$issuer_csr" -noout -verify -subject
./scripts/root-ca-docker.sh root-sign "$image_id" "$offline_store" "$issuer_csr"
```

公開中間CA証明書をDockerホストへ返し、`README.md` §2.3 のWebUI準備とCompose起動へ進む。

```bash
install -m 0644 -- "$offline_store/ca/docker-issuing-ca.crt" \
  "$public_transfer_dir/docker-issuing-ca.crt"
```

## 5. ルート秘密鍵を保管する

- 運用中は `$offline_store/ca/` をオフライン保管先で管理する。保管先と鍵の所有者とモードは `stat -c '%a %U %n' "$offline_store" "$offline_store/ca/root-ca.key"` で確認する。想定値はディレクトリ `700`、秘密鍵 `600`。
- 暗号化バックアップ媒体に `ca/` を複製し、バックアップ媒体もオフラインで保管する。秘密鍵のパスフレーズは媒体とは別の保管先に置く。
- バックアップ媒体上で公開ルート証明書のSHA-256指紋を発行記録と照合する。復元時は同じ指紋のルート証明書と暗号化秘密鍵を使用する。
- オンライン側と共有するものは `root-ca.crt`、承認された中間CAのCSRと `docker-issuing-ca.crt`、必要な照合情報。秘密鍵の配備先はオフライン保管先とバックアップ媒体。

暗号化した専用バックアップ媒体をマウントした後の例。媒体のマウントポイントを実際の値に置き換える。

```bash
backup_mount=/mnt/offline-pki-backup
if mountpoint -q -- "$backup_mount"; then
    backup_dir=$(mktemp -d -- "$backup_mount/SPK-GW-SEC-root.XXXXXX")
    cp -a -- "$offline_store/ca" "$backup_dir/ca"
    cmp -- "$offline_store/ca/root-ca.crt" "$backup_dir/ca/root-ca.crt"
    cmp -- "$offline_store/ca/root-ca.key" "$backup_dir/ca/root-ca.key"
    openssl x509 -in "$backup_dir/ca/root-ca.crt" -noout -fingerprint -sha256
else
    printf '%s\n' '暗号化バックアップ媒体をマウントしてください。' >&2
fi
```

## 検証範囲

実行スクリプトの構文、Docker呼び出しのモックでネットワーク無効・ローカルイメージ限定・マウント指定を確認。既存の `ca.sh` を使ったルートCA発行・中間CA署名はOpenSSLで確認済み。Docker Engineでのコンテナ実行は未確認。
