# Changelog

## 2027.1.2+1

- Aligned with `adk_dart: ^2027.1.2` (`2027.1.2+1` release sync) and `adk_mcp: ^2027.1.2`.
- Completed `adk-web` wire-protocol parity (`/dev/apps/{app}/build_graph` JSON, trace `logs`, `/run_live` optional `app_name` & HTTP 400 guard, camelCase eval responses, integer `EvalStatus`), CLI `eval`/`eval_set`/`test` wiring, `ServiceRegistry` `sqlite` memory & task stores, Dart Dockerfile auto-detection, and symmetric null-stripping in conformance replay validation.

## 2027.1.2

- Synced with `adk_dart: ^2027.1.2` and `adk_mcp: ^2027.1.2` (`adk-python` `345588edf..22d9bd699` / `v2.17.1`; `adk-web` `33b24b4`).
- Added `ServiceRegistry` regression tests verifying `sqlite://` URIs preserve `?mode=ro` read-only mode and decode percent-encoded paths (including spaces and `#`, with and without query options) (`22d9bd699`).

## 2026.12.31

- Synced with `adk_dart: ^2026.12.31` and `adk_mcp: ^2026.12.31` (`adk-python` `16cba76fc..345588edf` / `v2.17.1`; `adk-web` `33b24b4`).

## 2026.12.30

- Synced with `adk_dart: ^2026.12.30` and `adk_mcp: ^2026.12.30` (`adk-python` `4f970a25d..16cba76fc` / `v2.17.1`; `adk-web` `33b24b4`).
- Added unit test confirming `createLocalSessionService` defaults to shared `SqliteSessionService` when `perAgent` is omitted (`5933e2d28` / `4c0ae842`).

## 2026.12.29

- Synced with `adk_dart: ^2026.12.29` and `adk_mcp: ^2026.12.29` (`adk-python` `229e79b64..4f970a25d` / `v2.17.1`; `adk-web` `33b24b4`).
- Raised minimum Dart SDK constraint to `^3.13.0` (`9a29b94f`) and adopted Dart 3.13 private named initializing formals (`093a7269`).
- Fixed stale `adkPackageVersion` in `packages/adk/lib/src/version.dart` (`2026.12.9` -> `2026.12.26`, `a11f7493`).
- Refactored Dev Web Server HTTP route dispatch (`web_server.dart`, `web_server_eval_and_a2a_routes.dart`) to Dart 3 list/record pattern matching and `switch` expressions (`7483b0e4`).
- Migrated conformance data models (`lib/src/cli/conformance/test_case.dart`) to Dart 3.13 primary constructors (`9f39fbbc`).

## 2026.12.26

- Synced with `adk_dart: ^2026.12.26` and `adk_mcp: ^2026.12.26` (`adk-python` `229e79b64` / `v2.17.1`; `adk-web` `33b24b4`).
- Allowed optional whitespace around PEP 440 version comparison operators in `_dockerfile_template.dart`'s `_normalRequirementPattern` so requirements like `requests == 2.31.0` preserve Docker layer caching (`99cad0fc`).

## 2026.12.24

- Synced with `adk_dart: ^2026.12.24` and `adk_mcp: ^2026.12.24` (`adk-python` `636c3bc77..229e79b64` / `v2.17.1`; `adk-web` `33b24b4`).
- Updated deploy Dockerfile templates, `cli_deploy.dart`, and `_docker_deployer.dart` to copy and install `requirements.txt` before copying agent source when no local path/archive/option dependencies are present (`cf1c01c6f` / `d7b6b382`).

## 2026.12.23+1

- Synced with `adk_dart: ^2026.12.23+1` and `adk_mcp: ^2026.12.23+1` (`adk-python` `62c207772..636c3bc77` / `v2.17.1`; `adk-web` `33b24b460`).
- Formatted `time_to_first_response_token_v1` in seconds in `formatSummaryMetricLine` and forwarded `enableSseStreaming` from `EvalConfig` to `InferenceConfig` in CLI eval (`b970fc970` / `bf636c72`).

## 2026.12.23

- Synced with `adk_dart: ^2026.12.23` and `adk_mcp: ^2026.12.23` (`adk-python` `60566084d..62c207772` / `v2.17.1`; `adk-web` `33b24b460`).
- Bounded debug trace and span retention in `ApiServerSpanExporter` (`512` events) and `InMemoryExporter` (`4096` spans / `512` sessions, including `gen_ai.conversation.id`) (`0b7a796d2` / `61c9729f`).

