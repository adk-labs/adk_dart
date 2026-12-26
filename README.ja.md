# Agent Development Kit (ADK) for Dart

[English](README.md) | [한국어](README.ko.md) | 日本語 | [中文](README.zh.md)

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)

ADK Dartは、モジュール型ランタイムプリミティブ、ツールオーケストレーション、MCP（Model Context Protocol）連携を備えた、自律型AIエージェント構築および実行のためのオープンソースかつコードファースト（Code-First）なDartエンジニアリングフレームワークです。

実用的なランタイム互換性、非同期パイプラインの完全性、および優れた開発者体験（DX）と直感的な使いやすさに焦点を当てたGoogle ADKアーキテクチャのDartネイティブポートです。

---

## 最新アップデート

- **2026.12.9 (`adk-python` `v2.16.0` パリティ同期, `36873b39e..84e103b79`)**:
  - **テレメトリ & ワークフロー**: ワークフロー/ノードの OpenTelemetry スパンに `gcp.vertex.agent.invocation_id` を記録；ワークフロー再開時に失敗した試行状態（`state.route = null` および失敗した `completed`/`sequence` リプレイエントリ）をクリア。
  - **評価 & モデル**: 分かち書きのないスクリプト（タイ語/ラオ語/クメール語/ミャンマー語）向けに `_UnicodeAwareTokenizer` の Unicode 文字単位フォールバックを追加、LLM-as-a-judge 判定パース（`_extractLabelValue`、`parseCritique`）を強化、Gemini Interactions ストリーミングの不正な関数呼び出し引数をガード（`InteractionsStreamState.hasParseError`）。
  - **GroundingPlugin、BQAA & MCP**: `GroundingPlugin` にセッション/ターンスコープのファクト（`FactScope`、`registerFact`、`deleteFact`、`clearFacts`）と `agentNames` フィルタを追加；BigQuery Agent Analytics 評価 SQL（`content_text_summary`、ペア化された `transfer_to_agent` `function_response`、大文字小文字を区別しないスキーマ照合、書き込みリトライ強化）を更新；MCP mTLS を HTTPS URL に制限（`shouldUseMtlsForConnection`）し `SessionContext.close({Duration? timeout})` を保護。
- **2026.12.3 (Web/WASM, Pure-Dart ランタイム & `flutter_adk` 移行)**:
  - **Web & WASM 対応 (`adk_core.dart`)**: `adk_core.dart`、評価モデル、テレメトリ、プラットフォームヘルパーの `dart:io` 依存を条件付き `_io.dart` / `_stub.dart` エクスポートと `package:http` に置き換え（`dart compile wasm` 対応）。
  - **Pure-Dart ランタイム & クラウドクライアント**: `adk_litertlm` を Pure-Dart `litertlm_dart`（Flutter 非依存）へ移行；`HttpA2aClient` & `DefaultA2aClientFactory`（HTTP JSON-RPC 2.0 `message/send` + SSE `message/stream`、VM/Web 分離）、`GoogleCloudSpeechRestRecognizer`（`AudioTranscriber.withGoogleCloudSpeech`）、`HttpGkeApiClient`（Kubernetes ConfigMap/Job/Pod ログ REST）、`RestVertexAiRagClient.uploadFile`（`multipart/related`）、Pure-Dart GCS V4 Signed URL（`generateGcsV4SignedUrl` / `RsaPrivateKey` + IAM `signBlob` フォールバック）、Google Maps リージョナル Secret Manager REST + `http.Client` 注入、`FunctionTool` VM 条件付きリフレクションスキーマ推論、`adk run` / `adk web` Dart `agent.dart` 実行ブリッジを実装。
  - **`flutter_adk` & パッケージング**: `flutter_adk` を `package:material_ui/material_ui.dart`（`^1.12.0`、Dart `^3.13.0`、Flutter `>=3.47.0`）へ移行、`.pubignore` のルート固定修正、`mysql_client_plus`（`>=0.1.3 <0.3.0`）緩和、サンプル/テンプレートを Gemini 4（`gemini-4-hydrogen`, `gemini-4-carbon`）に更新。
