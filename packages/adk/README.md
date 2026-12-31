# Agent Development Kit (ADK) for Dart (`adk`)

English | [한국어](README.ko.md) | [日本語](README.ja.md) | [中文](README.zh.md)

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](LICENSE)
[![pub package](https://img.shields.io/pub/v/adk.svg)](https://pub.dev/packages/adk)

`adk` is the command-line interface (CLI) toolchain and unified entrypoint for the Agent Development Kit (ADK) in Dart.

It bundles the `adk` command-line executable (`adk create`, `adk run`, `adk web`, `adk api_server`, `adk deploy`, `adk eval`, `adk eval_set`, `adk optimize`, `adk generate_agent_card`, `adk conformance`, `adk migrate session`, `adk telemetry`, `adk test`, `adk doctor`, `adk --version`) and provides top-level access to the full ADK Dart runtime via `package:adk/adk.dart`.

---

## What's New

- **2026.12.31 Sync**: Aligned with `adk_dart ^2026.12.31` and `adk_mcp ^2026.12.31` (`adk-python` `v2.17.1` / `16cba76fc..345588edf`, `adk-web` `33b24b4`).
- **2026.12.30 Sync**: Aligned with `adk_dart ^2026.12.30` and `adk_mcp ^2026.12.30` (`adk-python` `v2.17.1` / `4f970a25d..16cba76fc`, `adk-web` `33b24b4`); covers `createLocalSessionService` defaulting to shared `SqliteSessionService` (`5933e2d28`).
- **2026.12.29 Sync**: Aligned with `adk_dart ^2026.12.29` and `adk_mcp ^2026.12.29` (`adk-python` `v2.17.1` / `229e79b64..4f970a25d`, `adk-web` `33b24b4`); raises minimum Dart SDK to `^3.13.0`, fixes `packages/adk/lib/src/version.dart` sync, refactors Dev Web Server routes to Dart 3 pattern matching, and migrates conformance models to primary constructors.
- **2026.12.26 Sync**: Aligned with `adk_dart ^2026.12.26` and `adk_mcp ^2026.12.26` (`adk-python` `v2.17.1` / `229e79b64`, `adk-web` `33b24b4`); allows optional whitespace around PEP 440 version operators in deploy Dockerfile requirement detection (`99cad0fc`).
- **2026.12.24 Sync**: Aligned with `adk_dart ^2026.12.24` and `adk_mcp ^2026.12.24` (`adk-python` `v2.17.1` / `636c3bc77..229e79b64`, `adk-web` `33b24b4`); installs agent `requirements.txt` before copying source in deploy Dockerfiles when no local deps exist (`cf1c01c6f`).
- **2026.12.23+1 Sync**: Aligned with `adk_dart ^2026.12.23+1` and `adk_mcp ^2026.12.23+1` (`adk-python` `v2.17.1` / `62c207772..636c3bc77`, `adk-web` `33b24b460`); forwards `enableSseStreaming` and formats `time_to_first_response_token_v1` in seconds (`b970fc970`).
- **2026.12.23 Sync**: Aligned with `adk_dart ^2026.12.23` and `adk_mcp ^2026.12.23` (`adk-python` `v2.17.1` / `60566084d..62c207772`, `adk-web` `33b24b460`); bounds debug trace/span retention in `ApiServerSpanExporter` and `InMemoryExporter` (`0b7a796d2`).
- **2026.12.22+1 Patch**: Aligned with `adk_dart ^2026.12.22+1` (`bda511dc`: `AgentRegistry` `cloud-platform` scope & direct `LlmAsJudge<BaseCriterion>` live `BaseLlm` preservation).
- **2026.12.22 Sync**: Aligned with `adk_dart ^2026.12.22` and `adk_mcp ^2026.12.22` (`adk-python` `v2.17.1` / `cabb13699..ab5c9ec5f`, `adk-web` `33b24b4`); includes `ToolOutputClippingPlugin`, Anthropic `httpOptions` & Interactions delta coalescing, live `BaseLlm` judge support, and thought-filtered CLI eval output.
- **2026.12.21 Sync**: Aligned with `adk_dart ^2026.12.21` and `adk_mcp ^2026.12.21` (`adk-python` `v2.17.1` / `0a39bd4e6..cabb13699`, `adk-web` `33b24b4`); includes `InMemoryMemoryService` rewind snapshot hardening and unified `resolveModelAsync` with per-step `LlmRequest` caching.
- **2026.12.20 Release**: Aligned with `adk_dart ^2026.12.20` and `adk_mcp ^2026.12.20`; registers `mongodb://` and `mongodb+srv://` (including multi-host replica sets) in CLI `ServiceRegistry` for `MongoDbSessionService` and `MongoDbMemoryService` backed by the real `mongo_dart` driver.
- **2026.12.19 Sync**: Aligned with `adk_dart ^2026.12.19` and `adk_mcp ^2026.12.19` (`adk-python` `v2.17.1` / `a6a10be53..0a39bd4e6`, `adk-web` `33b24b4`); includes case-insensitive list-typed `schemaExpectsText` parity, past-week audit fixes, and SQLite monotonic session `update_time` / snapshot read / span links updates.
- **2026.12.18 Sync**: Aligned with `adk_dart ^2026.12.18` and `adk_mcp ^2026.12.18` (`adk-python` `v2.17.1` / `c5571403a..a6a10be53`, `adk-web` `v1.0.8` / `4b7d115`); includes `--api_key` `env_vars` preservation in `adk deploy agent_engine`, `urlContextMetadata`, DeepSeek-V3.1 inline tool calls, `DatabaseSessionService` batched `appendEvents`, and OAuth2 `client_credentials` non-interactive auth.
- **2026.12.17 Sync**: Aligned with `adk_dart ^2026.12.17` and `adk_mcp ^2026.12.17` (`adk-python` `v2.17.0` / `2459a46e3..c5571403a`, `adk-web` `v1.0.8` / `4b7d115`); includes `fileSearch` / `includeServerSideToolInvocations`, `AuthHandler.getAuthResponseAsync` locking, strict `BaseTool.fromConfig`, and hardened MCP session cancellation/race guards.
- **2026.12.16 Sync**: Aligned with `adk_dart ^2026.12.16` and `adk_mcp ^2026.12.16` (`adk-python` `v2.16.1` / `80e48f7ce..2459a46e3`, `adk-web` `v1.0.8` / `4b7d11542`); includes A2A `-32602` invalid params handling and judge `rationale` formatting in `prettyPrintEvalResult`.
- **2026.12.12 Sync**: Aligned with `adk_dart ^2026.12.12` and `adk_mcp ^2026.12.12` (`adk-python` `v2.16.1` / `4fcf00dab..5b3096eb3`, `adk-web` `v1.0.8` / `4b7d11542`); includes optional `ADK_API_TOKEN` Bearer authentication middleware and Agent Engine `--otel_to_cloud` `env_vars` preservation.
- **100% `adk-python` `2.17.1` & `adk-web` CLI Parity**: Full support for `adk create` (`--type CODE|CONFIG|BASIC|WORKFLOW`), `adk run [query]` (`--jsonl`, `--timeout`, `--in_memory`, `--resume`, `--replay`), `adk web` / `adk api_server` (Eventarc/PubSub/Webhook triggers, OIDC validation, Enterprise/Express mode, `/dev/apps` routes, HTTP 500 unconfigured eval manager guard, UTF-8 `data:` URL decoding), `adk deploy` (`cloud_run`, `docker`, `agent_engine`, `gke`), `adk eval` (`pass@k` and `pass^k` multi-run criteria), `adk eval_set` (`create`, `add_eval_case`, `generate_eval_cases`), `adk optimize`, `adk generate_agent_card`, `adk migrate session --allow-unsafe-unpickling`, and `adk test --rebuild`.
- **Modularized CLI & Dev Web Server Architecture**: Split CLI command dispatchers and Dev Web Server routes into focused `part` / `part of` modules (`cli_run_and_web.dart`, `cli_eval_and_optimize.dart`, `cli_conformance_and_migrate.dart`, `web_server_session_and_run_routes.dart`, `web_server_eval_and_a2a_routes.dart`, `web_server_assets_and_helpers.dart`).
- **ADK 2.0 Workflows, CascadeLive & Managed Agent**: Exposes upstream ADK 2.0 Workflows, `CascadeLive` + `ElevenLabs` speech pipelines, and GCP Managed Agent APIs.
- **Unified CLI Toolchain**: Ships the `adk` executable entrypoint for global activation (`dart pub global activate adk`) and local package workflows.
- **Unified SDK Entrypoint**: Full ADK Dart agent, runner, workflow, and tool APIs accessible through a clean, top-level package namespace.
- **MCP-Ready API Surface**: Includes MCP-enabled types and toolsets via upstream `adk_dart`.

## Key Features

- **Global & Local CLI Toolchain**: Run `adk create`, `adk run`, `adk web`, `adk api_server`, `adk deploy`, `adk eval`, `adk eval_set`, `adk optimize`, `adk generate_agent_card`, `adk conformance`, `adk migrate session`, `adk telemetry`, `adk test`, and `adk doctor`.
- **Complete ADK Runtime**: Seamlessly construct Agents, Sequential/Parallel/Loop workflows, LLM providers, and Tools.
- **Top-Level Package Namespace**: Direct import via `import 'package:adk/adk.dart';`.

## Ecosystem Packages & Roles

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

- **`adk`** (this package): CLI toolchain executable and top-level unified entrypoint for Dart VM and server environments.
- **`adk_dart`**: Core SDK runtime library providing the fundamental agent primitives, engine, and multi-agent coordination.
- **`flutter_adk`**: Flutter-specific multi-platform plugin providing platform channels, Web-safe runtime surfaces, and UI components.
- **`adk_mcp`**: Dedicated MCP (Model Context Protocol) integration package for client and server capabilities.
- **`adk_litertlm`**: On-device LLM acceleration package for LiteRT and Gemini Nano runtime on edge devices.

## When To Use `adk`

Use `adk` when:

- You want to use the `adk` CLI tool in your terminal (`dart pub global activate adk`).
- You are developing backend, server-side, or VM Dart applications and want the unified ADK entrypoint.

Use other packages when:

- You are writing Flutter client applications (Mobile/Desktop/Web): use `flutter_adk`.
- You are building internal modular extensions against the low-level SDK: use `adk_dart`.

## Package Links

- [adk](https://pub.dev/packages/adk): Short-name facade package that exports
  the ADK Dart API with `package:adk/adk.dart`.
- [adk_dart](https://pub.dev/packages/adk_dart): Core runtime package that
  provides the full ADK Dart VM/CLI surface.
- [flutter_adk](https://pub.dev/packages/flutter_adk): Flutter-focused package
  for web-safe multi-platform Flutter integration.

## Platform Support Matrix (Current)

Status legend:

- `Y` Supported
- `Partial` Partially supported / environment dependent
- `N` Not supported

| Feature / Surface | Dart VM / CLI | Flutter (Android/iOS/Linux/macOS/Windows) | Flutter Web | Notes |
| --- | --- | --- | --- | --- |
| Import via `package:adk/adk.dart` (facade to `adk_dart`) | Y | Partial | N | Re-exports `package:adk_dart/adk_dart.dart` (full VM-first surface). |
| `adk` CLI executable | Y | N | N | Terminal/VM-only command entrypoint. |
| Runtime/tool features through facade (`MCP`, skills, sessions, etc.) | Y | Partial | N | Behavior follows `adk_dart` full API surface and its platform constraints. |
| Web-safe entrypoint from this package | N | N | N | `adk` does not provide `adk_core`; use `flutter_adk` or `adk_dart/adk_core.dart` directly for Web-safe surface. |

## Feature Support Matrix (Current)

This package is a facade. Runtime behavior comes from `adk_dart`, and this
package mainly provides short import/CLI ergonomics.

Status legend:

- `Y` Supported
- `Partial` Partial / integration required
- `N` Not supported yet

### Supported / Working

| Area | Feature | Status | Notes |
| --- | --- | --- | --- |
| Package role | Short import path (`package:adk/adk.dart`) | Y | Primary purpose of this package. |
| API surface | Re-export of `adk_dart` runtime/tooling APIs | Y | Uses upstream API surface directly. |
| CLI | `adk` executable entrypoint forwarding | Y | `bin/adk.dart` forwards to upstream CLI. |
| Runtime parity | Feature behavior aligned with `adk_dart` | Y | Same implementation path as upstream package. |

### Partial / Not Yet Supported

| Area | Feature | Status | Notes |
| --- | --- | --- | --- |
| Runtime implementation | Independent runtime implementation in this package | N | `adk` does not implement runtime itself; it delegates to `adk_dart`. |
| Feature divergence | Separate feature set different from `adk_dart` | N | Feature availability follows upstream `adk_dart` status. |
| Release decoupling | Independent publishability from upstream core | Partial | Depends on availability of matching `adk_dart` hosted versions. |

## Installation

```bash
dart pub add adk
```

Or with `pubspec.yaml`:

```yaml
dependencies:
  adk: ^2026.12.31
```

For local repository development:

```yaml
dependencies:
  adk:
    path: packages/adk
```

Then:

```bash
dart pub get
```

## Gemini API Key Setup

Use `GOOGLE_API_KEY` as the primary key environment variable.

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
```

`adk_dart` also accepts `GEMINI_API_KEY` as a compatibility alias.

For Vertex AI usage:

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

Detailed runtime behavior and full setup guidance:
[adk_dart README](https://github.com/adk-labs/adk_dart/blob/main/README.md#-gemini-api-key-setup)

## Import

```dart
import 'package:adk/adk.dart';
```

## Feature Highlight

Runnable feature-highlight sample (Google Search single agent + coordinator
multi-agent):

- `example/feature_highlight_agents.dart`

### Define a single agent

```dart
import 'package:adk/adk.dart';

class EchoModel extends BaseLlm {
  EchoModel() : super(model: 'echo');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('hello from adk'));
  }
}
```

## CLI

Global:

```bash
dart pub global activate adk
adk --help
```

Local package execution:

```bash
dart run adk --help
```

## Related Package

- Core implementation package: <https://pub.dev/packages/adk_dart>
- Repository: <https://github.com/adk-labs/adk_dart>

## License

This project is licensed under Apache 2.0. See [LICENSE](LICENSE).
