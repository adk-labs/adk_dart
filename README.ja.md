<div align="center">

# Agent Development Kit (ADK) for Dart

マルチエージェント AI システムをコードファーストで構築・オーケストレーション・評価・デプロイするためのオープンソース Dart フレームワーク。

[English](https://github.com/adk-labs/adk_dart/blob/main/README.md) | [한국어](https://github.com/adk-labs/adk_dart/blob/main/README.ko.md) | 日本語 | [中文](https://github.com/adk-labs/adk_dart/blob/main/README.zh.md)

[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/LICENSE)

[クイックスタート](#クイックスタート) · [CLI & Dev Web UI](#cli--dev-web-ui) · [パッケージ構成](#パッケージ構成とアーキテクチャ) · [AI エージェント](#ai-コーディングエージェントとスキル) · [llms.txt](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [ドキュメント](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md) · [変更履歴](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)

</div>

---

## 最新アップデート

最新ベースライン: **`2026.12.31`** (`adk-python v2.17.1` 互換、全 5 パッケージ Dart `^3.13.0`)。

- **ワークフローとランタイムの堅牢化**: hold ベースのワークフローリプレイスケジューリング、スコープ付き `findFinishedScopeRuns`、rewind 時の `int`/`double` 状態差分保持、`StreamingResponseAggregator` / `AnthropicLlm` / `LiteLlm` の改善。
- **トランスポートと永続化**: Gemini REST、Vertex AI RAG、BigQuery メタデータ、`loadWebPage` へのデフォルト HTTP/SSE タイムアウト追加、および `mongo_dart` を用いた実 MongoDB セッション・メモリ・ツールセット連携。
- **Dart 3.13 & Flutter WASM**: 最小 SDK を Dart `^3.13.0` に引き上げ、プライマリコンストラクタ、パターンマッチング、および 10 個のドメイン別サブエントリポイント（`adk_core.dart` Web/WASM 対応）を提供。

詳細なリリース履歴は [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md) をご覧ください。

## 主な機能

- **コードファーストなランタイム**: `BaseAgent`、`LlmAgent`（`Agent` エイリアス）、`Runner` / `InMemoryRunner`、明示的なイベント/セッションコンテキストを提供。
- **マルチエージェント & ADK 2.0 DAG ワークフロー**: `SequentialAgent`、`ParallelAgent`、`LoopAgent`、`subAgents`、および宣言型 ADK 2.0 `Workflow` グラフ（`BaseNode`、`JoinNode`、HITL、リプレイ/再開）。
- **マルチモデル & リアルタイム SSE ストリーミング**: Gemini（`gemini-4-hydrogen`）、Anthropic Claude（`AnthropicLlm`）、OpenAI/LiteLLM/Ollama（`LiteLlm`）、Gemma、Apigee、`LLMRegistry` を統一的に利用可能。
- **ツールエコシステム & MCP**: `FunctionTool`、OpenAPI ツール（外部 `$ref` 対応）、Google API/データツール（BigQuery/Bigtable/Spanner）、`adk_mcp` による Streamable HTTP / stdio MCP を標準サポート。
- **Flutter & Web/WASM 対応**: Web セーフな `adk_core.dart` と `flutter_adk` UI Kit（43 以上の Material 3 ウィジェット）でモバイル・デスクトップ・WASM Web を単一コードベースで構築可能。
- **CLI・Dev Web UI・評価スイート**: `adk` CLI（`create`、`run`、`web`、`api_server`、`eval`、`deploy`）でスキャフォールド、可視化デバッグ、`pass@k` / `pass^k` 評価、デプロイまで対応。

## クイックスタート

### 1. インストール

```bash
dart pub add adk_dart
```

または `pubspec.yaml` に追加してください（Dart `^3.13.0` 以上が必要）。

```yaml
dependencies:
  adk_dart: ^2026.12.31
  # CLI + 統合エントリポイントを使う場合:
  # adk: ^2026.12.31
```

`main` ブランチを直接利用する場合:

```yaml
dependencies:
  adk_dart:
    git:
      url: https://github.com/adk-labs/adk_dart.git
      ref: main
```

### 2. API キー設定

`.env` ファイルを作成するか環境変数を設定します。`GOOGLE_API_KEY` を推奨し、互換エイリアスとして `GEMINI_API_KEY` もサポートしています（両方設定された場合は `GEMINI_API_KEY` を優先）。

**Gemini API（デフォルト）:**

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
```

**Vertex AI:**

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

> `adk create` は `GOOGLE_API_KEY="YOUR_API_KEY"` を含む `.env` を生成します。`ADK_DISABLE_LOAD_DOTENV=1` を指定しない限り `adk` CLI が自動で読み込みます。

### 3. 最初のエージェントを実行

#### 基本の Gemini エージェント (`Agent` + `InMemoryRunner`)

```dart
import 'package:adk_dart/adk_dart.dart';

Future<void> main() async {
  final Agent agent = Agent(
    name: 'assistant',
    model: 'gemini-4-hydrogen',
    instruction: '簡潔で親切なアシスタントです。',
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
    newMessage: Content.userText('Dart の isolate を一文で説明してください。'),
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

#### カスタムツール (`FunctionTool`)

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
  description: '指定された都市の現在の天気を取得します。',
  func: getWeather,
  declaration: FunctionDeclaration(
    name: 'get_weather',
    description: '指定された都市の現在の天気を取得します。',
    parameters: <String, dynamic>{
      'type': 'OBJECT',
      'properties': <String, dynamic>{
        'city': <String, dynamic>{
          'type': 'STRING',
          'description': '都市名（例: Tokyo）',
        },
      },
      'required': <String>['city'],
    },
  ),
);

final Agent weatherAgent = Agent(
  name: 'weather_agent',
  model: 'gemini-4-hydrogen',
  instruction: '天気を聞かれたら get_weather ツールを使用してください。',
  tools: <Object>[weatherTool],
);
```

#### リアルタイム SSE ストリーミング (`RunConfig` + `StreamingMode.sse`)

```dart
import 'dart:io';
import 'package:adk_dart/adk_dart.dart';

await for (final Event event in runner.runAsync(
  userId: 'user_1',
  sessionId: session.id,
  newMessage: Content.userText('Dart をテーマに俳句を詠んでください。'),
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

#### マルチエージェントパイプライン (`SequentialAgent` + セッション状態)

```dart
import 'package:adk_dart/adk_dart.dart';

final LlmAgent writer = LlmAgent(
  name: 'writer',
  model: 'gemini-4-hydrogen',
  instruction: '依頼されたトピックの短い下書きを作成してください。',
  outputKey: 'draft',
);

final LlmAgent reviewer = LlmAgent(
  name: 'reviewer',
  model: 'gemini-4-hydrogen',
  instruction: '次の下書きを要点 2 つに磨いてください:\n{draft}',
);

final SequentialAgent pipeline = SequentialAgent(
  name: 'write_and_review',
  subAgents: <BaseAgent>[writer, reviewer],
);
```

#### MCP サーバー接続 (`McpToolset`)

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
  instruction: '接続された MCP ツールを使って回答してください。',
  tools: <Object>[mcpToolset],
);
```

## CLI & Dev Web UI

公式 `adk` CLI をグローバルインストールすると、作成・実行・デバッグ・評価・デプロイをターミナルから行えます。

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

`adk web` 起動後、`http://127.0.0.1:8000/dev-ui/` でインタラクティブな Dev Web UI が開きます。
その他の主なコマンド: `adk api_server`, `adk eval`, `adk eval_set`, `adk optimize`, `adk deploy`, `adk conformance`, `adk generate_agent_card`, `adk migrate session`, `adk doctor`。

## パッケージ構成とアーキテクチャ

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

| パッケージ | 推奨ユースケース | 役割 |
| :--- | :--- | :--- |
| [`adk`](https://pub.dev/packages/adk) | ターミナル CLI & サーバー/VM アプリ | 公式 `adk` CLI 実行ファイルおよび `adk_dart` を再エクスポートする統合エントリポイント。 |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | バックエンド・クラウド・CLI・拡張 SDK | コアランタイム、ADK 2.0 ワークフロー、モデル、セッション、ツール、評価、A2A を提供。 |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Flutter アプリ（Mobile/Desktop/Web/WASM） | Web セーフ `adk_core` ファサード、43 以上の Material 3 ウィジェット、7 種のコントローラ。 |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 独立した MCP 連携 | Streamable HTTP / stdio MCP クライアント・プロトコル転送パッケージ。 |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | オンデバイス / オフライン推論 | Flutter 非依存の Pure-Dart `LiteRtLmModel` アダプタ（`litertlm_dart` ベース）。 |

> **選択的バレル Import**: `package:adk_dart/adk_dart.dart`（フル VM）と `package:adk_dart/adk_core.dart`（Web/WASM セーフ）に加え、10 個のドメイン別バレル（`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry,live}.dart`）を提供します。

## プラットフォーム対応と ADK Python 互換性

| 機能領域 | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | 備考 |
| :--- | :---: | :---: | :---: | :--- |
| フル API (`adk_dart.dart`) | ✅ | ⚠️ 一部 | ❌ | `dart:io`、`dart:ffi`、`dart:mirrors` 経路を含む。 |
| Web セーフ API (`adk_core.dart`) | ✅ | ✅ | ✅ | `dart compile wasm` および `flutter build web --wasm` 検証済み。 |
| マルチエージェント & ワークフロー | ✅ | ✅ | ✅ | DAG グラフ、HITL、並列/ループ、SSE ストリーミングが全プラットフォームで動作。 |
| OpenAPI 仕様 & 外部 `$ref` | ✅ | ✅ | ✅ | ローカルポインタ、相対ファイル、リモート HTTP/HTTPS スキーマをキャッシュ付きで解決。 |
| ビルトインコード実行（Gemini） | ✅ | ✅ | ✅ | クラウドサンドボックス上で実行。 |
| ローカルコード実行 (`UnsafeLocal`) | ✅ | ⚠️ 制限 | ❌ | サブプロセス起動が必要（VM/デスクトップ専用）。 |
| MCP（Streamable HTTP） | ✅ | ✅ | ✅ | HTTP/SSE 上の JSON-RPC（Web は CORS が必要）。 |
| MCP（stdio） | ✅ | ⚠️ 一部 | ❌ | `dart:io` のローカルプロセスパイプが必要。 |
| インライン `Skill` / `SkillToolset` | ✅ | ✅ | ✅ | ディレクトリ読み込み（`loadSkillFromDir`）は VM/IO 専用。 |
| セッション（`memory`, SQLite, Postgres, MySQL, MongoDB, Vertex） | ✅ | ⚠️ 一部 | ⚠️ Memory/REST | ローカル DB/ファイル永続化は IO/ネットワーク権限が必要。 |
| CLI・Dev Web UI・A2A サーバー | ✅ | ❌ | ❌ | ターミナルおよびサーバープロセス専用。 |
| GCP データツール（BQ / Bigtable / Spanner / Secrets） | ⚠️ 認証 | ⚠️ 認証 | ⚠️ 認証 | ビルトイン REST クライアント内蔵、有効な認証情報/ADC が必要。 |
| 音声・STT/TTS | 🔌 委譲 | 🔌 委譲 | 🔌 委譲 | 端末 STT/TTS 注入または `GoogleCloudSpeechRestRecognizer` を使用。 |

<details>
<summary><strong>ADK Python v2.17.1 互換性マトリクス全体を表示</strong></summary>

凡例: `✅` 実装・テスト済み · `⚠️` プラットフォーム/認証情報/環境制約あり · `🚧` 進行中 / 予定。

| `adk-python` 領域 | Dart 状態 | Dart 実装 API | 備考 |
| --- | --- | --- | --- |
| パッケージ/バージョン基準 | ✅ | `adkVersion`, パッケージバージョン | 全 5 パッケージ `2026.12.31` 統一（`adk-python v2.17.1`）。 |
| エージェント & ランナー | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | 呼び出し、フォールバック、リワインド、状態、コールバック、遷移対応。 |
| LLM フロープロセッサ | ✅ | `flows/llm_flows` | 指示、ID、コンテンツ、コンパクション、キャッシュ、コード実行、出力スキーマ、HITL。 |
| ワークフローランタイム | ✅ | `Workflow`, `BaseNode`, 関数/ツール/LLM ノード, `NodeTool`, ジョイン, ルート, リプレイ | リトライ、タイムアウト、HITL、並列ワーカー、hold ベースリプレイ、DOT 出力。 |
| イベント & コンテンツ変換 | ✅ | `Event`, `EventActions`, コンテンツ/パート, ノードパスヘルパー | 構造化アクション、ツール応答変換、A2A メタデータ保持。 |
| セッション & 状態 | ✅ | In-memory, SQLite, Postgres, MySQL, MongoDB(`mongo_dart`), Vertex AI | 単調タイムスタンプと移行ヘルパーを含む。 |
| メモリ & アーティファクト | ✅ | In-memory, MongoDB, Vertex AI RAG; In-memory/ファイル/GCS | Pure-Dart GCS V4 Signed URL および `RestVertexAiRagClient.uploadFile` 内蔵。 |
| ツール & ツールセット | ✅ | Function, Agent, OpenAPI, Google API, 検索/RAG, データツール | Google Search、File Search、URL Context、コード実行、Computer Use、Maps、Vertex RAG。 |
| MCP 統合 | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTP は全プラットフォーム、stdio は VM 専用。 |
| モデル/プロバイダ | ✅ | Gemini REST/Live SSE, `AnthropicLlm`, `LiteLlm`, Gemma, Apigee, `LLMRegistry` | リアルタイム SSE ストリーミングおよび HTTP/SSE タイムアウト内蔵。 |
| 認証 & クレデンシャル | ✅ | 認証スキーム, クレデンシャルマネージャ, OAuth2, `ToolAuthHandler` | OAuth ディスカバリ、トークン更新、`client_credentials`、状態保存対応。 |
| 評価 & シミュレーション | ✅ | 評価マネージャ/サービス, 指標評価器, LLM-as-a-judge, ユーザーシミュレータ | `pass@k` / `pass^k`、ストリーミング TTFT 指標、軌跡/ルーブリック/安全性評価。 |
| プラグイン & テレメトリ | ✅ | プラグインマネージャ, デバッグ/クリッピング/アーティファクト, OpenTelemetry/SQLite | SQLite スパン/リンク永続化（`user_version = 4`）、保持上限、ライフサイクルフック。 |
| CLI・開発サーバー・デプロイ | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/optimize/conformance/migrate` | `adk-web` Dev UI 内蔵、Cloud Run/Docker/GKE/Agent Engine 対応。 |
| A2A プロトコル | ✅ | A2A コンバータ, `HttpA2aClient`, JSON-RPC/REST, `RemoteA2aAgent` | Pure-Dart VM/Web クライアント、ストリーミング、SQLite プッシュキュー。 |
| コード実行 | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor` | ビルトイン/ローカル/Docker/GKE/Cloud Run サンドボックス対応。 |
| データ/クラウド統合 | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Skill Registry, Slack, Toolbox | ビルトイン REST クライアント内蔵、認証情報/IAM が必要。 |
| スキル (Skills) | ✅ | `Skill`, `SkillToolset`, ローカル/インメモリ/GCS | インラインは Web セーフ、ディレクトリ読み込みはファイルシステムが必要。 |
| Flutter/Web-safe UI Kit | ✅ | `adk_core`, `flutter_adk`(`material_ui`), 43+ M3 ウィジェット, 7 コントローラ | `flutter build web --wasm` 検証済み。 |
| OpenAPI 外部参照 (`$ref`) | ✅ | `OpenApiSpecParser`, `externalDocuments` | ローカルポインタ、相対ファイル、リモート HTTP/HTTPS キャッシュ解決。 |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | Spanner PostgreSQL 方言向け近傍探索。 |
| 音声文字起こし | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | REST 認識器内蔵およびカスタム登録フック。 |
| Python サンプルツリー | 🚧 | `example/`, `examples/`, `flutter_adk/example` | 20 以上の代表例を提供し順次拡充中。 |

</details>

## AI コーディングエージェントとスキル

Antigravity、Claude Code、Codex、Gemini CLI、Cursor などの AI コーディングエージェントが適切なパッケージを見つけて正確に実装できるよう、専用ガイドと内蔵スキルを提供しています。

- **LLM 向けインデックス**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt)（`llmstxt.org` 形式のパッケージ・バレル・不変条件・スキル一覧）。
- **リポジトリ指示書**: [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md)、[`CLAUDE.md`](https://github.com/adk-labs/adk_dart/blob/main/CLAUDE.md)、[`GEMINI.md`](https://github.com/adk-labs/adk_dart/blob/main/GEMINI.md)。
- **内蔵 Dart Package Skills**: `pub.dev` 配布パッケージ（`adk_dart` の `skills/` および `flutter_adk` の `packages/flutter_adk/skills/`）に同梱され、[`.agents/skills/`](https://github.com/adk-labs/adk_dart/tree/main/.agents/skills) と同期されています。

### AI エージェント向け重要ルール

- **パッケージ選択**: CLI と短い VM import は `adk`、VM コア/ドメインバレルは `adk_dart`、Flutter と Web/WASM は `flutter_adk`（または `package:adk_dart/adk_core.dart`）、独立 MCP は `adk_mcp`、オンデバイス LiteRT-LM は `adk_litertlm`。
- **Cold `Stream<Event>`**: `runner.runAsync(...)` は `await for` または `.listen(...)` で購読するまで実行されません。
- **AOT/Web ツールスキーマ**: Flutter AOT または Web/WASM 対象では `FunctionTool` に `name`、`description`、`declaration`（`FunctionDeclaration`）を必ず明示してください。
- **Web セーフ境界**: `adk_core.dart` / `flutter_adk` では `dart:io`、`dart:ffi`、`dart:mirrors` を使用しないでください。

### コピペで使えるプロンプト

| 用途 | プロンプト |
| :--- | :--- |
| **Dart バックエンド/CLI (`adk_dart`)** | `https://github.com/adk-labs/adk_dart/blob/main/llms.txt を読んで、adk_dart(gemini-4-hydrogen) と天気 FunctionTool、InMemoryRunner を使った Dart CLI エージェントを作成してください。` |
| **Flutter / Web WASM UI (`flutter_adk`)** | `flutter_adk(Web/WASM safe) と packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md に従い、明示的な FunctionDeclaration を持つ AdkChatView を実装してください。` |
| **`adk web` + MCP 連携** | `adk CLI(dart pub global activate adk) でエージェントを作成し、McpToolset(StreamableHTTPConnectionParams) で MCP サーバーを接続してポート 8000 で adk web を起動してください。` |

### 同梱スキル

| スキル | 用途 |
| :--- | :--- |
| [`adk-dart-setup`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md) | パッケージ/バレル選択（`adk`, `adk_dart`, `flutter_adk`）、API キー/Vertex AI 設定、`adk` CLI 操作。 |
| [`adk-dart-agent-builder`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-agent-builder/SKILL.md) | `LlmAgent`、`FunctionTool`、`McpToolset`、ADK 2.0 `Workflow` DAG、セッション/状態、`pass@k` 評価。 |
| [`flutter-adk-ui-builder`](https://github.com/adk-labs/adk_dart/blob/main/packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md) | Flutter チャット/スタジオ UI（`AdkChatView`, `AdkDevStudioView`）、コントローラ、テーマ、ストレージ。 |
| [`adk-dart-architecture`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-architecture/SKILL.md) | ランタイム構成、Web セーフ（`adk_core.dart`）vs VM（`adk_dart.dart`）境界、互換性規約。 |
| [`adk-dart-debug`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-debug/SKILL.md) | `Event` ストリーム、`DebugLoggingPlugin`、`adk web` トレースを使ったデバッグ。 |

## ドキュメント & サンプル

- **AI エージェント向けインデックス**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md)
- **実行可能なサンプル（20+）**: [`examples/README.md`](https://github.com/adk-labs/adk_dart/blob/main/examples/README.md) · [`example/example.dart`](https://github.com/adk-labs/adk_dart/blob/main/example/example.dart)
- **ドキュメント一覧**: [`docs/README.md`](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **変更履歴**: [`CHANGELOG.md`](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)
- **API エントリポイント**: [`lib/adk_dart.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_dart.dart) · [`lib/adk_core.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_core.dart)

## テスト & コントリビューション

```bash
dart analyze
dart test
```

不具合報告・機能要望・PR は [GitHub Issues](https://github.com/adk-labs/adk_dart/issues) および [adk-labs/adk_dart](https://github.com/adk-labs/adk_dart) へお気軽にどうぞ。

## ライセンス

Apache License 2.0 の下でライセンスされています。詳細は [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/LICENSE) をご覧ください。
