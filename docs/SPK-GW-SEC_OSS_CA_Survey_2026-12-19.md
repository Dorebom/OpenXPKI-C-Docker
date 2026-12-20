# SPK-GW-SEC｜X.509認証局OSS調査

調査日 2026-12-19（JST）。隔離LANでのTLS/mTLS検証と、将来のGW・機器の証明書ライフサイクル管理を想定した。比較は公式文書、配布元リポジトリ、リリースノートに基づく。実機での発行・更新・失効試験、性能測定、製品サポート契約の確認は未実施。

## 選定結果

| 要件 | 第一候補 | 判断理由 |
| --- | --- | --- |
| 隔離LANでTLS/mTLSを早く検証 | **Smallstep step-ca** | 小さな構成でサーバ・クライアント証明書の発行と更新を試せる。ACMEも使える。OCSPが必須なら別候補を選ぶ。 |
| GW・機器へのESTによる自動登録と更新 | **OpenXPKI Community** | ESTの初回登録・再登録をOSS版で使える。機器台帳や承認ルールと連携する場合にワークフローを使える。 |
| ESTに加え、機器台帳やフリート管理も導入 | **Lamassu IoT** | 機器と証明書の管理、CRL・OCSPを同一製品で扱える。Kubernetesを前提とする本番構成の運用負荷を含めて評価する。 |
| EST/CMP、外部CA連携、産業機器やOPC UA | **Trustpoint** | 機器登録、ローカルCA、既存CAへのRA連携、OPC UA GDS Pushを備える。現場のクライアントとバックアップ復元の試験を先行する。 |
| サービス向け発行API、監査、CRL・OCSP | **OpenBao PKI** | ロールによる発行制御、機器側CSR署名、複数発行CA、監査ログを利用できる。ESTを要件とする機器にはESTを備えた別候補を選ぶ。 |

SPK-GW-SECでは、隔離LANのmTLS検証に **step-ca**、機器の登録・更新の検証に **OpenXPKI Community** を推す。運用側で早期から **ESTとOCSPの両方** が必須なら、**Lamassu IoT** を先に比較する。上表の製品評価は、以下の公式資料と対象機器での検証項目を根拠にした。

## 製品比較

