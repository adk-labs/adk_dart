<div align="center">

# Agent Development Kit (ADK) for Dart (`adk`)

Official CLI toolchain and unified VM entrypoint for the ADK Dart ecosystem.

English | [한국어](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.ko.md) | [日本語](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.ja.md) | [中文](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/README.zh.md)

[![pub package](https://img.shields.io/pub/v/adk.svg)](https://pub.dev/packages/adk)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE)

[Quick Start](#installation--quick-start) · [CLI Commands](#cli-commands) · [Ecosystem](#ecosystem-packages) · [Platform Support](#platform-support) · [Changelog](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)

</div>

---

## What's New

Latest baseline: **`2027.1.2`** (aligned with `adk_dart ^2027.1.2`, `adk_mcp ^2027.1.2`, `adk-python v2.17.1` / `22d9bd699`, `adk-web 33b24b4`, Dart `^3.13.0`).

- **SQLite Session URI Options (`22d9bd699`)**: `ServiceRegistry` preserves `?mode=ro` query options and percent-encoded paths (including spaces and `#`) end-to-end when opening `SqliteSessionService`.

- **Local Session & Replay Alignment**: `createLocalSessionService` defaults to shared `SqliteSessionService` with hold-based workflow replay parity from `adk_dart ^2027.1.2`.
- **Dart 3.13 & Server Modernization**: Minimum SDK raised to Dart `^3.13.0`, Dev Web Server routes refactored to pattern matching, and conformance models migrated to primary constructors.
- **Persistence & Streaming Eval**: Added `mongodb://` / `mongodb+srv://` registration via `mongo_dart`, opt-in SSE streaming evaluation (`time_to_first_response_token_v1`), and bounded debug trace retention.

See [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md) for the complete release history.

## Key Features

- **Full `adk` CLI Toolchain**: Scaffold, chat, debug with bundled `adk-web`, evaluate (`pass@k` / `pass^k`), optimize, generate A2A agent cards, migrate sessions, and deploy from one executable.
- **Unified Top-Level Entrypoint**: Import the full VM-first ADK Dart runtime (`Agent`, `Runner`, `Workflow`, tools, MCP, A2A) via `import 'package:adk/adk.dart';`.
- **Bundled Dev Web UI**: Launch a local server and visual event/trace inspector at `http://127.0.0.1:8000/dev-ui/` with `adk web`.

## Installation & Quick Start

### Use the CLI Globally

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

### Use as a Dart Library

```bash
dart pub add adk
```

Or add to `pubspec.yaml` (requires Dart `^3.13.0`):

```yaml
dependencies:
  adk: ^2027.1.2
```

Configure `GOOGLE_API_KEY` (or `GEMINI_API_KEY`) in `.env` (for Vertex AI, set `GOOGLE_GENAI_USE_VERTEXAI=1`, `GOOGLE_CLOUD_PROJECT`, and `GOOGLE_CLOUD_LOCATION`), then run:

```dart
import 'package:adk/adk.dart';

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

## CLI Commands

| Command | Description |
| :--- | :--- |
| `adk create` | Scaffold a new agent project (`--type CODE\|CONFIG\|BASIC\|WORKFLOW`). |
| `adk run [query]` | Run an interactive chat or single-shot query (`--jsonl`, `--timeout`, `--resume`, `--replay`). |
| `adk web` | Start the local Dev Web Server with bundled `adk-web` UI at `/dev-ui/`. |
| `adk api_server` | Serve REST/SSE/A2A agent APIs without the browser Dev UI. |
| `adk eval` / `adk eval_set` | Manage eval sets and score agents (`pass@k`, `pass^k`, streaming TTFT). |
| `adk optimize` | Optimize agent prompts and configurations. |
| `adk deploy` | Deploy to `cloud_run`, `docker`, `agent_engine`, or `gke`. |
| `adk generate_agent_card` | Generate an A2A agent card JSON definition. |
| `adk conformance` | Run ADK conformance test suites. |
| `adk migrate session` | Migrate persisted session databases across formats. |
| `adk telemetry` / `adk doctor` / `adk test` | Inspect telemetry, check local environment health, and run agent tests. |

## Ecosystem Packages

```mermaid
flowchart LR
    Bin["adk CLI Executable\n(bin/adk.dart)"]
    WebUI["adk-web Static Bundle\n(lib/src/cli/browser/)"]
    AdkPkg["adk\n(CLI & Unified Facade)"]
    Core["adk_dart\n(Core Runtime SDK)"]
    Mcp["adk_mcp\n(MCP Transport)"]

    Bin --> AdkPkg
    WebUI --> AdkPkg
    AdkPkg --> Core
    Core --> Mcp
```

| Package | When to Use |
| :--- | :--- |
| [`adk`](https://pub.dev/packages/adk) (this package) | Running CLI commands or building Dart VM/server agents with a short import path. |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | Depending directly on core SDK primitives or Web-safe `adk_core.dart`. |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Building Flutter Mobile, Desktop, or Web/WASM apps with turnkey Material 3 UI widgets. |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | Using standalone Streamable HTTP or stdio MCP transport primitives. |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | Running on-device LiteRT-LM / Gemini Nano inference without Flutter. |

## Platform Support

| Surface | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | Notes |
| :--- | :---: | :---: | :---: | :--- |
| `import 'package:adk/adk.dart';` | ✅ | ⚠️ Partial | ❌ | Re-exports full VM-first `package:adk_dart/adk_dart.dart`. |
| `adk` CLI executable | ✅ | ❌ | ❌ | Terminal/VM-only command entrypoint. |
| Web-safe entrypoint (`adk_core`) | ❌ | ❌ | ❌ | Use [`flutter_adk`](https://pub.dev/packages/flutter_adk) or `package:adk_dart/adk_core.dart`. |

<details>
<summary><strong>Facade Feature Matrix</strong></summary>

| Area | Feature | Status | Notes |
| :--- | :--- | :---: | :--- |
| Package role | Short import path (`package:adk/adk.dart`) | ✅ | Primary purpose of this package. |
| API surface | Re-exports `adk_dart` runtime & tooling APIs | ✅ | Uses upstream API surface directly. |
| CLI | `adk` executable forwarding (`bin/adk.dart`) | ✅ | Forwards directly to upstream CLI toolchain. |
| Runtime parity | Behavior aligned with `adk_dart ^2027.1.2` | ✅ | No separate forked runtime logic. |
| Web-safe subset | Standalone `adk_core` export | ❌ | Provided by `adk_dart` and `flutter_adk`. |

</details>

## For AI Coding Agents

- **Index & Instructions**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md) · [`skills/adk-dart-setup/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md)
- **Package Rule**: Use `adk` (`package:adk/adk.dart`) for CLI commands and Dart VM/server apps; use [`flutter_adk`](https://pub.dev/packages/flutter_adk) or `package:adk_dart/adk_core.dart` for Flutter Web/WASM.
- **Starter Prompt**: `Read https://github.com/adk-labs/adk_dart/blob/main/llms.txt and activate the adk CLI (dart pub global activate adk), scaffold a project with adk create my_agent, and run adk web --port 8000 .`

## Links & Resources

- **Core Package**: [pub.dev/packages/adk_dart](https://pub.dev/packages/adk_dart)
- **Full Setup & Docs**: [adk_dart README](https://github.com/adk-labs/adk_dart/blob/main/README.md) · [docs/README.md](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **Changelog**: [packages/adk/CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/CHANGELOG.md)
- **Issues & Source**: [github.com/adk-labs/adk_dart](https://github.com/adk-labs/adk_dart)

## License

Licensed under the Apache License 2.0. See [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/packages/adk/LICENSE).
