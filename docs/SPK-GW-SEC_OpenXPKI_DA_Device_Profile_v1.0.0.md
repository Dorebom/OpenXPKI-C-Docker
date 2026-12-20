# SPK-GW-SEC｜OpenXPKIでGM・参加ノードのDA証明書を発行する

2026-12-20（JST） · OpenXPKI Community 3.34.4 · 開発PKIキット

[資料一覧（MOC）](../MOC.md) · [WSL2でのOpenXPKI構築](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md) · [発行後のチェーン作成・信頼ルート配布](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md)

GMと参加ノードの両方に **ECHONET Lite DA Device** を使う。各機器の秘密鍵とCSRを個別に作り、同じ開発中間CAに署名を申請する。この手順で確認する範囲は、会員向け仕様書で確認した鍵用途と、開発PKIでの証明書発行・検証。

| 証明書プロファイルの項目 | 設定 |
| --- | --- |
| 内部名／WebUI表示 | `da_device`／**ECHONET Lite DA Device** |
| Subject Style | **Device Serial Number**。開発試験では `serialNumber` で機器を識別する。 |
| 鍵・証明書署名 | EC P-256（`prime256v1`）、中間CAによる `ecdsa-with-SHA256`。 |
| Key Usage（`2.5.29.15`） | **`digitalSignature` のみ、`critical: true`**。 |
| Extended Key Usage（`2.5.29.37`） | **拡張を省略**。プロファイルの空マップで既定のEKUを上書きし、CSRの拡張コピーも無効にする。 |
| 鍵の生成場所 | 各機器側。WebUIでは機器が作ったPKCS#10 CSRをアップロードする。 |

発行設定は [profiles/da_device.yaml](../profiles/da_device.yaml) にある。識別子とSubjectはキットの開発用で、上流テンプレートのサンプルポリシーOIDも省略する。製品向けの機器識別子、証明書ポリシー、配布・更新に関する条件は、適用するDA仕様と認定CAの要件で確認する。

## 1. 稼働済みWSL2環境にプロファイルを追加

更新ZIPから、次の3ファイルを **既存キットの同じ相対パス** に配置する。`profiles/` は同じキットに追加する。

- [compose.yaml](../compose.yaml)
- [scripts/seed-config.sh](../scripts/seed-config.sh)
- [profiles/da_device.yaml](../profiles/da_device.yaml)

既存の作業ディレクトリと `runtime/` を使う。サービスを一時停止し、起動時の `seed` でプロファイルを既存の設定ボリュームに配置する。起動し直したバックエンドが追加設定を読み込む。

```bash
cd "$HOME/ws/SPK-GW-SEC_OpenXPKI_Dev_PKI_Kit_v1.0.0"
./scripts/compose.sh stop web client server &&
  ./scripts/compose.sh up
```

その後、`democa` が返すプロファイル一覧で `da_device` と `00_device` を確認する。

```bash
./scripts/compose.sh exec -T --user pkiadm server \
  oxi api get_cert_profiles --realm democa -- with_subject_styles=1
```