| OSS | ライセンス | 発行・登録 | 失効・CA鍵保護 | 運用上の差 | 主な一次資料 |
| --- | --- | --- | --- | --- | --- |
| **Smallstep step-ca** | Apache-2.0 | CLI/API、ACME、SCEP。X.509サーバ・クライアント証明書の発行と更新。 | 更新拒否と組み込みの簡易CRL。OSS版の内蔵OCSPはなし。PKCS#11は対応ビルド・イメージ、YubiKey PIVやKMSは構成に応じて利用。 | 1インスタンスから署名に使う中間CAは1つ。隔離LANや短命証明書を使う開発基盤に適する。 | [実装・ライセンス](https://github.com/smallstep/certificates) · [機能制約](https://smallstep.com/docs/step-ca/) · [失効](https://smallstep.com/docs/step-ca/certificate-authority-server-production/#consider-active-revocation) · [鍵保護](https://smallstep.com/docs/step-ca/cryptographic-protection/) |
| **OpenBao PKI** | MPL-2.0 | HTTP APIでCSRに署名。ACME対応。ロールで証明書の発行条件を制御。 | CRL、差分CRL、OCSP。2.7系では別配布のプラグインを使うPKCS#11外部鍵署名に対応。 | 複数発行CAと監査ログ。既存にOpenBaoがあると導入しやすい。HSMを使う場合は製品とプラグインの組み合わせでCSR生成、証明書署名、失効情報署名を確認。 | [ライセンス](https://github.com/openbao/openbao/blob/main/LICENSE) · [PKI API](https://openbao.org/docs/2.5.x/api/secret/pki/) · [PKI運用](https://openbao.org/docs/2.5.x/secrets/pki/considerations/) · [2.7系変更履歴](https://openbao.org/community/release-notes/2-7-0/) · [監査](https://openbao.org/docs/audit/) |
| **OpenXPKI Community** | Apache-2.0 | EST、SCEP、JSON-RPC。CA/RA、承認ワークフロー、証明書プロファイル。ACMEとSimpleCMCはEnterprise版。 | CRLの生成・配布構成。HSMを用いたCA運用が可能。OCSPが必須なら応答サービスの構成を別途確認。 | 機器の登録条件や承認を作り込みやすい。複数のPKI領域と発行CAのロールオーバーをサポート。 | [公式概要](https://www.openxpki.org/) · [Community版の登録方式](https://openxpki.readthedocs.io/en/master/frontend/endpoints.html) · [CRLの配布設定](https://openxpki.readthedocs.io/en/master/backend/realm.html) |
| **Lamassu IoT** | MPL-2.0 | ESTによる初回登録・再登録、機器台帳、CA管理API。 | CRLとOCSP。ソフトウェア鍵、PKCS#11、クラウドKMSの選択肢。 | 自社運用の本番手順はKubernetesとHelmが中心。PostgreSQL、RabbitMQ、OIDCプロバイダーも運用対象。 | [実装・ライセンス](https://github.com/lamassuiot/lamassuiot) · [EST](https://lamassu.io/docs/platform/pki/enrollment-protocols/) · [構成](https://lamassu.io/docs/platform/concepts/architecture/) · [デプロイ](https://lamassu.io/docs/deployment/overview/) |
| **Trustpoint** | MIT | EST、CMP、SCEP、独自REST。ローカルCAとEST/CMPの上位CA・RA連携。OPC UA GDS Push。 | 失効・CRL管理とPKCS#11。HSMは対象機種と対応する署名方式を確認する。 | 初の安定版1.0.0は2026-10-30。1.0.4の機能表では一部SCEP処理とロールオーバー時の端末への信頼配布に制約があり、AOKIによるゼロタッチ登録は実証段階。 | [実装・ライセンス](https://github.com/Trustpoint-Project/trustpoint) · [機能と制約](https://trustpoint.readthedocs.io/en/latest/features/capabilities.html) · [変更履歴](https://trustpoint.readthedocs.io/en/latest/release_notes.html) |
| **EJBCA Community 9.6** | LGPL-2.1 | CA/RAのWeb操作、REST登録、SCEPクライアントモード、基本CMP。ACME・ESTはEnterprise版。 | CRL、OCSP。**Community 9.6でHSM Crypto Tokenの利用はEnterprise版に移行。** | プロファイルや管理UIを試す用途に適する。KeyfactorはCEを学習・検証・試作向けに位置づけ、保守・セキュリティリリースは保証外としている。 | [実装・ライセンス](https://github.com/Keyfactor/ejbca-ce) · [機能差](https://www.ejbca.org/community-vs-enterprise/) · [9.6 CE変更履歴](https://docs.keyfactor.com/ejbca/latest/ejbca-community-9-6-release-notes) · [ACME](https://docs.keyfactor.com/ejbca/9.6/acme) · [EST](https://docs.keyfactor.com/ejbca/9.6/est) |
| **Dogtag PKI** | GPL-2.0／LGPL-2.0（構成物により異なる） | CA、ACME、管理・登録機能。鍵回復用のKRAやスマートカード向け機能もある。 | CRL、OCSP、HSM連携。 | Java/Tomcatと389 Directory Serverを含む構成。Red Hat系Linuxでこれらを既に運用している場合に比較しやすい。 | [実装](https://github.com/dogtagpki/pki) · [RPMライセンス](https://github.com/dogtagpki/pki/blob/master/pki.spec) · [データ格納](https://www.dogtagpki.org/wiki/PKI_LDAP) · [HSM](https://www.dogtagpki.org/wiki/HSM) |

実験用の補助候補には、オフラインでの署名・CRL作成を扱える [OpenSSL ca](https://docs.openssl.org/3.6/man1/openssl-ca/) と、ESTクライアント・サーバの相互接続や実装を試せる [GlobalSign est](https://github.com/globalsign/est) がある。Kubernetesで証明書を配る用途では [cert-managerのCA Issuer](https://cert-manager.io/docs/configuration/ca/) も使えるが、CRL生成やOCSP応答を提供する仕組みは運用者が用意する。

## GW・機器で確認する点

### 初回登録とmTLS認証

機器側で秘密鍵を生成・保持し、CAに渡すのはCSRとする。初回登録では、工場で配布した機器固有証明書などの初期認証情報を用い、登録局（RA）または同等の発行ポリシーで機器台帳のIDとCSRを照合する。CSRの署名は対応する鍵の所持を示す。機器台帳上のどのIDに証明書を発行できるかは登録局側で判定し、CSRのSAN要求を許可された機器IDに制限する。ACMEのDNS名制御の確認と、機器個体の初回認証は要件を分けて評価する。  
[RFC 7030 EST](https://datatracker.ietf.org/doc/html/rfc7030) · [RFC 8555 ACME](https://datatracker.ietf.org/doc/html/rfc8555) · [RFC 8995 BRSKI](https://datatracker.ietf.org/doc/html/rfc8995)

試験構成は、オフラインのルートCAとオンラインの発行CAから始める。サーバ証明書と機器クライアント証明書はプロファイルを分け、SAN、EKU、有効期間の制約を検証する。アプリケーションやMQTTブローカーは、証明書の検証結果と機器IDを操作権限に対応づける。  
[RFC 5280 X.509プロファイル](https://datatracker.ietf.org/doc/html/rfc5280) · [Smallstepの本番構成資料](https://smallstep.com/docs/step-ca/certificate-authority-server-production/)

### PoCで測定・記録する項目

| 試験 | 観測する結果 |
| --- | --- |
| 初回登録 | 台帳登録済み機器のCSRが発行され、未登録機器や別個体のIDを要求したCSRが拒否される。 |
| TLS/mTLS | 正しい信頼チェーン・SAN・EKUで接続でき、別環境の発行CAや用途違いの証明書は拒否される。 |
| 更新 | 同一鍵更新と新鍵への更新のうち採用する方式を確認する。更新中の電源断、期限直前／期限後の復旧、再試行時の登録状態を確認する。 |
| 失効 | 失効登録時刻から対象GW・MQTTブローカーが新規接続を拒否するまでを実測する。TLSセッション再開、既存接続を切断する方式、CRL/OCSPが届かない場合の挙動は個別に確認する。 |
| CA更新と障害復旧 | 発行CA切替中に旧・新証明書を受け入れ、切替後の旧CAの扱いを確認する。バックアップから発行設定、台帳、失効状態、必要な署名鍵またはHSM参照を復元する。 |

CRL・OCSPの価値は、検証する側が取得し、失効結果を接続判定に反映して初めて得られる。隔離LANでは機器やブローカーが失効情報を取得できる経路と、取得不能時の判定を定義する。既存接続に対する遮断時間は、新規TLS接続を拒否する時間と別に扱う。  
[RFC 5280](https://datatracker.ietf.org/doc/html/rfc5280) · [RFC 8446 TLS 1.3](https://datatracker.ietf.org/doc/html/rfc8446)