- **2026.12.2 (`adk-python` `30737fa45..36873b39e`)**:
  - **コード実行とアーティファクト**: `_uniqueFileName` による重複回避を追加し、コード実行時に生成された各画像を個別のアーティファクトとして保存。
  - **Eventarc の Stable 昇格**: `EventarcToolset` と `EventarcToolConfig` を実験的ステージから `FeatureStage.stable` (`defaultOn: true`) へ昇格。
  - **リモートサンドボックスのパス隔離**: `resolveSandboxPath` を追加・エクスポートし、Daytona、E2B、OpenSandbox、AgentEngine/VMaaS 環境で初期化・I/O 前にワークスペース外へのパス脱出をブロック。
  - **認証および OpenAPI 検証**: `InMemoryCredentialService` / `SessionStateCredentialService` での空 `credentialKey` の安全な処理、`jsonToAuthScheme`/`jsonToAuthCredential` ヘルパーの追加、`RestApiTool` での未解決 `$ref` の拒否を実装。
- **ADK Python `2.15.1` および `adk-web` 完全互換**:
  - **ランタイムおよびモデル**: 公式Gemini wire-formatシリアライズ用の `LlmRequest.toGenerateContentBody()`, `Event.acceptConvenienceKwargs`, `LlmAgent.rejectMisplacedGenerateContentKwargs` ガード, `AuthHandler.getAuthResponseAsync`, `FileArtifactService` 改行コード保持をサポート。
  - **ツール、MCP、ワークフロー**: `BaseTool.displayTitle` (`adk:tool_display_names` メタデータ), `FunctionTool` Enum確認ワイヤー値保持, MCPサーバー終了時のセッション自動再生成, `ReplayManager` `waitForOutput` 再開ガードを追加。
  - **評価および Dev UI**: マルチラン評価基準 `pass@k` (`>= 1` 成功) / `pass^k` (全 `k` 成功), `adk generate_agent_card` CLIコマンド, Web UIでのUTF-8 `data:` URLデコードに対応。
- **ドメイン別サブエントリポイントバレルおよびモジュール化**: `adk_dart.dart`, `adk_core.dart` に加え、9つのドメイン別エントリポイント (`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry}.dart`) を追加し、大規模サブシステムを `part` / `part of` でモジュール化。
- **ADK 2.0 ワークフローおよび Managed Agent サポート**: コアなADK 2.0アーキテクチャを完全サポート:
  - **v2 ワークフロー**: `Workflow`, `BaseNode`, `JoinNode`等による宣言型DAGノードグラフスケジューリング、依存関係管理、条件分岐ルーティング、状態マージ。
  - **Managed Agents**: `ManagedAgent`および`RemoteMcpServer`設定を介したGCP Vertex AI Managed Agents Interactions APIとの直接RPC連携。
- **MCP プロトコルコアパッケージ分離**: `packages/adk_mcp`を追加し、Streamable HTTP MCPトランスポート層を独立パッケージとしてモジュール化。
- **MCP 仕様強化**: セッション復元、リクエストIDに基づくSSE応答マッチング、キャンセル通知割り込み、CapabilityベースのRPC利用など安定性を強化。

## ADK Python 互換性ステータス

ADK Dartは、Dartの静的型システム、非同期ストリーム（`Stream<Event>`）、パッケージ構造、プラットフォーム制約を尊重しながら、`adk-python`と同様に動作するように設計されています。現在のリリースベースラインは`adk-python` `2.16.0`に準拠しています。

ステータス凡例:

- `✅` 実装済みかつ互換性/ランタイムテスト通過。
- `⚠️` プラットフォーム、認証情報、環境制約付きで実装済み。
- `🚧` 計画中 / 未実装。

