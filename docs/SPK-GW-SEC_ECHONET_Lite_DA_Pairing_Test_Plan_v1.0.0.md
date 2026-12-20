# SPK-GW-SEC｜ECHONET Lite DA 実機ペアリング試験

2026-12-20（JST） · OpenXPKI Community 3.34.4 開発PKI · GM／参加ノード

[資料一覧（MOC）](../MOC.md) · [DA用証明書の発行](SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md) · [証明書チェーンの配布](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md) · [結果記録](#6-結果記録)

## 1. 試験構成

GMと参加ノードが、初回DAペアリングで自機のリーフ証明書と発行元中間CA証明書を送り、相手が事前登録済みのRoot Aでチェーンを検証できることを確認する。拒否系は相手が送るチェーンだけを、独立したRoot B配下に変更する。エコーネットコンソーシアムは、DAで証明書を用いた相互認証を行い、ペアリング済み機器にグループ鍵を配信する構成を説明している。[ECHONET セキュリティ強化の取り組み](https://echonet.jp/security_enhancement_efforts/)

| ケース | GMの送信用チェーン | 参加ノードの送信用チェーン | 双方のDA信頼ストア | 期待結果 |
| --- | --- | --- | --- | --- |
| **N1** 正常 | GM A → 中間CA A | 参加ノード A → 中間CA A | Root Aのみ | 双方が相手を検証し、DAペアリングが成立 |
| **R1** 参加ノード側を変更 | GM A → 中間CA A | 参加ノード B → 中間CA B | Root Aのみ | GMが参加ノード Bのチェーンを受信し、信頼できるルートがなく拒否 |
| **R2** GM側を変更 | GM B → 中間CA B | 参加ノード A → 中間CA A | Root Aのみ | 参加ノードがGM Bのチェーンを受信し、信頼できるルートがなく拒否 |

既存の開発ルートをRoot A、OpenXPKIで登録済みの発行用中間CAを中間CA Aと呼ぶ。Root Bの証明書はPCでの事前検証に使う。実機の信頼ストアは、全ケースでRoot Aの公開証明書1枚とする。送信する証明書は各機器とも **リーフ → 発行元中間CA** の順の2枚とする。[RFC 5216 §5.3](https://datatracker.ietf.org/doc/html/rfc5216#section-5.3) · [RFC 8446 §4.4.2](https://datatracker.ietf.org/doc/html/rfc8446#section-4.4.2)

## 2. 未信頼Root Bを用意する

以下は、既存のOpenXPKI環境でDA用のA証明書を発行し、[チェーン配布手順](SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md)まで済ませた状態を前提とする。コマンドはdog-9のWSL2上で実行する。実機が鍵を内部に保持する構成では、その鍵のCSRと、対応するA証明書をWSL2に配置する。

| 機器 | 読み込むCSRとA証明書 | A用の送信設定 |
| --- | --- | --- |
| GM | `~/spk-da-gm/device.csr`、`~/spk-da-gm/device.crt` | `~/spk-da-gm/device-chain.pem` |
| 参加ノード | `~/spk-da-node/device.csr`、`~/spk-da-node/device.crt` | `~/spk-da-node/device-chain.pem` |

中間CA BはRoot Bで署名し、GMと参加ノードのB証明書を発行する。既存CSRを再利用するので、AとBでデバイスの公開鍵とSubject DNを揃えられる。B証明書は今回の開発プロファイルに合わせて、EC P-256の公開鍵、`ecdsa-with-SHA256`、criticalなKey UsageのDigital Signature、EKU省略とする。2台分の秘密鍵は実機の元の鍵をそのまま使う。Root Bと中間CA BはOpenXPKIに登録せず、この手順の出力先で管理する。

### 2.1 Root B、中間CA BとB証明書を発行する

出力先は `~/spk-da-pairing-root-b/`。すでにある場合は、試験記録との対応を保つため既存のものを確認して再利用するか、下記の `out` を別の新規パスに変更する。日時を同期した隔離試験環境で実行する。CA鍵の作成時にそれぞれ新しいパスフレーズを入力し、確認入力で同じものをもう一度入れる。署名時は、その行が示すRoot B鍵または中間CA B鍵を作成したときのパスフレーズを入力する。

```bash
(
  set -euo pipefail
  umask 077

  out="$HOME/spk-da-pairing-root-b"
  if [[ -e "$out" || -L "$out" ]]; then
    printf '既存の出力先を確認してください (%s)\n' "$out" >&2
    exit 1
  fi

  stage=$(mktemp -d -- "$out.new.XXXXXX")
  trap 'rm -rf -- "$stage"' EXIT

  cat > "$stage/extensions.cnf" <<'EXT'
[intermediate]
basicConstraints = critical,CA:TRUE,pathlen:0
keyUsage = critical,keyCertSign,cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always

[device]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EXT

  printf '%s\n' 'Root B鍵のパスフレーズを設定'
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 \
    -aes-256-cbc -out "$stage/root-b.key"
  openssl req -new -x509 -config /dev/null -sha256 -days 90 \
    -key "$stage/root-b.key" -out "$stage/root-b.crt" \
    -subj '/O=SPK-GW-SEC/CN=DA Test Untrusted Root B' \
    -addext 'basicConstraints=critical,CA:TRUE,pathlen:1' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign' \
    -addext 'subjectKeyIdentifier=hash'

  printf '%s\n' '中間CA B鍵のパスフレーズを設定'
  openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:prime256v1 \
    -aes-256-cbc -out "$stage/issuing-b.key"
  openssl req -new -config /dev/null -sha256 \
    -key "$stage/issuing-b.key" -out "$stage/issuing-b.csr" \
    -subj '/O=SPK-GW-SEC/CN=DA Test Untrusted Issuing CA B'
  openssl x509 -req -sha256 -days 60 -set_serial 0x1001 \
    -in "$stage/issuing-b.csr" -out "$stage/issuing-b.crt" \
    -CA "$stage/root-b.crt" -CAkey "$stage/root-b.key" \
    -extfile "$stage/extensions.cnf" -extensions intermediate \
    -copy_extensions none

  issue_test_device() {
    local role=$1 source=$2 serial=$3 subject a_pub b_pub a_dn b_dn
    openssl req -in "$source/device.csr" -verify -noout
    subject=$(openssl x509 -in "$source/device.crt" -noout -subject -nameopt compat)
    subject=${subject#subject=}
    if [[ "$subject" != /* ]]; then
      printf 'A証明書のSubject DNを読み取れません (%s)\n' "$role" >&2
      return 1
    fi

    openssl x509 -req -sha256 -days 7 -set_serial "$serial" \
      -in "$source/device.csr" -out "$stage/$role-b.crt" -subj "$subject" \
      -CA "$stage/issuing-b.crt" -CAkey "$stage/issuing-b.key" \
      -extfile "$stage/extensions.cnf" -extensions device -copy_extensions none

    a_pub=$(openssl x509 -in "$source/device.crt" -noout -pubkey)
    b_pub=$(openssl x509 -in "$stage/$role-b.crt" -noout -pubkey)
    a_dn=$(openssl x509 -in "$source/device.crt" -noout -subject -nameopt RFC2253)
    b_dn=$(openssl x509 -in "$stage/$role-b.crt" -noout -subject -nameopt RFC2253)
    if [[ "$a_pub" != "$b_pub" || "$a_dn" != "$b_dn" ]]; then
      printf 'A/Bの公開鍵またはSubject DNが不一致 (%s)\n' "$role" >&2
      return 1
    fi

    openssl x509 -in "$stage/$role-b.crt" -outform PEM > "$stage/$role-b-chain.pem"
    openssl x509 -in "$stage/issuing-b.crt" -outform PEM >> "$stage/$role-b-chain.pem"
  }

  issue_test_device gm "$HOME/spk-da-gm" 0x1002
  issue_test_device node "$HOME/spk-da-node" 0x1003

  mv -T --no-clobber -- "$stage" "$out"
  if [[ -e "$stage" ]]; then
    printf '出力先を確保できませんでした (%s)\n' "$out" >&2
    exit 1
  fi
  trap - EXIT
  printf 'Root B試験素材の作成完了 (%s)\n' "$out"
)
```

B証明書の有効期間は発行後7日。期限を過ぎた場合は、試験の前に新しい一式を用意し、記録する指紋を更新する。実機に渡すB素材は、GMなら `gm-b-chain.pem`、参加ノードなら `node-b-chain.pem`。リーフと中間CAを別々に指定する実装では、`gm-b.crt` または `node-b.crt` と、共通の `issuing-b.crt` を、それぞれ自機証明書と送信用中間CAに設定する。CAの秘密鍵は発行側に保管する。

### 2.2 AとBの検証結果を比較する

A証明書は双方に配布したRoot Aで検証し、B証明書は同梱の中間CA Bと検証専用のRoot Bで検証する。次に、受信機と同じRoot Aだけを信頼してB証明書を検証し、**中間CA Bまで渡した状態で信頼済みルートに到達できない**ことを確認する。OpenSSL 3系の `-no-CApath` と `-no-CAstore` で既定のCAディレクトリとストアの参照を無効にする。[OpenSSL verify](https://docs.openssl.org/3.0/man1/openssl-verify/)

```bash
(
  set -euo pipefail

  gm="$HOME/spk-da-gm"
  node="$HOME/spk-da-node"
  b="$HOME/spk-da-pairing-root-b"

  fingerprint() { openssl x509 -in "$1" -noout -fingerprint -sha256; }

  root_a_fp=$(fingerprint "$gm/root-ca.crt")
  node_root_fp=$(fingerprint "$node/root-ca.crt")
  root_b_fp=$(fingerprint "$b/root-b.crt")
  if [[ "$root_a_fp" != "$node_root_fp" || "$root_a_fp" == "$root_b_fp" ]]; then
    printf '%s\n' '双方のRoot Aの一致と、Root Bとの相違を確認してください' >&2
    exit 1
  fi

  verify=(openssl verify -x509_strict -show_chain -no-CApath -no-CAstore)
  "${verify[@]}" -CAfile "$node/root-ca.crt" -untrusted "$gm/issuing-ca.crt" "$gm/device.crt"
  "${verify[@]}" -CAfile "$gm/root-ca.crt" -untrusted "$node/issuing-ca.crt" "$node/device.crt"

  check_b() {
    local role=$1 receiver_root=$2 leaf="$b/$1-b.crt" result
    "${verify[@]}" -CAfile "$b/root-b.crt" -untrusted "$b/issuing-b.crt" "$leaf"
    if result=$(LC_ALL=C "${verify[@]}" -CAfile "$receiver_root" \
      -untrusted "$b/issuing-b.crt" "$leaf" 2>&1); then
      printf 'FAIL: Root AがB証明書を受理しました (%s)\n' "$role" >&2
      return 1
    fi
    printf '%s\n' "$result"
    if [[ "$result" != *'error 20 at 1 depth lookup:'* ]]; then
      printf 'FAIL: 期待した中間CA Bでの信頼パス検証エラーと異なります (%s)\n' "$role" >&2
      return 1
    fi
    printf 'PASS: 中間CA Bまで提示してもRoot Aへ到達できません (%s)\n' "$role"
  }

  check_b node "$gm/root-ca.crt"
  check_b gm "$node/root-ca.crt"

  for cert in "$gm/root-ca.crt" "$gm/issuing-ca.crt" "$node/issuing-ca.crt" \
    "$gm/device.crt" "$node/device.crt" "$b/root-b.crt" "$b/issuing-b.crt" \
    "$b/gm-b.crt" "$b/node-b.crt"; do
    printf '\n%s\n' "$cert"
    openssl x509 -in "$cert" -noout -subject -issuer -serial -dates -fingerprint -sha256
  done
  for cert in "$b/gm-b.crt" "$b/node-b.crt"; do
    printf '\n%s\n' "$cert"
    openssl x509 -in "$cert" -noout -ext keyUsage,extendedKeyUsage
  done
)
```

終了コード0を確認し、A→Aの `OK` が2つ、B→Bの `OK` が2つ、B→Aの `PASS` が2つ、Bリーフの拡張表示が **Key Usage critical / Digital Signatureのみ、EKUの項目なし** であることを確認する。表示された証明書のSHA-256指紋を試験記録に転記する。実機のペアリング判定には、次節以降の証跡を使う。

## 3. 実機の準備

1. 試験用GMと参加ノードの両方を隔離LANに接続し、実機の日時と証明書の有効期間を突き合わせる。CAへの接続が不要なことも確認する場合は、OpenXPKIやAIAの取得先に到達できない試験ネットワークで行い、失効確認に必要な素材がある実装では実機の通常の方針に従って事前に用意する。
2. 両機器のDA用信頼ストアにRoot Aだけを登録する。登録済みの指紋を事前検証のRoot Aと照合する。DAの検証に使われる共有ストアやキャッシュも確認し、Root Bや中間CA Bを信頼アンカーとする設定や、システムのCAストアへフォールバックする設定がないことを確認する。
3. 自機の鍵とリーフ、送信用中間CAを設定する。相手の中間CAが送信によって得られたことを確認できるよう、事前登録やキャッシュで補完されない状態から始める。信頼ストア用のRoot Aと、送信用のリーフ／中間CAは別の用途として設定する。
4. 両機器のDA／EAP-TLSのデバッグログを有効にする。製品のログ表示名、設定反映・ペアリング解除の操作は採用ファームウェアの手順に従う。各ケースの開始時に試験用ペアだけの登録状態・グループ鍵・TLS再開キャッシュをクリアし、**フルハンドシェイク**を実行する。初期化が完了したことを確認してから、新しい試験IDでログを採取する。
5. 両側で時刻と試験IDを記録し、取得できるPANA Session IDやEAP/TLSの接続IDでログを対応づける。同じ試行の証跡を `N1-gm.log`、`N1-node.log`、必要に応じて `N1.pcapng` のようにまとめる。R1、R2も同じ命名規則を使う。

## 4. 正常系と拒否系を実行する

| ケース | 操作 | 実機のPASS条件 |
| --- | --- | --- |
| **N1** 正常 | 双方のAチェーンを有効にし、試験用グループに参加ノードを新規ペアリングする。 | GMと参加ノードの両方で、送信と相手側の受信に **リーフ A → 中間CA A** の同じ順序・指紋が記録される。双方がローカルのRoot Aを信頼アンカーとして検証に成功する。EAP-TLS認証とDAペアリングが完了し、GM側のグループ鍵配信と参加ノード側の受領・インストール成功が確認できる。 |
| **R1** GMが拒否 | GMはAのまま、参加ノードの送信用設定を `node-b-chain.pem` に切り替える。信頼ストアを維持し、試験用ペアの状態をクリアして再試行する。 | GMで **参加ノード B → 中間CA B** の受信と指紋の一致を確認する。GMの証明書検証が未信頼CAを理由に失敗し、DAペアリング失敗で終了する。この試行でGMは対象ノードへグループ鍵を配信せず、参加ノード側でも新しいグループ鍵がインストールされない。 |
| **R2** 参加ノードが拒否 | 参加ノードをAに戻し、GMの送信用設定を `gm-b-chain.pem` に切り替える。信頼ストアを維持し、試験用ペアの状態をクリアして再試行する。 | 参加ノードで **GM B → 中間CA B** の受信と指紋の一致を確認する。参加ノードの証明書検証が未信頼CAを理由に失敗し、DAペアリング失敗で終了する。この試行で対象ノードへのグループ鍵配信と新しいグループ鍵のインストールが発生しない。参加ノードが自己証明書を送る前に処理が終了した場合も、この条件で判定する。 |

ケース間で鍵、機器識別子、暗号設定、信頼ストアを揃え、表に従って送信用証明書チェーンだけを切り替える。ロード直後のログで自機リーフの指紋を照合してからペアリングを開始する。終了後は双方のAチェーンを戻し、試験用ペアの状態をクリアして、AチェーンとRoot Aの設定を再度照合する。

## 5. 見るべきログ

| 確認項目 | 採取する証跡 | 判定への使い方 |
| --- | --- | --- |
| 同一の試行 | 両側の時刻、試験ID、接続ID、取得できる場合はPANA Session ID、TLSバージョン、フルハンドシェイク表示 | ケース間のログの混在や再開セッションを除外する |
| TLS `Certificate` の送信内容と受信内容 | 両機器で、実際に送った／受け取った各証明書の順序、枚数、SHA-256指紋。N1は両方向、R1/R2は変更した送信機と拒否した受信機が必須 | 指紋一覧と照合し、意図したリーフと中間CAの2枚が、この試行で渡ったことを確認する |
| 受信側の検証 | 受信側のローカル検証結果、検証パス、採用した信頼アンカーの指紋、失敗時は理由と失敗箇所 | N1では両側でRoot Aを採用したこと、R1/R2では表の受信機で未信頼CAにより拒否したことを確認する |
| DAの完了状態とグループ鍵 | EAP-TLS認証結果、DA完了／失敗、グループ鍵の配信、受領、インストールの成否。イベントや状態だけを記録する | N1では認証から鍵配信まで完了したこと、拒否系ではペア成立や鍵配信・インストールへ進まないことを確認する |

**受信したリストと、検証後のパスは別々に記録する。** 検証後のパスはローカルのRoot Aを含み得るため、そこに中間CAが表示されるだけでは相手が中間CAを送った証跡にならない。実装がOpenSSLの場合は、受信側のピア証明書取得APIの扱いを確認する。`SSL_get_peer_cert_chain()` はTLSサーバー側ではリーフを含まないため `SSL_get0_peer_certificate()` を併用し、検証済みパスの `SSL_get0_verified_chain()` とは分けて記録する。EAP-TLS 1.3の証明書メッセージは暗号化されるため、通常のキャプチャは接続時刻・セッションの補助証跡に使い、証明書の並びは実機のTLSログで確認する。[OpenSSL ピア証明書取得API](https://docs.openssl.org/3.0/man3/SSL_get_peer_cert_chain/) · [RFC 9190 §2.1.8](https://datatracker.ietf.org/doc/html/rfc9190#section-2.1.8) · [RFC 5191 §2](https://datatracker.ietf.org/doc/html/rfc5191#section-2)

**失敗理由は拒否側のログで確認する。** `unknown_ca`（TLSアラート48）や、ベンダーが記録する同等の未信頼アンカー／信頼パス構築失敗を確認する。OpenSSLの `unable to get local issuer certificate` は、中間CAが届かなかった場合にも出る。R1/R2ではBのリーフと中間CAが実際に届いたこと、事前検証でRoot Bによる検証が成功したこと、受信機の信頼ストアがRoot Aのままであることを合わせて判定する。[RFC 8446 §6.2](https://datatracker.ietf.org/doc/html/rfc8446#section-6.2)

タイムアウト、相手側からの汎用エラー、期限切れ、識別子エラー、証明書の未送信だけで終了した場合は、未信頼CA拒否のPASS条件を満たさない。相手のCA名リストに応じてBのリーフが選択されない実装では、Bチェーンの送信前に終了した事実と選択条件を記録する。証跡が不足する場合は **判定保留**、期待条件に反したことを確認できた場合は **FAIL** とする。

## 6. 結果記録

### 試験環境

| 項目 | 記入欄 |
| --- | --- |
| 実施者／実施日（JST） | |
| DA仕様・証明書プロファイルの版 | |
| GMの機体ID／ファームウェア | |
| 参加ノードの機体ID／ファームウェア | |
| ネットワーク構成／CAへの疎通条件 | |
| 両機器のDA信頼ストアと確認方法 | |
| A→A、B→B、B→Aの事前検証ログ | |
| ドキュメント／ログの保管場所 | |

### 証明書の指紋

| 証明書 | ファイル名 | SHA-256指紋 |
| --- | --- | --- |
| Root A | `root-ca.crt` | |
| 中間CA A | `issuing-ca.crt` | |
| GM A | `~/spk-da-gm/device.crt` | |
| 参加ノード A | `~/spk-da-node/device.crt` | |
| Root B | `root-b.crt` | |
| 中間CA B | `issuing-b.crt` | |
| GM B | `gm-b.crt` | |
| 参加ノード B | `node-b.crt` | |

### 実施記録と判定

「送信／受信」の欄には、実ログで確認した順序で証明書名と指紋を記入する。上表に対応づけたログ行番号や時刻を「証跡」に残す。「検証結果」には、成功時は信頼アンカーの指紋、失敗時は理由・コードと検証が失敗した側を記入する。

| ケース／試行ID | 開始時刻（JST）／接続ID／TLS版 | GMの送信／受信 | 参加ノードの送信／受信 | 検証結果（GM／参加ノード） | EAP-TLS／DA結果 | グループ鍵（GM配信／ノード受領・導入） | 証跡 | 判定 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| N1／ | | | | | | | | 未実施 |
| R1／ | | | | | | | | 未実施 |
| R2／ | | | | | | | | 未実施 |

試験手順書の作成時点では、開発用サンプルを用いたB素材の発行とOpenSSLによる事前検証を確認済み。実機の3ケースは未実施。既存のWSL2上のHTTPS mTLS試験ログは、別ノートに記録している。[WSL2実行手順と試験結果](SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md)
