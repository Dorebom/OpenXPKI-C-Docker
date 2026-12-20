# SPK-GW-SEC｜DA機器の送信用証明書チェーンと信頼ルートの配布

2026-12-20（JST） · OpenXPKI Community 3.34.4 · WSL2開発環境

[資料一覧（MOC）](../MOC.md) · [DA用証明書の発行](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md) · [ファイルの配置](#2-取得する証明書と保存先) · [相互検証](#5-双方のチェーンをオフラインで確認)

今回の開発環境では、GMと参加ノードを同じ開発中間CAで発行し、**同じ開発ルートCAの公開証明書**を双方の信頼ストアに登録する。各機器の送信用ファイルは **自機のデバイス証明書 → 自機の発行元中間CA証明書** の順で作る。

実機に配布した後は、[GMと参加ノードの実機DAペアリング試験](SPK-GW-SEC_ECHONET_Lite_DA_Pairing_Test_Plan_v1.0.0.md)で、双方の証明書送信と信頼済みルートによる検証を確認する。

## 1. DAで信頼するルートCAの調査結果

エコーネットコンソーシアムの認証局公募説明会資料（2026年8月、12ページ）には、A社・B社・C社のルートCA配下で発行された機器が、同じECHONET Lite DA通信に参加する例がある。2026年12月15日の発表では、DA仕様向け証明書の認証局運用機関として4機関が認定されている。**複数の発行元を想定した構成**が公式資料に示されている。

[認証局公募の説明会資料（公開ZIPの12ページ）](https://echonet.jp/notification/20260804/) · [認証局運用機関の認定発表](https://echonet.jp/notification/20261215/)

相互認証に必要なのは、**各機器の信頼ストアに、相手の証明書チェーンを検証できる信頼済みルートCAが事前にあること**。たとえばGMがA社ルート配下、参加ノードがB社ルート配下なら、GMはB社ルート、参加ノードはA社ルートを信頼して相手を検証する。今回の開発PKIでは発行元を揃えたため、Root CA証明書も同じ1枚で足りる。製品で搭載する信頼ルートの範囲・登録・更新方法は、採用する版のDA仕様と認定CAの運用要件で確認する。

EAP-TLSのRFC 5216 §5.3は、サーバーがルートを除いたチェーンを送ることを推奨し、サーバー側で中間CA証明書を取得できない場合に、事前設定または相手の送信によって得る場合を説明している。本ノートは、**初回ペアリングでGMと参加ノードの双方が自機チェーンを送る構成**を扱う。TLSに渡すルートの信頼は、製造・設定などの信頼できる経路で確立する。

[RFC 5216 §5.3 証明書検証](https://datatracker.ietf.org/doc/html/rfc5216#section-5.3) · [RFC 8446 §4.4.2 チェーンの順序と信頼アンカー](https://datatracker.ietf.org/doc/html/rfc8446#section-4.4.2) · [DAの証明書プロファイル仕様書の案内](https://echonet.jp/notification/20260828/)

## 2. 取得する証明書と保存先

GMと参加ノードについて、[DA用プロファイルの発行・検証手順](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md)で証明書を発行する。今回のWSL2では、GMが `~/spk-da-gm/`、参加ノードが `~/spk-da-node/` を使用する。

| ファイル | 入手・作成元 | GMの保存先 | 参加ノードの保存先 |
| --- | --- | --- | --- |
| 自機の秘密鍵 | 各機器でCSRを作る際に生成し、その機器に保管 | `~/spk-da-gm/device.key` | `~/spk-da-node/device.key` |
| 自機のリーフ証明書 | OpenXPKIの発行結果から **Download PEM (CRT) format** | `~/spk-da-gm/device.crt` | `~/spk-da-node/device.crt` |
| 自機の発行元中間CA証明書 | キットの `runtime/web/issuing-ca.crt` | `~/spk-da-gm/issuing-ca.crt` | `~/spk-da-node/issuing-ca.crt` |
| 信頼済み開発ルートCA証明書 | キットの `runtime/issuer/root-ca.crt`。ルートCAの発行記録と指紋を照合して配布 | `~/spk-da-gm/root-ca.crt` | `~/spk-da-node/root-ca.crt` |
| 自機の送信用チェーン | `device.crt` と `issuing-ca.crt` をこの順で連結 | `~/spk-da-gm/device-chain.pem` | `~/spk-da-node/device-chain.pem` |

**OpenXPKIでの保存操作。** 各機器の **Download PEM (CRT) format** はリーフを取得する操作なので、`device.crt` として保存する。追加で必要な中間CAはキットの上記ファイルから用意できる。WebUIから中間CAを取得する場合は、発行済み証明書の詳細で **Issuer** を開き、**Certificate Chain** の中間CAの行から **PEM (CRT)** を取得する。キットの `issuing-ca.crt` とSHA-256指紋を照合する。

OpenXPKI 3.34.4の **Download certificate chain (PKCS7)** はルートを除くPKCS#7（`.p7b`）のエクスポート。下の手順ではPEMで機器に渡すため、リーフと中間CAのPEMから `device-chain.pem` を作る。ルートは、別に照合した公開証明書を信頼ストア用として保存する。

[OpenXPKI 3.34.4の証明書ダウンロード実装](https://github.com/openxpki/openxpki/blob/v3.34.4/core/server/OpenXPKI/Client/Service/WebUI/Page/Certificate.pm)

## 3. 信頼ルートを照合して、自機チェーンを作る

キットのトップディレクトリで実行する。先に、両機器の `device.crt` と `device.key` を [DA用プロファイル手順の検査](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md#4-発行した証明書を検証する) に通す。

### 3.1 開発ルートCAの指紋と中間CAを確認

```bash
cd "$HOME/ws/SPK-GW-SEC_OpenXPKI_Dev_PKI_Kit_v1.0.0"

(
  set -euo pipefail
  root=runtime/issuer/root-ca.crt
  issuer=runtime/web/issuing-ca.crt

  openssl x509 -in "$root" -noout -fingerprint -sha256
  read -r -p '開発ルートCA発行時に照合済みのSHA-256指紋（コロン区切り）: ' expected
  actual=$(openssl x509 -in "$root" -noout -fingerprint -sha256)
  if [[ "${actual#*=}" != "$expected" ]]; then
    printf '%s\n' 'FAIL: 開発ルートCAの指紋が発行記録と一致しません' >&2
    exit 1
  fi

  openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
    -CAfile "$root" "$issuer"
)
```

入力するのは、信頼できる発行記録で確認済みの指紋の `=` 以降。今回のルートCA作成スクリプトは、作成時の指紋を `~/spk-gw-sec-dev-root-ecdsa/root-ca-fingerprint.txt` にも記録している。成功時は `runtime/web/issuing-ca.crt: OK` が出る。

### 3.2 GMと参加ノードのディレクトリへ配置して連結

指紋と中間CAの確認後に実行する。各機器の証明書がこの中間CAで検証でき、手元の鍵と一致することを確認してから、配布ファイルを配置する。

```bash
(
  set -euo pipefail
  root=runtime/issuer/root-ca.crt
  issuer=runtime/web/issuing-ca.crt

  prepare_device() (
    local dir=$1 staged cert_pub key_pub
    openssl verify -x509_strict -no-CApath -no-CAstore \
      -CAfile "$root" -untrusted "$issuer" "$dir/device.crt"

    cert_pub=$(openssl x509 -in "$dir/device.crt" -noout -pubkey)
    key_pub=$(openssl pkey -in "$dir/device.key" -pubout)
    if [[ "$cert_pub" != "$key_pub" ]]; then
      printf 'FAIL: device.crt と device.key が不一致 (%s)\n' "$dir" >&2
      exit 1
    fi

    staged=$(mktemp -- "$dir/.device-chain.XXXXXX")
    trap 'rm -f -- "$staged"' EXIT
    openssl x509 -in "$dir/device.crt" -outform PEM > "$staged"
    openssl x509 -in "$issuer" -outform PEM >> "$staged"
    install -m 0644 -- "$root" "$dir/root-ca.crt"
    install -m 0644 -- "$issuer" "$dir/issuing-ca.crt"
    chmod 0644 -- "$staged"
    mv -T -- "$staged" "$dir/device-chain.pem"
  )

  prepare_device "$HOME/spk-da-gm"
  prepare_device "$HOME/spk-da-node"
)
```

`openssl x509 -outform PEM` は各PEMの終端を改行で揃える。これにより、WebUIで保存したリーフの末尾に改行がなくても、中間CAの開始行が直前の終端行に連結されず、以前の `PEM routines::bad end line` を避けられる。

## 4. DA実装に渡すファイル

| DA実装で使う設定 | GM | 参加ノード |
| --- | --- | --- |
| 自機の秘密鍵 | `~/spk-da-gm/device.key` | `~/spk-da-node/device.key` |
| ペアリングで提示する自機チェーン | `~/spk-da-gm/device-chain.pem` | `~/spk-da-node/device-chain.pem` |
| 相手の検証に使う信頼ルート | `~/spk-da-gm/root-ca.crt` | `~/spk-da-node/root-ca.crt` |

この表のパスは同じWSL2上での配置。採用するDA実装の資格情報設定で、自機の証明書チェーンと信頼ルートを対応する項目に指定する。機器側がリーフと中間CAを個別に受け取る形式なら、同じディレクトリの `device.crt` と `issuing-ca.crt` を指定する。

| 初回ペアリングで受け取る側 | 相手から受け取る証明書 | 使用するローカルの信頼ルート |
| --- | --- | --- |
| GM | 参加ノードのリーフ証明書 → 参加ノードの発行元中間CA証明書 | GMに配置した `root-ca.crt` |
| 参加ノード | GMのリーフ証明書 → GMの発行元中間CA証明書 | 参加ノードに配置した `root-ca.crt` |

送信用PEMにはこの2枚を入れる。信頼ルートの公開証明書は別ファイルで事前配布し、各機器の秘密鍵はその機器に保管する。PEMはローカルのファイル形式で、EAP-TLSのTLS Certificateメッセージでは、証明書はX.509のDER形式のエントリとして送られる。実機試験では、DA実装の送信チェーンと受信側の検証ログを方向別に照合する。

## 5. 双方のチェーンをオフラインで確認

下のコマンドは、送信用PEMが各機器のリーフと中間CAの2枚を含むこと、両機器の信頼ルートが今回の想定どおり同じこと、受信側のRoot CAで相手のチェーンを検証できることを確認する。相手側の中間CA証明書を検証に与えるときは、**相手が送る予定の `device-chain.pem`** から与える。

```bash
(
  set -euo pipefail
  gm="$HOME/spk-da-gm"
  node="$HOME/spk-da-node"

  cmp -s -- "$gm/root-ca.crt" "$node/root-ca.crt" || {
    printf '%s\n' 'FAIL: 今回の開発PKIで両機器に配置した信頼ルートが異なります' >&2
    exit 1
  }

  check_peer_chain() {
    local receiver=$1 sender=$2
    local chain="$sender/device-chain.pem"

    if [[ $(grep -c '^-----BEGIN CERTIFICATE-----$' "$chain") != 2 ]] ||
       ! cmp -s -- "$chain" <(
         openssl x509 -in "$sender/device.crt" -outform PEM &&
         openssl x509 -in "$sender/issuing-ca.crt" -outform PEM
       ); then
      printf 'FAIL: チェーンは自機のリーフと中間CAの2枚を順番に含む必要があります (%s)\n' "$chain" >&2
      return 1
    fi

    printf '\n%s が %s を検証\n' "$receiver" "$sender"
    openssl crl2pkcs7 -nocrl -certfile "$chain" |
      openssl pkcs7 -print_certs -noout
    openssl verify -x509_strict -show_chain -no-CApath -no-CAstore \
      -CAfile "$receiver/root-ca.crt" -untrusted "$chain" "$sender/device.crt"
  }

  check_peer_chain "$gm" "$node"
  check_peer_chain "$node" "$gm"
)
```

両方向で `device.crt: OK` が表示され、チェーン表示は `depth=0` の相手機器、`depth=1` の中間CA、`depth=2` の開発ルートCAとなる。OpenSSLの `-untrusted` は、受け取ったチェーンの中間CAをパス構築の材料として渡す指定。信頼の起点は `-CAfile` で指定した受信側のRoot CA。

この確認の対象はファイル配置、チェーンの順序、受信側の信頼ルートでの署名・パス検証。DAペアリング実装への設定反映と送受信の実測、適用する失効確認要件の検証は実機試験で記録する。

## 6. この更新で確認した結果

OpenXPKI 3.34.4のプロファイル処理を通した開発用の2枚を使い、§3と§5のコマンドを検証した。末尾改行のないリーフから送信用チェーンを生成し、両方向で `device.crt: OK` を確認した。再実行でもリーフと秘密鍵が保持された。誤ったルート指紋、送信用チェーンへのルート混入、相手を発行していない別のルートでの検証は、それぞれ失敗することを確認した。

[OpenSSL verify](https://docs.openssl.org/3.0/man1/openssl-verify/) · [資料一覧（MOC）](../MOC.md)