| `adk-python` 領域 | Dart ステータス | Dart 実装 API およびインターフェース | 備考 |
| --- | --- | --- | --- |
| パッケージ/バージョン基準 | ✅ | `adkVersion`, パッケージバージョン | `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, `adk_litertlm` 最新(`2026.12.9`)アライメント完了; ADK基準は `2.16.0`。 |
| エージェントおよびランナー | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | 呼び出し、フォールバック、セッションロールバック/リワインド（Rewind）、セッション状態、コールバック、Agent Transfer実装完了。 |
| LLM フロープロセッサ | ✅ | `flows/llm_flows` 配下の要求/応答プロセッサ | 指示、ID、コンテンツ、トークンコンパクション、コンテキストキャッシュ、コード実行、出力スキーマ、ツール確認（HITL）、エージェント移行。 |
| ワークフローランタイム | ✅ | `Workflow`, `BaseNode`, 関数/ツール/LLMノード, `NodeTool`, ジョイン, ルーティング, 動的ノード, リプレイ | リトライ、タイムアウト、入力要求/HITL、並列ワーカー、ワークフローリプレイおよび状態復元 (State Restoration)、グラフシリアライズ、DOT可視化。 |
| イベントおよびコンテンツ変換 | ✅ | `Event`, `EventActions`, コンテンツ/パートモデル, ノードパスヘルパー | 構造化イベントアクション、ノードパス構築、関数/ツール応答変換、A2Aメタデータ保持。 |
| セッションおよび状態 | ✅ | In-Memory, SQLite, Database, Vertex AI セッションサービス, 移行ヘルパー | ローカルおよびリモートセッションAPI実装完了。 |
| メモリおよびアーティファクト | ✅ | In-Memoryメモリ, Vertex AI メモリ/RAG, In-Memory/ファイル/GCSアーティファクト | Pure-Dart GCS V4 Signed URL (`generateGcsV4SignedUrl`, ローカル RSA-SHA256 + IAM `signBlob`) および `RestVertexAiRagClient.uploadFile` を内蔵。 |
| ツールおよびツールセット | ✅ | 関数ツール, エージェントツール, OpenAPIツール, Google APIツール, 検索/RAGツール, データツール | Google検索、URL Context、コード実行、Computer Use、Google Maps、Vertex AI Search、Vertex RAG対応。 |
| MCP 統合 | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTPはVM/Flutter/Webで動作。Stdioはプロセス実行が必要なためVM専用。 |
| モデル/プロバイダ | ✅ | Gemini REST/Live SSE, Anthropic Claude (`AnthropicLlm`), LiteLLM/OpenAI (`LiteLlm` - GPT-4o, o3-mini, Ollama, DeepSeek, Groq), Gemma, Apigee, Chat Completions, `LLMRegistry` | 全プロバイダでSSEリアルタイムトークンストリーミングおよび動的モデルルーティングを提供。 |
| 認証およびクレデンシャル | ✅ | 認証スキーム, クレデンシャルマネージャ, OAuth2交換/更新, サービスアカウントフック | ツール認証、OAuthディスカバリ、トークン交換/更新、セッション状態でのクレデンシャル保存対応。 |
| 評価およびシミュレーション | ✅ | 評価マネージャ/サービス, メトリクス評価器, LLM-as-a-judge, ユーザーシミュレータ | 軌跡/最終応答/ルーブリック/安全性メトリクス、シミュレータ生成を実装。 |
| プラグインおよびテレメトリ | ✅ | プラグインマネージャ, デバッグ/グローバル/リフレクション/アーティファクト保存, OpenTelemetry/SQLite | SQLiteトレース永続化、メトリクス計測、自動トレース、プラグインライフサイクルフック。 |
| CLI, 開発サーバー, デプロイ | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/conformance/migrate` | Dart CLI環境向けに移植完了。 |
| A2A プロトコル | ✅ | A2Aコンバータ, エグゼキュータ, エージェントカード, `HttpA2aClient`, JSON-RPC/RESTタスクルート, `RemoteA2aAgent` | Pure-Dart `HttpA2aClient`（`message/send`, SSE `message/stream`, VM/Web）内蔵。ストリーミング、タスク再開/キャンセル/再購読、プッシュ通知、SQLite永続プッシュキュー。 |
| コード実行 | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor`, `VertexAiCodeExecutor` | LLMフロー(`code_execution.dart`) + ローカル(Python/Dart/Node/shell)、Docker、GKE(`HttpGkeApiClient`)、Cloud Runサンドボックス、Gemini内蔵実行は即利用可能。`AgentEngineSandboxCodeExecutor`と非推奨`VertexAiCodeExecutor`はクライアント注入が必要。 |
| データ/クラウド統合 | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Skill Registry, Slack, Toolbox | ランタイムクライアントおよびファサード実装済み（リージョナル Secret Manager REST 含む）。 |
| スキル (Skills) | ✅ | `Skill`, `SkillToolset`, インメモリ/GCSスキルソース, スキルプロンプト整形 | インラインおよびディレクトリ読み込み対応（ファイルシステムはFlutter Web未対応）。 |
| Flutter/Web-Safe API & UI Kit | ✅ | `adk_core`, `flutter_adk` (`material_ui`), 40+ Turnkey M3 ウィジェット, 7種のリアクティブコントローラ, `AdkTheme`, WASM対応 | Flutter Web/WASM コンパイル検証済み (`flutter build web --wasm`)。`package:material_ui` (`^1.12.0`) 移行済み；`AdkChatView`, `AdkDevStudioView`, `AdkAgentManagementView`, 7種のコントローラ, SSEストリーミングを標準提供。 |
| OpenAPI 外部参照 (`$ref`) | ✅ | `OpenApiSpecParser`, `externalDocuments`, マルチファイルスキーマリゾルバ | ローカルポインタ、相対ファイルパス (`./`, `../`)、リモート HTTP/HTTPS `$ref` キャッシュおよび循環参照防止をサポート。 |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | Spanner PostgreSQL ダイアレクトの JSONB オプションに基づく近似最近傍 (ANN) ベクトル検索をサポート。 |
| 音声テキスト変換ランタイム | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | Pure-Dart Google Cloud Speech REST 認識器 (`AudioTranscriber.withGoogleCloudSpeech`) 内蔵およびカスタム認識器フック対応。 |
| Python サンプルツリー網羅 | 🚧 | サンプルコード, `flutter_adk/example`, ドキュメント | 代表的なDart/Flutterサンプルを提供。Python全サンプルツリーは順次拡充中。 |

## どのパッケージを使うべきか？

```mermaid
flowchart TD
    adk["adk\nCLIツールチェーン & 統合VMエントリーポイント"]
    flutter_adk["flutter_adk\nFlutter マルチプラットフォーム & Web/WASM UI Kit"]
    adk_litertlm["adk_litertlm\nオンデバイス LiteRT-LM / Gemini Nano"]
    adk_dart["adk_dart\nコアランタイム & マルチエージェント SDK"]
    adk_mcp["adk_mcp\nModel Context Protocol トランスポート"]

    adk --> adk_dart
    flutter_adk -->|"adk_core (Web-safe)"| adk_dart
    adk_litertlm --> adk_dart
    adk_dart --> adk_mcp