新規構築の場合は、[WSL2構築手順](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#3-openxpkiの起動とca登録) の `up` で同じプロファイルが配置される。発行には `democa` の中間CA登録が完了している状態を使う。中間CAの登録結果は `democa: verified ca-signer-1` で確認できる。

## 2. GMと参加ノードでCSRを作る

同じWSL2で両機器を模擬する場合は、キットのトップディレクトリで次を実行する。開発用の機器識別子として `GM-0001` と `NODE-0001` を使う。

```bash
./scripts/mtls.sh device-csr "$HOME/spk-da-gm" GM-0001
./scripts/mtls.sh device-csr "$HOME/spk-da-node" NODE-0001
```

| 対象 | WebUIに入力するCSR | 保存する発行結果 | 機器側に保管する秘密鍵 |
| --- | --- | --- | --- |
| GM | `~/spk-da-gm/device.csr` | `~/spk-da-gm/device.crt` | `~/spk-da-gm/device.key` |
| 参加ノード | `~/spk-da-node/device.csr` | `~/spk-da-node/device.crt` | `~/spk-da-node/device.key` |

各生成コマンドで `Certificate request self-signature verify OK` と、対応する `serialNumber` を確認する。すでにDA用の鍵・CSRがある場合は、対応する機器のディレクトリから再利用する。

## 3. WebUIで2件を発行する

1. [管理WebUI](https://127.0.0.1:9443/webui/democa/) の **User Login** で `dev-requester` にログインし、**Request → Request certificate** を開く。
2. **Certificate Profile** で **ECHONET Lite DA Device** を選び、**Subject Style** は **Device Serial Number** を選ぶ。
3. **Upload CSR (PKCS10)** で、対象機器の `device.csr` を指定する。テキスト入力を使う場合はPEMの開始行と終了行も含める。**Serial Number** に、GMなら `GM-0001`、参加ノードなら `NODE-0001` が入っていることを確認する。
4. **Additional Request Information** で申請者と連絡先を確認し、**System Environment** は **Development** を選ぶ。**Review Request** でプロファイルと識別子を確認して **Submit request** を押す。GMと参加ノードの2件について行う。
5. `dev-approver` の **Home → My Tasks** で各申請を開く。機器識別子、対応するCSR、共通プロファイルを照合して **Approve Request** を押す。**Certificate Issued** になったら **Download PEM (CRT) format** で取得し、§2のパスに保存する。

[OpenXPKIのCSR申請フロー](https://openxpki.readthedocs.io/en/master/lifecycle/request.html)

## 4. 発行した証明書を検証する

OpenXPKIキットのトップで、2枚について中間CAから開発ルートCAまでのチェーン、機器側の秘密鍵との一致、機器識別子、Key UsageとEKUを確認する。`device.crt` はそれぞれ発行済みのリーフ証明書を指定する。

```bash
(
  set -euo pipefail

  verify_da_cert() {
    local directory=$1 serial=$2
    local certificate="$directory/device.crt"
    local certificate_key private_key_public subject extensions

    openssl verify -x509_strict -no-CApath -no-CAstore \
      -CAfile runtime/issuer/root-ca.crt \
      -untrusted runtime/web/issuing-ca.crt "$certificate"

    certificate_key=$(openssl x509 -in "$certificate" -noout -pubkey)
    private_key_public=$(openssl pkey -in "$directory/device.key" -pubout)
    if [[ "$certificate_key" != "$private_key_public" ]]; then
      printf 'FAIL: %s certificate does not match its private key\n' "$serial" >&2
      return 1
    fi

    subject=$(openssl x509 -in "$certificate" -noout -subject -nameopt RFC2253)
    if [[ ",${subject#subject=}," != *",serialNumber=$serial,"* ]]; then
      printf 'FAIL: unexpected subject for %s\n%s\n' "$serial" "$subject" >&2
      return 1
    fi

    extensions=$(LC_ALL=C openssl x509 -in "$certificate" -noout \
      -ext keyUsage,extendedKeyUsage | sed -e 's/^[[:blank:]]*//' -e 's/[[:blank:]]*$//')
    if [[ "$extensions" != $'X509v3 Key Usage: critical\nDigital Signature' ]]; then
      printf 'FAIL: unexpected key usage for %s\n%s\n' "$serial" "$extensions" >&2
      return 1
    fi

    printf 'PASS: %s chain, key, serialNumber, critical digitalSignature, omitted EKU\n' "$serial"
  }

  verify_da_cert "$HOME/spk-da-gm" GM-0001
  verify_da_cert "$HOME/spk-da-node" NODE-0001
)
```

期待値は、両方の `device.crt: OK` と、`GM-0001`、`NODE-0001` に対応する2行の `PASS`。用途の判定は発行後の証明書に対して行う。DAのペアリング・相互接続の実証は、GMと参加ノードのDA実装を使う試験で記録する。

発行検証後は、[送信用証明書チェーンと信頼ルートの配布手順](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md)で、両機器それぞれの `device-chain.pem` と `root-ca.crt` を配置する。

## 5. この更新で確認した範囲

固定済みOpenXPKI 3.34.4イメージのモジュールを使い、`democa` のプロファイル一覧への掲載、Subjectの生成、OpenSSL向け発行設定の生成を確認した。その設定を使って試験用のGMと参加ノードの2枚を署名し、§4の検査が両方とも `PASS` になることを確認した。参加ノードの試験CSRに入れたEKUも、発行した証明書から省略された。

新規配置と旧キット構成からの更新は、`seed-config.sh` を使ったローカルの設定ボリュームで確認した。`dog-9` のWebUIからの申請・承認は、§1〜4の手順で実施する。

[資料一覧（MOC）](../MOC.md)