## 2026.12.22+1

- Synced with `adk_dart: ^2026.12.22+1` (`adk-python` `60566084d`, `62f149ef2` / `bda511dc`).

## 2026.12.22

- Synced with `adk_dart: ^2026.12.22` and `adk_mcp: ^2026.12.22` (`adk-python` `cabb13699..ab5c9ec5f` / `v2.17.1`; `adk-web` `33b24b4`).
- Updated CLI `convertContentToText` to omit model thought parts using `extractTextFromContent` (`34533f60c`).

## 2026.12.21

- Synced with `adk_dart: ^2026.12.21` and `adk_mcp: ^2026.12.21` (`adk-python` `0a39bd4e6..cabb13699` / `v2.17.1`; `adk-web` `33b24b4`).

## 2026.12.20

- Synced with `adk_dart: ^2026.12.20` and `adk_mcp: ^2026.12.20` (`adkVersion` `'2.17.1'`).
- Registered `mongodb://` and `mongodb+srv://` schemes for session and memory services in CLI `ServiceRegistry` (backed by real `mongo_dart` driver in `adk_dart`), and updated `_uriScheme` to handle multi-host replica set URIs cleanly.

## 2026.12.19

- Synced with `adk_dart: ^2026.12.19` and `adk_mcp: ^2026.12.19` (`adk-python` `a6a10be53..0a39bd4e6` / `v2.17.1`; `adk-web` `33b24b4`).
- Updated CLI `schemaExpectsText` to compare `'string'`/`'null'` case-insensitively and flatten list-typed `type` fields in `anyOf`/`oneOf`.

## 2026.12.18

- Synced with `adk_dart: ^2026.12.18` and `adk_mcp: ^2026.12.18` (`adk-python` `c5571403a..a6a10be53` / `v2.17.1`; `adk-web` `v1.0.8` / `4b7d115`).
- Preserved agent platform config `env_vars` and rejected non-object `env_vars` when `--api_key` or `--otel_to_cloud` is set in `adk deploy agent_engine`.

## 2026.12.17

- Synced with `adk_dart: ^2026.12.17` and `adk_mcp: ^2026.12.17` (`adk-python` `2459a46e3..c5571403a` / `v2.17.0`; `adk-web` `v1.0.8` / `4b7d115`).

## 2026.12.16

- Synced with `adk_dart: ^2026.12.16` and `adk_mcp: ^2026.12.16` (`adk-python` `80e48f7ce..2459a46e3` / `v2.16.1`; `adk-web` `v1.0.8` / `4b7d115`).
- Added `A2aInvalidParamsError` (`-32602`) mapping in A2A HTTP routes and `rationale` output in `prettyPrintEvalResult`.

## 2026.12.15

- Synced with `adk_dart: ^2026.12.15` and `adk_mcp: ^2026.12.15` (`adk-python` `9101195ae..80e48f7ce` / `v2.16.1`; `adk-web` `v1.0.8` / `4b7d115`).
- Includes `App` support in `AdkAgentMcpServer`/`buildMcpRunner`, `EvaluationGenerator` `App.unvalidated` & streamed generation counting, abort parallel-tool preservation & buffered session flush, `useAsOutput` successor propagation, HTTP 529 retry/fallback, Firestore/Memory/Artifact hardening, and BigQuery `popAgentSpan` unwinding.

## 2026.12.14

- Synced with `adk_dart: ^2026.12.14` and `adk_mcp: ^2026.12.14` (`adk-python` `5b3096eb3..9101195ae` / `v2.16.1`; `adk-web` `v1.0.8` / `4b7d115`).
- Includes `SessionInput.events` evaluation seeding, `ApigeeLlm` `allowedFunctionNames`/`VALIDATED` `tool_choice` mapping, `GeminiRestHttpTransport` request/SSE idle timeouts, and full Session & Memory parity hardening.

## 2026.12.12

- Synced with `adk_dart: ^2026.12.12` and `adk_mcp: ^2026.12.12` (`adk-python` `4fcf00dab..5b3096eb3` / `v2.16.1`; `adk-web` `v1.0.8` / `4b7d115`).
- Added optional `ADK_API_TOKEN` Bearer authentication middleware across `AdkWebServer` / `AdkApiServer` (HTTP 401 + `WWW-Authenticate`, WebSocket close `1008`, public `/health` & `/version` bypass, `OPTIONS` preflight, and conditional trigger route exemption).
- Preserved config `env_vars` when `--otel_to_cloud` is enabled in `deployToAgentEngine` and emitted `--otel_to_cloud` in `toAgentEngine`.