```

| 開発環境 | 推奨パッケージ | 理由 |
| --- | --- | --- |
| Dart VM/CLI環境（サーバー、ツール、テスト、フルAPI） | [`adk_dart`](https://pub.dev/packages/adk_dart) | フルランタイムAPIインターフェースを提供するプライマリパッケージ |
| Dart VM/CLI環境で短いimportパスを好む場合 | [`adk`](https://pub.dev/packages/adk) | `adk_dart`を再エクスポートするファサードパッケージ（`package:adk/adk.dart`） |
| Flutterアプリ開発（Android/iOS/Web/WASM/Linux/macOS/Windows） | [`flutter_adk`](https://pub.dev/packages/flutter_adk) | 43+ ウィジェット、7種コントローラ、`AdkTheme`、WASM/SSE完全対応のUI Kit |
| MCP(Model Context Protocol) クライアント/サーバー統合 | [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 独立型標準MCPプロトコルトランスポートパッケージ |
| オンデバイスエッジAI (Gemini Nano / LiteRT) | [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | オンデバイスLLMアクセラレータ統合パッケージ |

## プラットフォームサポートマトリクス

| 機能 / サーフェス | Dart VM / CLI | Flutter (Android/iOS/Linux/macOS/Windows) | Flutter Web | 備考 |
| --- | --- | --- | --- | --- |
| `package:adk_dart/adk_dart.dart` フルAPI | Y | Partial | N | `dart:io`, `dart:ffi`, `dart:mirrors` 等のVM専用パスを含むためWeb直接利用不可。 |
| `package:adk_dart/adk_core.dart` Web-safe API | Y | Y | Y | `adk_core` はIO/FFI依存を安全に除外。 |
| エージェントランタイム (`Agent`, `Runner`, Workflows) | Y | Y | Y | インメモリオーケストレーションは完全なクロスプラットフォーム。 |
| MCP over Streamable HTTP (`StreamableHTTPConnectionParams`) | Y | Y | Y | HTTPアクセス可能な環境で動作（WebはCORS設定が必要な場合あり）。 |
| MCP over stdio (`StdioConnectionParams`) | Y | Partial | N | `dart:io` `Process` によるローカルプロセス実行が必要。 |
| インラインスキル (`Skill` + `SkillToolset`) | Y | Y | Y | インラインスキル定義はWeb-safe。 |
| ディレクトリベーススキル読み込み (`loadSkillFromDir`) | Y | Partial | N | ファイルシステムAPIを使用（Webでは `UnsupportedError`）。 |
| CLI (`adk create/run/web/api_server/deploy`) | Y | N | N | CLIはVM/ターミナル専用。 |
| 開発Webサーバー + A2Aサービスエンドポイント | Y | N | N | サーバーホスティングはVM専用。 |
| DB/ファイルベースサービス (SQLite/Postgres/MySQL, ファイルアーティファクト) | Y | Partial | N | IO/ネットワークプリミティブに依存。 |

## プラットフォーム機能、制限および環境要件 (Platform Matrix & Limitations)

| 機能領域 | Dart VM (Server/CLI/Desktop) | Flutter Mobile (iOS/Android) | Flutter Web / WASM | 制限事項および環境要件 |
| :--- | :---: | :---: | :---: | :--- |
| **マルチエージェント & ワークフロー 2.0** | ✅ 完全対応 | ✅ 完全対応 | ✅ 完全対応 | DAGグラフ、順次/並列/ループエージェント、HITL一時停止の全環境動作。 |
| **Multi-LLM & SSE リアルタイムストリーミング** | ✅ 完全対応 | ✅ 完全対応 | ✅ 完全対応 | Gemini, Claude, OpenAI, Ollama, Groq トークン単位リアルタイムストリーミング。 |
| **OpenAPI 仕様 & 外部 `$ref` 解決** | ✅ 完全対応 | ✅ 完全対応 | ✅ 完全対応 | インライン、相対パス、リモートHTTP/HTTPS `$ref` スキーマ解決と循環参照防止。 |
| **Gemini 内蔵コード実行 (`BuiltIn`)** | ✅ 完全対応 | ✅ 完全対応 | ✅ 完全対応 | Google クラウドサンドボックスで実行。ローカルインフラ不要。 |
| **ローカルコード実行 (`UnsafeLocal`)** | ✅ 完全対応 | ⚠️ 権限制限 | ❌ ブラウザ制限 | Dart, Python, Node, Shell サブプロセス実行。ブラウザのプロセス生成制限に準拠。 |
| **コンテナ / K8s / Cloud Run サンドボックス** | ⚠️ インフラ要 | ⚠️ インフラ要 | ⚠️ インフラ要 | ホストの Docker デーモン、Kubernetes クラスタ、GCP 認証/IAM 権限が必要。 |
| **MCP 連携 (Streamable HTTP)** | ✅ 完全対応 | ✅ 完全対応 | ✅ 完全対応 | 標準 HTTP/SSE ベース JSON-RPC 通信 (Web はサーバーの CORS 許可が必要)。 |
| **MCP 連携 (Stdio パイプ)** | ✅ 完全対応 | ❌ プロセス制限 | ❌ サンドボックス制限 | `dart:io` `Process` パイプ通信 (Dart VM / Desktop / Server 専用)。 |
| **GCP データ連携 (Spanner/BQ 等)** | ⚠️ 認証要 | ⚠️ 認証要 | ⚠️ 認証要 | クライアント SDK 実装完了。呼出時にサービスアカウント JSON または ADC が必要。 |
| **音声会話 (STT / TTS)** | 🔌 デリゲート | 🔌 デリゲート | 🔌 デリゲート | 状態制御と波形 UI 完備。端末固有 STT (`speech_to_text`, Web Speech API) を注入。 |

## インストール

### 最新安定版（推奨）

```bash
dart pub add adk_dart
```

または `pubspec.yaml`:

```yaml
dependencies:
  adk_dart: ^2026.12.9
  # または統合CLIファサードパッケージ:
  # adk: ^2026.12.9
