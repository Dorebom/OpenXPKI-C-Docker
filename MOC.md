# SPK-GW-SEC｜OpenXPKI開発PKI 資料一覧

WSL2でキットを使う場合は、[WSL2 実行手順と検証結果](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md)から始める。管理WebUIの起動から証明書発行、正常系1件・拒否系2件のPASS確認までを、今回のログに沿って追える。

## WSL2の手順を続ける

| 現在の作業 | 開く箇所 |
| --- | --- |
| 準備段階 | [環境と配置](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#1-環境と配置) |
| ルートCA・中間CAを作る | [ルートCAと中間CA](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#2-ルートcaと中間ca) |
| DA仕様に合わせて開発ルートCAの設定を見直す | [ca.shのルートCA設定・照合・試験発行](docs/SPK-GW-SEC_OpenXPKI_DA_Root_CA_Configuration_v1.0.0.md) |
| DA仕様に合わせて中間CAとデバイス証明書の設定を見直す | [ca.shとDA機器プロファイルの編集・反映・検証](docs/SPK-GW-SEC_OpenXPKI_DA_Issuing_CA_and_Device_Configuration_v1.0.0.md) |
| OpenXPKIを起動して中間CAを登録する | [OpenXPKIの起動とCA登録](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#3-openxpkiの起動とca登録) |
| WebUIでCSRを申請・承認する | [WebUIでGWとデバイス証明書を発行](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#4-webuiでgwとデバイス証明書を発行) |
| GMと参加ノードにDA用証明書を発行する | [DA用プロファイルの追加・発行・検証](docs/SPK-GW-SEC_OpenXPKI_DA_Device_Profile_v1.0.0.md) |
| DA機器にルートCAと送信用チェーンを配置する | [DA機器の送信用証明書チェーンと信頼ルートの配布](docs/SPK-GW-SEC_OpenXPKI_DA_Chain_Provisioning_v1.0.0.md) |
| GMと参加ノードの実機DAペアリングを試験する | [実機DA試験｜正常1件・未信頼CA拒否2件](docs/SPK-GW-SEC_ECHONET_Lite_DA_Pairing_Test_Plan_v1.0.0.md) |
| 発行済み証明書で接続する | [WSL2内でmTLSを試験](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#5-wsl2内でmtlsを試験) |
| 試験の証跡を確認する | [WSL2実行ログによる判定](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#6-wsl2実行ログによる判定) |
| エラーから復旧する | [エラーと復旧](docs/SPK-GW-SEC_OpenXPKI_WSL2_Runbook_and_Test_Results_v1.0.0.md#7-エラーと復旧) |

## 構成別の資料

| 目的 | 資料 |
| --- | --- |
| キットのコマンドを参照する。停止・バックアップを行う。 | [README](README.md) |
| Docker Composeの設定を手動で用意する。 | [Docker Compose構築手順](docs/SPK-GW-SEC_OpenXPKI_Dev_PKI_Docker_Compose_Setup_v1.0.0.md) |
| ルートCAの作成と署名をオフライン側で実施する。 | [ネットワークを無効にしたDockerでのルートCA運用](docs/Offline_Docker_Root_CA.md) |
| Debianに直接インストールする。 | [OpenXPKI・mTLSセットアップ](docs/SPK-GW-SEC_OpenXPKI_Dev_PKI_mTLS_Setup_v1.0.0.md) |
| 採用したCAソフトの比較を参照する。 | [認証局OSS比較](docs/SPK-GW-SEC_OSS_CA_Survey_2026-12-19.md) |