## 2026.12.11

- Synced with `adk_dart: ^2026.12.11` and `adk_mcp: ^2026.12.11` (`adk-python` `f1017e14d..4fcf00dab` / `v2.16.1`; `adk-web` `v1.0.8` / `4b7d115`).
- Updated `adkPackageVersion` to `'2026.12.11'` and `adkVersion` to `'2.16.1'`.

## 2026.12.9

- Synced with `adk_dart: ^2026.12.9` and `adk_mcp: ^2026.12.9` (`adk-python` `9438237f7..f1017e14d`; `adk-web` `v1.0.8` / `4b7d115`).
- Updated `adkPackageVersion` to `'2026.12.9'`.

## 2026.12.8

- Synced with `adk_dart: ^2026.12.8` and `adk_mcp: ^2026.12.8` (`adk-python` `c6e23e1e7..9438237f7`; `adk-web` `v1.0.8` / `4b7d11542`).
- Updated `adkPackageVersion` to `'2026.12.8'`.

## 2026.12.7

- Synced with `adk_dart: ^2026.12.7` and `adk_mcp: ^2026.12.7` (`adk-python` `b454d287d..c6e23e1e7`; `adk-web` `v1.0.8` / `4b7d11542`).
- Included `dotSrc` and `dark_mode` support in web graph endpoints and `Isolate.packageConfig` config merging for `adk web`/`adk run` Dart agent bridge.
- Updated `adkPackageVersion` to `'2026.12.7'`.

## 2026.12.6

- Synced with `adk_dart: ^2026.12.6` and `adk_mcp: ^2026.12.6` (`adk-python` `84e103b79..b454d287d`; `adk-web` `v1.0.8` / `4b7d11542`).
- Updated `adkPackageVersion` to `'2026.12.6'`.

## 2026.12.4

- Synced with `adk_dart: ^2026.12.4` and `adk_mcp: ^2026.12.4` (`adk-python` `v2.16.0` / `36873b39e..84e103b79`; `adk-web` `v1.0.8` / `4b7d11542`).
- Updated `adkPackageVersion` to `'2026.12.4'`.

## 2026.12.3

- Synced with `adk_dart: ^2026.12.3` and `adk_mcp: ^2026.12.3`.
- Added Dart `agent.dart` execution bridge for `adk run` and `adk web`.
- Cleaned up redundant test imports to resolve static analysis infos.

## 2026.12.2

- Synced with `adk_dart: ^2026.12.2` and upstream `adk-python` parity (`30737fa45..36873b39e`).

## 2026.12.1

- Bumped package version to `2026.12.1` and dependency `adk_dart: ^2026.12.1`.
- **Bounded & Creator-Scoped Default A2A Task Store (`a4929329c`)**:
  - Added `registerTaskStoreService` / `createTaskStoreService` (`memory` scheme) to `ServiceRegistry` and `createTaskStoreFromOptions` to `service_factory.dart`, returning `BoundedA2aTaskStore(InMemoryA2aTaskStore())` by default.
  - Updated `_AdkDevWebContext` in `web_server.dart` to enforce 10,000-task LRU eviction, 1-hour terminal-state TTL, and creator-scoped isolation on `_a2aTasksByApp` (cleaning up associated updates and push configs on eviction).
- **CLI, Deployers & Conformance Parity (`afdd869b`, `6cad120e`)**:
  - Aligned CLI deploy pipelines (Cloud Run, Docker, GKE, Agent Engine, `_dev_deploy`) and CLI conformance runner with `adk-python`.

## 2026.11.29