```

短いimportパッケージ（`adk`）を使用する場合:

```bash
dart pub add adk
```

### 開発版（Git参照）

```yaml
dependencies:
  adk_dart:
    git:
      url: https://github.com/adk-labs/adk_dart.git
      ref: main
```

```bash
dart pub get
```

## Gemini API 環境変数の設定

ADK Dartは以下の環境変数名を推奨します:

- `GOOGLE_API_KEY`（推奨）

互換性のため `GEMINI_API_KEY` エイリアスもサポートしています。

### オプション A: Gemini API モード（デフォルト）

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
```

### オプション B: Vertex AI モード

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

## クイックスタート (Quick Start)

環境変数または `.env` ファイルに `GOOGLE_API_KEY`（または `GEMINI_API_KEY`）を設定すると、以下のサンプルをすぐに実行できます。

### 1. 基本的な Gemini エージェント (`Agent` + `InMemoryRunner`)

```dart
import 'package:adk_dart/adk_dart.dart';

Future<void> main() async {
  final Agent agent = Agent(
    name: 'assistant',
    model: 'gemini-4-hydrogen',
    instruction: 'You are a concise, helpful assistant.',
  );

  final InMemoryRunner runner = InMemoryRunner(agent: agent);
  final Session session = await runner.sessionService.createSession(
    appName: runner.appName,
    userId: 'user_1',
    sessionId: 'session_1',
  );

  await for (final Event event in runner.runAsync(
    userId: 'user_1',
    sessionId: session.id,
    newMessage: Content.userText('Explain Dart isolates in one sentence.'),
  )) {
    if (event.isFinalResponse()) {
      final String text = event.content?.parts
              .where((Part p) => p.text != null && !p.thought)
              .map((Part p) => p.text!)
              .join() ??
          '';
      print(text);
    }
  }

  await runner.close();
}
```

