# SPK-GW-SEC｜DA用中間CA・デバイス証明書の設定変更手順

2026-12-20（JST） · OpenXPKI Community 3.34.4 · WSL2開発PKI

[資料一覧（MOC）](../MOC.md) · [ルートCA設定](SPK-GW-SEC_OpenXPKI_DA_Root_CA_Configuration_v1.0.0.md) · [中間CAの編集](#2-中間ca証明書を編集する) · [デバイスプロファイルの編集](#3-デバイス証明書プロファイルを編集する) · [発行結果の検証](#4-発行した証明書を検証する)

## 1. 仕様書と編集対象を対応づける

会員向けの「ECHONET Lite DA仕様向け 電子証明書プロファイル仕様書」から、採用版の **中間CA証明書** と **デバイス証明書** の要件をそれぞれ確認する。確認した値とともに版、ページ・表番号、必須／任意／省略、critical指定を記録する。認証局の割当事項は、利用する認証局の運用文書も参照する。本ノートで仕様書から確認済みのデバイス要件として扱うのは、ユーザーが照合した **Key UsageはDigital Signatureのみでcritical、Extended Key Usageは省略** の2点。中間CA固有の値とデバイスのその他の値は、下表で照合してから変更する。[ECHONET DA仕様書ダウンロード](https://echonet.jp/m_only/spec_da/) · [DA向け認証局募集案内](https://echonet.jp/notification/20260828/)

| 対象 | キット内の編集先 | 変更を反映する操作 |
| --- | --- | --- |
| 中間CAのSubjectと鍵 | [scripts/ca.sh](../scripts/ca.sh) の `issuer_subject`、`issuer_rfc2253`、`issuer_csr()` | 新しい鍵とCSRを用意し、Root Aで署名する |
| 中間CAの有効期間・署名・拡張 | 同じファイルの `root_sign()`、`[issuing_ca]` | 署名後、検証用の別Composeプロジェクトに中間CAを登録する |
| GMと参加ノードの共通プロファイル | [profiles/da_device.yaml](../profiles/da_device.yaml) | `seed` で配置し、OpenXPKIを起動して新規申請・発行する |

発行済み証明書には発行時の設定が署名されている。変更結果は、この手順で発行した新しい証明書を検査して確認する。

## 2. 中間CA証明書を編集する

### 2.1 現行値と仕様値の照合表

| 項目 | キットの現行値 | `ca.sh` の編集先・確認箇所 | DA採用値／根拠 |
| --- | --- | --- | --- |
| Subject DN | `O=SPK-GW-SEC`、`CN=SPK-GW-SEC Dev Docker ECDSA Issuing CA 01` | `issuer_subject` と `issuer_rfc2253` を対で更新 | |
| Issuer DN／証明書バージョン | 署名するRoot AのSubject／X.509 v3 | `root_sign()` の `-CA "$root_dir/root-ca.crt"` と拡張設定 | |
| 中間CAの公開鍵／CSR署名 | EC P-256（`prime256v1`）／ECDSA・SHA-256 | `issuer_csr()` の `openssl genpkey` と `openssl req -new -sha256`。`root_sign()` のCSR検査も照合 | |
| 中間CA証明書の署名 | Root AのEC鍵による `ecdsa-with-SHA256` | `root_sign()` の署名用 `-CAkey`、`-sha256`、発行後の `require_ecdsa_certificate()` | |
| 有効期間 | 825日 | `root_sign()` の `-days 825`、ルート残存期間の `-checkend`、エラー文中の日数を合わせる | |
| シリアル番号 | 16バイトの乱数を16進で渡す | `root_sign()` の `-set_serial "0x$(openssl rand -hex 16)"`。DAの範囲・生成規則を確認 | |
| Basic Constraints | critical、`CA:TRUE,pathlen:0` | `[issuing_ca]` の `basicConstraints`。`pathlen:0` は下位の非自己発行中間CAを設けずに機器証明書を発行する構成 | |
| Key Usage | critical、`keyCertSign,cRLSign` | `[issuing_ca]` の `keyUsage`。証明書署名とCRL署名の用途を照合 | |
| SKIとAKI | `subjectKeyIdentifier=hash`、`authorityKeyIdentifier=keyid:always` | `[issuing_ca]`。現行の中間CAのAKIはRoot AのSKIに対応 | |
| EKU、Certificate Policies、AIA、CRL Distribution Pointsなど | `[issuing_ca]` に指定なし | 仕様で必要な項目とcritical指定を確認し、認証局の運用OIDやURLで設定 | |

[RFC 5280 §4.2.1 証明書拡張](https://www.rfc-editor.org/rfc/rfc5280.html#section-4.2.1) · [OpenSSL拡張の設定構文](https://docs.openssl.org/3.0/man5/x509v3_config/)

### 2.2 編集する箇所

1. Subject DNの変更は、`issuer_subject` のOpenSSL slash形式と、`issuer_rfc2253` の照合値の両方に反映する。現行の2行は以下のとおり。発行したCSRの `openssl req -in runtime/issuer/issuing-ca.csr -noout -subject -nameopt RFC2253` を、仕様書から決めた期待値と照合する。

   ```bash
   issuer_subject='/O=SPK-GW-SEC/CN=SPK-GW-SEC Dev Docker ECDSA Issuing CA 01'
   issuer_rfc2253='subject=CN=SPK-GW-SEC Dev Docker ECDSA Issuing CA 01,O=SPK-GW-SEC'
   ```

2. 有効期間の変更は、署名コマンドの `-days 825` と、ルート証明書を825日分確認する `-checkend` を同じ日数に合わせる。エラー文中の日数も更新する。中間CAの発行・運用計画に、`prepare_web()` が確認するWebUIの90日と、DAリーフの有効期間も収める。鍵種別や署名方式を変える場合は、`require_p256()`、`require_ecdsa_certificate()`、Root Aの署名鍵、OpenXPKIのCAトークンと機器の互換性まで照合する。
3. 拡張は `root_sign()` 内で `"$stage/issuing-ca.ext"` に書き込むヒアドキュメントの `[issuing_ca]` を編集する。次は現行の開発値。DAで別の値が指定されている項目を、確定値に置き換える。

   ```ini
   [issuing_ca]
   basicConstraints = critical,CA:TRUE,pathlen:0
   keyUsage = critical,keyCertSign,cRLSign
   subjectKeyIdentifier = hash
   authorityKeyIdentifier = keyid:always
   ```

   中間CA用の `keyUsage` は中間CAの仕様表に従う。`digitalSignature` のみという機器用要件を `[issuing_ca]` に適用すると、証明書を署名するCAの `keyCertSign` が失われる。AIAやCRL Distribution Pointsを記載するときは、採用するURLと、配布・失効確認の運用もそろえる。

### 2.3 新しい中間CAを試験発行・登録する

1. キットを**新しいディレクトリ**に展開し、そのコピーの `scripts/ca.sh` を編集する。検証用のComposeプロジェクトには空きポートを割り当てる。以下は `9445` の例。既存プロジェクトを使う場合のCAロールオーバーは別作業で、キットの `register-ca` は同じエイリアスに別証明書が登録されていると停止する。
2. 署名作業側で、同じRoot Aから発行した既存の `docker-issuing-ca.crt` がある場合は、作業コピーの `root_sign()` にある `local target="$root_dir/docker-issuing-ca.crt"` のファイル名を `docker-issuing-ca-da-review.crt` など新規名に変更する。既存ファイルへの上書きは発行処理のガードにより停止する。オフラインDockerで署名する場合も、署名側に渡す作業コピーの `ca.sh` で変更する。
3. 新しいキットのトップでCSRを作成する。以下はdog-9から参照できる公開Root A証明書が、現行キットと同じホーム配下にある例。画面では、作成時の記録などで別途照合した **Root AのSHA-256指紋**を入力する。

   ```bash
   (
     set -euo pipefail
     bash -n ./scripts/ca.sh
     root_cert="$HOME/spk-gw-sec-dev-root-ecdsa/root-ca.crt"
     ./scripts/prepare-compose.sh 9445
     read -r -p '照合済みのRoot AのSHA-256指紋: ' expected_fp
     ./scripts/ca.sh issuer-csr "$root_cert" "$expected_fp"
     openssl req -in runtime/issuer/issuing-ca.csr -noout -verify -subject -nameopt RFC2253
   )
   ```

4. CSRのSubjectと転送時のSHA-256ハッシュを照合してから、Root Aの保管側で `root-sign` を実行する。dog-9のWSL2上の開発Root Aを使う場合は、作業コピーのトップで `./scripts/ca.sh root-sign "$HOME/spk-gw-sec-dev-root-ecdsa" runtime/issuer/issuing-ca.csr` を実行する。鍵をオフラインに保管している場合は、渡すファイル、ハッシュ照合、コンテナ実行とも既存のオフライン手順を使う。署名済みの**公開中間CA証明書**だけを署名側からCompose側へ戻す。[WSL2の中間CA署名手順](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#2-ルートcaと中間ca) · [オフラインDockerでの署名](Offline_Docker_Root_CA.md)
5. 新しいキットのトップで `./scripts/ca.sh prepare-web "$signed_issuer_cert"` を実行する。シェル変数 `signed_issuer_cert` には、戻した中間CA証明書の実パスを設定する。その後 `./scripts/compose.sh up && ./scripts/compose.sh register-ca` で登録し、`democa: verified` を確認する。`prepare-web` は署名済み中間CAがこのプロジェクトのCSR用秘密鍵に対応することも検査する。

## 3. デバイス証明書プロファイルを編集する

### 3.1 現行値と仕様値の照合表

`profiles/da_device.yaml` はGMと参加ノード共通。プロファイルに指定がない項目にはレルムの `default.yaml` が適用される。以下の既定値はキットが固定したコミット `783005459749a629a4781b28d53363544e30f443` に基づく。[OpenXPKIプロファイルガイド](https://openxpki.readthedocs.io/en/master/backend/profiles.html) · [キット固定版 default.yaml](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/profile/default.yaml)

| 項目 | 現行キットの値 | YAMLで編集する箇所 | DA採用値／根拠 |
| --- | --- | --- | --- |
| Subject DN／機器識別子 | `serialNumber` と開発用のDC列 | `style.00_device.subject.dn`。入力項目を変える場合は `style.00_device.ui.subject`、`template`、識別用の `metadata.entity` を合わせる | |
| Subject Alternative Name | DAプロファイル内に指定なし | 仕様表に従い `style.00_device.subject.san` またはUIで取得する `style.00_device.ui.san` を設定。採用するSANの型と取得元を確認 | |
| デバイス公開鍵 | `key.generate: client` でCSRを提出、`alg: [ec]`、曲線 `prime256v1` | `key` の許可条件。実機や開発用 `scripts/mtls.sh device-csr` の鍵・CSR生成条件もそろえる | |
| 証明書署名 | `digest: sha256` とEC中間CA鍵で `ecdsa-with-SHA256` | `digest` と、`democa` で使う署名用中間CAの鍵。CSRの署名は機器側で決まる | |
| 有効期間 | 既定の `validity.notafter: "+01"`（1年） | DA固有の指定は `da_device.yaml` のトップレベル `validity` で上書き。中間CAの期限内の運用を確認 | |
| 発行シリアル | 既定の `increasing_serials: 1`、`randomized_serial_bytes: 8` | 方式に指定がある場合は採用版の設定と発行結果を確認。Subjectの `serialNumber`（機器ID）とは別の項目 | |
| Basic Constraints、SKI、AKI | 既定のcriticalな `CA:FALSE`、非criticalのSKIとAKI | `extensions.basic_constraints`、`subject_key_identifier`、`authority_key_identifier`。中間CAのSKIと機器のAKIも照合 | |
| Key Usage | `critical: 1`、`digital_signature: 1` のみ | `extensions.key_usage` | **Digital Signatureのみ、critical**／仕様書で確認済み |
| Extended Key Usage | `extended_key_usage: {}` で省略 | `extensions.extended_key_usage` の空マップ、`extensions.copy: none` | **省略**／仕様書で確認済み |
| Certificate Policies、AIA、CRL Distribution Points | `policy_identifier: {}`。AIAとCRL配布点は初回seedで既定のサンプルURLを除去 | `extensions.policy_identifier`、`authority_info_access`、`crl_distribution_points`。DA固有に追加する値は実際のOIDとURLを入力 | |

### 3.2 YAML編集例

デバイスの鍵用途は次の既存設定を基準とする。上流の既定EKUを上書きする空マップと、CSR内の拡張を取り込まない `copy: none` を組み合わせ、発行結果でEKUが省略されることを確認する。

```yaml
key:
    generate: client
    alg: [ec]
    ec:
        curve_name: [prime256v1]
digest: sha256

extensions:
    copy: none
    key_usage:
        critical: 1
        digital_signature: 1
    extended_key_usage: {}
    policy_identifier: {}
```

- 有効期間をDA固有にする場合は、同じファイルのトップレベルに `validity:` と、1段下に `notafter: "+0006"` のように記述する。`"+0006"` は**6カ月の記法例**。採用する期間に置き換える。対象のOpenXPKI環境で試験発行し、`notBefore`、`notAfter` を確認する。[OpenXPKIの有効期間パラメーター](https://openxpki.readthedocs.io/en/master/backend/profiles.html#validity)
- Subject、SAN、識別子を変更するときは、入力フォーム、CSRのプリセット、DN／SANテンプレートをセットで確認する。SANの設定形式は固定版のサンプルを参照し、必要な型と入力源だけを使う。[固定版 tls_server.yamlのSubject/SAN記述例](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/profile/tls_server.yaml)
- ポリシーOIDだけを入れる場合は `policy_identifier` の空マップを、配下に `oid` を持つマップへ変更する。CPSや通知文が要件にある場合はOIDごとのマップを使用する。サンプルのOIDとURLは構文参照に使い、採用値は仕様書・認証局の記録から取得する。[キット固定版 sample.yaml](https://github.com/openxpki/openxpki-config/blob/783005459749a629a4781b28d53363544e30f443/config.d/realm.tpl/profile/sample.yaml)

### 3.3 Composeに反映し、新規発行する

プロファイルだけの変更なら、対象キットの `profiles/da_device.yaml` を編集し、同じディレクトリとComposeプロジェクトで以下を実行する。すでにDA用プロファイルに対応したキットが前提。旧キットから初めてDAを追加する場合は、既存の[DAプロファイル追加手順](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md#1-稼働済みwsl2環境にプロファイルを追加)も参照する。

```bash
(
  set -euo pipefail
  ./scripts/compose.sh stop web client server
  ./scripts/compose.sh up

  ./scripts/compose.sh exec -T --user openxpki server \
    cat /etc/openxpki/config.d/realm.tpl/profile/da_device.yaml |
    cmp - profiles/da_device.yaml

  ./scripts/compose.sh exec -T --user pkiadm server \
    oxi api get_cert_profiles --realm democa -- with_subject_styles=1
)
```

`up` の前処理で `seed-config.sh` が編集済みYAMLをバックエンドの設定ボリュームへ配置する。`cmp` が終了コード0で、プロファイル一覧に `da_device` と `00_device` が現れれば配置完了。YAMLのみの変更では既存のCA登録を使って新規発行する。

WebUIの **Request → Request certificate** で **ECHONET Lite DA Device** を選び、GMと参加ノードの2件をそれぞれ申請して承認する。新しい鍵・識別子で試験する場合は、`./scripts/mtls.sh device-csr "$HOME/spk-da-gm-review" GM-0001` と `./scripts/mtls.sh device-csr "$HOME/spk-da-node-review" NODE-0001` が開発用CSRの例。各公開証明書を対応するディレクトリの `device.crt` に保存する。実機の鍵を使う場合は、その機器のCSRを提出する。[DA機器証明書のWebUI発行手順](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md#3-webuiで2件を発行する)

## 4. 発行した証明書を検証する

検証用キットのトップで実行する。下記は §3.3 の試験用パスを使った例。別の場所に保存した場合は `check_device` の引数を変更する。署名側から受け取った中間CAそのものを確認する場合は、`issuer` をその実パスに変更する。

```bash
(
  set -euo pipefail
  root=runtime/issuer/root-ca.crt
  issuer=runtime/web/issuing-ca.crt

  openssl x509 -in "$issuer" -noout -text
  openssl verify -x509_strict -check_ss_sig -show_chain -no-CApath -no-CAstore \
    -CAfile "$root" "$issuer"

  check_device() {
    local dir=$1 cert="$1/device.crt" csr="$1/device.csr" cert_pub csr_pub use
    printf '\n%s\n' "$dir"

    openssl req -in "$csr" -noout -verify
    cert_pub=$(openssl x509 -in "$cert" -noout -pubkey)
    csr_pub=$(openssl req -in "$csr" -noout -pubkey)
    [[ -n "$cert_pub" && "$cert_pub" == "$csr_pub" ]] || {
      printf '%s\n' '証明書と対応するCSRの公開鍵が不一致' >&2
      return 1
    }

    openssl verify -x509_strict -check_ss_sig -show_chain -no-CApath -no-CAstore \
      -CAfile "$root" -untrusted "$issuer" "$cert"
    openssl x509 -in "$cert" -noout -text
    use=$(LC_ALL=C openssl x509 -in "$cert" -noout -ext keyUsage,extendedKeyUsage |
      sed -e 's/^[[:blank:]]*//' -e 's/[[:blank:]]*$//')
    [[ "$use" == $'X509v3 Key Usage: critical\nDigital Signature' ]] || {
      printf 'Key Usage／EKUがDA機器証明書の条件に不一致\n%s\n' "$use" >&2
      return 1
    }
    printf 'PASS: %s チェーン・CSR公開鍵・Key Usage・EKU\n' "$dir"
  }

  check_device "$HOME/spk-da-gm-review"
  check_device "$HOME/spk-da-node-review"
)
```

| 検証対象 | ログで照合する結果 |
| --- | --- |
| 中間CA | チェーン検証が `OK`。中間CAのIssuerがRoot AのSubjectに対応し、AKI、Basic Constraints、Key Usage、期間が採用仕様と一致 |
| GMと参加ノード | 両方が `OK` と `PASS`。Subjectの機器識別子が各申請に一致し、IssuerとAKIが発行元の中間CAに対応。その他の必須拡張、期間、署名方式が採用仕様と一致 |
| 実機配布 | 両機器に自機のリーフと新中間CAの送信用チェーン、信頼ストアに対応するRoot Aを配置し、実機のDAペアリングを実行 |

発行の照合結果には、仕様書の版・表番号、編集した設定、各証明書のSHA-256指紋、検証ログを記録する。実機の結果は正常系と拒否系の試験票に記録する。[DAチェーンの配布](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md) · [実機DAペアリング試験](SPK-GW-SEC_ECHONET_Lite_DA_Pairing_Test_Plan_v1.0.0.md)