- Bumped package version to `2026.11.29` and dependency `adk_dart: ^2026.11.29`.
- **CLI, Dev Web Server & `AgentLoader` Parity (`adk-python`)**:
  - Added `GoogleOidcVerifier` on `/apps/{app_name}/trigger/*` and rejected `--trigger_oidc_service_accounts` without `--trigger_oidc_audience`.
  - Supported multi-agent directories in `adk web` / `adk api_server`, gated dev/debug/eval/graph/telemetry-consent routes & `SqliteSpanExporter` behind `enableWebUi`, enforced `Host` DNS-rebinding checks and local-client eval mutation guards, and aligned HTTP error mappings (`AgentLoadError` -> `500`, missing agent -> `404`, `AlreadyExistsError`/`StaleSessionError` -> `409`, `NotFoundError` -> `404`).
  - Aligned `adk run` HITL `FunctionResponse` resume (`invocationId`) and `--reload_agents` watcher, `AgentLoader`/`NestedAgentLoader`, slash-containing artifact routes/`latest`/`422`, session list/create/rewind, `/run`/`/run_sse`/`/run_live` (`ADK_DEFAULT_APP_NAME`, `modalities`, `avatarConfig`), CORS, A2A `/.well-known/agent-card.json` & `tasks/cancel`, `Runner` caching via `runnersToClean`, `App` plugin merging in `_createRunner`, and CLI flag defaults (`--max_llm_calls`, `--service_name`, `--provider-args`, `create` `.gitignore`).

## 2026.11.28

- Bumped package version to `2026.11.28` and dependency `adk_dart: ^2026.11.28`.
- Synced with `adk_dart` `2026.11.28` (`adk-python` `03725e8c6..bee78e7ce`); bundled ADK Web remains at `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.27

- Bumped package version to `2026.11.27` and dependency `adk_dart: ^2026.11.27`.
- **1-Month CLI, Deployers, Dev Server & Trigger Parity (`bd77f3f2c`, `7d2c7b75d`, `84cb0742b`, `ec2ac7c5e`, `e2a21ac23`, `c890aa317`, `d61f4281d`, `f27b8f105`, `6507ad8da`)**:
  - Wired `--python_version` / `--python-version` (`3.11+` validation and precedence) across `cli_deploy.dart`, `_docker_deployer.dart`, `_cloud_run_deployer.dart`, and `_dockerfile_template.dart`.
  - Wired `shouldValidateAgentImportOnStartup` into Agent Engine deploys and ran best-effort duplicate `display_name` warnings on `adk deploy agent_engine` even without `--update_if_exists`.
  - Wired `getPropagatedContext` into `api_server.dart` / `web_server.dart` (`Google-Agent-Engine-Traceparent`, `supportID`, W3C `baggage` sanitization).
  - Returned HTTP `404` for `__`-prefixed reserved app names on `/run` and `/run_sse`, traversed `NodeTool`/`BaseNode` and `ParallelWorker` in `/app-info` with duplicate `LlmAgent` warnings, sanitized Pub/Sub base64 decode `400` and `TransientError.message` outputs with `reportError`, and aligned artifact save `500` error text (`Failed to save artifact`).

## 2026.11.26

- Bumped package version to `2026.11.26` and dependency `adk_dart: ^2026.11.26`.
- **Pure Dart Vertex AI Agent Engine REST Client**: Added `HttpAgentEngineRuntimesClient` (`lib/src/cli/http_agent_engine_runtimes_client.dart`) implementing `list` (AIP-160 filter + pagination), `create` (LRO polling), `update` (`updateMask`), and `delete` over Vertex AI REST API without external Python SDKs, wired into `adk deploy agent_engine --update_if_exists`.
- Synced with `adk_dart` `2026.11.26` (`adk-python` `2.15.1`, `54fc37e5f..03725e8c6`); bundled ADK Web remains at `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.24

- Bumped package version to `2026.11.24` and dependency `adk_dart: ^2026.11.24`.
- **CLI Deploy (`84cb0742b`)**: Warn on duplicate Agent Engine `display_name` with matching runtime IDs/timestamps and `--agent_engine_id=<ID>` guidance, and added `--update_if_exists` / `--update-if-exists` (mutually exclusive with `--agent_engine_id`, updating single match in place, failing on 2+ matches or Express Mode, and preserving pre-existing runtimes on update failure).
- Bundled ADK Web remains aligned with `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.23

- Bumped package version to `2026.11.23` and dependency `adk_dart: ^2026.11.23`.
- Synced with `adk_dart` `2026.11.23` (`adk-python` `2.15.0`, `c81876a49..4d9e2c75f`); bundled ADK Web remains at `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.20+1