### 2. カスタムツールの利用 (`FunctionTool`)

```dart
import 'package:adk_dart/adk_dart.dart';

Map<String, Object?> getWeather({
  required String city,
  ToolContext? toolContext,
}) {
  toolContext?.state['last_city'] = city;
  return <String, Object?>{'city': city, 'weather': 'Sunny', 'temp_c': 22};
}

final FunctionTool weatherTool = FunctionTool(
  name: 'get_weather',
  description: 'Gets the current weather for a city.',
  func: getWeather,
  declaration: FunctionDeclaration(
    name: 'get_weather',
    description: 'Gets the current weather for a city.',
    parameters: <String, dynamic>{
      'type': 'OBJECT',
      'properties': <String, dynamic>{
        'city': <String, dynamic>{
          'type': 'STRING',
          'description': 'City name, e.g. Seoul.',
        },
      },
      'required': <String>['city'],
    },
  ),
);

final Agent weatherAgent = Agent(
  name: 'weather_agent',
  model: 'gemini-4-hydrogen',
  instruction: 'Use get_weather when the user asks about the weather.',
  tools: <Object>[weatherTool],
);
```

### 3. リアルタイム SSE ストリーミング (`RunConfig` + `StreamingMode.sse`)

```dart
import 'dart:io';
import 'package:adk_dart/adk_dart.dart';

// Inside an async function with an existing runner & session:
await for (final Event event in runner.runAsync(
  userId: 'user_1',
  sessionId: session.id,
  newMessage: Content.userText('Write a short haiku about Dart.'),
  runConfig: RunConfig(streamingMode: StreamingMode.sse),
)) {
  if (event.partial == true) {
    final String chunk = event.content?.parts
            .where((Part p) => p.text != null && !p.thought)
            .map((Part p) => p.text!)
            .join() ??
        '';
    stdout.write(chunk);
  }
}
```

