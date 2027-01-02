<div align="center">

# Dart 用 Agent Development Kit (ADK) (`adk`)

ADK Dart エコシステムの公式 CLI ツールチェーンおよび統合 VM エントリポイントパッケージ。

[English](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.md) | [한국어](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.ko.md) | 日本語 | [中文](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.zh.md)

[![pub package](https://img.shields.io/pub/v/adk.svg)](https://pub.dev/packages/adk)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE)

[クイックスタート](#インストールとクイックスタート) · [CLI コマンド](#cli-コマンド) · [エコシステム](#エコシステムパッケージ) · [プラットフォーム対応](#プラットフォーム対応) · [変更履歴](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)

</div>

---

## 最新アップデート

最新ベースライン: **`2026.12.31`**（`adk_dart ^2026.12.31`、`adk_mcp ^2026.12.31`、`adk-python v2.17.1`、`adk-web 33b24b4`、Dart `^3.13.0`）。

- **ローカルセッションとリプレイの整合**: `createLocalSessionService` が共有 `SqliteSessionService` をデフォルトで使用し、`adk_dart ^2026.12.31` の hold ベースワークフローリプレイに対応。
- **Dart 3.13 とサーバーの刷新**: 最小 SDK を Dart `^3.13.0` に引き上げ、Dev Web Server ルートのパターンマッチング化および Conformance モデルのプライマリコンストラクタ移行を実施。
- **永続化とストリーミング評価**: `mongo_dart` による `mongodb://` / `mongodb+srv://` 登録、オプトイン SSE ストリーミング評価（`time_to_first_response_token_v1`）、トレース保持上限を追加。

詳細なリリース履歴は [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md) をご覧ください。

## 主な機能

- **統合 `adk` CLI ツールチェーン**: スキャフォールド、対話実行、`adk-web` デバッグ、評価（`pass@k` / `pass^k`）、最適化、A2A エージェントカード生成、セッション移行、デプロイを 1 つの実行ファイルで提供。
- **統合トップレベルエントリポイント**: `import 'package:adk/adk.dart';` でフル VM 向け ADK Dart ランタイム（`Agent`, `Runner`, `Workflow`, ツール, MCP, A2A）を直接利用可能。
- **内蔵 Dev Web UI**: `adk web` で `http://127.0.0.1:8000/dev-ui/` のビジュアルイベント/トレースインスペクタを起動。

## インストールとクイックスタート

### グローバル CLI として使用

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

### Dart ライブラリとして使用

```bash
dart pub add adk
```

または `pubspec.yaml` に追加してください（Dart `^3.13.0` 以上が必要）。

```yaml
dependencies:
  adk: ^2026.12.31
```

`.env` に `GOOGLE_API_KEY`（または `GEMINI_API_KEY`）を設定し（Vertex AI の場合は `GOOGLE_GENAI_USE_VERTEXAI=1`, `GOOGLE_CLOUD_PROJECT`, `GOOGLE_CLOUD_LOCATION`）、実行します。

```dart
import 'package:adk/adk.dart';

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
    newMessage: Content.userText('Hello from ADK Dart!'),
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

## CLI コマンド

| コマンド | 説明 |
| :--- | :--- |
| `adk create` | 新規エージェントプロジェクトを作成（`--type CODE\|CONFIG\|BASIC\|WORKFLOW`）。 |
| `adk run [query]` | 対話チャットまたは単発クエリを実行（`--jsonl`, `--timeout`, `--resume`, `--replay`）。 |
| `adk web` | `/dev-ui/` に `adk-web` UI を同梱したローカル開発サーバーを起動。 |
| `adk api_server` | ブラウザ UI なしで REST/SSE/A2A API のみを提供。 |
| `adk eval` / `adk eval_set` | 評価セット管理とスコア計測（`pass@k`, `pass^k`, ストリーミング TTFT）。 |
| `adk optimize` | プロンプトおよび設定の最適化。 |
| `adk deploy` | `cloud_run`, `docker`, `agent_engine`, `gke` へデプロイ。 |
| `adk generate_agent_card` | A2A エージェントカード JSON を生成。 |
| `adk conformance` | ADK 適合性テストスイートを実行。 |
| `adk migrate session` | 永続セッション DB 形式を移行。 |
| `adk telemetry` / `adk doctor` / `adk test` | テレメトリ確認、環境診断、エージェントテスト実行。 |

## エコシステムパッケージ

```mermaid
flowchart LR
    Bin["adk CLI 実行ファイル\n(bin/adk.dart)"]
    WebUI["adk-web 静的バンドル\n(lib/src/cli/browser/)"]
    AdkPkg["adk\n(CLI & 統合ファサード)"]
    Core["adk_dart\n(コアランタイム SDK)"]
    Mcp["adk_mcp\n(MCP トランスポート)"]

    Bin --> AdkPkg
    WebUI --> AdkPkg
    AdkPkg --> Core
    Core --> Mcp
```

| パッケージ | 推奨用途 |
| :--- | :--- |
| [`adk`](https://pub.dev/packages/adk)（本パッケージ） | ターミナル CLI 実行、または短い import パスの Dart VM/サーバー開発。 |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | コア SDK プリミティブや Web セーフ `adk_core.dart` への直接依存。 |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Material 3 UI ウィジェットを備えた Flutter Mobile/Desktop/Web(WASM) 開発。 |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | 独立した Streamable HTTP / stdio MCP トランスポート利用。 |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | Flutter 非依存のオンデバイス LiteRT-LM / Gemini Nano 推論。 |

## プラットフォーム対応

| 項目 | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | 備考 |
| :--- | :---: | :---: | :---: | :--- |
| `import 'package:adk/adk.dart';` | ✅ | ⚠️ 一部 | ❌ | VM 向け `package:adk_dart/adk_dart.dart` を再エクスポート。 |
| `adk` CLI 実行ファイル | ✅ | ❌ | ❌ | ターミナル/VM 専用。 |
| Web セーフエントリポイント (`adk_core`) | ❌ | ❌ | ❌ | [`flutter_adk`](https://pub.dev/packages/flutter_adk) または `package:adk_dart/adk_core.dart` を使用。 |

<details>
<summary><strong>ファサード機能マトリクスを表示</strong></summary>

| 領域 | 機能 | 状態 | 備考 |
| :--- | :--- | :---: | :--- |
| パッケージ役割 | 短い import パス (`package:adk/adk.dart`) | ✅ | 本パッケージの主目的。 |
| API 表面 | `adk_dart` ランタイム/ツール API 再エクスポート | ✅ | アップストリーム API をそのまま公開。 |
| CLI | `adk` 実行ファイル転送 (`bin/adk.dart`) | ✅ | アップストリーム CLI へ転送。 |
| ランタイム互換 | `adk_dart ^2026.12.31` と同一動作 | ✅ | 独自の分岐ランタイムなし。 |
| Web セーフサブセット | 独立した `adk_core` エクスポート | ❌ | `adk_dart` および `flutter_adk` で提供。 |

</details>

## AI コーディングエージェント向け案内

- **インデックス・指示書**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md) · [`skills/adk-dart-setup/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md)
- **パッケージ選択ルール**: CLI コマンドおよび Dart VM/サーバーアプリは `adk`(`package:adk/adk.dart`)、Flutter および Web/WASM アプリは [`flutter_adk`](https://pub.dev/packages/flutter_adk) または `package:adk_dart/adk_core.dart` を使用してください。
- **開始プロンプト**: `https://github.com/adk-labs/adk_dart/blob/main/llms.txt を読んで adk CLI(dart pub global activate adk) を有効化し、adk create my_agent でプロジェクトを作成して adk web --port 8000 . を起動してください。`

## リンク

- **コアパッケージ**: [pub.dev/packages/adk_dart](https://pub.dev/packages/adk_dart)
- **詳細設定・ドキュメント**: [adk_dart README](https://github.com/adk-labs/adk_dart/blob/main/README.ja.md) · [docs/README.md](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **変更履歴**: [packages/adk/CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)
- **Issue & リポジトリ**: [github.com/adk-labs/adk_dart](https://github.com/adk-labs/adk_dart)

## ライセンス

Apache License 2.0 の下でライセンスされています。詳細は [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE) をご覧ください。