- Bumped package version to `2026.11.20+1` and dependency `adk_dart: ^2026.11.20+1`.
- Synced with `adk_dart` `2026.11.20+1` (`adk-python` `fb08c7842..c81876a49`); bundled ADK Web remains at `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.20

- Bumped package version to `2026.11.20` and dependency `adk_dart: ^2026.11.20`.
- Wired `--validate-agent-import` / `--no-validate-agent-import` / `--skip-agent-import-validation` (default enabled) through `DeployCliOptions` and `DeployCommand` (`7d2c7b75d`), and added the post-reinstall `dev_server*` cleanup step to `dockerfileTemplate` (`5e91ab0a5`).

## 2026.11.19

- Bumped package version to `2026.11.19` and dependency `adk_dart: ^2026.11.19`.
- **ADK Web `v1.0.8` (`969cee92b..4b7d11542`)**: Rebuilt and synced the bundled Dev UI browser assets (`main-PJ4DBNMP.js`).
- **Upstream `adk-python` CLI & Server Parity (`c6586f19a..fb08c7842`)**:
  - Removed Visual Agent Builder endpoints (`/dev/apps/{app}/builder*`, `/builder/app/{app}*`) and built-in `__` agents (`c890aa317`, `e2a21ac23`), and stopped tagging YAML agents as Visual Builder apps in telemetry (`fb08c7842`).
  - Required a local loopback client for `POST /config/telemetry` (`3e6c5868f`), logged redacted `/run` response payloads (`ba774bcc3`), supported non-LLM root nodes in `app-info` (`ec2ac7c5e`), and printed cross-run criterion means in `adk eval` (`b64b540c1`).
  - Passed each `adk deploy --allow_origins` as its own server argument (`1ade0ba68`), improved `extra_packages` install/reinstall ordering & project detection (`5e91ab0a5`, `c16dac705`), and validated agent imports on Agent Engine container startup (`7d2c7b75d`).

## 2026.11.16

- Bumped package version to `2026.11.16` and dependency `adk_dart: ^2026.11.16`.
- Synced CLI feature registry and runtime flows with `adk_dart` `2026.11.16` (`287c0b0e6..c6586f19a` parity).

## 2026.11.15

- Bumped package version to `2026.11.15` and dependency `adk_dart: ^2026.11.15`.
- Wired the Visual Agent Builder (`/dev/apps/{app}/builder*`), Dev UI replay tests (`/dev/apps/{app}/tests*`), and Vertex AI Reasoning Engine adapter (`/api/reasoning_engine`, `/api/stream_reasoning_engine`) HTTP routes.


## 2026.11.14

- Bumped package version to `2026.11.14` and dependency `adk_dart: ^2026.11.14`.
- **Upstream `adk-python` CLI & Server Parity (`df9f9d045..287c0b0e6`)**:
  - Added `prettyPrintMultiRunSummaryTable` (`formatRunSymbol`, `getRunMetricScore`, `formatSummaryMetricLine`, `formatCriterionSummary`), default Pass Rate case-by-run summary output in `adk eval` when `--num_runs > 1` or `multi_run_config` is configured, and `multi_run_case_summaries` persistence in `.evalset_result.json` (`287c0b0e6`).
  - Defaulted `setupObserver` and `tearDownObserver` to `null` in `ApiServer` / `AdkWebServer` / `DevServer` so file watchers are only created when agent reload (`--reload_agents`) is enabled, preventing leaked watchers in tests and non-reload server runs (`12aab4aaa`).

## 2026.11.12

- Bumped package version to `2026.11.12` and dependency `adk_dart: ^2026.11.12`.
- **Upstream `adk-python` CLI & `adk-web` Parity (`67b217d00..df9f9d045`, `07a0702..969cee9`)**:
  - Added `POST /agent-identity/finalize` route and `AuthProviderCredentialsServiceClient` (`RestAuthProviderCredentialsServiceClient`, `finalizeAgentIdentityCredentials`) using Agent Identity Credentials v1 `/authProviders/` resource paths (`f0eb6139c`).
  - Disabled server `traceparent` continuation when `GOOGLE_CLOUD_AGENT_ENGINE_ID` is set so unsampled Agent Engine headers do not suppress ADK spans (`88b3afe70`).
  - Respected `display_name` from `.agent_engine_config.json` in `adk deploy agent_engine` (`resolveAgentEngineConfig`) unless overridden by `--display_name` (`319b5a70e`).
  - Supported standalone `BaseNode` / `Workflow` roots across `AgentLoader`, `AgentTestRunner`, and dev graph endpoints, and preserved raw string answers for string-typed interactive HITL prompts in `adk run` (`f0086e3f4`, `b989d6849`).
  - Rebuilt bundled `adk-web` static UI assets (`packages/adk/lib/src/cli/browser/`) with app-selector tooltip/line-wrapping and window-centered OAuth / Agent Identity popups (`6528d2f`, `969cee9`).

## 2026.11.9

- Bumped package version to `2026.11.9` and dependency `adk_dart: ^2026.11.9`.
- Synced CLI evaluation and A2A runtime with `adk_dart` `2026.11.9` (`adk-python` `1cb926d5b`, `67b217d00`: unary A2A `Task.history` `finish_task` resolution and off-frame synchronous metric evaluation with `evalClientLabel` propagation).

## 2026.11.8

- Bumped package version to `2026.11.8` and dependency `adk_dart: ^2026.11.8`.
- **100% `adk-python` `v2.14.0` & `adk-web` CLI & Server Parity**:
  - Ported 1:1 `src/google/adk/cli/` module tree (`cli_tools_click`, `cli_create`, `cli_deploy`, `cli_eval`, `fast_api`, `adk_web_server`, `agent_graph`, `service_registry`, `trigger_routes`, `conformance/`, `deployers/`, `_telemetry/`, `utils/`, `built_in_agents/`).
  - Added `adk generate_agent_card` command, `pass@k` / `pass^k` multi-run evaluation output, HTTP 500 unconfigured eval manager guard, and UTF-8 `data:` URL decoding in bundled Web UI assets (`e3e72dd24`, `b8a42797c`, `07a07025a`).
  - Modularized `cli.dart` and `web_server.dart` into focused `part` / `part of` files (`cli_run_and_web.dart`, `cli_eval_and_optimize.dart`, `cli_conformance_and_migrate.dart`, `web_server_session_and_run_routes.dart`, `web_server_eval_and_a2a_routes.dart`, `web_server_assets_and_helpers.dart`).
- Upgraded `crypto` to `^3.0.8` and `sqlite3` to `^3.9.0`.

## 2026.10.29

- Bumped package version to `2026.10.29` and dependency `adk_dart: ^2026.10.29`.
- **CLI & Dev Web Server Security & Reliability (`cli.dart`, `web_server.dart`, `adk-python` `27dda3e11`, `ff66b1f17`, `b7ac5ef75`, `3b227d6ec`, `e2e9336a7`)**:
  - Wrapped `FileSystemException` when reading `--avatar_config` into `CliUsageError` (`27dda3e11`).
  - Added `file://` URI support and `ADK_EVAL_STORAGE_URI` environment variable fallback for evaluation storage (`ff66b1f17`).
  - Protected internal special agents (`__*`) and `/dev/*` routes from foreign browser origins when wildcard or regex `allow_origins` are configured (`b7ac5ef75`).
  - Closed `/run_live` WebSockets cleanly with `1007` (`invalidFramePayloadData`) on malformed request frames and `1011` (`internalServerError`) on unhandled runner failures while aborting the active live session (`3b227d6ec`).