### 4. マルチエージェントパイプライン (`SequentialAgent` + セッション状態)

```dart
import 'package:adk_dart/adk_dart.dart';

final LlmAgent writer = LlmAgent(
  name: 'writer',
  model: 'gemini-4-hydrogen',
  instruction: 'Draft a short paragraph on the requested topic.',
  outputKey: 'draft',
);

final LlmAgent reviewer = LlmAgent(
  name: 'reviewer',
  model: 'gemini-4-hydrogen',
  instruction: 'Polish the following draft into 2 crisp bullets:\n{draft}',
);

final SequentialAgent pipeline = SequentialAgent(
  name: 'write_and_review',
  subAgents: <BaseAgent>[writer, reviewer],
);
```

### 5. MCP サーバーへの接続 (`McpToolset`)

```dart
import 'package:adk_dart/adk_dart.dart';

final McpToolset mcpToolset = McpToolset(
  connectionParams: StreamableHTTPConnectionParams(
    url: 'http://localhost:3000/mcp',
  ),
);

final Agent mcpAgent = Agent(
  name: 'mcp_agent',
  model: 'gemini-4-hydrogen',
  instruction: 'Use the connected MCP tools to help the user.',
  tools: <Object>[mcpToolset],
);
```

## MCP (Model Context Protocol)

ADK DartはMCPサポートを標準内蔵し、プロトコルプリミティブを専用パッケージとして提供します:

- `packages/adk_mcp`: Dart用MCPトランスポート/ライフサイクルコア
- `adk_dart` MCP層: ADKツール/ランタイム統合 (`McpToolset`, `McpSessionManager`, `LoadMcpResourceTool`, `McpInstructionProvider`)

## AI コーディングエージェントスキル (Antigravity, Claude Code, Codex, Gemini CLI)

本リポジトリは、AI コーディングエージェントが ADK Dart および Flutter パッケージを即座に理解し正確なコードを生成できるよう、ルートコンテキストファイル（[`AGENTS.md`](AGENTS.md), [`CLAUDE.md`](CLAUDE.md), [`GEMINI.md`](GEMINI.md)）と [`.agents/skills/`](.agents/skills/)（`.claude/skills/` シンボリックリンク含む）配下の 5 種のスキルを提供しています:

