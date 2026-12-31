# Agent Development Kit (ADK) for Dart

English | [한국어](https://github.com/adk-labs/adk_dart/blob/main/README.ko.md) | [日本語](https://github.com/adk-labs/adk_dart/blob/main/README.ja.md) | [中文](https://github.com/adk-labs/adk_dart/blob/main/README.zh.md)

[![License](https://img.shields.io/badge/License-Apache_2.0-blue.svg)](https://github.com/adk-labs/adk_dart/blob/main/LICENSE)
[![pub package](https://img.shields.io/pub/v/adk_dart.svg)](https://pub.dev/packages/adk_dart)
[![Package Sync](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml/badge.svg)](https://github.com/adk-labs/adk_dart/actions/workflows/package-sync.yml)

ADK Dart is an open-source, code-first Dart framework for building and running
AI agents with modular runtime primitives, tool orchestration, and MCP
integration.

It is a Dart port of ADK concepts with a focus on practical runtime compatibility and
developer ergonomics.

---

## What's New

- **2026.12.31 (`adk-python` `v2.17.1` / `345588edf` Parity Sync)**:
  - Rolled back `16cba76fc` (`c7425267b`) and added hold-based workflow replay scheduling (`c59d01d63`), extracted web-safe `findFinishedScopeRuns` for scoped task-input selection (`827e6ed47`), and preserved `int` vs `double` distinctions in rewind state deltas (`345588edf`).
  - Refined `StreamingResponseAggregator` empty-text and non-progressive handling (`d7a90997e`, `c74616f99`), hardened `AnthropicLlm` tool ID pairing (`709e67c66`), and added shallow `LiteLlm` `extra_body` merging (`66bcdb655`).
  - Added 60s default HTTP timeouts on `VertexAiRagMemoryService` / `RestVertexAiRagClient` (`c2c919ea9`), avoided reserved `"user"` agent names in `AgentRegistry` (`878de7baf`), enforced a shared 90s fetch budget in `loadWebPage` (`0808b32e0`), normalized Windows `FileSystemEntity`/`Uri` backslashes in `resolveSandboxPath` (`ff01fdb2c`), and added 60s timeout / 120s retry-deadline `Zone` options for BigQuery metadata tools (`398cd23bf`).
- **2026.12.30 (`adk-python` `v2.17.1` / `16cba76fc` Parity Sync)**:
  - Scoped workflow replay error seals via shared `InterruptTracker`, `isUserReply`, and `ownedInterruptIds` (`16cba76fc`), filtered rewound events in `LangGraphAgent` (`964eaea3a`), resumed `State` nested container tracking after temporary non-JSON values (`955eb4549`), split digit keycap emoji in `InMemoryMemoryService` (`2a6261888`), and covered `createLocalSessionService`'s default `SqliteSessionService` (`5933e2d28`).
  - Added `file_data` URI references in `FileArtifactService` (`2cdd88730`), restricted `GcsArtifactService` listing/versions to unpadded numeric versions (`5c4dcadd2`), normalized trailing slashes in `OAuth2DiscoveryManager` (`ff720bd13`), preserved schema instance values in `OpenApiSpecParser.sanitizeSchemaTypes` (`2fa33120b`), and added `ThinkingLevel.XHIGH` in `AgentConfig.json` (`aaca760cd`).
  - Added `A2A-Extensions` merging into `A2aClientCallContext.serviceParameters` when `useLegacy: false` (`e72d560cd`), covered id-less long-running A2A calls (`58c2ecd01`), and skipped unevaluated/non-text turns in `PerTurnUserSimulatorQualityV1` (`c1ce275d9`, `d8d8dd31d`).
- **2026.12.29 (`adk-python` `v2.17.1` / `4f970a25d` Parity Sync, Dart `^3.13.0`)**:
  - Skipped `part.thought` reasoning parts and redacted exception text via `reportError` in `SlackRunner` (`a946fefa4`, `7f73f7542`), preserved existing `oauth2.refreshToken` on non-rotating refreshes (`580c24ee4`), asked compaction summaries to copy exact identifiers verbatim (`bff36c2a7`), ordered `InMemoryMemoryService` ties newest-first (`d1d06cd51`), resolved bare `models/<name>` Gemini resource names after explicit registrations in `LLMRegistry` (`e5b1391bf`), and preserved `LiteLlm` refusal text without inline tool-call parsing (`084fd508d`).
  - Raised minimum Dart SDK to `^3.13.0` across all 5 packages and examples, adopted private named initializing formals, Dart 3.13 primary constructors, and idiomatic pattern matching, modernized docs/Mermaid diagrams and agent skills, and added Shift-Left quality gates.
- **2026.12.26 (`adk-python` `v2.17.1` / `229e79b64` Parity Fixes)**:
  - Fixed `FunctionTool` argument validation under `FUNCTION_TOOL_ARG_VALIDATION` for preprocessed `DateTime`, `Duration`, `Enum`, and `Set<Enum>` values (`99cad0fc`), added snake_case `derived_struct_data`/`extractive_answers` fallbacks in `DiscoveryEngineSearchTool`, allowed whitespace around PEP 440 operators in `adk` deploy Dockerfile requirement detection, added async `headerProvider` support in `ApiRegistry` (`756776f6`), and broadened `retryIdempotentMcpCall` to retry transient `Exception`s once including idempotent session initialization in `McpSessionManager.callTool`.
- **2026.12.24 (`adk-python` `v2.17.1` Parity Sync, `636c3bc77..229e79b64`)**:
  - Guarded A2A and Interactions debug log builders behind `assert` so release/AOT builds skip formatting work (`229e79b64`, `0d7728420`), extracted `content` text from `DiscoveryEngineSearchTool` `extractiveAnswers` maps (`3cd1696fe`), reflected and parsed ISO 8601 `DateTime`/`Duration` tool arguments in `FunctionTool` (`3a4b783ab`), resolved `ApiRegistry` Google auth headers lazily per request via `asyncHeaderProvider` (`d6d9008a7`), retried idempotent MCP tool listing once on `TimeoutException` / session termination (`178714e7b`), and installed agent `requirements.txt` before copying source in `adk` deploy Dockerfiles when no local deps exist (`cf1c01c6f`).
- **2026.12.23+1 (`adk-python` `v2.17.1` Parity Sync, `62c207772..636c3bc77`)**:
  - Guarded `LlmEventSummarizer` against incomplete finish reasons and thought-only/blank summaries (`636c3bc77`), added `buildInteractionsResponseLog` logging `model_output` text in non-streaming Interactions calls (`f5bc04b6c`), fixed minimum TTL docstring examples on `VertexAiSessionService.createSession` (`08a2a4af9`), and added opt-in SSE streaming evaluation with the informational `time_to_first_response_token_v1` metric (`b970fc970`).
- **2026.12.23 (`adk-python` `v2.17.1` Parity Sync, `60566084d..62c207772`)**:
  - Added `buildInteractionsEventLog` and dropped echoed input steps on polled deferred interactions (`31ddb1ec1`, `3063223d7`), skipped task-mode `RemoteA2aAgent` release events when unwinding (`57f9620d1`), confirmed non-ASCII compaction sizing parity (`b663337d5`), converted `nullable` fields in exported MCP JSON schemas (`62c207772`), covered empty-string Basic auth precedence (`03ff9b670`), and bounded debug trace/span retention in `adk` CLI `ApiServerSpanExporter` / `InMemoryExporter` (`0b7a796d2`).
- **2026.12.22+1 (Patch Release, `bda511dc`)**:
  - Requested the `https://www.googleapis.com/auth/cloud-platform` scope in `AgentRegistry` default Google access-token resolution (`adk-python` `60566084d`) and preserved upgraded `JudgeModelOptions` carrying live `BaseLlm` instances in direct `LlmAsJudge<BaseCriterion>` subclasses (`62f149ef2`).
- **2026.12.22 (`adk-python` `v2.17.1` Parity Sync, `cabb13699..ab5c9ec5f`)**:
  - Hardened parallel worker retries, transfer resume allowlist, loader response lookup, and rewound turn anchoring (`755d7e6a`); forwarded Claude `httpOptions` (`headers`, `timeout`, `extraBody`) and coalesced Interactions API text deltas per step (`d61fff7d`); added web-safe `ToolOutputClippingPlugin` (`c8a38ed3`); and ported 9 evaluation/CLI eval fixes including live `BaseLlm` judge models, pinned-session artifact copying, exact `passAtK`, CJK Ext B & variation-selector tokenization, session replay queueing, and thought filtering (`732007cf`).
- **2026.12.21 (`adk-python` `v2.17.1` Parity Sync, `0a39bd4e6..cabb13699`)**:
  - Hardened `InMemoryMemoryService` to keep rewound events and invocations out when older session snapshots are ingested (`03ffd0692`), routed all flow model reads through `resolveModelAsync` with a per-step `LlmRequest` `StepModelCache` (`14d5a38f1`, `cabb13699`), and fixed SQLite test temp path + `.pubignore` `/var/` exclusion.
- **2026.12.20 (Real MongoDB Driver Integration, `mongo_dart: ^0.10.10`)**:
  - Wired a real lazy `mongo_dart` wire-protocol driver as the default backend for `MongoDbSessionService`, `MongoDbMemoryService`, `getMongoClient()`, `MongoDbToolset`, and CLI `ServiceRegistry` (`mongodb://` & `mongodb+srv://`, including multi-host replica sets and automatic `authSource=admin`), while keeping web builds isolated via conditional stub imports and verifying live CRUD, TTL indexes, and SCRAM-SHA-256 auth against Docker `mongo:7`.
- **2026.12.19 (`adk-python` `v2.17.1` Parity Sync, `a6a10be53..0a39bd4e6`)**:
  - Closes past-week Dec 11–18 audit gaps (`6048a58b`) and ports Dec 19 upstream updates: Apigee reasoning/cached token usage, LiteLLM OpenAI HTTP PDF `file_uri`, `ReflectAndRetryModelPlugin` streamed partial skip, `RemoteA2aAgent` shared resolution across clones, OpenAPI server URL variable defaults, multi-turn shared tool response splitting, workflow string `result` JSON text preservation, parallel scalar state write ordering, rewind artifact `customMetadata`, config module denylist (`pydantic`, `fastapi`, private segments), monotonic `SqliteSessionService` `update_time` & snapshot read transactions, and SQLite span links (`PRAGMA user_version = 4`).
- **2026.12.18 (`adk-python` `v2.17.1` Parity Sync, `c5571403a..a6a10be53`)**:
  - **Models, Schemas & Streaming**: Classified unversioned Gemini aliases as current models (`isGeminiMajorOrNewer`), normalized Anthropic inline media MIME types, injected `x-litellm-session-id` for proxied LiteLLM calls, propagated `urlContextMetadata` across `LlmResponse`/`Event`/persistence, clamped LiteLLM reasoning tokens, preserved nullable JSON schemas (`lowercaseSchemaTypes`), renumbered duplicate FC IDs, and added DeepSeek-V3.1 inline tool call parsing.
  - **Agents, Flows, Runners & Workflow**: Answered failed `TaskAgentTool` delegations with error payloads, validated `temp:_adk_grounding_metadata` after parallel tool calls, filtered tool sub-branch events from compaction summaries, defaulted `rerunOnResume` for transferred `RemoteA2aAgent`, triggered `onRunErrorCallback` for setup failures, superseded parent state deltas on child writes, and emitted events for action-only agent callbacks.
  - **Sessions & Artifacts**: Rejected hierarchical name collisions & pruned empty dirs in `FsspecArtifactService`, rejected Windows trailing dots/spaces & reserved device names in `FileArtifactService`, and batched `NetworkDatabaseSessionService.appendEvents` in one transaction.
  - **Tools, MCP, Auth, Plugins & CLI**: Added `SessionContext.runGuarded` crash guards, `LoadMcpResourceTool.checkRequireConfirmation`, shared camelCase & HITL credential redaction, non-interactive OAuth2 `client_credentials` exchange in `ToolAuthHandler`, `computeProjectId` enforcement in `askDataInsights`, and `--api_key` `env_vars` preservation in `adk deploy agent_engine`.
- **2026.12.17 (`adk-python` `v2.17.0` Parity Sync, `2459a46e3..c5571403a`)**:
  - **Models, Examples & Workflow**: Added `ToolDeclaration.fileSearch` and `LlmToolConfig.includeServerSideToolInvocations` (`4be4c461b`), `GeminiDecisionsClassifier.defaultModel = 'gemini-decision-2'` across Gemini API & Vertex AI (`8e6fea923`), `example_util.dart` string escaping (`24a2fcc4b`), `debug_output.dart` language formatting (`4ce0e9bb6`), and `workflow_execution_helpers.dart` resume `result` preservation (`3510ebf45`).
  - **Sessions, Memory & Artifacts**: Added `FeatureName.inMemorySessionServiceEventIdIndex` (`e8c8a136a`), preserved turns outside truncated sessions in `InMemoryMemoryService` (`6574a4fe3`), and added Windows filename validation in `FileArtifactService.saveArtifact` (`038cbc26f`).
  - **Auth, Tools & Config**: Added `AuthHandler.getAuthResponseAsync` per-session locking (`c5571403a`), OpenAPI custom method path extraction (`257e0ec69`), BQAA `askDataAgent` latency optimization (`fb1ced5bd`), Spanner `vectorStoreSimilaritySearch` (`72636a792`), enum schema parameter parsing fixes (`e5d04ec4a`), and strict web-safe `BaseTool.resolveConfigKwargs` / `fromConfig` (`cb2629cf9`).
  - **MCP Session Lifecycle**: Hardened `SessionContext.start` cancellation & `close()` guard, `McpSessionManager` detached `close()` / mTLS cleanup, and `adk_mcp` initialization epoch race guards.
- **2026.12.16 (`adk-python` `v2.16.1` Parity Sync, `80e48f7ce..2459a46e3`)**:
  - **Evaluation, Models & Transport**: Added `SessionInput.events` for pre-populated evaluation sessions (`9101195ae`), mapped `allowedFunctionNames` and `FunctionCallingConfigMode.validated` in `ApigeeLlm` (`ca937f769`), added `GeminiRestHttpTransport` request/SSE idle timeouts, and hardened Session & Memory parity across all backends.
- **2026.12.12 (`adk-python` `v2.16.1` Parity Sync, `4fcf00dab..5b3096eb3`)**:
- **2026.12.11 (`adk-python` `v2.16.1` Parity Sync, `f1017e14d..4fcf00dab`)**:
- **2026.12.9 (`adk-python` `v2.16.0` Parity Sync, `36873b39e..84e103b79`)**:
  - **Telemetry & Workflow**: Stamped `gcp.vertex.agent.invocation_id` on workflow/node OpenTelemetry spans; cleared failed attempt state (`state.route = null` and failed `completed`/`sequence` replay entries) on workflow resume.
  - **Evaluation & Models**: Added Unicode character-level fallback in `_UnicodeAwareTokenizer` for unspaced scripts (Thai/Lao/Khmer/Myanmar), tightened LLM-as-a-judge verdict parsing (`_extractLabelValue`, `parseCritique`), and hardened Gemini Interactions streaming (`InteractionsStreamState.hasParseError`) against malformed or non-object function-call arguments.
  - **GroundingPlugin, BQAA & MCP**: Added session/turn scoped facts (`FactScope`, `registerFact`, `deleteFact`, `clearFacts`) and `agentNames` filtering to `GroundingPlugin`; updated BigQuery Agent Analytics eval SQL (`content_text_summary`, paired `transfer_to_agent` `function_response`, case-insensitive schema matching, write retry hardening); restricted MCP mTLS to HTTPS URLs (`shouldUseMtlsForConnection`) and guarded `SessionContext.close({Duration? timeout})`.
- **2026.12.3 (Web/WASM, Pure-Dart Runtime & `flutter_adk` Migration)**:
  - **Web & WASM Compatibility (`adk_core.dart`)**: Replaced `dart:io` usage across `adk_core.dart`, evaluation models, telemetry, and platform helpers with conditional `_io.dart` / `_stub.dart` exports and `package:http` transport (`dart compile wasm` clean).
  - **Pure-Dart Runtime & Cloud Clients**: Migrated `adk_litertlm` to pure-Dart `litertlm_dart` (no Flutter dependency); added `HttpA2aClient` & `DefaultA2aClientFactory` (HTTP JSON-RPC 2.0 `message/send` + SSE `message/stream`, VM/Web split), `GoogleCloudSpeechRestRecognizer` (`AudioTranscriber.withGoogleCloudSpeech`), `HttpGkeApiClient` (Kubernetes ConfigMap/Job/Pod logs REST), `RestVertexAiRagClient.uploadFile` (`multipart/related`), pure-Dart GCS V4 Signed URL (`generateGcsV4SignedUrl` / `RsaPrivateKey` + IAM `signBlob` fallback), Google Maps regional Secret Manager REST + `http.Client` injection, `FunctionTool` VM conditional reflection schema inference & mixed-parameter invocation, and `adk run` / `adk web` Dart `agent.dart` execution bridge.
  - **`flutter_adk` & Packaging**: Migrated `flutter_adk` to `package:material_ui/material_ui.dart` (`^1.12.0`, Dart `^3.13.0`, Flutter `>=3.47.0`), anchored root `.pubignore` patterns, widened `mysql_client_plus` (`>=0.1.3 <0.3.0`), and updated examples/templates to Gemini 4 (`gemini-4-hydrogen`, `gemini-4-carbon`).
- **2026.12.2 (`adk-python` `30737fa45..36873b39e`)**:
  - **Code Execution & Artifacts**: Deduplicate code execution image artifact names via `_uniqueFileName` so each generated image is saved as its own artifact.
  - **Eventarc Stable Promotion**: Promoted `EventarcToolset` and `EventarcToolConfig` from experimental to `FeatureStage.stable` (`defaultOn: true`).
  - **Remote Sandbox Containment**: Added and exported `resolveSandboxPath` and enforced workspace containment checks before sandbox initialization/I/O across Daytona, E2B, OpenSandbox, and AgentEngine/VMaaS environments.
  - **Auth & OpenAPI Validation**: Added empty `credentialKey` handling in `InMemoryCredentialService` and `SessionStateCredentialService`, `jsonToAuthScheme`/`jsonToAuthCredential` helpers, and unresolved `$ref` rejection in `RestApiTool`.
- **ADK Python `2.15.1` & `adk-web` Parity**:
  - **Runtime & Models**: Added `LlmRequest.toGenerateContentBody()` for official Gemini wire-format serialization, `Event.acceptConvenienceKwargs` (`author`, `text`, `thought`, `functionCall`, `functionResponse`, `customMetadata`), `LlmAgent.rejectMisplacedGenerateContentKwargs` guard, `AuthHandler.getAuthResponseAsync` async token/state cleanup, and `FileArtifactService` exact line-ending preservation.
  - **Tools, MCP & Workflows**: Added `BaseTool.displayTitle` (surfaced via `adk:tool_display_names` metadata), `FunctionTool` enum confirmation wire values, automatic MCP session recreation on server termination, and `ReplayManager` `waitForOutput` resume guard.
  - **Evaluation & Dev UI**: Added `pass@k` (`>= 1` pass) and `pass^k` (all `k` pass) multi-run evaluation criteria, `adk generate_agent_card` CLI command, and UTF-8 `data:` URL decoding in the Web UI.
- **Domain-Scoped Sub-Entrypoint Barrels**: Added 9 selective domain entrypoints (`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry}.dart`) alongside `adk_dart.dart` and `adk_core.dart`, and modularized large internal subsystems using Dart `part` / `part of` files.
- **ADK 2.0 Workflows & Managed Agent**: Added native support for core ADK 2.0 features:
  - **v2 Workflows**: Programmatic node graph scheduling, dependencies, conditional routing, and state merging via `Workflow`, `BaseNode`, `JoinNode`, etc.
  - **Managed Agents**: Direct connection to GCP Managed Agents Interactions API via `ManagedAgent` and `RemoteMcpServer` configuration mapping.
- **MCP Protocol Core Package**: Added `packages/adk_mcp` and moved MCP
  streamable HTTP protocol handling into a dedicated package.
- **MCP Spec Hardening**: Improved MCP lifecycle and transport behavior
  (session recovery, SSE response matching by request id, cancellation
  notifications, capability-aware RPC usage).

## Key Features

- **Code-First Agent Runtime**: Build agents with `BaseAgent`, `LlmAgent`
  (`Agent` alias), and explicit invocation/session context objects.
- **Event-Driven Execution**: Run agents asynchronously with `Runner` /
  `InMemoryRunner` and stream `Event` outputs.
- **Multi-Agent Composition**: Compose agent hierarchies with `subAgents` and
  orchestrate specialized workflows.
- **Tooling Ecosystem**: Use function tools, OpenAPI tools, Google API toolsets,
  data tools (BigQuery/Bigtable/Spanner), and MCP toolsets.
- **MCP Integration**: Connect to remote MCP servers through streamable HTTP
  using `McpToolset` and `McpSessionManager` (backed by `adk_mcp`).
- **Developer CLI + Web UI**: Scaffold projects and run chat/dev server with
  the `adk` CLI (`create`, `run`, `web`, `api_server`).

## ADK Python Compatibility Status

ADK Dart is intended to behave like `adk-python` while using Dart-native
types, async streams, package structure, and platform constraints. The current
release baseline tracks `adk-python` `2.17.1`.

Status legend:

- `✅` Implemented and covered by compatibility/runtime tests.
- `⚠️` Implemented with platform, credential, or environment constraints.
- `🚧` Not fully implemented yet / planned.

| `adk-python` area | Dart status | Dart implementation surface | Notes |
| --- | --- | --- | --- |
| Package/version baseline | ✅ | `adkVersion`, package versions | `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, and `adk_litertlm` are aligned on `2026.12.31`; exported ADK baseline is `2.17.1`. |
| Agents and runner | ✅ | `BaseAgent`, `LlmAgent`/`Agent`, `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `Runner`, `InMemoryRunner` | Core invocation, live fallback, rewind, session state, callback, and transfer behavior are ported. |
| LLM flow processors | ✅ | request/response processors under `flows/llm_flows` | Covers instructions, identity, contents, compaction, context cache, code execution, output schema, tool confirmation, auth preflight, and agent transfer. |
| Workflow runtime | ✅ | `Workflow`, `BaseNode`, function/tool/LLM-agent nodes, `NodeTool` (workflow-as-tool), joins, routes, dynamic nodes, replay helpers | Python v2 workflow primitives are ported, including retry, timeout, request-input/HITL, parallel workers, replay/rehydration, START-edge routing guards, completed-task batching, strict node input-schema validation, graph serialization, and status-aware DOT output. |
| Events and content conversion | ✅ | `Event`, `EventActions`, content/part models, node path helpers | Includes structured event actions, node-path building, function/tool response conversion, and A2A metadata preservation. |
| Sessions and state | ✅ | in-memory, SQLite, database, Vertex AI session services, migration helpers | Local and remote session APIs are implemented; network/cloud backends require their normal credentials and endpoints. |
| Memory and artifacts | ✅ | in-memory memory, Vertex AI memory/RAG, in-memory/file/GCS artifacts | Built-in pure-Dart GCS V4 Signed URL (`generateGcsV4SignedUrl`, local RSA-SHA256 + IAM `signBlob`) and `RestVertexAiRagClient.uploadFile`; live cloud calls require normal credentials/endpoints. |
| Tools and toolsets | ✅ | function tools, agent tools, OpenAPI tools, Google API tools, retrieval tools, environment tools, data tools | Includes built-in Gemini tool payload compatibility for Google Search, URL Context, code execution, computer use, Google Maps, Enterprise Web Search, Vertex AI Search, and Vertex RAG. |
| MCP integration | ⚠️ | `adk_mcp`, `McpToolset`, `McpSessionManager`, `StreamableHTTPConnectionParams`, `StdioConnectionParams` | Streamable HTTP works across VM/Flutter/Web when HTTP/CORS allows it. Stdio requires local process execution and is VM-only. |
| Models/providers | ✅ | Gemini REST/live SSE, Anthropic Claude (`AnthropicLlm`), LiteLLM/OpenAI (`LiteLlm` for GPT-4o, o3-mini, Ollama, DeepSeek, Groq), Gemma, Apigee, Chat Completions, `LLMRegistry` | Universal multi-model architecture with real-time SSE token streaming across all providers. Real provider calls require API keys or local endpoint availability. |
| Auth and credentials | ✅ | auth schemes, credential manager/service, OAuth2 exchanger/refresher, service-account hooks | Ported for tool auth, auth response persistence, OAuth discovery, token exchange/refresh, and session-state credential storage. |
| Evaluation and simulation | ✅ | eval managers/services, metric evaluators, LLM-as-judge, user simulators | Local/GCS eval-set managers, trajectory/final-response/rubric/safety metrics, and simulator-driven generation are implemented. |
| Plugins and telemetry | ✅ | plugin manager, debug/global/reflection/save-artifact plugins, OpenTelemetry/SQLite/cloud telemetry | SQLite trace persistence, metrics instrumentation, auto tracing, and plugin lifecycle hooks are implemented. |
| CLI, dev server, and deploy | ✅ | `adk create/run/web/api_server/deploy/eval/eval_set/conformance/migrate` | Behavior is ported for Dart CLI usage. Some command output formatting can differ from Python because the implementation is Dart-native. |
| A2A protocol | ✅ | A2A converters, executor, agent card, `HttpA2aClient`, JSON-RPC/REST task routes, `RemoteA2aAgent` | Built-in pure-Dart `HttpA2aClient` (`message/send`, SSE `message/stream`, VM & Web), streaming, task resume/cancel/resubscribe, push notification config, and persistent push callback retry queue. |
| Code execution | ⚠️ | `BuiltInCodeExecutor`, `UnsafeLocalCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`, `CloudRunSandboxCodeExecutor`, `AgentEngineSandboxCodeExecutor`, `VertexAiCodeExecutor` | LLM flow (`code_execution.dart`) + local (Python/Dart/Node/shell), Docker, GKE (`HttpGkeApiClient`), Cloud Run sandbox, and Gemini built-in execution work out of the box; `AgentEngineSandboxCodeExecutor` and deprecated `VertexAiCodeExecutor` take an injected client; live execution depends on runtime/cloud availability. |
| Data/cloud integrations | ⚠️ | BigQuery, Bigtable, Spanner, Pub/Sub, Secret Manager, Agent Registry, Skill Registry, Slack, Toolbox | Runtime clients and facades are implemented (including regional Secret Manager REST); live behavior depends on cloud credentials, service enablement, and environment configuration. |
| Skills | ✅ | `Skill`, `SkillToolset`, local/in-memory/GCS skill sources, skill prompt formatting | Inline and directory-backed skills are implemented. Filesystem-backed loading is not available on Flutter Web. |
| Flutter/Web-safe API & UI Kit | ✅ | `adk_core`, `flutter_adk` (`material_ui`), 40+ Turnkey M3 Widgets, 7 Reactive Controllers, `AdkTheme`, WASM Support | Fully Web/WASM compiled (`flutter build web --wasm` clean). Migrated to `package:material_ui` (`^1.12.0`); features `AdkChatView`, `AdkDevStudioView`, `AdkAgentManagementView`, `AdkSplitPaneView`, 7 controllers, and SSE streaming. |
| OpenAPI external refs | ✅ | `OpenApiSpecParser`, `externalDocuments`, multi-file schema resolver | Supports local pointers, relative file imports (`./`, `../`), and remote HTTP/HTTPS `$ref` resolution with deep caching and circular ref prevention. |
| Spanner PostgreSQL ANN | ✅ | `spanner.approx_cosine_distance`, `approx_euclidean_distance`, `approx_dot_product` | Approximate Nearest Neighbor vector search queries supported for Spanner PostgreSQL dialect via JSONB options. |
| Speech transcription bootstrap | ✅ | `AudioTranscriber`, `GoogleCloudSpeechRestRecognizer` | Built-in pure-Dart Google Cloud Speech REST recognizer (`AudioTranscriber.withGoogleCloudSpeech`) plus custom recognizer registration hook. |
| Python sample tree coverage | 🚧 | examples, `flutter_adk/example`, docs/worklog | Runtime behavior is prioritized first. Representative Dart/Flutter examples exist, but the full Python sample tree is not mirrored one-for-one yet. |

## Ecosystem Architecture & Package Guide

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

| If you are... | Use this package | Role & Key Value |
| :--- | :--- | :--- |
| Running CLI commands in terminal (`adk create`, `adk run`, `adk web`) or building server agents | [`adk`](https://pub.dev/packages/adk) | Official CLI toolchain executable and unified entrypoint for Dart VM. |
| Building Dart backend, cloud, or VM agents with core SDK primitives | [`adk_dart`](https://pub.dev/packages/adk_dart) | Core SDK runtime library providing the fundamental agent, runner, and workflow engine. |
| Building a Flutter client app (Mobile, Desktop, Web, WASM) | [`flutter_adk`](https://pub.dev/packages/flutter_adk) | Full UI Kit with 43+ turnkey widgets, 7 reactive controllers, `AdkTheme` & `AdkCardStyle`, and WASM support. |
| Integrating Model Context Protocol (MCP) clients / servers | [`adk_mcp`](https://pub.dev/packages/adk_mcp) | Standalone MCP client/server protocol transport package. |
| Running on-device LLM acceleration on edge devices | [`adk_litertlm`](https://pub.dev/packages/adk_litertlm) | On-device LiteRT / Gemini Nano accelerator integration. |

Quick rule:

- Use `adk` when activating the global CLI tool (`dart pub global activate adk`) or building server agents.
- Use `adk_dart` when depending directly on low-level SDK primitives.
- Use `flutter_adk` for Flutter apps (Android/iOS/Web/macOS/Windows/Linux).

## Platform Capabilities, Limitations & Environment Constraints

| Feature Area | Dart VM (Server/CLI/Desktop) | Flutter Mobile (iOS/Android) | Flutter Web / WASM | Notes & Requirements |
| :--- | :---: | :---: | :---: | :--- |
| **Multi-Agent Runtime & Workflows** | ✅ Full | ✅ Full | ✅ Full | Core orchestration, DAG graphs, HITL, parallel/loop agents run everywhere. |
| **Multi-LLM & SSE Streaming** | ✅ Full | ✅ Full | ✅ Full | Gemini, Claude, OpenAI, Ollama, Groq chunk-by-chunk real-time streaming. |
| **OpenAPI Spec & External `$ref`** | ✅ Full | ✅ Full | ✅ Full | Inlined, relative files, and remote HTTP/HTTPS schemas with deep caching. |
| **Built-in Code Execution** | ✅ Full | ✅ Full | ✅ Full | Executes in Gemini cloud sandbox; zero local infrastructure needed. |
| **Local Code Execution (`UnsafeLocal`)**| ✅ Full | ⚠️ Limited | ❌ Sandbox | Runs Dart, Python, Node, Shell via subprocess. Browser security forbids OS process spawning. |
| **Container / GKE / Cloud Run Sandbox** | ⚠️ Config | ⚠️ Config | ⚠️ Config | Requires host Docker daemon, Kubernetes cluster, or GCP credentials/IAM. |
| **MCP Integration (Streamable HTTP)** | ✅ Full | ✅ Full | ✅ Full | Standard JSON-RPC over HTTP/SSE works everywhere (subject to CORS on Web). |
| **MCP Integration (Stdio Process)** | ✅ Full | ❌ OS Process | ❌ Sandbox | Spawns local CLI MCP servers via `dart:io` pipes (VM/Desktop only). |
| **GCP Enterprise Data (Spanner/BQ/etc.)**| ⚠️ Auth | ⚠️ Auth | ⚠️ Auth | Full client API implemented; requires valid Service Account / ADC credentials. |
| **Voice & Speech-to-Text (STT/TTS)** | 🔌 Delegate | 🔌 Delegate | 🔌 Delegate | Reactive state & waveforms ready; inject device STT (`speech_to_text`, Web Speech API) via 1st-class delegate hooks. |

## Design Philosophy

- `adk_dart` is the Python-compatible runtime core package.
  It preserves ADK SDK concepts and prioritizes broad feature implementation on
  Dart VM execution paths.
- `adk` is an ergonomics facade.
  It does not implement a separate runtime and simply re-exports `adk_dart`
  under a shorter package name.
- `flutter_adk` is the Flutter multi-platform layer.
  It intentionally exposes a web-safe subset (`adk_core`) so one Flutter code
  path can target Android/iOS/Web/Linux/macOS/Windows with consistent behavior.

Terminology note:

- In this repository, `VM/CLI` means Dart VM processes (CLI tools, server
  processes, tests, and non-Flutter desktop Dart apps).
- For Flutter desktop UI apps, prefer `flutter_adk` as the default integration
  package.

## Package Links

- [adk_dart](https://pub.dev/packages/adk_dart): Core ADK Dart runtime package
  with the full VM/CLI-focused API surface.
- [adk](https://pub.dev/packages/adk): Short-name facade package that
  re-exports `adk_dart` for import ergonomics.
- [flutter_adk](https://pub.dev/packages/flutter_adk): Flutter-focused package
  that exposes the web-safe ADK surface for multi-platform Flutter apps.

## Platform Support Matrix (Current)

Status legend:

- `Y` Supported
- `Partial` Partially supported / environment dependent
- `N` Not supported

| Feature / Surface | Dart VM / CLI | Flutter (Android/iOS/Linux/macOS/Windows) | Flutter Web | Notes |
| --- | --- | --- | --- | --- |
| Full API surface via `package:adk_dart/adk_dart.dart` | Y | Partial | N | Full surface includes `dart:io`, `dart:ffi`, and `dart:mirrors` paths, so Web cannot use this entrypoint directly. |
| Web-safe API surface via `package:adk_dart/adk_core.dart` | Y | Y | Y | `adk_core` intentionally excludes IO/FFI/mirrors-only APIs. |
| Agent runtime (`Agent`, `Runner`, workflows) via `adk_core` | Y | Y | Y | In-memory orchestration path is cross-platform. |
| MCP over Streamable HTTP (`StreamableHTTPConnectionParams`) | Y | Y | Y | Works where HTTP is available (Web may need CORS-compatible MCP server config). |
| MCP over stdio (`StdioConnectionParams`) | Y | Partial | N | Requires local process execution via `dart:io` `Process`; unavailable on Web. |
| Skills with inline `Skill` + `SkillToolset` | Y | Y | Y | Inline skill definitions are web-safe. |
| Directory-based skill loading (`loadSkillFromDir`) | Y | Partial | N | Uses filesystem APIs; Web path throws `UnsupportedError`. |
| CLI (`adk create/run/web/api_server/deploy`) | Y | N | N | CLI is VM/terminal-only. |
| Dev web server + A2A serving endpoints | Y | N | N | Server hosting path is VM/runtime process oriented. |
| DB/file-backed services (sqlite/postgres/mysql sessions, file artifacts) | Y | Partial | N | Relies on IO/network/file primitives; Flutter runtime support depends on host/platform policies. |

## Feature Support Matrix (Current)

This matrix is rebuilt from a fresh source audit plus targeted runtime tests
(`dev_web_server`, `cli_adk_web_server`, `mcp_http`, `mcp_tooling`,
`session_persistence`) rather than legacy compatibility notes.

Status legend:

- `Y` Supported
- `Partial` Partial / integration required
- `N` Not supported yet

### Supported / Working

| Area | Feature | Status | Notes |
| --- | --- | --- | --- |
| Core runtime | Agent execution (`Runner`, `InMemoryRunner`) | Y | Event-driven run / rewind / live paths are implemented and tested. |
| Sessions | `memory://`, local sqlite, `postgresql://`, `mysql://` session persistence | Y | SQLite(local FFI) + network backends are wired through `DatabaseSessionService`; live Postgres/MySQL roundtrip tests are included (env-gated). |
| Artifacts | `memory://` and local file artifacts | Y | Artifact CRUD/version APIs are wired through web + runner flows. |
| MCP | Streamable HTTP + stdio tool/resource/prompt flows | Y | `adk_mcp` + `McpSessionManager` cover initialize/call/pagination/notifications. |
| CLI | `create`, `run`, `web`, `api_server`, `deploy` | Y | Parsed and executed through `lib/src/dev/cli.dart`; `deploy` supports dry-run and real command execution path. |
| CLI run | `--save_session`, `--resume`, `--replay`, `--message` | Y | Session snapshot import/export and replay paths are implemented. |
| Web server | `/dev-ui` static hosting and config endpoint | Y | Bundled UI serving and SPA fallback are implemented. |
| Web server | `/health`, `/version`, `/list-apps`, `/run`, `/run_sse`, `/run_live` | Y | Core dev runtime API works and is covered by web tests. |
| Web server | Python-style session/memory/artifact routes | Y | `/apps/{app}/users/{user}/sessions...` CRUD and artifact routes are implemented. |
| Web server | Debug/Eval/Trace route families | Y | Includes `/debug/trace/*`, `/apps/{app}/metrics-info`, `/apps/{app}/eval-*`, and event graph endpoints. |
| Web options | `allow_origins`, `url_prefix`, `reload`, `reload_agents`, logo, telemetry flags | Y | Options are parsed and propagated into runtime/web context. |
| A2A | Agent card endpoints (`/.well-known/agent.json`, `/a2a/<app>/.well-known/agent.json`) | Y | Agent card generation/serving works when `--a2a` is enabled. |
| A2A | RPC routes (`message/send`, `message/stream`, `tasks/get`, `tasks/cancel`, `tasks/resubscribe`, push config set/get) | Y | JSON-RPC + REST-style task routes are implemented and tested. |
| A2A | Push callback delivery reliability | Y | Push notifications use persistent SQLite queue + retry/backoff + startup/background draining. |
| Extra plugins | Dynamic plugin loading via class specs | Y | Supports built-ins, registered factories, `package:...:Class`, absolute file specs, and dotted class paths. |
| Telemetry | `SqliteSpanExporter` physical sqlite persistence | Y | Spans are persisted in real sqlite tables and are queryable via debug trace endpoints. |
| Tools runtime | Unified bootstrap registration API | Y | `configureToolRuntimeBootstrap(...)` / `resetToolRuntimeBootstrap(...)` provide one-place wiring for BigQuery/Bigtable/Spanner/Toolbox/audio adapters. |

### Partial / Not Yet Supported

| Area | Feature | Status | Notes |
| --- | --- | --- | --- |
| Sessions | `mysql://` TLS/SSL transport options | Y | Uses `mysql_client_plus`; supports TLS flags (`secure`/`ssl`/`tls`, `sslmode=require`), CA file (`ssl_ca_file`), client cert/key (`ssl_cert_file` + `ssl_key_file`), optional verify toggle (`ssl_verify=false`), and auto secure-retry for auth plugins that require TLS (unless explicitly disabled). |
| Sessions | `VertexAiSessionService` remote persistence compatibility | Y | Service uses Vertex Session API client paths (`create/get/list/delete`, events append/list) with HTTP transport. |
| Artifacts | `gs://` default artifact backend | Y | `GcsArtifactService` now includes built-in live HTTP/auth providers; custom providers remain optional. |
| Tools runtime | BigQuery default client | Y | Bundled REST client is available by default (token required via credentials/env/gcloud ADC). |
| Tools runtime | Bigtable default clients | Y | Bundled REST admin/data clients are available by default (token required via credentials/env/gcloud ADC). |
| Tools runtime | Spanner default client | Y | Bundled REST client is available by default (token required via credentials/env/gcloud ADC). |
| Tools runtime | Spanner embedder runtime | Y | Built-in Vertex AI embedding runtime is available (project/location + token required); custom embedder injection remains optional. |
| Tools runtime | BigQuery Data Insights default provider | Y | Built-in HTTP stream provider is available; injection is optional for customization/tests. |
| Tools runtime | Discovery Engine search without handler | Y | Uses built-in Discovery Engine API HTTP path when `searchHandler` is not provided. |
| Tools runtime | Toolbox integration without delegate | Y | Built-in native toolbox HTTP delegate is available (`/api/toolset/*`, `/api/tool/*/invoke`); custom delegate registration is still supported. |
| Secrets | Secret Manager access without fetcher | Y | Built-in Secret Manager HTTP fetcher is available; injection is optional. |
| Audio | Speech transcription runtime bootstrap | Partial | Recognizer is still required, but can now be provided per instance or globally via `AudioTranscriber.registerDefaultRecognizer(...)`. |
| OpenAPI | External multi-file `$ref` resolution | Y | Supports local pointers, relative file imports (`./`, `../`), and remote HTTP/HTTPS `$ref` resolution with deep caching and circular ref prevention. |
| Spanner | PostgreSQL vector/ANN support | Y | Supports `spanner.approx_cosine_distance`, `approx_euclidean_distance`, and `approx_dot_product` for Spanner PostgreSQL dialect via JSONB options. |

## Installation

### Stable Release (Recommended)

```bash
dart pub add adk_dart
```

Or add to your `pubspec.yaml`:

```yaml
dependencies:
  adk_dart: ^2026.12.31
  # Or use the unified facade + CLI package:
  # adk: ^2026.12.31
```

If you prefer a shorter import path, use the facade package:

```bash
dart pub add adk
```

### Development Version

Use a git dependency in your `pubspec.yaml`:

```yaml
dependencies:
  adk_dart:
    git:
      url: https://github.com/adk-labs/adk_dart.git
      ref: main
```

Then:

```bash
dart pub get
```

## Gemini API Key Setup

ADK Dart recommends the following primary environment variable name:

- `GOOGLE_API_KEY` (recommended)

ADK Dart also accepts `GEMINI_API_KEY` as a compatibility alias.

### Option A: Gemini API mode (default)

Create a `.env` file (or export env vars in your shell):

```env
GOOGLE_GENAI_USE_VERTEXAI=0
GOOGLE_API_KEY=your_google_api_key
# Optional alias (if both are set, GEMINI_API_KEY is used first):
# GEMINI_API_KEY=your_google_api_key
```

### Option B: Vertex AI mode

```env
GOOGLE_GENAI_USE_VERTEXAI=1
GOOGLE_CLOUD_PROJECT=your-gcp-project-id
GOOGLE_CLOUD_LOCATION=us-central1
GOOGLE_API_KEY=your_google_api_key
```

Notes:

- `adk create ...` generates `.env` with `GOOGLE_API_KEY="YOUR_API_KEY"` by
  default.
- `adk` CLI loads `.env` automatically unless
  `ADK_DISABLE_LOAD_DOTENV=1` (or `true`) is set.

## Quick Start

Set `GOOGLE_API_KEY` (or `GEMINI_API_KEY`) in your environment or `.env` file, then run any of the examples below.

### 1. Basic Gemini Agent (`Agent` + `InMemoryRunner`)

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

### 2. Agent with a Custom Tool (`FunctionTool`)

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

### 3. Real-Time SSE Streaming (`RunConfig` + `StreamingMode.sse`)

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

### 4. Multi-Agent Pipeline (`SequentialAgent` + Session State)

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

### 5. Connecting an MCP Server (`McpToolset`)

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

ADK Dart includes MCP support and now ships protocol primitives as a dedicated
package:

- `packages/adk_mcp`: MCP transport/lifecycle core for Dart
- `adk_dart` MCP layer: ADK tool/runtime integration (`McpToolset`,
  `McpSessionManager`, `LoadMcpResourceTool`, `McpInstructionProvider`)

For most users, importing `package:adk_dart/adk_dart.dart` is sufficient.

## AI Coding Agent Skills (Antigravity, Claude Code, Codex, Gemini CLI)

This repository includes official agent instructions ([`AGENTS.md`](https://github.com/adk-labs/adk_dart/blob/main/AGENTS.md), [`CLAUDE.md`](https://github.com/adk-labs/adk_dart/blob/main/CLAUDE.md), [`GEMINI.md`](https://github.com/adk-labs/adk_dart/blob/main/GEMINI.md)) and modular skills under [`.agents/skills/`](https://github.com/adk-labs/adk_dart/tree/main/.agents/skills) (also linked at `.claude/skills/`) so AI coding assistants can build and debug ADK Dart & Flutter apps accurately out of the box:

| Skill | Path | Purpose |
| --- | --- | --- |
| **`adk-dart-setup`** | [`.agents/skills/adk-dart-setup/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/.agents/skills/adk-dart-setup/SKILL.md) | Package & barrel selection (`adk`, `adk_dart`, `flutter_adk`), API key / Vertex AI setup, and `adk` CLI commands. |
| **`adk-dart-agent-builder`** | [`.agents/skills/adk-dart-agent-builder/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/.agents/skills/adk-dart-agent-builder/SKILL.md) | Building `LlmAgent`, `FunctionTool` / `BaseTool` / `McpToolset`, ADK 2.0 `Workflow` DAGs, multi-agent systems, sessions/state, callbacks/plugins, and `pass@k` / `pass^k` evaluations. |
| **`flutter-adk-ui-builder`** | [`.agents/skills/flutter-adk-ui-builder/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/.agents/skills/flutter-adk-ui-builder/SKILL.md) | Building Flutter chat/studio UIs (`AdkChatView`, `AdkDevStudioView`), 7 controllers, specialized tool/eval cards, `AdkTheme` & `AdkCardStyle`, and `AdkStorageSessionService`. |
| **`adk-dart-architecture`** | [`.agents/skills/adk-dart-architecture/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/.agents/skills/adk-dart-architecture/SKILL.md) | Runtime architecture, Web-safe (`adk_core.dart`) vs VM (`adk_dart.dart`) boundaries, and `adk-python` / `adk-web` parity conventions. |
| **`adk-dart-debug`** | [`.agents/skills/adk-dart-debug/SKILL.md`](https://github.com/adk-labs/adk_dart/blob/main/.agents/skills/adk-dart-debug/SKILL.md) | Diagnosing and fixing agent/workflow issues via `Event` stream inspection, `DebugLoggingPlugin`, and `adk web` trace/run endpoints. |

## Documentation

- Repository: <https://github.com/adk-labs/adk_dart>
- API surface entrypoint: [`lib/adk_dart.dart`](https://github.com/adk-labs/adk_dart/blob/main/lib/adk_dart.dart)
- Documentation index: [`docs/README.md`](https://github.com/adk-labs/adk_dart/blob/main/docs/README.md)
- Work-unit logs: [`docs/worklog/`](https://github.com/adk-labs/adk_dart/tree/main/docs/worklog)
- Reference knowledge: [`docs/knowledge/`](https://github.com/adk-labs/adk_dart/tree/main/docs/knowledge)
- Python compatibility status tracker: `docs/python_parity_status.md` (workspace tracker)
- Python-to-Dart implementation manifest: `docs/python_to_dart_parity_manifest.md` (workspace tracker)

## Feature Highlight

Runnable examples and 20+ sample projects:

- [`example/example.dart`](https://github.com/adk-labs/adk_dart/blob/main/example/example.dart)
- [`examples/README.md`](https://github.com/adk-labs/adk_dart/blob/main/examples/README.md)

### Define a single agent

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

### Define a multi-agent system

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

  // Use coordinator with Runner / InMemoryRunner.
  print(coordinator.name);
}
```

### Development CLI and Web UI

```bash
dart pub global activate adk
adk create my_agent
cd my_agent
adk run .
adk web --port 8000 .
```

`adk web` starts a local development server and UI at
`http://127.0.0.1:8000`.

## Test

```bash
dart test
dart analyze
```

## Contributing

Issues and pull requests are welcome:

- Issues: <https://github.com/adk-labs/adk_dart/issues>
- Repository: <https://github.com/adk-labs/adk_dart>

## License

This project is licensed under Apache 2.0. See [LICENSE](https://github.com/adk-labs/adk_dart/blob/main/LICENSE).