## 2026.10.24

- Bumped package version to `2026.10.24` and dependency `adk_dart: ^2026.10.24`.
- Synced CLI runtime and `adk-web` server integration with `adk_dart` `2026.10.24` (`adk-python` `v2.13.0` parity: `MongoDbMemoryService`, BigQuery workflow node observations, `AgentTool` `temp:` state propagation, failed A2A task error events, and `LiteLlm` quoted tool call filtering).

## 2026.10.23

- Bumped package version to `2026.10.23` and dependency `adk_dart: ^2026.10.23`.
- **Multi-Run CLI Evaluation & Dev Web Server (`cli_eval.dart`, `cli.dart`, `web_server.dart`)**:
  - Added `--num_runs` option to `adk eval` and formatted multi-run evaluation summaries and per-case metric aggregation breakdowns (`MEAN_OVER_INVOCATIONS`, `MEAN_OF_RUNS`, `MIN_OVER_RUNS`, `PASS_RATE`).
  - Added `cache_creation_token_count` serialization in `/run` and `/run_sse` event payloads.
  - Aborted active `/run` and `/run_sse` agent runs immediately when the HTTP client disconnects (`response.done` error listener).
- Upgraded direct and dev dependencies (`crypto: ^3.0.7`, `sqlite3: ^3.7.1`, `yaml: ^3.1.4`, `http: ^1.6.0`, `meta: ^1.19.0`, `lints: ^6.1.0`, `test: ^1.33.0`).

## 2026.10.22