| スキル名 | パス | 主な役割 |
| --- | --- | --- |
| **`adk-dart-setup`** | [`.agents/skills/adk-dart-setup/SKILL.md`](.agents/skills/adk-dart-setup/SKILL.md) | パッケージ（`adk`, `adk_dart`, `flutter_adk`）およびドメインバレルの選択、API キー/Vertex AI 設定、`adk` CLI の使い方 |
| **`adk-dart-agent-builder`** | [`.agents/skills/adk-dart-agent-builder/SKILL.md`](.agents/skills/adk-dart-agent-builder/SKILL.md) | `LlmAgent`, `FunctionTool`/`BaseTool`/`McpToolset`, ADK 2.0 `Workflow` DAG, マルチエージェント, セッション/状態, `pass@k`/`pass^k` 評価ガイド |
| **`flutter-adk-ui-builder`** | [`.agents/skills/flutter-adk-ui-builder/SKILL.md`](.agents/skills/flutter-adk-ui-builder/SKILL.md) | Flutter ターンキービュー（`AdkChatView`, `AdkDevStudioView`）、7種コントローラ、専用ツール/評価カード、`AdkTheme` 連携ガイド |
| **`adk-dart-architecture`** | [`.agents/skills/adk-dart-architecture/SKILL.md`](.agents/skills/adk-dart-architecture/SKILL.md) | ランタイム内部構造、Web-safe（`adk_core.dart`）と VM（`adk_dart.dart`）境界ルール、`adk-python`/`adk-web` 互換規約 |
| **`adk-dart-debug`** | [`.agents/skills/adk-dart-debug/SKILL.md`](.agents/skills/adk-dart-debug/SKILL.md) | `Event` ストリーム検査、`DebugLoggingPlugin`、`adk web` トレース/実行エンドポイントを用いたデバッグガイド |

## 機能ハイライトコード例

### 単一エージェントの定義

```dart
import 'package:adk_dart/adk_dart.dart';

class EchoModel extends BaseLlm {
  EchoModel() : super(model: 'echo');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final String userText = request.contents.isEmpty
        ? ''
        : request.contents.last.parts
              .where((Part part) => part.text != null)
              .map((Part part) => part.text!)
              .join(' ');

    yield LlmResponse(content: Content.modelText('echo: $userText'));
  }
}

Future<void> main() async {
  final Agent agent = Agent(name: 'echo_agent', model: EchoModel());
  final InMemoryRunner runner = InMemoryRunner(agent: agent);

  final Session session = await runner.sessionService.createSession(
    appName: runner.appName,
    userId: 'user_1',
    sessionId: 'session_1',
  );

  await for (final Event event in runner.runAsync(
    userId: 'user_1',
    sessionId: session.id,
    newMessage: Content.userText('hello'),
  )) {
    print(event.content?.parts.first.text ?? '');
  }
}
```

### マルチエージェントシステムの構成

```dart
import 'package:adk_dart/adk_dart.dart';

class StubModel extends BaseLlm {
  StubModel() : super(model: 'stub');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('done'));
  }
}

void main() {
  final Agent greeter = Agent(
    name: 'greeter',
    model: StubModel(),
    instruction: 'Handle greetings.',
  );

  final Agent worker = Agent(
    name: 'worker',
    model: StubModel(),
    instruction: 'Handle execution tasks.',
  );

  final Agent coordinator = Agent(
    name: 'coordinator',
    model: StubModel(),
    instruction: 'Route requests to sub-agents.',
    subAgents: <BaseAgent>[greeter, worker],
  );

  print('Coordinator configured: ${coordinator.name}');
}
```

### 開発用 CLI および Web UI

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

`adk web` コマンドは `http://127.0.0.1:8000` でローカル開発サーバーと対話型デバッグUIを起動します。

## テスト

```bash
dart test
dart analyze
```

## ライセンス

本プロジェクトは Apache 2.0 ライセンスの下で配布されています。詳細は [LICENSE](LICENSE) ファイルをご参照ください。
