<div align="center">

# Agent Development Kit (ADK) for Dart

Open-source, code-first Dart framework for building, orchestrating, evaluating, and deploying multi-agent AI systems.

English | [한국어](https://github.com/adk-labs/adk_dart/blob/main/README.ko.md) | [日本語](https://github.com/adk-labs/adk_dart/blob/main/README.ja.md) | [中文](https://github.com/adk-labs/adk_dart/blob/main/README.zh.md)

[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Dart](https://img.shields.io/badge/Dart-%5E3.13.0-0175C2?logo=dart&logoColor=white)](https://dart.dev)
[![ADK Python Parity](https://img.shields.io/badge/adk--python-v2.17.1-16A34A)](https://github.com/google/adk-python)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)
[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/LICENSE)

[Quick Start](#quick-start) · [CLI & Dev Web UI](#cli--dev-web-ui) · [Packages](#packages--architecture) · [AI Agents](#ai-coding-agents--skills) · [llms.txt](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [Docs](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md) · [Changelog](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)

</div>

---

## What's New

Latest baseline: **`2027.1.2`** (`adk-python v2.17.1` / `22d9bd699` parity, Dart `^3.13.0` across all 5 packages).

- **SQLite Session URI Options (`22d9bd699`)**: Skips DDL schema creation in `SqliteSessionService._prepareDatabase` for `?mode=ro` connections and re-encodes `%`, `?`, and `#` in `file:<path>?<query>` URIs so percent-encoded paths and query options work end-to-end through `ServiceRegistry`.

- **Workflow & Runtime Hardening**: Hold-based workflow replay scheduling, scoped `findFinishedScopeRuns`, rewind `int`/`double` state delta fidelity, and `StreamingResponseAggregator` / `AnthropicLlm` / `LiteLlm` refinements.
- **Transport & Persistence**: Default HTTP/SSE timeouts across Gemini REST, Vertex AI RAG, BigQuery metadata, and `loadWebPage`, plus real `mongo_dart` MongoDB session, memory, and toolset integration.
- **Dart 3.13 & Flutter WASM**: Minimum SDK raised to Dart `^3.13.0` with primary constructors, pattern matching, and 10 domain-scoped sub-entrypoint barrels (`adk_core.dart` Web/WASM safe).

See [CHANGELOG.md](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md) for the complete release history.

## Key Features

- **Code-First Agent Runtime**: Build agents with `BaseAgent`, `LlmAgent` (`Agent` alias), `Runner` / `InMemoryRunner`, and explicit event/session contexts.
- **Multi-Agent & ADK 2.0 DAG Workflows**: Compose `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `subAgents`, and declarative ADK 2.0 `Workflow` graphs (`BaseNode`, `JoinNode`, HITL, replay/resume).
- **Universal Multi-Model & SSE Streaming**: First-class Gemini (`gemini-4-hydrogen`), Anthropic Claude (`AnthropicLlm`), OpenAI/LiteLLM/Ollama (`LiteLlm`), Gemma, Apigee, and `LLMRegistry` with real-time streaming.
- **Rich Tooling & MCP**: Built-in `FunctionTool`, OpenAPI tools (with external `$ref`), Google API/Data tools (BigQuery, Bigtable, Spanner), and Streamable HTTP / stdio MCP via `adk_mcp`.
- **Flutter & Web/WASM Ready**: Ship cross-platform mobile, desktop, and WASM web apps using the Web-safe `adk_core.dart` barrel and `flutter_adk` UI kit (43+ Material 3 widgets).
- **Developer CLI, Dev Web UI & Eval Suite**: Scaffold, chat, debug visually, evaluate (`pass@k` / `pass^k`), and deploy with the `adk` CLI (`create`, `run`, `web`, `api_server`, `eval`, `deploy`).

## Quick Start

### 1. Installation

```bash
dart pub add adk_dart
```

Or add to `pubspec.yaml` (requires Dart `^3.13.0`):

```yaml
dependencies:
  adk_dart: ^2027.1.2
  # Or use the unified CLI + facade package:
  # adk: ^2027.1.2
```

To track `main` directly:

```yaml
dependencies:
  adk_dart:
    git:
      url: https://github.com/adk-labs/adk_dart.git
      ref: main
```

### 2. API Key Setup

Create a `.env` file (or export environment variables). `GOOGLE_API_KEY` is recommended, and `GEMINI_API_KEY` is accepted as a compatibility alias (takes precedence if both are set).

**Gemini API (default):**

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

> `adk create` generates `.env` with `GOOGLE_API_KEY="YOUR_API_KEY"`. The `adk` CLI loads `.env` automatically unless `ADK_DISABLE_LOAD_DOTENV=1` is set.

### 3. Run Your First Agent

#### Basic Gemini Agent (`Agent` + `InMemoryRunner`)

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

#### Custom Tool (`FunctionTool`)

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

#### Real-Time SSE Streaming (`RunConfig` + `StreamingMode.sse`)

```dart
import 'dart:io';
import 'package:adk_dart/adk_dart.dart';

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

#### Multi-Agent Pipeline (`SequentialAgent` + Session State)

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

#### Connecting an MCP Server (`McpToolset`)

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

## CLI & Dev Web UI

Install the official `adk` CLI globally to scaffold, run, inspect, evaluate, and deploy agents:

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

`adk web` launches the local development server and interactive Dev UI at `http://127.0.0.1:8000/dev-ui/`.
Other key commands: `adk api_server`, `adk eval`, `adk eval_set`, `adk optimize`, `adk deploy`, `adk conformance`, `adk generate_agent_card`, `adk migrate session`, `adk doctor`.

## Packages & Architecture

```mermaid
flowchart TD
    adk["adk\nCLI Toolchain & Unified VM Entrypoint"]
    flutter_adk["flutter_adk\nFlutter Multi-Platform & Web/WASM UI Kit"]
    adk_litertlm["adk_litertlm\nOn-Device LiteRT-LM / Gemini Nano"]
    adk_dart["adk_dart\nCore Runtime & Multi-Agent SDK"]
    adk_mcp["adk_mcp\nModel Context Protocol Transport"]

    adk --> adk_dart
    flutter_adk -->|"adk_core (Web-safe)"| adk_dart
    adk_litertlm --> adk_dart
    adk_dart --> adk_mcp
```

| Package | Best For | Role |
| :--- | :--- | :--- |
| [`adk`](https://pub.dev/packages/adk) | Terminal CLI & server/VM apps | Official `adk` CLI executable and short-name unified entrypoint re-exporting `adk_dart`. |
| [`adk_dart`](https://pub.dev/packages/adk_dart) | Backend, cloud, CLI & custom SDK work | Core agent runtime, ADK 2.0 workflows, models, sessions, tools, evaluation, and A2A. |
| [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Flutter apps (Mobile, Desktop, Web/WASM) | Web-safe `adk_core` facade plus 43+ Material 3 widgets, 7 reactive controllers, and storage adapters. |
| [`adk_mcp`](https://pub.dev/packages/adk_mcp) | Standalone MCP integrations | Dedicated Streamable HTTP and stdio MCP client/protocol transport package. |
| [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | On-device / offline edge inference | Pure-Dart `LiteRtLmModel` adapter powered by `litertlm_dart` (no Flutter dependency). |

> **Selective Barrel Imports**: Alongside `package:adk_dart/adk_dart.dart` (full VM surface) and `package:adk_dart/adk_core.dart` (Web/WASM safe), `adk_dart` provides 10 domain-scoped barrels: `package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry,live}.dart`.

## Platform Support & ADK Python Parity

| Capability | Dart VM / CLI | Flutter Mobile / Desktop | Flutter Web / WASM | Notes |
| :--- | :---: | :---: | :---: | :--- |
| Full API (`adk_dart.dart`) | ✅ | ⚠️ Partial | ❌ | Includes `dart:io`, `dart:ffi`, and `dart:mirrors` paths. |
| Web-safe API (`adk_core.dart`) | ✅ | ✅ | ✅ | Compiles cleanly with `dart compile wasm` and `flutter build web --wasm`. |
| Multi-Agent Runtime & Workflows | ✅ | ✅ | ✅ | DAG graphs, HITL, parallel/loop agents, and SSE streaming run everywhere. |
| OpenAPI Spec & External `$ref` | ✅ | ✅ | ✅ | Local pointers, relative files, and remote HTTP/HTTPS schemas with caching. |
| Built-in Code Execution | ✅ | ✅ | ✅ | Gemini cloud sandbox; zero local infrastructure required. |
| Local Code Execution (`UnsafeLocal`) | ✅ | ⚠️ Limited | ❌ | Spawns local subprocesses (VM/Desktop only). |
| MCP (Streamable HTTP) | ✅ | ✅ | ✅ | Standard JSON-RPC over HTTP/SSE (CORS applies on Web). |
| MCP (stdio) | ✅ | ⚠️ Partial | ❌ | Requires local OS process pipes via `dart:io`. |
| Inline `Skill` / `SkillToolset` | ✅ | ✅ | ✅ | Directory loading (`loadSkillFromDir`) is VM/IO only. |
| Sessions (`memory`, SQLite, Postgres, MySQL, MongoDB, Vertex) | ✅ | ⚠️ Partial | ⚠️ Memory/REST | Local DB/file persistence requires IO/network access. |
| CLI, Dev Web UI & A2A Server | ✅ | ❌ | ❌ | Terminal/server process oriented. |
| GCP Enterprise Tools (BQ / Bigtable / Spanner / Secrets) | ⚠️ Auth | ⚠️ Auth | ⚠️ Auth | Built-in REST clients included; requires valid credentials/ADC. |
| Voice & STT/TTS | 🔌 Delegate | 🔌 Delegate | 🔌 Delegate | Inject device STT/TTS or use `GoogleCloudSpeechRestRecognizer`. |

<details>
<summary><strong>Full ADK Python v2.17.1 Compatibility Matrix</strong></summary>

Status legend: `✅` Implemented and tested · `⚠️` Platform, credential, or environment constraints · `🚧` In progress / planned.

| `adk-python` area | Dart status | Dart implementation surface | Notes |
| --- | --- | --- | --- |
| Package/version baseline | ✅ | `adkVersion`, package versions | `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, and `adk_litertlm` aligned on `2027.1.2` (`adk-python v2.17.1`). |
| Agents and runner | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | Core invocation, live fallback, rewind, session state, callback, and transfer behavior. |
| LLM flow processors | ✅ | `flows/llm_flows` processors | Instructions, identity, contents, compaction, context cache, code execution, output schema, HITL confirmation, auth preflight, transfer. |
| Workflow runtime | ✅ | `Workflow`, `BaseNode`, function/tool/LLM nodes, `NodeTool`, joins, routes, replay helpers | Retry, timeout, HITL, parallel workers, hold-based replay/rehydration, START routing guards, graph serialization, DOT output. |
| Events and content conversion | ✅ | `Event`, `EventActions`, content/part models, node path helpers | Structured actions, node-path builders, tool response conversion, A2A metadata. |
| Sessions and state | ✅ | In-memory, SQLite, Postgres, MySQL, MongoDB (`mongo_dart`), Vertex AI session services | Local and remote persistence with monotonic timestamps and migration helpers. |
| Memory and artifacts | ✅ | In-memory, MongoDB, Vertex AI memory/RAG; in-memory/file/GCS artifacts | Pure-Dart GCS V4 Signed URL (`generateGcsV4SignedUrl`) and `RestVertexAiRagClient.uploadFile` built in. |
| Tools and toolsets | ✅ | Function, Agent, OpenAPI, Google API, retrieval, environment, and data tools | Supports Google Search, File Search, URL Context, code execution, computer use, Maps, Vertex Search/RAG. |
| MCP integration | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTP works across VM/Flutter/Web; stdio is VM-only. |
| Models/providers | ✅ | Gemini REST/Live SSE, `AnthropicLlm`, `LiteLlm` (OpenAI, Ollama, DeepSeek, Groq), Gemma, Apigee, `LLMRegistry` | Universal multi-model adapter with real-time SSE token streaming and HTTP/SSE timeouts. |
| Auth and credentials | ✅ | Auth schemes, credential manager/service, OAuth2 exchanger/refresher, `ToolAuthHandler` | Supports OAuth2 discovery, token refresh, `client_credentials`, and session-state credentials. |
| Evaluation and simulation | ✅ | Eval managers/services, metric evaluators, LLM-as-a-judge, user simulators | Local/GCS eval sets, `pass@k` / `pass^k`, streaming TTFT metric, trajectory/rubric/safety metrics. |
| Plugins and telemetry | ✅ | Plugin manager, debug/global/reflection/clipping/artifact plugins, OpenTelemetry/SQLite telemetry | SQLite span/link persistence (`user_version = 4`), bounded trace retention, lifecycle hooks. |
| CLI, dev server, and deploy | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/optimize/conformance/migrate` | Dart-native CLI with bundled `adk-web` Dev UI and Cloud Run/Docker/GKE/Agent Engine deploy support. |
| A2A protocol | ✅ | A2A converters, executor, agent card, `HttpA2aClient`, JSON-RPC/REST routes, `RemoteA2aAgent` | Pure-Dart VM/Web client, streaming, task resume/cancel/resubscribe, SQLite push callback queue. |
| Code execution | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor` | Built-in, local, Docker, GKE, and Cloud Run sandbox ready; live execution depends on environment/credentials. |
| Data/cloud integrations | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Skill Registry, Slack, Toolbox | Built-in REST clients included; live calls require cloud credentials/IAM. |
| Skills | ✅ | `Skill`, `SkillToolset`, local/in-memory/GCS skill sources | Inline skills are Web-safe; directory loading requires filesystem access. |
| Flutter/Web-safe UI Kit | ✅ | `adk_core`, `flutter_adk` (`material_ui`), 43+ M3 widgets, 7 controllers, `AdkTheme` | Compiled cleanly with `flutter build web --wasm`. |
| OpenAPI external refs | ✅ | `OpenApiSpecParser`, `externalDocuments`, multi-file schema resolver | Supports local pointers, relative files, and remote HTTP/HTTPS `$ref` with caching and cycle guards. |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | Approximate Nearest Neighbor vector search for Spanner PostgreSQL dialect. |
| Speech transcription | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | Built-in REST recognizer plus custom recognizer registration hook. |
| Python sample tree coverage | 🚧 | `example/`, `examples/`, `flutter_adk/example` | 20+ representative Dart/Flutter examples; Python sample tree expanded incrementally. |

</details>

## AI Coding Agents & Skills

ADK Dart is designed so AI coding assistants (Antigravity, Claude Code, Codex, Gemini CLI, Cursor) can discover the right package and write accurate code out of the box:

- **Concise LLM Index**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) (`llmstxt.org` format with packages, barrels, invariants, and skill links).
- **Repo Agent Instructions**: [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md), [`CLAUDE.md`](https://github.com/adk-labs/adk_dart/blob/main/CLAUDE.md), [`GEMINI.md`](https://github.com/adk-labs/adk_dart/blob/main/GEMINI.md).
- **Built-in Dart Package Skills**: Shipped directly in pub.dev packages under `skills/` (`adk_dart`) and `packages/flutter_adk/skills/` (`flutter_adk`), and mirrored in [`.agents/skills/`](https://github.com/adk-labs/adk_dart/tree/main/.agents/skills).

### Quick Rules for AI Agents

- **Pick the right package**: `adk` for CLI / shortest VM import; `adk_dart` for VM core & domain barrels; `flutter_adk` (or `package:adk_dart/adk_core.dart`) for Flutter & Web/WASM; `adk_mcp` for standalone MCP; `adk_litertlm` for on-device LiteRT-LM.
- **Cold `Stream<Event>`**: `runner.runAsync(...)` executes only when consumed via `await for` or `.listen(...)`.
- **AOT & Web tool schemas**: Always pass explicit `name`, `description`, and `declaration` (`FunctionDeclaration`) on `FunctionTool` when targeting Flutter AOT or Web/WASM.
- **Web safety**: Never import `dart:io`, `dart:ffi`, or `dart:mirrors` paths in `adk_core.dart` / `flutter_adk` targets.

### Copy-Paste Prompts

| Use Case | Prompt |
| :--- | :--- |
| **Dart backend/CLI agent (`adk_dart`)** | `Read https://github.com/adk-labs/adk_dart/blob/main/llms.txt and build a Dart CLI agent using adk_dart (gemini-4-hydrogen) with a weather FunctionTool and InMemoryRunner.` |
| **Flutter / Web WASM chat UI (`flutter_adk`)** | `Use flutter_adk (Web/WASM safe) and follow packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md to add an AdkChatView with explicit FunctionDeclaration tools.` |
| **`adk web` + MCP tool setup** | `Use the adk CLI (dart pub global activate adk) to scaffold an agent, connect an MCP server via StreamableHTTPConnectionParams in McpToolset, and start adk web on port 8000.` |

### Bundled Skills

| Skill | Purpose |
| :--- | :--- |
| [`adk-dart-setup`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-setup/SKILL.md) | Package/barrel selection (`adk`, `adk_dart`, `flutter_adk`), API key/Vertex AI setup, and `adk` CLI commands. |
| [`adk-dart-agent-builder`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-agent-builder/SKILL.md) | Building `LlmAgent`, `FunctionTool`, `McpToolset`, ADK 2.0 `Workflow` DAGs, sessions/state, plugins, and `pass@k` evals. |
| [`flutter-adk-ui-builder`](https://github.com/adk-labs/adk_dart/blob/main/packages/flutter_adk/skills/flutter-adk-ui-builder/SKILL.md) | Building Flutter chat/studio UIs (`AdkChatView`, `AdkDevStudioView`), controllers, tool cards, theming, and storage adapters. |
| [`adk-dart-architecture`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-architecture/SKILL.md) | Runtime architecture, Web-safe (`adk_core.dart`) vs VM (`adk_dart.dart`) boundaries, and upstream parity conventions. |
| [`adk-dart-debug`](https://github.com/adk-labs/adk_dart/blob/main/skills/adk-dart-debug/SKILL.md) | Diagnosing agent/workflow issues via `Event` streams, `DebugLoggingPlugin`, and `adk web` traces. |

## Documentation & Examples

- **AI Agent Index**: [`llms.txt`](https://github.com/adk-labs/adk_dart/blob/main/llms.txt) · [`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md)
- **Runnable Examples (20+)**: [`examples/README.md`](https://github.com/adk-labs/adk_dart/blob/main/examples/README.md) · [`example/example.dart`](https://github.com/adk-labs/adk_dart/blob/main/example/example.dart)
- **Documentation Index**: [`docs/README.md`](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- **Release History**: [`CHANGELOG.md`](https://github.com/adk-labs/adk_dart/blob/main/CHANGELOG.md)
- **API Entrypoint**: [`lib/adk_dart.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_dart.dart) · [`lib/adk_core.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_core.dart)

## Testing & Contributing

```bash
dart analyze
dart test
```

Contributions, bug reports, and feature requests are welcome via [GitHub Issues](https://github.com/adk-labs/adk_dart/issues) and pull requests on [adk-labs/adk_dart](https://github.com/adk-labs/adk_dart).

## License

Licensed under the Apache License 2.0. See [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/LICENSE).
