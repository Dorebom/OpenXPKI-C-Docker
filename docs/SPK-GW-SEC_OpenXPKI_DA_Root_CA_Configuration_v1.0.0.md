# SPK-GW-SEC｜DA用ルートCA証明書の設定変更手順

2026-12-20（JST） · OpenXPKI Community 3.34.4 開発PKI · `scripts/ca.sh`

[資料一覧（MOC）](../MOC.md) · [オフラインDockerでのルートCA運用](Offline_Docker_Root_CA.md) · [DA用機器証明書の発行](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md) · [チェーンの配布](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md)

## 1. 仕様書の確認範囲

この手順では、開発用の信頼済み **Root A** の証明書プロファイルを、ECHONET Lite DAの採用仕様に照合し、確認した項目をキットの `scripts/ca.sh` に反映する。Root Aの作成は `root_init()`、中間CAへの署名は `root_sign()` が担当する。OpenXPKIへの登録は発行後に行う。拒否試験用 **Root B** は実機試験ノートで別に作成する。[実機DAペアリング試験](SPK-GW-SEC_ECHONET_Lite_DA_Pairing_Test_Plan_v1.0.0.md)

エコーネットコンソーシアムの会員向け資料から、採用する版の **電子証明書プロファイル仕様書** を開く。ルートCA／トラストアンカーの記載を探し、版・ページ・表番号と、各項目の必須・任意・禁止、値、critical指定を記録する。ルートCA固有の値や証明書サンプルが得られない項目は「確認待ち」とし、必要に応じて採用する認証局のCP/CPSや配布仕様で確認する。今回確認済みの `digitalSignature`（critical）とEKU省略は、GMと参加ノードの**機器証明書**の条件として扱う。[ECHONET DA仕様書ダウンロード](https://echonet.jp/m_only/spec_da/) · [DA向け認証局募集案内](https://echonet.jp/notification/20260828/)

本ノートのコード例は現行の開発設定から作った編集用の出発点。会員向けのルートCA詳細値は未照合。実運用で採用するルート証明書と配布・更新経路は、利用する認証局と運用要件に従って確認する。[ECHONET 認証局運用機関の認定](https://echonet.jp/notification/20261215/)

## 2. 現行値と変更先を照合する

採用する仕様版、確認日、確認者を先に記録し、表の右欄に確定値と根拠ページを記入する。「省略」も明記する。

| 項目 | 現行キットの開発値 | `ca.sh` の変更先・確認点 | DAの採用値／根拠 |
| --- | --- | --- | --- |
| 証明書の形式とバージョン | X.509 v3、PEM出力 | `root_init()` の `openssl req -new -x509`。必要に応じて配布時のPEM／DERを確認 | |
| Subject DN、Issuer DN | `O=SPK-GW-SEC`、`CN=SPK-GW-SEC Dev ECDSA Root CA`。自己署名なのでIssuerはSubjectと同じ | `-subj` の属性名、値、RDN順。後述の設定ファイル方式では `[root_dn]` | |
| シリアル番号 | OpenSSLが生成 | `openssl req -x509`。規則がある場合は桁・範囲・生成規則を確認し、手動指定する場合は `-set_serial` | |
| 公開鍵 | EC P-256（`prime256v1`／`secp256r1`）、named curve | `openssl genpkey` の `-algorithm EC`、`ec_paramgen_curve`、`ec_param_enc` | |
| 証明書の署名アルゴリズム | `ecdsa-with-SHA256` | ECルート鍵と `openssl req` の `-sha256` の組み合わせ。下位証明書への署名は `root_sign()` 側も確認 | |
| 有効期間 | 発行時点から3650日 | `-days 3650`。固定日時指定や日数の数え方が要求される場合は別途確認 | |
| Basic Constraints | critical、`CA:TRUE,pathlen:1` | `basicConstraints`。critical、`cA`、`pathLenConstraint` の値または省略 | |
| Key Usage | critical、`keyCertSign,cRLSign` | `keyUsage`。許可ビットとcritical指定。証明書とCRLの署名用途を照合 | |
| Subject Key Identifier（SKI） | `subjectKeyIdentifier=hash`、非critical | `subjectKeyIdentifier`。生成方式とcritical指定 | |
| Authority Key Identifier（AKI） | 指定なし。利用環境の実出力で省略を確認 | `authorityKeyIdentifier`。要否、値、critical指定。中間CAのAKIが新ルートのSKIに対応することも確認 | |
| Extended Key Usage（EKU） | 指定なし | `extendedKeyUsage`。ルート用プロファイルの要否を確認 | |
| Certificate Policies、SAN、Name Constraints、CRL Distribution Points、AIAなど | 指定なし | 必要な拡張のみ追加し、OID・URL・値とcritical指定を確認。拡張追加後は実機側での受理条件も照合 | |

`keyCertSign` は証明書署名の検証を許可するビットで、これを設定する場合は `Basic Constraints` の `cA` も真にする。`pathlen:1` は今回の開発構成で想定する中間CA段数に対応する。信頼アンカーに含まれる制約の扱いは検証実装の設定にも依存する。`pathLenConstraint` に変更がある場合は、ルートの表示と実機で扱うチェーンの両方を確認する。[RFC 5280 §4.2.1.3](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.3) · [§4.2.1.9](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1.9) · [§6.2](https://www.rfc-editor.org/rfc/rfc5280.html#section-6.2)

## 3. ca.shに反映する

既存ZIPを新しい作業ディレクトリに展開し、作業コピーの `scripts/ca.sh` を開く。`root_init()` 内の `openssl genpkey` と `openssl req -new -x509` が発行時の設定箇所。Subject、日数、単純な拡張の変更は、表で照合した値を既存の `-subj`、`-days`、`-addext` に反映する。拡張が複数行にわたる場合や、Policy OIDに修飾子を付ける場合は、以下の設定ファイル方式を使える。[OpenSSL req](https://docs.openssl.org/3.0/man1/openssl-req/) · [OpenSSL x509v3_config](https://docs.openssl.org/3.0/man5/x509v3_config/)

### 設定ファイル方式の編集例

`root_init()` の既存の `openssl req -new -x509` から始まる発行コマンドを、次のブロックに置き換える。`genpkey`、その後の自己署名検証と保存処理は引き続き使う。ここでは既存の開発値を記載しているため、DA採用値が確定した行を置き換えて使う。

```bash
    cat > "$stage/root-ca.cnf" <<'EOF'
[req]
prompt = no
distinguished_name = root_dn

[root_dn]
O = SPK-GW-SEC
CN = SPK-GW-SEC Dev ECDSA Root CA

[da_root_ca]
basicConstraints = critical,CA:TRUE,pathlen:1
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
EOF

    openssl req -new -x509 -config "$stage/root-ca.cnf" \
        -extensions da_root_ca -sha256 -days 3650 \
        -key "$stage/root-ca.key" -out "$stage/root-ca.crt"
    rm -- "$stage/root-ca.cnf"
```

- Subject DNは `[root_dn]` に指定する。拡張は `[da_root_ca]` に指定し、critical必須の拡張だけ値の先頭に `critical,` を付ける。
- 例えば自己署名ルートのAKIに鍵識別子を入れる明示要件があれば、SKIの行に続けて `authorityKeyIdentifier = keyid:always` を指定できる。ルートでAKIを省略する要件なら生成結果で省略を確認する。
- `certificatePolicies`、`crlDistributionPoints`、`authorityInfoAccess` などは、ルートCAへの記載要否、運用で割り当てられたOID、URLを照合してから記述する。
- オフラインDocker版の `scripts/root-ca-docker.sh` は `ca.sh` をコンテナへ読み取り専用で渡す。上の例は設定ファイルをコンテナ内の発行作業ディレクトリに生成するので、同じ編集済み `ca.sh` をLinux直実行とオフラインDockerの両方で使える。

### 有効期間・アルゴリズムの依存箇所

| 変更点 | 下位の発行処理で照合する条件 |
| --- | --- |
| Root Aの有効期間 | `root_sign()` は中間CAの有効期間825日分の残存期間をチェックする。中間CAの日数を変える場合は同じ関数の `-checkend` と `-days`、`prepare_web()` が前提とするWebUIの90日も照合する |
| Root Aの曲線・署名方式 | `require_ecdsa_certificate()` はEC P-256と `ecdsa-with-SHA256` を検査し、ルート発行・中間CA署名・WebUI準備で共用する。採用値が異なる場合はここに加え、`root_sign()` の署名指定、Compose準備時のプロファイルチェック、機器とWebUI側の互換性も照合する |
| 中間CA自体のSubjectや拡張 | 中間CAのSubjectは `issuer_subject` と `issuer_rfc2253`、中間CA用の拡張は `root_sign()` 内の `[issuing_ca]`。中間CAの仕様行で別途照合する |

## 4. 試験発行と検証

変更したキットのトップディレクトリで、新規パスへ試験発行する。`root-init` は新しいルート鍵を生成し、指定先が存在する場合は停止する。秘密鍵の設定時に新しいパスフレーズを2回入力し、自己署名時に同じパスフレーズを入力する。オフラインDockerを使う場合は、[オフラインDockerでのルートCA運用](Offline_Docker_Root_CA.md)に従い、新しい保管先で実行する。

```bash
(
  set -euo pipefail
  bash -n ./scripts/ca.sh
  candidate="$HOME/spk-gw-sec-da-root-candidate"
  ./scripts/ca.sh root-init "$candidate"
)
```

公開証明書を確認する。以下はLinux直実行の例。オフラインDockerで作成した場合は `candidate` を保管先の `ca/` に読み替える。

```bash
(
  set -euo pipefail
  candidate="$HOME/spk-gw-sec-da-root-candidate"
  cert="$candidate/root-ca.crt"

  openssl x509 -in "$cert" -noout -text
  openssl x509 -in "$cert" -noout \
    -subject -issuer -nameopt RFC2253 -serial -dates -fingerprint -sha256
  openssl verify -x509_strict -check_ss_sig -no-CApath -no-CAstore \
    -CAfile "$cert" "$cert"
)
```

1. `Version: 3`、Subject／Issuer、シリアル、期間、鍵種別・曲線、署名方式、拡張の値とcritical、仕様で省略する項目を §2 の確定欄と突き合わせる。
2. `openssl verify` が `OK` になることを確認し、指紋を `root-ca-fingerprint.txt` の発行記録と照合する。OpenSSLの `OK` はローカルの署名・パス検証の結果なので、DAの個別項目は表の照合結果で判定する。
3. 検証用の別Composeプロジェクトで中間CA CSRを作成し、新しいルートで署名する。できあがった `docker-issuing-ca.crt` を下記で検証する。既存のRoot A、中間CA、発行済み証明書を使う実行環境とは作業先を分ける。[WSL2のCA発行・登録手順](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#2-ルートcaと中間ca)

```bash
(
  set -euo pipefail
  candidate="$HOME/spk-gw-sec-da-root-candidate"
  openssl verify -x509_strict -check_ss_sig -show_chain -no-CApath -no-CAstore \
    -CAfile "$candidate/root-ca.crt" "$candidate/docker-issuing-ca.crt"
)
```

新ルートへ切り替える場合は、公開証明書と指紋を確定し、対象のPKIで中間CAを登録する。GMと参加ノードの信頼ストアを切り替え、各機器へ配布するリーフと送信用中間CAの組み合わせを確認した後に実機試験を行う。ルート秘密鍵は発行側のオフライン保管先に置く。[DAチェーンの配布](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md) · [実機DAペアリング試験](SPK-GW-SEC_ECHONET_Lite_DA_Pairing_Test_Plan_v1.0.0.md)

## 5. 変更結果の記録

| 項目 | 記入欄 |
| --- | --- |
| DA仕様書の版・表番号、認証局資料の版 | |
| 変更した行・対応理由 | |
| 発行日時（JST）／担当者／OpenSSLの版 | |
| Root AのSHA-256指紋 | |
| ルートCAプロファイル照合結果 | |
| 自己署名・中間CAチェーン検証ログ | |
| GM／参加ノードへの配布・実機試験の記録先 | |