- Bumped package version to `2026.10.22` and dependency `adk_dart: ^2026.10.22`.
- **Dev Web Server & CLI Deployment (`web_server.dart`, `cli_deploy.dart`, `conformance_replay_plugin.dart`)**:
  - Exposed `POST /apps/{app_name}/users/{user_id}/sessions/{session_id}/rewind` and cancelled any active `/run`, `/run_sse`, or `/run_live` session runs before rewinding.
  - Restricted `allowSpecialAgents` to require both `enableWebUi` and a loopback `serverHost`.
  - Added `Dockerfile` and `deployment.yaml` to reserved extra package names in `adk deploy`.
  - Executed `exit_loop` directly during conformance replay instead of looking up a recorded tool response.

## 2026.10.15

- Bumped package version to `2026.10.15` and dependency `adk_dart: ^2026.10.15`.

- **Web Server & Graph Serialization (`web_server.dart`, `agent_graph.dart`)**:
  - Added screencast WebSocket endpoint (`/apps/{appName}/screencast`) for live computer use and browser screencast streaming.
  - Serialized nested workflow nodes, parallel workers, and input/output schemas in graph serialization (`agent_graph.dart`).
  - Added wire mappings for `A2aTaskState.rejected` and `unknown`.
  - Returned HTTP 404 for missing evaluation results or sessions.

## 2026.10.10

- **Full 1:1 `adk-python` CLI Option & Subcommand Parity**:
  - **`adk create`**: Added `--model` / `-m`, `--api_key` / `-k`, `--project` / `-p`, `--region` / `-r`, and `--type` (`CODE` | `CONFIG` | `BASIC` | `WORKFLOW`) with `root_agent.yaml`, `sub_agent_1.yaml`, `sub_agent_2.yaml`, and `.env` generation.
  - **`adk run [query]`**: Added optional positional `[query]`, `--timeout` (`30`, `10s`, `5m`, `1h`), `--in_memory`, `--jsonl` (structured JSONL event output), `--default_llm_model`, `--save_session` / `--no-save_session`, `-v` / `--verbose`, `--log_level` / `--verbosity`, auto-resume on trailing user event, and exit code `2` on HITL pause.
  - **`adk web` & `adk api_server`**: Added `--avatar_config`, `--max_llm_calls`, `--default_llm_model`, `--trigger_sources` (`pubsub`, `eventarc`, `webhook`), `--trigger_oidc_audience`, `--trigger_oidc_service_accounts`, `--with_ui` / `--no-with_ui`, `--gemini_enterprise_app_name`, `--express_mode`, `/dev/apps/...` routes, and `/run_live` WebSocket message/keepalive/concurrency bounds.
  - **`adk deploy`**: Added `adk deploy docker` (`toDocker`), `--cluster_name`, `--service_type`, `--worker_pool`, `--with_cloud_run_sandbox`, `--extra_packages`, `--provider_args`, `--env KEY=VALUE`, `--trigger_sources`, `--trigger_oidc_audience`, `--trigger_oidc_service_accounts`, `--adk_version`, mutual-exclusivity validation (`--use_local_storage` vs service URIs), and `--with_ui` production warning.
  - **`adk eval_set` / `adk migrate session` / `adk test`**: Added `adk eval_set generate_eval_cases`, `adk migrate session --allow-unsafe-unpickling`, `adk test [folder] --rebuild -- <args>`, `adk --version`, and `adk doctor` / `adk diag`.
- Synced `adk-web` browser bundle (`main-NZEGJ4FM.js`) and completed 100% API doc comments and examples.

## 2026.10.7

- Bumped package version to `2026.10.7` and dependency `adk_dart: ^2026.10.7`.
- Synced `adk-web` browser bundle (`main-FSTPJ7PI.js`) and `built_in_agents` (`adk_agent_builder_assistant` with `_adk_symbols.py`) with upstream v2.11.0+.

## 2026.9.11

- Bumped package version to `2026.9.11` and dependency `adk_dart: ^2026.9.11`.
- Updated CLI runtime to support upstream v2.9.0 parity features.

## 2026.9.7

- Bumped package version to `2026.9.7` and dependency `adk_dart: ^2026.9.7`.
- Synced fresh `adk-web` Angular bundle into `lib/src/cli/browser/` featuring Live video response streaming and updated trace inspector.
- Updated CLI tooling to support fallback models and latest workflow engine orchestration.

## 2026.8.17+2

- Updated README installation guides with latest `pubspec.yaml` dependency specifications.

## 2026.8.17+1

- Physically migrated all CLI submodules, Dev WebServer, and Angular Web UI static bundle into `packages/adk` as a standalone official CLI package.
- 100% parity with `adk-python` click commands including `adk telemetry`, `adk test`, and `adk doctor`.
- Upgraded default model in starter templates to `gemini-3.7-flash`.
- Updated dependency alignment to `adk_dart: ^2026.8.17`.

## 2026.8.17

- Bumped package version to `2026.8.17` and dependency `adk_dart: ^2026.8.17`.
- Synced facade release with `adk_dart` `2026.8.17` rollout.

## 2026.7.30

- Bumped package version to `2026.7.30` and dependency `adk_dart: ^2026.7.30`.

## 2026.7.24

- Bumped package version to `2026.7.24`.
- Updated dependency alignment to `adk_dart: ^2026.7.24`.
- Synced facade release with `adk_dart` `2026.7.24` rollout.

## 2026.7.11

- Bumped package version to `2026.7.11`.
- Updated dependency alignment to `adk_dart: ^2026.7.11`.
- Synced facade release with `adk_dart` `2026.7.11`, including ADK 2.0
  Managed Agent support, Interactions API integration, and
  `RemoteMcpServer` for server-side tool execution.

## 2026.6.6

- Bumped package version to `2026.6.6`.
- Updated dependency alignment to `adk_dart: ^2026.6.6`.
- Synced facade release with `adk_dart` `2026.6.6`, including the `2.2.0` ADK baseline update, workflow parity expansion, event conversion fixes, telemetry/plugin updates, and latest runtime hardening.

## 2026.4.17

- Bumped package version to `2026.4.17`.
- Updated dependency alignment to `adk_dart: ^2026.4.17`.
- Synced facade release with `adk_dart` `2026.4.17`, including the `1.31.0` ADK baseline update and latest live/runtime parity fixes.

## 2026.3.21

- Bumped package version to `2026.3.21`.
- Updated dependency alignment to `adk_dart: ^2026.3.21`.
- Synced facade release with the latest `adk_dart` parity work, including session/storage parity, `SpannerAdminToolset`, `environment_simulation`, evaluation metric expansion, Slack/Agent Registry/IAM integration surfaces, and the latest A2A/Discovery Engine/skills compatibility updates.

## 2026.3.13

- Bumped package version to `2026.3.13`.
- Updated dependency alignment to `adk_dart: ^2026.3.13`.
- Synced facade release with the latest `adk_dart` parity work, including skills/API Registry/A2A runtime alignment, Anthropic and BigQuery parity updates, and CLI conformance/MCP schema improvements.

## 2026.3.6

- Bumped package version to `2026.3.6`.
- Updated dependency alignment to `adk_dart: ^2026.3.6`.
- Synced facade release with `adk_dart` `2026.3.6`, including the latest local session-path fix and March Python parity updates.

## 2026.3.2+4

- Bumped package version to `2026.3.2+4`.
- Synced facade release with `adk_dart` `2026.3.2+4`, including positional deploy target parity updates.

## 2026.3.2+3

- Bumped package version to `2026.3.2+3`.
- Synced facade release with `adk_dart` `2026.3.2+3`, including conformance live-mode execution support.

## 2026.3.2+2

- Bumped package version to `2026.3.2+2`.
- Synced facade release with `adk_dart` `2026.3.2+2`, including web/api_server project loading parity and `/run` auto session-create request behavior.

## 2026.3.2+1

- Bumped package version to `2026.3.2+1`.
- Synced facade release with the `adk_dart` `2026.3.2+1` build and CLI parity updates.

## 2026.3.2

- Bumped package version to `2026.3.2`.
- Updated dependency to `adk_dart: 2026.3.2`.

## 2026.3.1

- Bumped package version to `2026.3.1`.
- Updated dependency to `adk_dart: 2026.3.1`.
- Synced facade release with the latest `adk_dart` runtime and telemetry parity updates.

## 2026.2.28

- Switched package versioning scheme to date-based `YYYY.M.D`.
- Updated dependency constraint to `adk_dart: ^2026.2.28`.
- Synced facade package release with latest `adk_dart` web/MCP parity work.

## 0.1.2

- Added package topics metadata on pub.dev to improve discoverability.
- Updated dependency constraint to `adk_dart: ^0.1.2`.

## 0.1.1

- Bumped `adk` package version to align with `adk_dart` `0.1.1`.
- Re-export surface now includes the latest parity additions delivered in `adk_dart`.

## 0.1.0

- Initial package release for `adk_dart`.
