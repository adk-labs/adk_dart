## 2027.1.2+1

- **Comprehensive Parity Remediation (Waves A, B, and C)**:
  - **Models & Utils (`ba0baf2d`, `8580481e`)**: Added Vertex AI Gemini/Claude REST support, web-safe `RestGeminiCacheClient`, registered `Claude` and `OpenAILlm` in `LLMRegistry`, replaced raw `LiteLlm` `cache_config` with `cache_control_injection_points`, enabled async `FallbackModel.connect`, migrated `yaml_utils` to `package:yaml`, and fixed `_YamlEncoder` to emit `{}` / `[]` for empty collections.
  - **Core Runtime & Persistence (`17c7af64`, `b5a0be76`)**: Fixed compaction summarizer forwarding and guards, `RunConfig` options and `serviceTier` validation, bounded parallel tool concurrency, `ManagedAgent` callbacks, `LlmAgent` model caching, explicit processor names, `VertexAiSessionHttpApiClient` top-level payload flattening / LRO polling / `:appendEvent` / ADC fallback / independent 429 retry, `VertexAiMemoryBankHttpApiClient.ingestEvents` real endpoint & allowlist fix, `VertexAiRagMemoryService` `listFiles` fallback & global `defaultClientFactory`, `VertexAiExampleStore` canonical `storedContentsExample` schema & async `ExampleTool`, atomic `GcsArtifactService` `uploadType=multipart` & eliminated N+1 list GETs, `isRewindTombstone` `displayName == null`, `ArtifactVersion` `getTime()`, and `allowUnsafeUnpickling` opt-in guard on SQLAlchemy pickle migration.
  - **Security & Integrations (`a6787897`)**: Added DNS lookup SSRF blocking in `RestApiTool`, pure-Dart RS256 JWKS verification (`iss`/`nbf`/outbound Bearer) in `TeamsHttpApp`, web-safe `HttpKmsClient` & ephemeral per-instance `LocalKmsClient` secrets, `SimpleSlackAppAdapter` / `events_api` dispatch in `DefaultSlackSocketModeHandler`, `buildAuthHeaders`, and `callback_helpers` credential checks (`isSensitiveUriSegment`, `holdsCredential`, `maskCredentialValues`).
  - **Telemetry, Evaluation, TTS, GEPA & Cloud REST Wiring (`ac372490`, `bfaa5e28`, `1584c7a3`)**: Wired real REST transports in `OtlpMetricExporter`, `CloudMonitoringMetricsExporter`, `CloudLoggingExporter`, `HttpGcsStorageStore`, `HttpCloudTtsClient`, `performVertexAiEvalRest`, and `performVertexAiScenarioGenerationRest` (no fabricated scores/templates on HTTP errors). Enabled default REST wiring across `GcsEvalSetsManager`, `GcsEvalSetResultsManager`, `CloudTtsLlm`, `VertexAiEvalFacade`, and `ScenarioGenerator` when HTTP/token providers are supplied. Added `GEPARootAgentOptimizerConfig` `model_configuration` JSON parsing and web-safe `runDir` checkpoint resume (`gepa_state.json`), `BigQueryToolConfig.kmsKeyName`, `McpToolset` `progressCallback`/`toolListCacheTtlSeconds`, and `startNodeSpanForType` reusing `TelemetryContext`.
  - **A2A v2, Executors, `FunctionTool`, Skills & Antigravity (`5e34cdf4`, `3f30e9c7`, `ce381a99`)**: Added `A2aAgentExecutorConfig` `useLegacy`/`forceNewVersion`, `A2aAgentExecutor.effectiveUseLegacy`/`fromAdkEvent`, `RemoteA2aAgent` `forwardSessionIdAsContextId`/`cardRequestInterceptors`, `toA2a` `pushConfigStore`, `A2aApplication.handleRpcRequest`, `part_converter` `video_metadata`/`media_resolution` preservation, and `AgentCardBuilder` security scheme cross-validation. Added `CodeExecutionRequest.stdin` & POSIX process-group kill on timeout in `UnsafeLocalCodeExecutor`/`LocalEnvironment`, `FunctionTool` `Stream` draining, `loadSkillsFromDirectoriesAsync`, and `coalesceAntigravityEvents`.

## 2027.1.2

- **Upstream sync baseline (`adk-python` `345588edf..22d9bd699`)**:
  - Synced `adk-python` `22d9bd699` (`fix: preserve SQLite session URI options`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b4`.
  - Aligned `adk_mcp` dependency to `^2027.1.2` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2027.1.2`.
- **SQLite Session URI Read-Only & Encoded Path Fixes (`22d9bd699`)**:
  - Skipped DDL schema setup in `SqliteSessionService._prepareDatabase` when `_readOnly` is `true` so read queries (`getSession`, `listSessions`) on `?mode=ro` databases succeed while write operations still fail with SQLite's `readonly` `FileSystemException`.
  - Added `_encodeSqliteUriFilePath` in `lib/src/sessions/sqlite_session_service.dart` to re-encode `%`, `?`, and `#` when constructing `file:<path>?<query>` URIs for `SQLITE_OPEN_URI`, preventing percent-encoded paths such as `sessions%20%231.db` from being truncated as URI fragments when combined with query parameters.
  - Verified `ServiceRegistry` (`packages/adk/lib/src/cli/service_registry.dart`) preserves full `sqlite://` URIs end-to-end and added regression tests in `packages/adk/test/cli_service_registry_test.dart` and `test/session_persistence_services_test.dart`.

## 2026.12.31

- **Upstream sync baseline (`adk-python` `16cba76fc..345588edf`)**:
  - Ported all applicable commits from upstream `adk-python` (`16cba76fc..345588edf`, 14 commits; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b4`.
  - Notes: `3a06eaece` (Python CHANGELOG link formatting fixes) is N/A in Dart; `c7425267b` cleanly rolled back `16cba76fc` workflow replay changes before the targeted hold-based fix in `c59d01d63`.
  - Aligned `adk_mcp` dependency to `^2026.12.31` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.31`.
- **Workflow Rollback & Rerun Hold, Scoped Task Input & Rewind State Types (`9f95676d`)**:
  - Reverted `16cba76fc` changes from `lib/src/workflow/{replay_manager,workflow,workflow_execution_helpers}.dart` and corresponding test assertions (`c7425267b`).
  - Added replay-drain guard, `_isHeldForReplay`, held-node scheduling with deadlock escape hatch, and `JoinNode` held-predecessor readiness in `lib/src/workflow/workflow.dart`, plus `completed`/`succeeded` `runCounter` increment in `lib/src/workflow/workflow_execution_helpers.dart` (`c59d01d63`).
  - Extracted shared web-safe `findFinishedScopeRuns` into `lib/src/events/isolation_scope.dart` (reused by `Runner` and `flows/llm_flows/contents.dart`); scoped `contents.dart` task-input selection with `invocationId`, `taskInputEvents`, structural part deduplication, and `functionResponse` fallback skipping (`827e6ed47`).
  - Added `stateValuesEqualForRewind` in `lib/src/runners/runner.dart` to distinguish `int` vs `double` recursively across maps, sets, and lists during rewind state delta computation (`345588edf`).
- **Streaming Aggregation, `AnthropicLlm` Tool ID Pairing & `LiteLlm` `extra_body` Merge (`d1132fee`)**:
  - Updated `StreamingResponseAggregator` in `lib/src/utils/streaming_utils.dart` to absorb empty text parts while preserving thought signatures and metadata, emit an empty text part when closing with no deduplicated parts, hold back non-progressive all-`inlineData` chunks, and handle single non-partial `functionCall`-first events without splitting text-first tool-call turns (`d7a90997e`, `c74616f99`).
  - Updated `AnthropicLlm`'s `_ToolUseIdSanitizer` to register all calls unconditionally, keep stray invalid-ID results out of pending registries, and prefer ID-less calls for ID-less results (`709e67c66`).
  - Added non-mutating shallow `_mergeExtraBody` merging in `LiteLlm` across `buildRequestHeaders` and `generateContent`, and fixed the non-streaming HTTP branch to encode `requestPayload` (`66bcdb655`).
- **RAG/BigQuery Timeouts, `AgentRegistry` Reserved Name, `loadWebPage` Budget & Windows Paths (`9b21af9b`)**:
  - Added `defaultVertexAiRagHttpTimeoutMs = 60000`, `VertexAiRagClientWithOptionsFactory`, and optional `httpOptions` on `VertexAiRagMemoryService` and `RestVertexAiRagClient` (replacing hardcoded 30s timeouts) (`c2c919ea9`).
  - Added `_cleanAgentName` in `AgentRegistry.getRemoteA2aAgent` to rename reserved `"user"` to `"agent_user"` on both stored-card and `displayName` branches (`878de7baf`).
  - Replaced `loadWebPage`'s separate 60s body timer with a shared 90s fetch budget (`maxFetchDuration`) checked across resolved address attempts, before body reads, and on streamed chunks, preserving per-attempt timeout messages (`0808b32e0`).
  - Normalized backslashes to forward slashes in `resolveSandboxPath` for `FileSystemEntity` (`_io.dart`) and `Uri` (`_io.dart` and `_stub.dart`) while preserving raw `String` inputs (`ff01fdb2c`).
  - Added `BigQueryRequestOptions` (`timeout: 60s`, `retryDeadline: 120s`) propagated via `Zone` (`runWithBigQueryRequestOptions`) across all 5 metadata tool calls (`listDatasets`, `getDataset`, `listTables`, `getTable`, `getJob`) with deadline-bounded retries in `_RestBigQueryClient._requestJson` (`398cd23bf`).

## 2026.12.30

- **Upstream sync baseline (`adk-python` `4f970a25d..16cba76fc`)**:
  - Ported all applicable commits from upstream `adk-python` (`4f970a25d..16cba76fc`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b4`.
  - Notes: `0a989edfe` (Python `pip install "google-adk[eval]"` quickstart README blurb) is N/A in Dart; `58c2ecd01` (id-less long-running A2A calls) and `5933e2d28` (`createLocalSessionService` default `SqliteSessionService`) were already aligned in Dart and now have dedicated regression tests.
  - Aligned `adk_mcp` dependency to `^2026.12.30` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.30`.
- **Workflow Replay, LangGraph, State & Memory Parity (`4c0ae842`)**:
  - Added shared `isUserReply`, `ownedInterruptIds`, `isTerminalWorkflowEvent`, `InterruptReply`, and `InterruptTracker` across `ReplayManager` indexing, sequence scanning, and `_workflowResultFromEvents` / `_applyWorkflowResumeResponses`, scoping error seals by path, preserving surviving sibling emitters and schemas, resetting cached index prefixes on `WorkflowDataError`, rejecting branch replies for `wf_auth:`/`wf_tool_confirmation:`, and excluding user-authored error seals from root prompts (`16cba76fc`).
  - Updated `LangGraphAgent.runAsyncImpl` to pass `getActiveEvents(ctx.session.events)` into `getMessages` so rewound turns are skipped (`964eaea3a`).
  - Updated `State.recordNestedWrites` with `_withdrawnNestedKeys` / `_nonJsonNestedKeys` so nested containers that temporarily hold non-JSON values keep their snapshot and resume tracking when they become JSON again (`955eb4549`).
  - Split digit keycap emoji (`[0-9]\uFE0F?\u20E3`) from adjacent words in `InMemoryMemoryService` tokenization so `"1️⃣Install"` and `"Step1️⃣"` match both the word and the keycap (`2a6261888`), and added `SqliteMemoryService` regression coverage.
  - Added a regression test covering `createLocalSessionService`'s default `SqliteSessionService` return value (`5933e2d28`).
- **Artifacts, OAuth2 Discovery, OpenAPI & `AgentConfig.json` Parity (`722b1ce3`)**:
  - Added `file_data` URI reference support to `FileArtifactService` (`_FileArtifactMetadata.fileUri`, `FileArtifactVersion.fileUri`, scope validation on save, recursive `artifact://` resolution capped at `maxArtifactReferenceDepth` on load, and staging rollback on error) (`2cdd88730`).
  - Restricted `GcsArtifactService` key listing and version parsing to unpadded numeric versions (`^(?:0|[1-9][0-9]*)$`), ignoring stray unversioned objects, directory placeholders, and zero-padded versions like `/01` (`5c4dcadd2`).
  - Stripped repeated trailing slashes in `OAuth2DiscoveryManager.discoverAuthServerMetadata` and added trailing-slash-then-stripped fallback probing in `discoverResourceMetadata` (`ff720bd13`).
  - Replaced `inSchema` boolean tracking with `_SchemaPosition` in `OpenApiSpecParser.sanitizeSchemaTypes` so `default`, `enum`, `example`, `examples`, `const`, and `x-*` instance values stay untouched while nested schemas and user-named maps (e.g., header `x-next`) are still sanitized (`2fa33120b`).
  - Added `$defs.ThinkingLevel` (including `XHIGH`), snake_case/camelCase `ThinkingConfig` fields, and `thinking_config` in `lib/src/agents/config_schemas/AgentConfig.json` (`aaca760cd`).
- **A2A Extension `serviceParameters` & `PerTurnUserSimulatorQualityV1` Parity (`36630f85`)**:
  - Added `a2aV1HttpExtensionHeader` (`A2A-Extensions`), mutable `state` + `serviceParameters` on `A2aClientCallContext`, `extractExtensionHeaderValues`, `mergeExtensionHeaders`, `injectNewIntegrationExtensionIntoContext`, and `mergeExtensionIntoServiceParameters` in `lib/src/a2a/interceptors.dart`; wired `useLegacy` (default `true`) and outgoing `serviceParameters` header delivery in both `remote_a2a_agent_io.dart` and `remote_a2a_agent_stub.dart` without mutating caller maps (`e72d560cd`).
  - Added id-less long-running call regression coverage for `convertA2aMessageToEvent` (`58c2ecd01`).
  - Updated `PerTurnUserSimulatorQualityV1` to exclude unevaluated turns from the average, guard against complete judge outages turning turn-0 `PASSED` into `1.0 PASSED`, and mark audio-only/thought-only/empty-parts turns `NOT_EVALUATED` without calling the judge while keeping explicit empty text scored `0.0 FAILED` (`c1ce275d9`, `d8d8dd31d`).

## 2026.12.29

- **Upstream sync baseline (`adk-python` `229e79b64..4f970a25d`)**:
  - Ported all applicable commits from upstream `adk-python` (`229e79b64..4f970a25d`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b4`.
  - Notes: `2fe7a495f` (Python runtime lazy OAuth import) is N/A in statically compiled Dart; `4f970a25d` (`load_skill_from_dir` rename) is already publicly exported as `loadSkillFromDir` in `lib/src/skills/_utils.dart`.
  - Aligned `adk_mcp` dependency to `^2026.12.29` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.29`.
- **Slack, OAuth2 Refresh, Compaction & Memory Parity (`7ccfbc37`)**:
  - Updated `SlackRunner.handleMessage` to skip `part.thought` reasoning parts so model thoughts are never posted as Slack replies (`a946fefa4`), and redacted unhandled exception details via `reportError` so Slack users see a generic message with an opaque `error_id` correlation token unless `ADK_DEBUG_ERRORS` is enabled (`7f73f7542`).
  - Updated `updateCredentialWithTokens` to preserve existing `oauth2.refreshToken` when token refresh responses omit it or return `null`/empty string (`580c24ee4`, RFC 6749 §6).
  - Added instruction #3 to `LlmEventSummarizer._defaultPromptTemplate` asking compaction summaries to copy exact identifiers and values verbatim without shortening, rounding, or inventing them (`bff36c2a7`).
  - Updated `InMemoryMemoryService.searchMemory` so newer `event.timestamp` values win ties when multiple memories share the same keyword match count (keeping deterministic insertion order when timestamps also tie) (`d1d06cd51`).
- **`LLMRegistry` Gemini Resource Fallback & `LiteLlm` Refusal Preservation (`d8e03e16`)**:
  - Added fallback resolution for bare `models/<name>` Gemini API resource names in `LLMRegistry._resolveEntry` after explicit registrations, allowing `Gemini` and non-`GemmaLlm` subclasses while preserving the caller's original `models/<name>` spelling (`e5b1391bf`).
  - Extracted `message.refusal`, `delta.refusal`, and `provider_specific_fields.refusal` in `LiteLlm` (both non-streaming and streaming) as model text parts without ever passing refusal text through inline tool-call parsing (`084fd508d`).
- **Minimum Dart SDK Requirement (`9a29b94f`)**:
  - Raised `environment.sdk` to `^3.13.0` across all 5 monorepo packages (`adk_dart`, `adk_mcp`, `adk`, `adk_litertlm`, `flutter_adk`) and `examples/` to enable Dart 3.13 private named initializing formals and primary constructors.
- **Dart 3.13 Modernization & Pattern Matching (`72085cd2`, `093a7269`, `3fe8801e`)**:
  - Adopted Dart 3.13 private named initializing formals across 125 files (`prefer_initializing_formals`).
  - Migrated core error, A2A message, UI widget, and tool config classes (`lib/src/errors/`, `A2AMessage`, `UiWidget`, `BaseToolConfig`, `ToolArgsConfig`, `ToolConfig`) to Dart 3.13 primary constructors.
  - Refactored segment parsing, Firestore collection-group filtering, JSON schema type checks, optimizer token lookup, and MCP transport dispatch to idiomatic Dart 3 pattern matching and `switch` expressions.
- **Documentation, Agent Skills & Shift-Left Quality Gates (`13245913`, `9ac70004`, `a11f7493`, `9fbdf25a`)**:
  - Converted ASCII architecture/CLI diagrams across `README*.md` and `docs/` to Mermaid and added missing diagrams to localized docs.
  - Modernized all 5 AI coding agent skills (`.agents/skills/`, `skills/`, `packages/flutter_adk/skills/`) and `AGENTS.md` to `2026.12.26` (`adk-python` `2.17.1` / `adk-web` `33b24b4`) with automated mirror drift and API signature tests.
  - Modernized `tool/check_package_sync.dart` and `tool/sync_facade_versions.dart` for all 5 packages + both `version.dart` files, added `tool/check_docs_and_mermaid.dart` and `tool/shift_left_check.sh`, and expanded `.github/workflows/package-sync.yml` into 3 parallel Shift-Left jobs (`fast-gates`, `dart-packages`, `flutter-adk-check`).

## 2026.12.26

- **Upstream sync & parity audit fixes (2026-12-26)**:
  - Verified upstream `adk-python` (`229e79b64`; `adkVersion` remains `'2.17.1'`) and `adk-web` (`33b24b4`) are already up to date with no new commits since `2026.12.24`.
  - Aligned `adk_mcp` dependency to `^2026.12.26` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.26`.
- **`FunctionTool` Arg Validation, `DiscoveryEngineSearchTool` Snake-Case Fallbacks & Dockerfile Regex (`99cad0fc`)**:
  - Updated `FunctionTool._validateArgsAgainstDeclaration` so preprocessed `DateTime` (`format: 'date-time'`), `Duration` (`format: 'duration'`), `Enum`, and `Set<Enum>` arguments pass `FUNCTION_TOOL_ARG_VALIDATION`, and preserved typed `Set<Enum>` instances in `_preprocessArgs` when no element changes.
  - Added snake_case fallbacks (`struct_data`, `derived_struct_data`, `extractive_answers`) in `DiscoveryEngineSearchTool` document parsing.
  - Allowed optional whitespace around PEP 440 version comparison operators in `_dockerfile_template.dart`'s `_normalRequirementPattern` so requirements like `requests == 2.31.0` preserve Docker layer caching.
- **`ApiRegistry` Async `headerProvider` & Broader Idempotent MCP Retry (`756776f6`)**:
  - Added `ApiRegistryHeaderProvider` (`FutureOr<Map<String, String>> Function(ReadonlyContext)`) and wired both sync and async providers through `McpToolset.asyncHeaderProvider` for both `googleapis.com` (merged case-insensitively with Google auth headers) and non-Google servers (`d6d9008a7`).
  - Moved `retryIdempotentMcpCall` into `mcp_session_manager.dart` (re-exported from `mcp_toolset.dart`), broadened it to retry transient `Exception` subclasses once while leaving non-session-terminated `Error` subclasses unretried, and applied it to `McpSessionManager.callTool`'s idempotent `_ensureInitialized` call without retrying non-404 `tools/call` failures (`178714e7b`).

## 2026.12.24

- **Upstream sync baseline (2026-12-24)**:
  - Ported all applicable commits from upstream `adk-python` (`636c3bc77..229e79b64`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b4`.
  - Notes: `d0a859b57` and `08f5e50e1` are sample README-only commits; `671d97114` (`functools.partial` keyword introspection in Python `inspect.signature`) is Python-runtime-specific and N/A in Dart (closures hide captured parameters).
  - Aligned `adk_mcp` dependency to `^2026.12.24` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.24`.
- **Debug Log Guards, `DiscoveryEngineSearchTool` Extractive Answers & ISO 8601 Tool Args (`229e79b64`, `0d7728420`, `3cd1696fe`, `3a4b783ab` / `72485bfe`)**:
  - Wrapped `buildA2aRequestLog` / `buildA2aResponseLog` (`remote_a2a_agent_io.dart`, `remote_a2a_agent_stub.dart`) and `buildInteractionsEventLog` / `buildInteractionsResponseLog` (`interactions_utils.dart`) inside `assert(...)` closures so release/AOT builds skip formatting work when assertions are disabled (`229e79b64`, `0d7728420`).
  - Updated `DiscoveryEngineSearchTool` `DOCUMENTS` mode parsing to extract `content` text from `extractiveAnswers` map entries and skip missing/empty entries (`3cd1696fe`).
  - Reflected `DateTime` (`format: 'date-time'`) and `Duration` (`format: 'duration'`) in `_function_reflection_vm.dart` / `_function_reflection_types.dart` and parsed ISO 8601 string arguments in `FunctionTool._preprocessArgs`, warning and passing invalid strings through unchanged while leaving lists untouched (`3a4b783ab`).
- **`ApiRegistry` Lazy Dynamic Auth & Idempotent MCP Listing Retry (`d6d9008a7`, `178714e7b` / `7300060b`)**:
  - Added optional `asyncHeaderProvider` (`McpAsyncHeaderProvider` / `McpToolAsyncHeaderProvider`) to `McpToolset` and `McpTool`, reusing `super.asyncHeaderProvider` in `AgentRegistrySingleMcpToolset`.
  - Stopped baking static auth tokens into `StreamableHTTPConnectionParams.headers` in `ApiRegistry._serverFromPayload`; resolved auth headers lazily per request via `_getCombinedHeaders` on `googleapis.com` endpoints with case-insensitive caller override (`d6d9008a7`).
  - Added `retryIdempotentMcpCall` and wired single retry on `TimeoutException` or server-terminated session errors (discarding the dead session first) in `McpToolset.getTools()` (`178714e7b`).
- **Deploy Dockerfile Layer Caching (`cf1c01c6f` / `d7b6b382`)**:
  - Added `hasLocalPathDependency`, `inspectRequirements`, and `agentDepsInstallLayers` in `packages/adk/lib/src/cli/deployers/_dockerfile_template.dart`, and updated `cli_deploy.dart` and `_docker_deployer.dart` to copy/install `requirements.txt` before agent source when no local path/archive/option dependencies are present (`cf1c01c6f`).

## 2026.12.23+1

- **Upstream sync baseline (2026-12-23 patch 1)**:
  - Ported all 4 new upstream `adk-python` commits (`62c207772..636c3bc77`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b460`.
  - Aligned `adk_mcp` dependency to `^2026.12.23+1` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.23+1`.
- **Summarizer Incomplete Guard, Interactions `model_output` Log & Vertex Session TTL Docs (`636c3bc77`, `f5bc04b6c`, `08a2a4af9` / `eff3c7c5`)**:
  - Updated `LlmEventSummarizer.maybeSummarizeEvents` to reject incomplete `finishReason` values (allowing only `null`, `''`, `'STOP'`, `'FINISH_REASON_UNSPECIFIED'`, case-insensitive) and thought-only/blank/empty summary content so compaction keeps existing history (`636c3bc77`).
  - Added `buildInteractionsResponseLog` (supporting `outputs` and `steps` including `model_output` text truncation at 300 chars and non-text items) and logged it on non-streaming `generateContentViaInteractions` calls (`f5bc04b6c`).
  - Documented the 24-hour minimum `ttl` (`'86400s'`), ISO-8601 UTC `expireTime` (`'2027-10-01T00:00:00Z'`), and mutual exclusivity on `VertexAiSessionService.createSession` (`08a2a4af9`).
- **Opt-In SSE Streaming Evaluation & `time_to_first_response_token_v1` Metric (`b970fc970` / `bf636c72`)**:
  - Added `lib/src/evaluation/_sse_streaming_utils.dart` (`validateEnableSseStreaming`) enforcing `FeatureName.progressiveSseStreaming`.
  - Added `PrebuiltMetricNames.timeToFirstResponseTokenV1` / `PrebuiltMetrics.timeToFirstResponseTokenV1`, `lowerIsBetterEfficiencyMetrics`, `TimeToFirstResponseTokenV1Evaluator`, and `TimeToFirstResponseTokenV1MetricInfoProvider`, registered in `defaultMetricEvaluatorRegistry` with `requiresThreshold: false`.
  - Added strict-bool `enableSseStreaming` (mutually exclusive with live mode) to `EvalConfig` and `InferenceConfig`, auto-appending `time_to_first_response_token_v1` in `getEvalMetricsFromConfig` when `enableSseStreaming: true`.
  - Added validated `Invocation.timeToFirstResponseToken` (omitted from JSON when `null`), measured TTFT on the first visible non-thought text event under `RunConfig(streamingMode: StreamingMode.sse)` while dropping partial events from trajectory history, and forwarded TTFT through `LocalEvalService`, `AgentEvaluator`, `LocalEvalSampler`, `TimedInvocation`, and CLI eval (`formatSummaryMetricLine` renders seconds as `0.42s`).
  - Excluded `time_to_first_response_token_v1` from `GridSearchAgentOptimizer` quality metrics and marked it `lower is better` in `EvalCaseResultMultiRunAggregator`.

## 2026.12.23

- **Upstream sync baseline (2026-12-23)**:
  - Ported all 8 new upstream `adk-python` commits (`60566084d..62c207772`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b460`.
  - Note: `c32b879dc` (deferring Python `FunctionNode`/`_ToolNode` imports in `build_node`) is Python-runtime-specific and N/A under Dart static compilation.
  - Aligned `adk_mcp` dependency to `^2026.12.23` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.23`.
- **Interactions Logging & Deferred Polling, `RemoteA2aAgent` Unwind Guard & Compaction Non-ASCII Parity (`31ddb1ec1`, `3063223d7`, `57f9620d1`, `b663337d5` / `97b6c0cd`)**:
  - Added `buildInteractionsEventLog` logging status from nested `interaction` or top-level fields and error `code`/`message` from nested `error` or top-level fields, wired into `generateContentViaInteractions` streaming (`31ddb1ec1`).
  - Stripped echoed `user_input`/`function_result` steps from polled deferred interactions (`_dropEchoedInputSteps`) before converting to `LlmResponse` without altering non-polled immediate responses (`3063223d7`).
  - Guarded task-mode `RemoteA2aAgent.runAsyncImpl` (IO and stub) with `exitedNormally` and `on Object catch (_) { shouldReleaseTaskControl = false; rethrow; }` so cancellation or unwinding exceptions never emit `finish_task`/agent-state release events (`57f9620d1`).
  - Documented native Unicode JSON sizing parity in `_countCharsInContent` (no `\uXXXX` inflation for CJK/Cyrillic/Greek tool I/O) with regression coverage (`b663337d5`).
- **MCP Exported JSON Schema Nullable Conversion & Empty Basic Auth (`62c207772`, `03ff9b670` / `e267754a`)**:
  - Updated `geminiToJsonSchema` and `adkToMcpToolType` to deep-copy schemas, strip root `nullable`, lowercase type names, and convert `nullable: true` fields into JSON Schema forms (`type: [..., 'null']`, `null` in `enum`, `anyOf` wrapping for `$ref`/applicators) via `lowercaseSchemaTypes` (`62c207772`).
  - Verified and added regression tests confirming `McpTool` and `McpToolset` emit `Authorization: Basic ...` for empty-string usernames/passwords (overriding provider `Authorization` case-insensitively) while omitting the header when either value is `null` (`03ff9b670`).
- **CLI API Server Bounded Debug Trace Retention (`0b7a796d2` / `61c9729f`)**:
  - Capped `ApiServerSpanExporter.traceDict` (`debugTraceEventLimit = 512`) and `InMemoryExporter` spans (`debugSpanLimit = 4096`) and session trace index (`debugSessionTraceLimit = 512`, supporting `gen_ai.conversation.id`), evicting oldest entries first (`0b7a796d2`).

## 2026.12.22+1

- **`AgentRegistry` `cloud-platform` Scope (`60566084d` / `bda511dc`)**:
  - Updated `_defaultAgentRegistryAuthHeadersProvider` to pass `scopes: ['https://www.googleapis.com/auth/cloud-platform']` to default Google access-token resolution (matching upstream `adk-python` `60566084d`), and added `agentRegistryDefaultGoogleAccessTokenResolverForTest` with unit coverage.
- **Direct `LlmAsJudge<BaseCriterion>` Live `BaseLlm` Support (`62f149ef2` / `bda511dc`)**:
  - Updated `_extractJudgeOptions` in `llm_as_judge.dart` to return already-upgraded `JudgeModelOptions` instances directly from `criterion.extra['judge_model_options']` / `judgeModelOptions` so direct `LlmAsJudge<BaseCriterion>` subclasses without `parseCriterion` preserve live `BaseLlm` instances.
- Aligned `adk_mcp` dependency to `^2026.12.22+1` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.22+1` (`adkVersion` remains `'2.17.1'`).

## 2026.12.22

- **Upstream sync baseline (2026-12-22)**:
  - Ported all 16 new code commits from upstream `adk-python` (`cabb13699..ab5c9ec5f`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b4`.
  - Aligned `adk_mcp` dependency to `^2026.12.22` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.22`.
- **Workflow, Agents, Flows & Loader Tools (`eda8f0733`, `46f96de27`, `369dfd3be`, `ab5c9ec5f` / `755d7e6a`)**:
  - Hardened parallel worker retry handling, `transfer_to_agent` resume allowlist validation, loader tool response lookup (`_function_response_utils.dart`), and rewound turn anchoring across `workflow_execution_helpers.dart`, `workflow_nodes_and_edges.dart`, `llm_agent.dart`, `llm_request.dart`, `fallback_model.dart`, `anthropic_llm.dart`, `load_artifacts_tool.dart`, `load_mcp_resource_tool.dart`, `skill_toolset.dart`, and `contents.dart`.
- **Anthropic `httpOptions` & Interactions Text Coalescing (`1f5b37060`, `3e0b74184` / `d61fff7d`)**:
  - Added `timeout` (ms) to `HttpOptions` and forwarded `headers` (case-insensitive deduplication + Vertex tracking-header merge), `timeout`, and `extraBody` across `AnthropicLlm` and `AnthropicRestHttpTransport`.
  - Coalesced streamed Interactions API `text`/`thought_summary` deltas per step index on finalization without mutating partial chunks or merging distinct thought signatures.
- **`ToolOutputClippingPlugin` (`a51ab7d43` / `c8a38ed3`)**:
  - Added web-safe `ToolOutputClippingPlugin` (exported from `adk_dart` and `adk_core`) with `head`, `tail`, and `headTail` strategies, compact JSON-escaping-aware bounds, UTF-16 surrogate-pair safety, media preservation and depth-1 hoisting, `ComputerUseTool` default skip, and optional `saveToArtifact` offload with `maxArtifactBytes` and automatic `load_artifacts` exclusion.
- **Evaluation & CLI Eval Fixes (`31bbccc81..34533f60c` / `732007cf`)**:
  - Fixed GCS eval set and result listings to match only direct files under a trailing-slash prefix (`59c2e4856`), ignored variation selectors / orphaned combining marks and tokenized CJK Extension B individually in `RougeEvaluator` (`e4b2ad8a4`, `fe4260f32`), and switched `passAtK` to integer subtraction before division (`4219cf346`).
  - Moved `newRewindTombstone()` into `artifact_util.dart` (re-exported by `fsspec_artifact_service.dart`), copied session-scoped artifacts (with metadata and tombstones, skipping `user:`) into each fresh session on `numRuns > 1`, and sent a single `InferenceRequest` from `AgentEvaluator.generateInferences` (`5fb8895f1`).
  - Added live `BaseLlm` instance support to `JudgeModelOptions.judgeModel`, `BaseCriterion` (with redaction on serialization), `getEvalMetricsFromConfig`, `_judge_model_utils.dart`, and all judge-based evaluators (`62f149ef2`).
  - Preserved initial `userContent` when later user events contain only function responses (`31bbccc81`), added web-safe `generateResponsesFromSession` / `processQueryWithSession` with per-query queues (`03ea734a4`), and filtered thought parts out of `AgentEvaluator.formatDetailedResultRows` and CLI `convertContentToText` (`34533f60c`).

## 2026.12.21

- **Upstream sync baseline (2026-12-21)**:
  - Ported all 3 new upstream `adk-python` commits (`0a39bd4e6..cabb13699`; `adkVersion` remains `'2.17.1'`); `adk-web` remains at `33b24b4` (no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.21` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.21`.
- **Memory Rewind Hardening (`03ffd0692` / `ce843539`)**:
  - Tracked rewound event IDs and invocation IDs per session in `InMemoryMemoryService` so older session snapshots added after a rewind cannot resurrect rewound events, unseen sibling events, or target-invocation anchors.
- **Unified Flow Model Resolution & Per-Step Cache (`14d5a38f1`, `cabb13699` / `7a1c5485`)**:
  - Added `StepModelCache` on `LlmRequest` (keyed by `live` mode and guarded by agent identity; reset on `sanitizedForModelCall()`) and `_model_resolution.dart` helpers (`suppliesModel`, `resolveModelAsync`, `hasConformanceReplayConfig`, zone-bound `currentBoundLlmRequest` / `runWithBoundLlmRequest`).
  - Routed all LLM flow model reads (`basic.dart`, `output_schema_processor.dart`, `contents.dart`, `interactions_processor.dart`, `agent_transfer.dart`, `base_llm_flow.dart`, `runLive`, `finalizeDynamicInstructions`, `_processAgentTools`, and `_maybeAddGroundingMetadata`) through `resolveModelAsync(..., llmRequest: ...)` while preserving single-arg `_getLlm` override compatibility and conformance replay precedence.
- **Packaging Cleanup (`5e5b044b`)**:
  - Fixed `sqlite://` temp path in `unit4_state_session_memory_parity_test.dart` and added `/var/` to `.pubignore` so stray local temp directories are never created or uploaded.

## 2026.12.20

- **Real MongoDB Driver Integration (`252a9bb4`)**:
  - Added `mongo_dart: ^0.10.10` and wired a real lazy wire-protocol driver (`lib/src/sessions/_mongodb_driver_io.dart`) behind conditional imports (`_mongodb_driver_stub.dart` for web/non-IO, preserving the exact `501,072`-char `adk_core` JS compile smoke bundle).
  - Switched default factories for `MongoDbSessionService`, `MongoDbMemoryService`, `getMongoClient()`, and `MongoDbToolset` from implicit in-memory fallbacks to `MongoDartSessionClient` / `MongoDartClient` (keeping `InMemoryMongoDbSessionClient`, `MongoDbClient.inMemory`, and factory overrides intact for testing).
  - Implemented `MongoDartSessionDatabase` / `MongoDartSessionCollection` with concurrent-safe lazy open, `createIndexes` (including TTL `expireAfterSeconds`), `modernFindOne`/`modernFind`, `insertOne`/`updateOne`/`deleteOne`/`deleteMany`, `modernAggregate` (`maxTimeMS`), Atlas `listSearchIndexes`/`createSearchIndex`, BSON `ObjectId`/`BsonBinary` normalization, and error mapping (`11000` -> `MongoDbDuplicateKeyException`, command/write errors -> `MongoDbOperationFailure`).
  - Added pure-Dart `resolveMongoDbUriForDatabase` supporting `mongodb://`, `mongodb+srv://`, comma-separated replica set seed lists, automatic `authSource=admin` when credentials are present without a DB path or `authSource`, `mongoClientKwargs` forwarding, and `appname=adk-dart` default normalization.
  - Moved `MongoDbOperationFailure` into `mongodb_session_service.dart` (re-exported from `mongodb_memory_service.dart`) and added `'not allowed to do action'` handling to `_isIgnorableIndexError` for Atlas privilege errors.
  - Registered `mongodb://` and `mongodb+srv://` session and memory backends in CLI `ServiceRegistry` (handling multi-host replica set URIs before `Uri.parse`).
  - Verified against live Docker `mongo:7` containers (unauthenticated and SCRAM-SHA-256 authenticated with auto-injected `authSource=admin`), confirming actual `sessions`, `events`, `memories`, and TTL (`memory_ttl`, `expireAfterSeconds: 0`) indexes.
- **Release alignment**:
  - Aligned `adk_mcp` dependency to `^2026.12.20` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.20`; `adkVersion` remains `'2.17.1'` (`adk-python` `0a39bd4e6`, `adk-web` `33b24b4`, no new upstream commits since `2026.12.19`).

## 2026.12.19

- **Upstream sync baseline (2026-12-19)**:
  - Audited the past week of upstream `adk-python` (`af5986850^..a6a10be53`, 135 commits) and `adk-web` (`4b7d115` v1.0.8) and closed 23 partial/edge-case parity gaps (`6048a58b`).
  - Ported upstream `adk-python` commits `a6a10be53..0a39bd4e6` (19 commits; `adkVersion` remains `'2.17.1'`); `adk-web` updated to `33b24b4` (docs-only `README.md` change, browser bundle unchanged).
  - Aligned `adk_mcp` dependency to `^2026.12.19` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.19`.
- **Past-Week Audit Hardening (`6048a58b`)**:
  - Exempted root `Workflow` agents from missing-input checks, enforced empty `invocationId` and `_hasAlternateLlmInputSource` truthiness checks, and fixed `runsBelow` strict-ancestor and `_hasOpenTaskInterrupt` invocation scoping.
  - Added caller `outputSchema` validation on delegated workflow outputs, `RetryConfig.shouldRetry` filter validation, case-insensitive `_schemaAllowsNull`, `ReplayManager` ambiguous interrupt owner & per-owner error sealing, and A2A custom `requestConverter` `toUserParts` enforcement.
  - Hardened DeepSeek-V3.1 inline tool call parsing, LiteLLM empty correlation header suppression, `gemini-3.0rc1` version parsing, public adapter `includeOutputSchema` feature flag defaults, rubric verdict normalization, `LocalEvalService` `inferenceCallCount` & key-order-independent rubric equality, and list-wrapped `parseReasoning`.
  - Hardened MCP `SessionContext` cancel/close startup draining and `McpSessionManager.close()` error isolation, `evaluateRequireConfirmation` `toolContext`-only plans, `AuthHandler.hasExchangeableCredential`, `ToolAuthHandler` 401 budget handling, `BaseTool.fromConfig` (`list`/`tuple`, unannotated `**kwargs`, `Annotated` unions, cross-OS `PurePath`, `ExecuteBashTool`), legacy enum fallbacks, `LangchainTool` `isStructuredTool`, `MongoDbMemoryService` count mismatch `StateError`, and `FsspecArtifactService` `#`/`?`/`%` local filenames.
- **Models, Plugins, A2A, OpenAPI & VMaaS (`2ed51748f`, `68c4781dc`, `9017dc11a`, `d0cc51ed3`, `d256ab00c`, `8686dfd9b`)**:
  - Mapped Apigee reasoning (`thoughts_token_count`) and cached (`cached_content_token_count`) tokens preserving reported `0`.
  - Allowed HTTP PDF `file_uri` for `openai` models in `LiteLlm` with URI/displayName MIME inference and rejected unsupported non-proxied `openai`/`azure` document URLs.
  - Ignored `partial == true` streamed chunks in `ReflectAndRetryModelPlugin.afterModelCallback`.
  - Shared card/client resolution state across `RemoteA2aAgent.clone()` instances and reset resolution/auto-created factory on `cleanup()` in both IO and web stub implementations.
  - Substituted OpenAPI server URL variable defaults (including empty string `""`) before relative/HTTPS-downgrade checks and logged escaped warnings for unfilled placeholders.
  - Added `AgentEngineEnvironment.pause()`, opt-in `idlePauseSeconds`, concurrency locks around `execute`/`readFile`/`writeBytes`, and paused-sandbox resume in `_runWithRetry`.
- **Core Flows, Workflow, State, Rewind & Config Security (`4c4b1b755`, `d46f5f478`, `0cef686bb`, `c6c15ef9b`, `37b946eae`, `62b1abebf`, `7571e70e3`)**:
  - Split multi-turn shared tool response events so each `FunctionResponse` is sent only once under its owning call event.
  - Preserved literal JSON text answers for workflow `RequestInput` object schemas with a string `result` field.
  - Preserved temporal write order for parallel scalar `ToolContext.state` writes via `StateWriteSequence` and stripped internal tracking metadata on merged and single-event returns.
  - Preserved artifact `customMetadata` during `Runner.rewindAsync` when `getArtifactVersion` is available.
  - Blocked `pydantic`, `fastapi`, and private/dunder module segments across all packages in `config_agent_utils.dart`.
- **SQLite Sessions & Traces (`dfb5a2d85`, `98f15af34`, `52f714b03`)**:
  - Kept `SqliteSessionService` `sessions.update_time` strictly increasing using IEEE-754 next-after progression (rejecting overflow/`NaN`) and updated `_sessionMatchesStorageRevision` to `ORDER BY rowid DESC LIMIT 1`.
  - Wrapped `SqliteSessionService.getSession` and `listSessions` reads in single-snapshot `BEGIN` / `ROLLBACK` transactions with decoding outside the lock.
  - Preserved `SpanLink` entries in `SqliteSpanExporter` (`PRAGMA user_version = 4`, `links_json` migration, `TraceState.toHeader()`/`fromHeader()`, malformed entry isolation).

## 2026.12.18

- **Upstream sync baseline (2026-12-18)**:
  - Ported upstream `adk-python` commits `c5571403a..a6a10be53` (33 commits including `v2.17.1` release; bumped `adkVersion` to `'2.17.1'`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.18` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.18`.
- **Models, Schemas & Streaming (`2bc971c15`, `69a9db474`, `5c900bb8b`, `e263c3741`, `4959b1851`, `f6e44cbfa`, `b1f08e605`, `a6a10be53`)**:
  - Treated unversioned Gemini aliases (e.g. `gemini-flash-latest`) as current models via `isGeminiMajorOrNewer` while keeping legacy pre-Gemini-3 exclusions; normalized Anthropic inline image/PDF MIME types and dropped unsupported tool result images.
  - Added `LlmRequest.sessionId` & `LiteLlm` `x-litellm-session-id` proxy header injection; added `urlContextMetadata` across `LlmResponse`, `StreamingResponseAggregator`, `Event`, and persistence layers.
  - Prevented double-counting LiteLLM reasoning tokens with clamping; preserved nullable values in `lowercaseSchemaTypes` and `enforceStrictOpenAiSchema`; renumbered duplicate function call IDs in `populateClientFunctionCallId` & guarded ambiguous workflow interrupt owners; added DeepSeek-V3.1 inline tool call parsing.
- **Agents, Flows, Runners & Workflow (`ad82350c4`, `0aee58651`, `65403237c`, `2b6986a9f`, `f2e6782bf`, `6323360e5`, `9cce97796`)**:
  - Answered failed `TaskAgentTool` delegations with structured error payloads (unless config/invariant/interrupt/closed-queue); validated `temp:_adk_grounding_metadata` after parallel tool calls.
  - Filtered tool sub-branch events out of sliding-window and token-threshold compaction summaries while widening compacted timestamp ranges; defaulted `rerunOnResume` to `true` for transferred `RemoteA2aAgent` nodes.
  - Triggered `onRunErrorCallback` for invocation setup failures (without double-firing); dropped parent pending state deltas superseded by child runs; emitted events for action-only agent callbacks (`EventActions.isNotEmpty`).
- **Sessions & Artifacts (`8b4930707`, `13e808dc0`, `846d01735`)**:
  - Rejected hierarchical artifact name collisions and pruned empty directories in `FsspecArtifactService`; rejected Windows trailing dots/spaces and reserved device names in `FileArtifactService`.
  - Batched `NetworkDatabaseSessionService.appendEvents` in one transaction without pre-commit session mutation, and short-circuited empty/partial-only batches before locking in both `NetworkDatabaseSessionService` and `SqliteSessionService`.
- **Tools, MCP, Auth, Plugins & CLI (`889222270`, `acf67b087`, `fc09331ed`, `d139c00d5`, `b5606d0b1`, `5c12a7feb`, `0e36879bf`, `feedbdb51`)**:
  - Added `SessionContext.runGuarded` transport crash guards in `McpToolset`, shared `evaluateRequireConfirmation` for `LoadMcpResourceTool` and `McpTool`, and shared camelCase/PEM/HITL credential redaction across `DebugLoggingPlugin` and `BigQueryAgentAnalyticsPlugin`.
  - Added non-interactive OAuth2 `client_credentials` exchange in `ToolAuthHandler` (with secret stripping and `CredentialExchangeError` handling in `RestApiTool` / `IntegrationConnectorTool`), enforced `computeProjectId` in `askDataInsights`, hardened `DiscoveryEngineSearchTool` and sandbox template parsing, added `LangchainTool.resolveToolRunner`, and preserved config `env_vars` in `adk deploy agent_engine --api_key`.

## 2026.12.17

- **Upstream sync baseline (2026-12-17)**:
  - Ported upstream `adk-python` commits `2459a46e3..c5571403a` (22 commits including `v2.17.0` release; bumped `adkVersion` to `'2.17.0'`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.17` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.17`.
- **Models, Examples & Workflow (`4be4c461b`, `82d0ec4e7`, `8e6fea923`, `24a2fcc4b`, `4ce0e9bb6`, `3510ebf45`)**:
  - Added `ToolDeclaration.fileSearch` and `LlmToolConfig.includeServerSideToolInvocations` with wire serialization across Gemini API, context cache, conformance recordings, agent tree cloner, and `Gemini._preprocessRequest`.
  - Updated `GeminiDecisionsClassifier.defaultModel` to `'gemini-decision-2'` and unified model resolution across Gemini API and Vertex AI; matched LiteLLM empty `{}` function call args handling.
  - Hardened `example_util.dart` Python string literal escaping, `debug_output.dart` readable/unknown language formatting, and `workflow_execution_helpers.dart` `result` field preservation during workflow resume.
- **Sessions, Memory & Artifacts (`e8c8a136a`, `6574a4fe3`, `038cbc26f`)**:
  - Added `FeatureName.inMemorySessionServiceEventIdIndex` (`defaultOn: false`) with `Expando<_StoredEventIds>` in `InMemorySessionService`.
  - Fixed `InMemoryMemoryService.addSessionToMemory` to preserve turns outside truncated sessions; added Windows invalid character check in `FileArtifactService.saveArtifact`.
- **Auth, Tools & Config (`c5571403a`, `257e0ec69`, `fb1ced5bd`, `72636a792`, `e5d04ec4a`, `cb2629cf9`)**:
  - Added `AuthHandler.getAuthResponseAsync` per-session `lockScope` serialization, `ToolContext.getAuthResponseAsync`, `CredentialManager._loadFromAuthResponse` scope, and async `ToolAuthHandler._getAuthResponse`.
  - Added `GoogleApiToOpenApiConverter` custom method path parameter extraction & discovery metadata, `askDataAgent` pre-flight `getDataAgentInfo` skip, and Spanner `vectorStoreSimilaritySearch` bypass + embedding validation.
  - Fixed enum parameter schema parsing (`renderEnumValue`, `renderEnumMembers`, `jsonSchemaDefault`, `normalizeLegacyEnumSchema`) and made `BaseTool.resolveConfigKwargs` / `fromConfig` strict and web-safe (no `dart:io`), along with `BashToolPolicy.fromJson`, `ExecuteBashTool.fromConfig`, and `VertexAiRagRetrieval.fromConfig` (`configAbsPath`).
- **MCP Session Lifecycle & Race Guards**:
  - Ported upstream `SessionContext.start` cancellation & `close()` double-close guard, `McpSessionManager` detached `close()` / mTLS transport cleanup, and `adk_mcp` epoch guards in `McpRemoteClient` and `McpStdioClient`.

## 2026.12.16

- **Upstream sync baseline (2026-12-16)**:
  - Ported upstream `adk-python` commits `80e48f7ce..2459a46e3` (25 commits; `adkVersion` remains `'2.16.1'`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.16` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.16`.
- **Models, Schemas & Interactions (`db30c8f2f`, `a646e88ae`, `9c47fbb9e`)**:
  - Normalized Interactions API unsuccessful status handling (`failed`, `cancelled`, `budget_exceeded` -> error-only response with usage metadata and deduplicated streaming status updates) and `incomplete` truncation (`MAX_TOKENS` finish reason, `turnComplete: true`, error on thought-only truncation).
  - Added `FeatureName.toolOutputSchemaInDescription` (`TOOL_OUTPUT_SCHEMA_IN_DESCRIPTION`, default off) and `appendResponseSchemaToDescription` with `$ref`/`$defs` normalization, untrusted fence preservation, and per-adapter caps across OpenAI, Anthropic, OCI, Apigee, and LiteLLM (enabled by default).
- **A2A, Auth, Tools & MongoDB (`2459a46e3`, `3ea8101a5`, `8975bce1a`, `ebdb2f0cc`, `8050fff6c`, `ac5a1bcec`)**:
  - Filtered untrusted A2A user message parts via `toUserParts` / `DisallowedUserPartError` (`-32602` invalid params) and stripped nested `finish_task` parts via `withoutNestedFinishTask` in A2A executors.
  - Redacted `serviceAccount` and OAuth2 token fields in `AuthHandler._redactConfiguredSecrets`, implemented hierarchical OpenAPI server URL resolution with HTTPS downgrade protection, added `BaseTool.getConfirmationHint` hook (forwarded by `_PrefixedTool`), and wrapped each MongoDB memory text in its own `Content` with concurrent Vertex single-Content fallback.
- **Workflows, Evaluation & Optimization (`41eda9599`, `c8d13ae90`, `0b1ab1175`, `cf5334bf6`, `e75abd740`, `7d3cee3ad`)**:
  - Added `skipIfExchangeable` auth resume repopulation for non-exchangeable credentials in `ToolNode`, filtered non-answer single-turn model events in `AgentNode`, and rejected `TypedData` in `RetryConfig.exceptions`.
  - Surfaced judge `rationale` and `metadata` in `EvalMetricResultDetails`, `PerInvocationResult`, `AutoRaterScore`, `FinalResponseMatchV2Evaluator` (`parseReasoning`), `HallucinationsV1Evaluator`, `LocalEvalService`, and CLI `prettyPrintEvalResult`; fixed `RubricBasedFinalResponseQualityV1Evaluator` fallback when agent details are missing; and gated GEPA optimizers behind `FeatureName.gepaOptimizer`.

## 2026.12.15

- **Upstream sync baseline (2026-12-15)**:
  - Ported upstream `adk-python` commits `9101195ae..80e48f7ce` (29 commits; `adkVersion` remains `'2.16.1'`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.15` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.15`.
- **Artifacts, Sessions, Memory & Firestore (`5630c88af`, `ea228e2de`, `8ae0d4e42`, `2d24fd90e`, `93ecda37a`, `9ffb6244e`, `a293753e4`)**:
  - Normalized `InMemoryArtifactService` sessionless key encoding and hardened `FileArtifactService.deleteArtifact` to tolerate concurrent file removal while still propagating permission errors.
  - Coerced non-native `app:`/`user:` state values to JSON-safe forms in `FirestoreSessionService` while preserving native `DateTime`/`Uint8List` values and wired `structuredQuery['where']` filters on `HttpFirestoreDatabaseClient`.
  - Bounded `FirestoreMemoryService.searchMemory` to a single `array_contains_any` query (up to 30 keywords, 1,499 chars max per token) and propagated query failures.
  - Added version-aware binary `utf8mb4` collation (`utf8mb4_nopad_bin` / `utf8mb4_0900_bin` / `utf8mb4_bin`) for MySQL/MariaDB session/event keys in `NetworkDatabaseSessionService`.
  - Preserved distinct RAG memory events sharing a timestamp in `VertexAiRagMemoryService` and applied rewind deltas with invocation anchors in `InMemoryMemoryService`.
- **Models, Streaming, Caching & Live (`b41a974d2`, `2e10afcbd`, `fd5fec1d7`, `bd2b78bc7`, `d4b13d4c8`)**:
  - Counted tool calls/responses, media parts (258 tokens), and code execution payloads when sizing context caches in `GeminiContextCacheManager`.
  - Preserved empty `[]` and `{}` containers in `StreamingResponseAggregator` partial function call args.
  - Added HTTP `529` to transient retry/fallback status codes across `retryHttpStatusCodes`, `FallbackModel`, `ApigeeLlm`/`ChatCompletionsHttpClient` (including empty `httpStatusCodes` defaults), `GeminiStt`, `GeminiTts`, and `GeminiRestApiClient`.
  - Stopped forcing `session_resumption.transparent = true` on Live reconnect in `BaseLlmFlow._applyLiveSessionResumptionHandle`.
- **Tools, MCP, Code Execution, URL Validation & A2A (`e86cf9adc`, `67d543240`, `2255add20`, `7c28c38a3`, `80e48f7ce`)**:
  - Kept DOCX paragraphs whole across `p`-prefixed XML tags (`<w:proofErr>`, `<w:pPr>`, `<w:ptab/>`) and guarded against unclosed-tag backtracking in `load_artifacts_tool.dart`.
  - Reported nonzero `ContainerCodeExecutor` exit codes with empty stderr as errors.
  - Added `App` support in `buildMcpRunner` and `AdkAgentMcpServer`.
  - Added `validateProjectId` and RFC 1123 DNS-label location validation in `gda_headers.dart`, `mtls_utils`, `askDataInsights`, and `data_agent_tool.dart`, plus A2A default client cookie non-persistence docs/tests.
- **Workflow, Runners, Sessions & Abort (`6de0de67c`, `cbdebcb6e`, `f31399741`, `41368ebb9`, `42151c7d1`, `cf99e9ff8`)**:
  - Accepted nullable and list-typed schemas in `SetModelResponseTool` and `validateNodeData` while preserving required `null` values.
  - Propagated `useAsOutput` dynamic child outputs to caller successors (`_delegatedOutput`) without emitting duplicate parent events.
  - Tracked `unstoredEventCount` on `Session` via `addUnstoredEvent`/`removeUnstoredEvent` so temporary workflow LLM input events do not alter `SessionWriteBuffer` versions.
  - Flushed pending buffered session writes before abort sealing (`flushSessionForAbortSeal`, `supportsSessionFlush`, `flushLiveSession`) and preserved finished parallel plain tool responses on abort (`buildAbortEvents(..., keptEvents: ...)`).
- **Evaluation & Plugins (`92eb09709`, `decea1351`, `c8e616b14`)**:
  - Added `App.unvalidated` and `_buildEvalRunnerApp` in `EvaluationGenerator` so evals wrap bare agents/apps cleanly without deprecated `plugins=` arguments or mutating caller `App` instances.
  - Counted streamed model generations once across chunks via in-memory `Invocation.inferenceCallCount` in `EvaluationGenerator` and `InferenceCallCountV1Evaluator` (omitted from JSON).
  - Added `BigQueryAgentAnalyticsPlugin` `_TraceManager.popAgentSpan` to unwind orphaned child spans safely while guarding by agent name.

## 2026.12.14

- **Upstream sync baseline (2026-12-14)**:
  - Ported upstream `adk-python` commits `5b3096eb3..9101195ae` (`adkVersion` remains `'2.16.1'`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.14` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.14`.
- **Evaluation (`9101195ae`)**:
  - Added optional `SessionInput.events` to seed prior conversation turns directly into newly created evaluation sessions (deep-copied, marked restored via `markRestored`, dropped if `partial`, state deltas applied via `appendEvent`, and skipped when a pinned `sessionId` reuses an existing session).
  - Forwarded `initial_session.events` in `convertEvalSetToModernSchema` (`local_eval_sets_manager.dart`) and preserved `events` in `LocalEvalService` `_withoutPinnedSessionId`.
- **Models & Transport (`ca937f769`, `9b74f855`)**:
  - Added `FunctionCallingConfigMode.validated` and refactored `ApigeeLlm.buildChatCompletionsPayload` (`_buildToolChoice`) to map `allowedFunctionNames` and `VALIDATED` (single-name `ANY` -> named function `tool_choice`, multi-name/restricted `AUTO`/`VALIDATED` -> `allowed_tools`, ordered deduplication, undeclared-name `ArgumentError` validation, and prompt-cache-safe `tools` preservation).
  - Added request and SSE idle timeouts to `GeminiRestHttpTransport`.
- **Session & Memory Audit Hardening (`d3aea819..a2f8276d`)**:
  - Hardened `InMemorySessionService`, `SqliteSessionService`, `NetworkDatabaseSessionService`, `DatabaseSessionService`, `VertexAiSessionService`, `MongoDbSessionService`, `FirestoreSessionService`, and `RedisSessionService` (`prepareTables`, `close`, growable collections, full `Event`/`Part` field round-trips, MongoDB JSON state buckets and `AlreadyExistsError` pre-checks, Vertex 400 `raw_event` fallback retry, microsecond timestamps, and `redactDbUrl`).
  - Hardened `InMemoryMemoryService`, `SqliteMemoryService`, `VertexAiMemoryBankService`, `VertexAiRagMemoryService`, `MongoDbMemoryService`, and `FirestoreMemoryService` (`unorm.nfc` normalization, LIKE matched-token ranking, FTS rebuild on enable, read-only guards, `ingestEvents` default path, pre-retrieval `ragFileIds` scoping, `$unset expire_at`, deterministic SHA-256 fallback IDs, strong `BaseMemoryService?` typing, `loadMemory` top-level helper, `PreloadMemoryTool` alignment, and complete barrel exports).

## 2026.12.12

- **Upstream sync baseline (2026-12-12)**:
  - Ported upstream `adk-python` commits `4fcf00dab..5b3096eb3` (23 commits; `adkVersion` remains `'2.16.1'`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.12` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.12`.
- **Core, Artifacts, Sessions & A2A (`af5986850`, `2e7259dec`, `8834257be`, `978e460fc`, `2139500aa`)**:
  - Updated `Runner.runAsync` to reject empty root `LlmAgent` sessions without `newMessage`, `invocationId`, or alternate input sources (and avoid auto-creating empty sessions on invalid calls), while keeping source `partial` flags when `onEventCallback` returns `partial: null`.
  - Normalized `sessionId == null` in `InMemoryArtifactService` and `GcsArtifactService` to address the `user:` namespace consistently with `FileArtifactService`.
  - Implemented `SqliteSessionService.appendEvents` (`supportsBatchAppendEvents => true`) to persist batched non-partial events and derived state deltas in a single atomic SQLite transaction.
  - Hardened JSON-mode serialization in `EventActions` (`_coerceBytesInValue`) and A2A `event_converter` (`_serializeMetadataValue`) for `DateTime`, `Uint8List`, `Set`/`Iterable`, `Enum`, `Uri`, and `toJson()` objects.
- **Flows, Auth, MCP & OpenAPI (`055991835`, `5b3096eb3`, `3100b9f05`, `cecb9de85`, `f8ae18ed0`, `44eda109c`, `d78434ee4`)**:
  - Added `hasRelayableOtherAgentParts` and updated `getCurrentTurnContents` to skip non-relayable peer events when `includeContents == 'none'`.
  - Extracted `resolveToolsetCredentials` and wired it into `AuthLlmRequestProcessor` and `RequestConfirmationLlmRequestProcessor` so toolset credentials are populated before resuming paused tool calls.
  - Added `credentialKey` and `includeOutputSchema` (with 16,384-char cap and bounded warning cache) on `McpTool`, `McpToolset`, and `McpToolsetConfig`, and ensured `adkToMcpToolType` emits valid object `inputSchema` for parameterless tools.
  - Normalized parameterized media types and `text/plain` / `application/octet-stream` charset encoding in `RestApiTool`.
- **Evaluation & Workflow (`5d9f3dfc2`, `00c2a6f55`, `a007a1ff5`, `c806aed79`, `5c67a37b9`, `ae27ff8b6`)**:
  - Exported `defaultEfficiencyMetrics` and updated `aggregateEvalCaseResults` to treat efficiency metrics as lower-is-better (including `min_over_runs`) while preserving `EvalStatus.informational`.
  - Updated `LocalEvalService.evaluate` to clone invocations and rubrics before evaluation so caller `InferenceResult` objects are never mutated, and updated `DefaultAutoRaterResponseParser` to match verdicts strictly by first token.
  - Added `shouldRetry` and `getRetryDelay` methods to `WorkflowRetryConfig`, updated `ToolNode` to pause when `beforeToolCallback` requests confirmation or auth (and skip already-consumed auth resumes), and narrowed `_schemaExpectsText` / `_validateWorkflowResumeResponse` for list/union schemas.

## 2026.12.11

- **Upstream sync baseline (2026-12-11)**:
  - Ported upstream `adk-python` commits `f1017e14d..4fcf00dab` (39 commits; `adkVersion` bumped to `'2.16.1'` per `c30a93cd6`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.11` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.11`.
- **A2A, Core, Memory & Workflow (`c30a93cd6`, `62b135e8c`, `5035d67b4`, `c1326e0f1`, `99e8524bb`, `3a5027d8d`, `50d22fcc5`, `7b4b0335f`, `f530127f5`, `60e567bd2`)**:
  - Added `a2aClientErrorCode` (`'A2A_CLIENT_ERROR'`) for client-side `RemoteA2aAgent` failures with nested-hop remapping to `a2aTaskFailedErrorCode`, marked `a2aExperimental` `@Deprecated` with updated default warning text, added non-thought text fallback when `finish_task` completes without a matching call, preserved `stateDelta`/`artifactDelta` working status updates in `convertEventToA2aEvents` and last status message in `TaskResultAggregator`, and kept metadata-only empty-part A2A messages.
  - Unified Unicode combining-mark tokenization in `memory/_utils.dart` for `InMemoryMemoryService` and `SqliteMemoryService`, added `environmentLogSummary` in `ManagedAgent`, added JSON-safe sanitization in `getStructuredModelResponse`, and preserved JSON schema `properties` defaults in `validateWorkflowResumeResponse`.
- **Tools, Skills, Models, OCI, MCP & GKE (`aebfa18aa`, `dae3482a5`, `3e708023f`, `cb046c5f7`, `85690f8b0`, `da232f88b`)**:
  - Added empty-body `message` + status code in `RestApiTool` 2xx non-JSON responses, preferred `SKILL.md` over `skill.md` in `listSkillsInGcsDir`, omitted `reasoning_content` for Groq in `LiteLlm`, mapped OCI finish reasons (`STOP`/`MAX_TOKENS`/`SAFETY`/`FINISH_REASON_UNSPECIFIED`) with error `LlmResponse` on empty non-STOP replies, added bounded drain on `SessionContext.close` timeouts, and added `GkeCodeExecutor` sandbox warmpool/connection config support.
- **Evaluation (`87bf5921c`, `083cbfaf6`, `51d74bac0`)**:
  - Dropped rewound turns and skipped empty state-only buckets in `EvaluationGenerator.convertEventsToEvalInvocations`, serialized non-JSON tool values and stripped inline media bytes in `HallucinationsV1Evaluator` / `RubricBasedMultiTurnTrajectoryEvaluator`, and added `generateContentWithTimeoutRetry` + `HttpRetryOptions.jitter` across LLM-backed evaluators.
- **Plugins, Integrations & Classifiers (`c4b62febb`, `89a764e1b`, `4fcf00dab`, `6d44e7965`, `c3578d2d1`, `e3231dc5e`, `2b46f6625`)**:
  - Added configurable `maxContentLength`/`maxArgsLength` to `LoggingPlugin`, held back partial SSE text and grounding metadata in `ModelArmorPlugin`, and staged `LLM_REQUEST` emission in `BigQueryAgentAnalyticsPlugin` until the first subsequent boundary (`afterModelCallback`, `onModelErrorCallback`, `onEventCallback`, `afterAgentCallback`, `onAgentErrorCallback`, `afterRunCallback`, `onRunErrorCallback`, `flush`, `shutdown`).
  - Added ADK client-info headers (`x-goog-api-client`) to default `HttpFirestoreDatabaseClient` instances, unified `GcsBackendAdapter.createObject` onto a single `pipeFile(..., finalizeOnClose: true)` call with `gcsfs >= 2026.12.0` validation, and added multi-question `questions`, `routeQuestion`, `routeFn`, and `routes` support to `ClassifierNode`.

## 2026.12.9

- **Upstream sync baseline (2026-12-09)**:
  - Ported upstream `adk-python` commits `9438237f7..f1017e14d` (38 commits; `adkVersion` remains `'2.16.0'`); `adk-web` remains at `v1.0.8` (`4b7d115`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.9` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.9`.
- **Core, Flows, Sessions, A2A & Workflow (`0a9d84622`, `91ee804d2`, `2d7f26514`, `678d88749`, `137176d22`, `dfb8b6868`, `85662c999`, `17717fe36`)**:
  - Scoped `is_user_input` in `RemoteA2aAgent` converters to `author == 'user'`, enforced SHA-256 `deriveScopedSessionId` in `LangGraphAgent` and `code_execution.dart`, deduplicated relayed `Event`s in `getContents` and copied non-text relayed parts, added one-time multi-`appName` warning on `VertexAiSessionService`, added `authConfig` to workflow `FunctionNode`, finalized callback responses in `BaseLlmFlow` CFC, filtered active events in `findPreviousInteractionState`, and ensured `adk_request_confirmation` is recognized by `extractEventInterruptIds` fallback.
- **Models & Caching (`4aed406bb`, `19e61f794`, `5eabd69f2`, `05553b341`, `354f60cc4`)**:
  - Added `lib/src/utils/genai_api_version.dart` to send `v1beta` per request for default Gemini Developer API clients across `generateContent`, `connect` (Live), `ManagedAgent`, and `GeminiContextCacheManager` (`GeminiVersionedCacheClient`).
  - Dropped `stopSequences` with a warning on `OpenAIResponsesLlm`, added `warnIfAnyModeWithGroundingOnlyTools`, quoted untrusted tool responses with fencing markers + preamble in `Gemma`, and rejected partially valid/malformed streamed tool-call delta merges in `ApigeeLlm`.
- **Tools, Schemas, mTLS, Simulator & Artifacts (`5745c06fa`, `624374a67`, `fbe79d83c`, `526e379d3`, `57221356b`, `ff1c1210f`, `5d64b2ade`)**:
  - Rejected empty/whitespace/`null` path parameters in `RestApiTool`, unified `reservedToolNames` and skipped colliding prefixed tools in `BaseToolset.getToolsWithPrefix`, supported `.mtls.sandbox.googleapis.com` and `.p.googleapis.com` in `mtls_utils`, isolated `AgentSimulatorEngine` state stores per session, bounded `dereferenceSchema` (`maxDepth=32`, `maxExpansions=2048`), added service-account token caching/eviction + 401 retry/mTLS cache clear in `ToolAuthHandler`/`RestApiTool`, and decoded XML entities/char refs in DOCX artifacts.
- **Optimization, Fsspec & Classifiers (`116767aef`, `a6ece03cb`, `444893ebc`, `f1017e14d`, `72988bf4b`)**:
  - Enforced single-parent `subAgents`, cycle detection, duplicate child-name rejection, shared `AgentTool` memoization, and `BuiltInPlanner.thinkingConfig` merge precedence in `AgentTreeCloner`.
  - Added opt-in `GridSearchScheduler.successiveHalving` and `seed` to `GridSearchAgentOptimizerConfig`.
  - Added `getAuthenticatedUrl` and `getSignedUrl` to `FsspecArtifactService`, and added Web-safe Vertex AI endpoint & ADC/`VertexDecisionsCredentials` support to `GeminiDecisionsClassifier`.

## 2026.12.8

- **Upstream sync baseline (2026-12-08)**:
  - Ported upstream `adk-python` commits `c6e23e1e7..9438237f7` (21 commits; `adkVersion` remains `'2.16.0'`); `adk-web` remains at `v1.0.8` (`4b7d11542`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.8` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.8`.
- **Live Context Updates, Cancellation & Cache Sizing (`11def2b3a`, `0172246c8`, `4f9780792`, `7edd10e51`, `f0e4338a1`)**:
  - Added `ContextUpdater` (`lib/src/live/context_updater.dart`), `RunConfig.enableLiveContextUpdates`, `BaseLlmConnection.supportsContextUpdate`, and `BaseLlmFlow.runLive` wiring to push updated system instructions and tool declarations when session state changes or a turn ends.
  - Updated `GeminiLlmConnection.sendContextUpdate` so an empty string clears `systemInstruction`, added `isGemini3OrNewerLive` (keeping `isGemini3XLive` as a forwarding alias), propagated `sendTask` errors/aborts during `runLive` teardown, and updated `ContextCacheRequestProcessor` to prefer `initialPromptTokenCount` over cumulative `promptTokenCount`.
- **OAuth2 State Pinning, Plugin Callbacks, Examples & Workflow (`70ea6496b`, `372c89a1a`, `8a33b0629`, `d42044e59`, `d95678cb3`)**:
  - Added constant-time UTF-8 OAuth2 state validation and pinning in `storeAuthResponse` and `findWorkflowAuthRequestConfig` (`lib/src/auth/auth_resume.dart`, `lib/src/auth/auth_preprocessor.dart`, `lib/src/workflow/workflow_nodes_and_edges.dart`).
  - Updated `SaveFilesAsArtifactsPlugin` and `MultimodalToolResultsPlugin` to return `null` on unhandled paths, rendered `FunctionResponse` items in `convertExamplesToText` as JSON, added `_toJsonSafe` rich-type serialization in workflow node content helpers, and added `error.body` fallback in `DynamicNodeFailError` when streaming `response.text` throws.
- **OpenAI, GDA Tools, MCP, Fsspec GCS & BigQuery Views (`9438237f7`, `fba0a862d`, `f17b433b6`, `e8503aac1`, `e25c8e473`, `de169d929`)**:
  - Updated `OpenAIResponsesLlm` to send unchained/non-overridden `systemInstruction` as the leading `developer` message in `input`.
  - Added `gdaHeaders` (`x-goog-api-client: GOOGLE_ADK gda-tool/<tool_name>`) across `data_insights_tool.dart` and `data_agent_tool.dart`.
  - Added `BucketLayout` / `syncLookupBucketLayout` Rapid GCS detection in `GcsBackendAdapter._isRapidBucket`, hard-link output size verification in `ContainerCodeExecutor`, and stale-view inspection (`BigQueryStoredViewInspector`) plus bounded parallel analytics view creation in `BigQueryAgentAnalyticsPlugin`.

## 2026.12.7

- **Upstream sync baseline (2026-12-07)**:
  - Ported upstream `adk-python` commits `b454d287d..c6e23e1e7` (3 commits; `adkVersion` remains `'2.16.0'`); `adk-web` remains at `v1.0.8` (`4b7d11542`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.7` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.7`.
- **A2A Security & `FileUriPolicy` (`cd370b4d6`, `c6e23e1e7`)**:
  - Added `FileUriPolicy`, `FileUriContext`, `DisallowedAction` (`placeholder`, `drop`, `reject`), `DisallowedFileUriError`, and `defaultFileUriPolicy` (`lib/src/a2a/converters/file_uri_policy.dart`, exported from `lib/a2a.dart` and `lib/adk_dart.dart`).
  - Default-denied caller-chosen A2A file URIs in `convertA2aPartToGenaiPart`, `makeA2aPartConverter`, and `FunctionResponse.parts` filtering (`lib/src/a2a/converters/part_converter.dart`), replacing disallowed URIs with sanitized placeholders (`isFileUriPlaceholder`) unless explicitly admitted.
  - Stripped file URI placeholders alongside `FunctionResponse` in `convertA2aRequestToAgentRunRequest`, prevented synthetic HITL prompts from file URI placeholders and caught `DisallowedFileUriError` in `event_converter.dart`, validated `A2aAgentExecutorConfig`/`A2aRemoteAgentConfig` mutual exclusivity, and raised `A2aInvalidParamsError` (`-32602`) before `submitted` in `A2aAgentExecutor`.
- **Workflow (`2fbd38dfb`)**:
  - Added `Graph` (`lib/src/workflow/workflow_nodes_and_edges.dart`) with `Graph.validateGraph()` reachability and terminal-node computation, and validated graphs passed directly to `Workflow(..., graph: ...)` as well as `Workflow.copyWith` and `Workflow.clone` (`lib/src/workflow/workflow.dart`).
- **Packaging, CLI & Documentation**:
  - Added `dotSrc` and `dark_mode` handling in `adk` web graph endpoints (`c230f5ea`), resolved `Isolate.packageConfig` and merged configs in `adk web`/`adk run` Dart agent bridge (`3f75a138`), optimized `.pubignore` across all 5 packages (`91e7ca61`), shipped `AGENTS.md` and `skills/` in `adk_dart`/`flutter_adk` (`6cf24dcc`), and cleaned up `README.md` links and Effective Dart API docs (`0c4df0f7`, `2c1f27f3`).
- **Tests**:
  - Added `test/upstream_dec07_workflow_graph_parity_test.dart` and `test/upstream_dec07_a2a_file_uri_policy_parity_test.dart`.

## 2026.12.6

- **Upstream sync baseline (2026-12-06)**:
  - Ported upstream `adk-python` commits `84e103b79..b454d287d` (6 commits, `adkVersion` remains `'2.16.0'`); `adk-web` remains at `v1.0.8` (`4b7d11542`, no new upstream commits).
  - Aligned `adk_mcp` dependency to `^2026.12.6` and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.6`.
- **Environment, Live & Models (`d7a9a0a39`, `416c5e03f`, `a14064c4b`)**:
  - Added `BaseEnvironment.release(Context ctx)` default no-op lifecycle hook and updated `initialize()`/`close()`/`EnvironmentScope.shared` docs (`lib/src/tools/environment/`).
  - Extended Gemini 3 Live handling to Gemini 4 and newer Live models (`isGeminiLiveTranslate`, `isGemini4OrNewerLive`, updated `isGemini3XLive`) and stripped `proactive_audio` / `proactiveAudio` for Gemini 4+ Live while preserving other proactivity fields (`lib/src/utils/model_name_utils.dart`, `lib/src/flows/llm_flows/basic.dart`, `lib/src/models/gemini_llm_connection.dart`).
  - Paired streamed `step.delta` `function_result` chunks with `step.start` metadata (`InteractionsStreamState.functionResultStepsByIndex`) so `call_id` and `name` are read from the step start with fallback to legacy delta fields (`lib/src/models/interactions_utils.dart`).
- **Code Execution & Pure-Dart Live / Sandbox Transports (`80e438b63`, `138aae15`, `9594679d`, `0b081566`)**:
  - Stored `AgentEngineSandboxCodeExecutor` session-to-sandbox bindings in a bounded in-process LRU map (max 1024) guarded by per-session async locks instead of caller-writable `session.state['sandbox_name']`, with Agent Engine ownership validation and numeric project ID binding normalization (`lib/src/code_executors/agent_engine_sandbox_code_executor.dart`).
  - Added pure-Dart Gemini Live API WebSocket transport (`BidiGenerateContent`, web WebSocket support, live `toolCallCancellation`), pure-Dart REST `HttpAgentEngineSandboxClient`, serializer/LRO helper deduplication, and updated examples (live bidi, callbacks, OpenAPI).
- **Workflow (`b20736916`, `b454d287d`)**:
  - Restored transient single-turn node input before the first active node event on workflow resume (matching timestamp) and removed it on exit (`lib/src/workflow/workflow.dart`).
  - Preserved per-item `rerunOnResume` across `Node` cloning (`parallelWorker`, `maxParallelWorkers`, `itemRerunOnResume`, `hasExplicitRerunOnResume`, `resolveClonedRerunOnResume`) and cloned `LlmAgent` inside `buildNode` instead of mutating in place (`lib/src/workflow/workflow_nodes_and_edges.dart`).
- **Web/WASM & Tests**:
  - Aligned `lib/src/utils/mtls_utils_stub.dart` signatures with `mtls_utils_io.dart` and switched `lib/src/tools/environment/daytona_environment.dart` to conditional `base_environment.dart`.
  - Added `test/upstream_dec06_env_live_interactions_parity_test.dart`, `test/upstream_dec06_sandbox_bindings_parity_test.dart`, and `test/upstream_dec06_workflow_parity_test.dart`.

## 2026.12.4

- **Upstream sync baseline (2026-12-04)**:
  - Ported upstream `adk-python` `v2.16.0` (`36873b39e..84e103b79`, 15 commits); `adk-web` remains at `v1.0.8` (`4b7d11542`, no new upstream commits).
  - Bumped `adkVersion` to `'2.16.0'`, aligned `adk_mcp` dependency to `^2026.12.4`, and bumped all monorepo packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.4`.
- **Telemetry & Workflow**:
  - Stamped `gcp.vertex.agent.invocation_id` on workflow/node OpenTelemetry spans (`lib/src/telemetry/node_tracing.dart`, re-exported via `lib/src/telemetry/_instrumentation.dart`).
  - Cleared failed attempt results on workflow resume (`state.route = null` on direct errors in `lib/src/workflow/workflow_execution_helpers.dart`, and evicting failed `completed`/`sequence` entries gated on `eventPathBuilder == childPath` in `lib/src/workflow/replay_manager.dart`).
- **Evaluation & Models**:
  - Fixed ROUGE-1 tokenization for unspaced scripts (Thai, Lao, Khmer, Myanmar) via Unicode character-level fallback in `_UnicodeAwareTokenizer.tokenize` (`lib/src/evaluation/final_response_match_v1.dart`).
  - Tightened LLM-as-a-judge verdict parsing (`_extractLabelValue`, `parseCritique`) to support `Verdict`/`Valid`/`Invalid` headers, markdown bold/italic formatting, and last-match extraction (`lib/src/evaluation/final_response_match_v2.dart`).
  - Hardened Gemini Interactions streaming against malformed or non-object streamed function-call JSON arguments via `InteractionsStreamState.hasParseError` (`lib/src/models/interactions_utils.dart`).
- **Integrations (`GroundingPlugin`)**:
  - Added session/turn scoped facts (`FactScope`, `_FactStore`, `registerFact`, `deleteFact`, `clearFacts`) and `agentNames` filtering to `GroundingPlugin` (`lib/src/integrations/discovery_engine/`).
- **Plugins (BigQuery Agent Analytics) & MCP**:
  - Updated BQAA eval SQL (`lib/src/plugins/_bigquery_agent_analytics_eval_sql.dart`) with `content_text_summary`, inline sentinel filtering, `AGENT_TRANSFER` ordering (`event_seq = 4`), and paired empty `transfer_to_agent` `function_response` via `ARRAY_CONCAT_AGG`.
  - Added case-insensitive schema field comparison/merging (`schemaFieldsMatch`, `mergeSchemaFields`) and write retry/error logging hardening (`409`/`429`/`500`/`503`/`504`, `TimeoutException`, `runtimeType`) in `lib/src/plugins/bigquery_agent_analytics_models.dart` and `bigquery_agent_analytics_plugin.dart`.
  - Restricted MCP mTLS to HTTPS URLs (`McpSessionManager.shouldUseMtlsForConnection`) and guarded `SessionContext.close({Duration? timeout})` against hanging or failing teardown.
- **Tests**:
  - Added `test/upstream_dec04_v2_16_parity_test.dart` covering all `v2.16.0` parity units.

## 2026.12.3

- **Packaging & pub.dev fixes**:
  - Anchored root-only patterns in `.pubignore` (`/examples/`, `/docs/`, etc.) so `lib/src/examples/` is included in published archives.
  - Widened `mysql_client_plus` dependency constraint to `'>=0.1.3 <0.3.0'` for `0.2.0` compatibility.
- **Web & WASM compatibility (`adk_core.dart`)**:
  - Replaced `dart:io` usage in `adk_core.dart` and evaluation models (`eval_config.dart`, `eval_metrics.dart`, `eval_result.dart`, `eval_case_result_multi_run_aggregator.dart`) with conditional `_stub.dart` / `_io.dart` exports and `package:http` transport, enabling clean `dart compile wasm` compilation.
- **Runtime & tooling updates**:
  - Added VM conditional reflection schema inference and mixed-parameter invocation to `FunctionTool`, pure-Dart Google Cloud Speech REST recognizer, and Kubernetes GKE REST client.
  - Added pure-Dart A2A HTTP JSON-RPC 2.0 & SSE client (`HttpA2aClient`, `DefaultA2aClientFactory`, VM/Web conditional split).
  - Added pure-Dart Vertex AI RAG `RestVertexAiRagClient.uploadFile` (`multipart/related`).
  - Added pure-Dart GCS V4 Signed URL generator (`generateGcsV4SignedUrl`, `RsaPrivateKey`, local RSA-SHA256 + IAM `signBlob` fallback).
  - Added Google Maps Secret Manager regional endpoint auto-detection (`projects/*/locations/{loc}/secrets/...`) and `http.Client` injection.
  - Bumped all workspace packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.3`.

## 2026.12.2

- **Upstream sync baseline (2026-12-02)**:
  - Ported upstream `adk-python` commits `30737fa45..36873b39e` (12 commits); `adk-web` remains at `v1.0.8` (`4b7d11542`, no new upstream commits).
- **Code execution artifact naming (`3b4c72e99`)**:
  - Updated `lib/src/flows/llm_flows/code_execution.dart` (`_saveImageArtifactsAndYield` / `_uniqueFileName`) so each code execution image is saved as its own artifact with unique filename deduplication (`<stem>_1<ext>`, `<stem>_2<ext>`, etc.).
- **Eventarc feature promotion (`e35763142`)**:
  - Promoted `FeatureName.eventarcToolset` and `FeatureName.eventarcToolConfig` from `FeatureStage.experimental` to `FeatureStage.stable` (`defaultOn: true`) in `lib/src/features/_feature_registry.dart` and removed experimental feature gates from `EventarcToolset`.
- **Remote sandbox workspace containment (`b72f46698`)**:
  - Added and exported `resolveSandboxPath` in `lib/src/tools/environment/base_environment.dart` (`lib/adk_dart.dart`, `lib/tools.dart`) and validated paths before sandbox initialization/I/O across Daytona (`integrations/daytona` & `tools/environment`), E2B, OpenSandbox, and AgentEngine/VMaaS environments.
- **Auth & OpenAPI validation (`5a3f7931c`)**:
  - Updated `InMemoryCredentialService` and `SessionStateCredentialService` so empty `credentialKey` returns `null` on `loadCredential` and throws `ArgumentError` on `saveCredential`.
  - Added `jsonToAuthScheme` and `jsonToAuthCredential` helpers in `lib/src/tools/openapi_tool/auth/auth_helpers.dart`, wired JSON auth parsing into `RestApiTool` and `IntegrationConnectorTool`, and rejected unresolved `$ref` in `RestApiTool` `requestBody` and `mediaTypeObject['schema']`.
- **Tests & package sync**:
  - Added regression coverage in `test/upstream_dec02_parity_test.dart` and updated Eventarc stage assertions.
  - Bumped all workspace packages (`adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, `flutter_adk`) to `2026.12.2`.

## 2026.12.1

- **Upstream `adk-python` Parity (`bee78e7ce..30737fa45`)**:
  - Updated `adkPackageVersion` to `'2026.12.1'` (`adkVersion` remains `'2.15.1'`).
  - **Compaction (`9f0ed1f83`)**: Updated `_extractPromptTokenCount` in `lib/src/apps/compaction.dart` to prefer `initial_prompt_token_count` / `initialPromptTokenCount` (falling back to `prompt_token_count` / `promptTokenCount`) so multi-hop Gemini continuations do not trigger premature token-threshold compaction, and added `initialPromptTokenCount` to `GeminiUsageMetadata`.
  - **Models / LiteLlm (`cd867daa9`)**: Preserved empty-text signed Anthropic thinking blocks (`text: ''`, non-empty `thoughtSignature`) in `_aggregateStreamingThoughtParts` and `_contentToMessageParams` (`lib/src/models/lite_llm_message_converter.dart`) while keeping opaque signature-only parts (`text == null`) excluded.
  - **Artifacts (`6700fc9cc`)**: Preserved `FileData.displayName` under `adkDisplayName` metadata on save and restored it on load for URI-backed artifacts across `GcsArtifactService` (in-memory & live HTTP) and `FsspecArtifactService`.
  - **Evaluation (`0cbbe7ca4`)**: Added `AgentEvaluator.formatDetailedResultRows` in `lib/src/evaluation/agent_evaluator.dart` and wired `printDetailedResults` so `null` `score` and `threshold` values render as empty cells (`''`) without throwing or discarding evaluation results.
  - **A2A (`a4929329c`)**: Added `A2aTaskStore`, `InMemoryA2aTaskStore`, and `BoundedA2aTaskStore` (`lib/src/a2a/utils/bounded_task_store.dart`, exported from `a2a.dart` and `adk_dart.dart`) enforcing creator-only task scoping, 1-hour terminal-state TTL (`completed`, `failed`, `canceled`, `rejected`), and 10,000-task LRU eviction; wired as the default in `toA2a` and `A2aApplication`.
  - Verified `adk-web` remains aligned with `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).
- **Parity & Security Audit Fixes (`4ebae9f8..8146a985`)**:
  - Hardened A2A security/wire protocol, tool auth/shell/SSRF/zip guards, code-executor sandboxes, telemetry scopes/metrics/exporters/redaction, `ModelArmor` fail-closed behavior, S3 SigV4, `VMaaS`, `AgentRegistry` revocation, `LiveKit`, `Workflow` `ToolNode` HITL/graph validation, live cache/streaming cleanup, and evaluator polarity/audio simulator parity.

## 2026.11.29

- **Full `adk-python` Runtime, Engine & API Parity Audit (`bee78e7ce`)**:
  - Updated `adkPackageVersion` to `'2026.11.29'` (`adkVersion` remains `'2.15.1'`).
  - **Runner, Flows & Compaction**: Aligned `Runner` (`autoCreateSession = false` default, `app`/`agent`/`plugins` validation, `InvocationContext`, `RunConfig`, event compaction, resume flow) and `BaseLlmFlow` / `SingleFlow` processors (dynamic instruction fencing/routing, context cache, code execution, `UnimplementedError` live fallback).
  - **Tools, Agents & Workflow**: Aligned tool execution, `request_confirmation`, `set_model_response`, auth helpers, `BaseAgent`/`LlmAgent`/`LoopAgent`/`ParallelAgent`/`SequentialAgent`, `agent_transfer`, `Workflow` event-driven scheduler/`JoinNode` loop reactivation/`ReplayManager`, `RemoteA2aAgent` task isolation, and `AgentConfig` (`Agent` alias).
  - **State, Sessions & Memory**: Aligned `State`, `ReadonlyContext`/`Context`, instruction templating, `InMemory`/`Sqlite`/`Database`/`NetworkDatabase`/`MongoDB`/`Buffered`/`VertexAI` session services, `InMemoryMemoryService`, `VertexAiMemoryBankService.retrieveProfiles`, `VertexAiLoadProfilesTool`, and `loadMemoryTool`/`preloadMemoryTool` singletons.
  - **Models**: Aligned `LiteLlm` incremental SSE streaming & `responseSchema` payload, `FallbackModel` HTTP `statusCode` failover & live session-resumption owner pinning, `Uint8List`-only base64 serialization, `LLMRegistry` routing/`provider:model` overrides (`gemma-4*`, `Gemma3Ollama`, `anthropic/*`, multi-slash LiteLLM), `Gemini` / `GeminiLlmConnection` / `interactions_utils` / `GeminiContextCacheManager`, `AnthropicLlm` prompt caching & streaming signatures, and `ApigeeLlm` completions/refusals.
  - **Evaluation**: Fixed tokenizer regexes & `_UnicodeAwareTokenizer`, `LlmAsJudge` `judge_model_options` & `numSamples: 5` + thought filtering, simulator template placeholder order, path-traversal & custom metric guards, `MetricInfo.requiresThreshold`, legacy `.test.json` conversion, `LocalEvalService`, `AgentEvaluator`, efficiency metrics/schemas, and `EvalResult` serialization.
  - **Artifacts, Auth & Plugins**: Aligned `FileArtifactService` (`apps/{appName}/users/{userId}` isolation, rewind tombstones, `versions`-only delete, reserved names), `GcsArtifactService` (nested versions, `adkIsText`, `gs://` URI, pagination, 412 retry, signed/authenticated URLs), `AuthHandler`/`CredentialManager` PKCE S256 & secret redaction (`temp:`-only storage, default HTTP exchangers/refreshers), `ToolCallIntegrityPlugin` 9-field HMAC & non-short-circuiting `onEventCallback`, `DebugLoggingPlugin` redaction, `SaveFilesAsArtifactsPlugin` >20MB placeholder, `ReflectAndRetryModelPlugin`, `ModelArmorPlugin`, `ContextFilterPlugin.removeAmount`, and `BigQueryAgentAnalyticsPlugin`.

## 2026.11.28

- **Upstream `adk-python` Parity (`03725e8c6..bee78e7ce`)**:
  - Updated `adkPackageVersion` to `'2026.11.28'` (`adkVersion` remains `'2.15.1'`).
  - **Model Armor (`bee78e7ce`)**: Overrode `ModelArmorPlugin.close()` in `lib/src/integrations/model_armor/model_armor.dart` to intentionally leave the shared client open when a runner closes so sibling runners screening concurrently are unaffected; added parity tests in `test/upstream_nov28_model_armor_close_parity_test.dart`.
  - Verified `adk-web` remains aligned with `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.27

- **1-Month Upstream Parity Audit Fixes (`adk-python` `2.15.1` / `03725e8c6`, `adk-web` `v1.0.8` / `4b7d11542` — no new upstream commits since `2026.11.26`)**:
  - Updated `adkPackageVersion` to `'2026.11.27'` (`adkVersion` remains `'2.15.1'`).
  - **Integrations & Sessions (`aa98d180b`, `4c880408b`, `6b2d45523`, `73dca84ef`, `c4376a657`)**: Aligned `OpenAIDecisionsClassifier` wire request/response schema (`answers` list, `confidence`, `probabilities` lists, `1e-6` tolerance); switched `AgentEngineEnvironment.readFile` exit code `67` (`> 1 MiB`) to multi-slice `dd` chunked reading; added transactional `_applyScopedStateDelta` and JSON-safe/Base64 state serialization in `RedisSessionService`; added `aadObjectId` sender resolution and `errorMessage` handling in `TeamsRunner`.
  - **Core, Models, Flows & Tools (`da786ed22`, `2084efbe1`, `1c7e8f76b`, `29956a8e6`, `a702e3c08`, `ec2ac7c5e`)**: Restricted `AnthropicLlm` forced-tool-choice (`ANY`) downgrade to `thinking['type'] == 'enabled'` (allowing adaptive/disabled thinking); aligned `CallbackType` enum values (`before_agent`, etc.) and per-`Context` `callbackInfo` scoping; expanded `config_agent_utils` blocked modules/prefixes; trimmed/merged `adk:tool_display_names` metadata and forwarded `title` on `_PrefixedTool`; enforced `0` limits for memory and process count in `ExecuteBashTool`'s `ulimit` shell prefix; traversed `NodeTool`/`BaseNode` tools in `agent_info.dart`.
  - **Plugins, Feature Registry & Telemetry (`03b4fbcee`, `ea298d4bd`, `983383519`, `ed76f9450`, `e738c26fe`, `f27b8f105`)**: Added `toolName` and `defaultGuidance` to `ToolReflectionContext` with full guidance replacement semantics in `ReflectAndRetryToolPlugin`; aligned `FeatureName` stages/defaults (`bigQueryToolConfig`, `dataAgentToolConfig` -> `stable`; `mongoDbSessionService`, `toolArgsMatcher` -> `defaultOn: true`; added `mcpModernProtocol`); added `lib/src/telemetry/_agent_engine.dart` for `Google-Agent-Engine-Traceparent`, Agent Engine isolation, and W3C `baggage` sanitization.

## 2026.11.26

- **Upstream `adk-python` `2.15.1` Parity (`54fc37e5f..03725e8c6`) & Pure Dart Cloud Backends**:
  - Updated `adkVersion` to `'2.15.1'` (`4e3aff79a`) and `adkPackageVersion` to `'2026.11.26'`.
  - **Plugins & Credentials (`e3dbdc172`, `851b7707a`, `3e322e9a9`)**: Expanded `credentialArgNames` / `credentialArgSuffixes` (`secret_access_key`, `_secret_access_key`, `x_amz_signature`, `x_goog_signature`) in `lib/src/utils/credential_names.dart`; added deterministic `event_id` and `invocation_id` tiebreakers, `SessionRollup.root_agent`, and per-turn/scope `scoped_system_prompt` resolution in `_bigquery_agent_analytics_eval_sql.dart`.
  - **Models & A2A (`1c384506e`, `50961696a`)**: Handled Claude API `2026-10-21` / SDK 2.x sampling removal (`temperature`, `topP`, `topK`) with warnings in `AnthropicLlm`; propagated untriggered `AdkAbortException` raised inside `runner.runAsync` in `A2aAgentExecutor`.
  - **Telemetry (`8d064dc91`, `825a44c5d`, `0019b8658`)**: Recorded `gen_ai.client.inference.duration` (`genAiClientInferenceDurationMetricName`, `recordClientInferenceDuration`) alongside operation duration; skipped serializing request conversation history when content capture is off; added `ContentCapturingMode`, `TelemetryConfig` content/experimental flags, and experimental `'reasoning'` part tagging (`type: 'reasoning'`).
  - **Optimization (`d723cb87b`, `276b7e0e6`)**: Added `cloneAgentWithParams` (`lib/src/optimization/agent_tree_cloner.dart`) for dotted parameter overrides and multi-objective `GridSearchAgentOptimizer` (`lib/src/optimization/grid_search_agent_optimizer.dart`, gated by `FeatureName.gridSearchAgentOptimizer`).
  - **Pure Dart Fsspec Cloud Storage Backends**: Added pure Dart REST `FilesystemProtocol` implementations (`GcsFsspecFilesystem` for `gs://`, `S3FsspecFilesystem` with AWS SigV4 HMAC-SHA256 for `s3://`, and `AzureBlobFsspecFilesystem` with SharedKey HMAC-SHA256 / SAS / Bearer auth for `abfs://`/`abfss://`/`az://`) in `lib/src/integrations/fsspec/cloud_filesystems.dart` and wired them into `urlToFs` / `FsspecArtifactService`.
  - Verified `adk-web` remains aligned with `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.24

- **Upstream `adk-python` Parity (`4d9e2c75f..54fc37e5f`)**:
  - Updated `adkPackageVersion` to `'2026.11.24'` (`adkVersion = '2.15.0'`).
  - **Skills (`6686413c2`)**: Added `loadSkillFromMarkdown` across both VM (`lib/src/skills/skill.dart`) and Web (`lib/src/skills/skill_web.dart`) to build a `Skill` directly from `SKILL.md` text and optional `Resources`.
  - **Classifiers (`b4ae4fb8d`)**: Added `GeminiDecisionsClassifier` (`lib/src/labs/classifiers/gemini_decisions_classifier.dart`) targeting `POST /v1beta/decisions` (`gemini-decision-1`) with `Choice`, `Binary` (`noul`), and `Score` questions, multimodal inputs, refusal handling, and injectable HTTP client support.
  - **Telemetry (`8c0d2f880`)**: Added `lib/src/telemetry/_genai_instrumentor.dart` and updated `tracing.dart` / `metrics.dart` so Gemini inferences are recorded once when `opentelemetry-instrumentation-google-genai` is installed, gating semconv inference token metrics on `opentelemetry-util-genai <= 1.3b0`.
  - **Models, Flows, Live & Plugins (`9c22a89fe`, `17c4a10af`)**: Tracked transient user instruction contents on `LlmRequest` (`isTransientUserContent`, `lastNonTransientContent`, `copyRequestScopedFields`), gated dynamic instruction content routing via `supportsDynamicInstructionRouting` across `BaseLlm`/`GoogleLlm`/`AnthropicLlm`/`LiteLlm`/`FallbackModel`/`CascadeLive` and live/CFC sessions, updated `ContextFilterPlugin`, `MultimodalToolResultsPlugin`, and `ModelArmorPlugin` to skip transient instructions, and copied request-scoped config/tools when screening live user input.
  - Verified `adk-web` remains aligned with `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.23

- **Upstream `adk-python` `2.15.0` Parity (`c81876a49..4d9e2c75f`)**:
  - Updated `adkVersion` to `'2.15.0'` (`e636d5889`) and `adkPackageVersion` to `'2026.11.23'`.
  - **Discovery Engine (`9efe12527`)**: Added `GroundingPlugin` (`lib/src/integrations/discovery_engine/plugin.dart`), `Fact`, `GroundingClient` interface, `GroundingLimits.maxFactChars`, and `GroundingResult.copyWith` for post-model grounding verification with fact deduplication, hierarchical chunking, UTF-8 byte-offset segment rebasing, fail-open error handling, and `onResult` callbacks.
  - **Artifacts / Fsspec (`481e1b2f1`, `4d9e2c75f`)**: Added `AzureBackendAdapter` (`abfs://`, `abfss://`, `az://`) with custom metadata support, `adlfs` version gating, container-scoped prefix listing, and `BlobAlreadyExists`/`ConditionNotMet` conflict mapping; tightened `S3BackendAdapter` metadata key/value validation (RFC 9110 HTTP token keys, printable ASCII values without edge spaces, percent-encoding, and default `application/octet-stream` content type).
  - **LangChain (`f578fcd2d`)**: Updated `LangchainTool` and `LangchainTool.fromConfig` to treat empty `name`/`description` strings as omitted and preserve the wrapped tool's metadata.
  - Verified `adk-web` remains aligned with `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.20+1

- **Upstream `adk-python` Parity (`fb08c7842..c81876a49`)**:
  - **Telemetry (`ecc6b6e01`)**: Added `gen_ai.response.model` (`genAiResponseModel`) attribute to LLM call, generate-content, and inference spans, resolved from `llmResponse.modelVersion` with fallback to `llmRequest.model`.
  - **Models / Apigee (`7b07e7df7`)**: Added `reportMalformedFunctionCalls` (`lib/src/models/malformed_function_calls.dart`) and wired non-streaming and streaming SSE tool-call argument validation in `ApigeeLlm` to surface malformed function call JSON errors clearly.
  - **A2A (`5523aa733`)**: Reverted streamed artifact `lastChunk` buffering in `RemoteA2aAgent` to match upstream `adk-python`.
  - **Workflow (`f04b5fe42`, `c81876a49`)**: Implemented in-place child retries on `Workflow` (`Workflow.retryConfig` propagation via constructor/`copyWith`/`clone`, `WorkflowContext.attemptCount`, keeping `NodeStatus.running` during retry attempts, non-multiplying nested workflow failures, detached dynamic child handling, and flushing checkpoints/completed outputs before rethrowing).
  - Verified `adk-web` remains aligned with `v1.0.8` (`4b7d11542`, `main-PJ4DBNMP.js`).

## 2026.11.20

- **Nov 19 Parity Follow-up Fixes**:
  - Fixed a fixed-length list `UnsupportedError` in `MultimodalToolResultsPlugin` (`session` mode) when multiple tool calls return multimodal parts in the same turn (`2b7e32098`).
  - Wired `experimental(FeatureName.bufferedSessionService).checkEnabled()` in `BufferedSessionService` and `BufferedSessionServiceConfig` (`e1deb17f5`).
  - Wrapped `TimeoutException`, `SocketException`, and `HttpException` into transient `CheckGroundingApiException`s in `CheckGroundingClient` so timeouts/network errors are retried and return `GroundingStatus.apiError` on exhaustion (`abcc0205b`).

## 2026.11.19

- **Upstream `adk-python` Parity (`c6586f19a..fb08c7842`, 51 commits)**:
  - Updated `adkPackageVersion` to `'2026.11.19'` (`adkVersion = '2.14.1'`).
  - **Core, Sessions, Workflow, A2A & Plugins**:
    - Added `BufferedSessionService`, `SessionWriteBuffer`, `SessionPersistenceError`, and `BaseSessionService.appendEvents` / `flushSession` for background batched session persistence (`e1deb17f5`, `f4fab7885`), and preserved out-of-order timestamp events in `InMemorySessionService` and `RedisSessionService` `getSession` (`b7c9c40f8`).
    - Persisted streamed `RemoteA2aAgent` output even without `last_chunk` (`dbae28d3c`), coalesced workflow node status checkpoints per scheduler tick (`6dbe5bb6d`), and ignored unsupported resume response schema shapes (`01b4b5a76`).
    - Isolated `McpInstructionProvider` from session state (`889ddd313`), stopped `MultimodalToolResultsPlugin` resending inline media in session mode (`2b7e32098`), widened `getAgentsDict` to support non-LLM root nodes (`ec2ac7c5e`), dropped `parentAgent` from `BaseAgent.toString()` (`8ec642c12`), and defaulted `ManagedAgent` Developer API calls to `v1beta` (`30cb66ec1`).
    - Unified `isGoogleApisUrl` across ADK (`72578551c`), tagged Cloud Run (`cloud_run`) and Kubernetes (`k8s`) runtimes in client labels (`1997a12b8`), and omitted hosting runtime tags on non-Google API endpoints (`c38ecdae6`).
  - **Models, Context Caching & Live Connections**:
    - Added `BaseLlmConnection.sendContextUpdate` across `GeminiLlmConnection` and `CascadeLiveConnection` (`6ccd07b79`).
    - Kept Gemini Developer API on `v1beta` by default (`aa0f434a8`), merged ADK tracking headers on live sessions with caller-supplied clients (`761538ab2`), accepted content lists in Interactions code execution results (`6959bac7b`), and treated Gemini 4+ as Gemini 3+ in `LiteLlm` (`de1d3079e`).
    - Attached initial `cachedContent` seeds on turn 1 (`3256db08c`) and stopped retrying context cache creation on models that refuse explicit caching (`43e959ee4`).
    - Added `FeatureName.bufferedSessionService` and `FeatureName.checkGrounding` to the feature registry.
  - **Integrations, Environments, Skills, Tools, Evaluation & Optimization**:
    - Added Discovery Engine `CheckGroundingClient` and grounding models (`lib/src/integrations/discovery_engine/`, `abcc0205b`).
    - Refactored `FsspecArtifactService` into per-backend adapters (`backends.dart`) with S3 artifact metadata support (`90c3a2941`, `b916291fc`), added `searchScope` to BigQuery `askDataInsights` (`9eb6d9d93`), and added serializable state helpers to `AgentEngineEnvironment` / `SandboxManager` (`fa9ae7e01`).
    - Added `EnvironmentScope` with per-scope initialization locking (`691ecbeed`) and updated `SkillToolset` to stop writing skills during request building and lazily refresh stale `.adk_skill_hash` copies when scripts run (`5f2f2279c`, `d94b5e214`).
    - Accepted all SDK thinking levels in `ModelConsultTool` and reported the actually sent level (`c74df83c0`, `8fa57e82a`), routed Gemini 4+ default thinking budgets to `thinking_level` via `withGemini4ThinkingLevel` across `SemanticArgMatcher`, simulators, and prompt optimizers (`fa7b20458`, `36ac021eb`), and added `CrossRunCriterionSummary` / `summarizeCrossRunCriteria` (`b64b540c1`).

## 2026.11.16

- **Upstream `adk-python` Parity (`287c0b0e6..c6586f19a`)**:
  - Updated `adkPackageVersion` to `'2026.11.16'` (`adkVersion = '2.14.1'`).
  - **Environment `workingDir` Discovery Before Initialization (`d05e48203`)**:
    - Added non-abstract `Directory? get workingDir` on `BaseEnvironment` (defaulting to `null` when unknown), made `LocalEnvironment()` report `workingDir == null` until `initialize()` creates a temporary workspace (and reset to `null` on `close()`), and exposed fixed sandbox paths (`DaytonaEnvironment`, `E2BEnvironment`, `OpenSandboxEnvironment`, `AgentEngineEnvironment`) immediately before `initialize()` and after `close()`.
    - Added `workingDirOrNone` (tolerating legacy `StateError` before `initialize()`) and updated `EnvironmentToolset` and `SkillToolset` to advertise the environment / skills directory based on `workingDir` rather than `isInitialized` without prematurely starting sandboxes.
  - **`DYNAMIC_INSTRUCTION_ROUTING` Enabled by Default (`c6586f19a`)**:
    - Added `FeatureName.dynamicInstructionRouting` (`defaultOn: true`) and synced upstream `FeatureName` registry entries (`eventarcToolConfig`, `fallbackModel`, `inMemorySessionServiceLightCopy`, `livekit`, `mongodbToolSettings`, `mongodbToolset`, `skillLifecycle`).
    - Added `LlmRequest.appendDynamicInstructions`, `LlmRequest.insertTransientUserContent`, `labelDynamicInstruction` (`<<<BEGIN_SYSTEM_INSTRUCTION>>>` ... `<<<END_SYSTEM_INSTRUCTION>>>` fencing with marker elision), and `finalizeDynamicInstructions` / `DynamicInstructionsLlmRequestProcessor` in `BaseLlmFlow`, routing tool-contributed dynamic instructions (`LoadArtifactsTool`, `LoadMcpResourceTool`) and `PreloadMemoryTool` context into transient user content while preserving static-instruction cache prefixes.

## 2026.11.15

- **Nov 14 Sync Parity Fixes (`df9f9d045..287c0b0e6` follow-up)**:
  - Fixed the inverted instrumentor guard in `ModelConsultTool` advisor telemetry, aligned the client provider name with the telemetry schema version (`f9d948c58`).
  - Preserved `FunctionDeclaration.behavior` across `copyWith()` and serialized it as `behavior` in Gemini Live/REST payloads; added `LiveRequest.partial` for streamed vs terminal live tool content and `execute_tool` tracing for live calls (`e5dd820da`).
  - Stopped failed `RemoteA2aAgent` task text from being promoted to workflow node output and downstream `JoinNode`s (`f67cc356c`).
  - Completed the credential name allowlist (`additional_headers`, `auth_config`, `auth_credential`, `auth_response_uri`, `code_verifier`, `private_key_id`, and `_auth_config` / `_authorization` / `_cookie` / `_cookies` suffixes) and masked standalone credential objects in telemetry serialization (`b6952874a`).
  - Isolated inline `AgentTool` runs with a fresh `invocationId` + `parentInvocationId`, and logged `[FORMATTER_FAILED]` when a BigQuery analytics `contentFormatter` throws (`5ce1d0c15`).
- **Barrels & Integrations**:
  - Added `package:adk_dart/live.dart`, exported live from `adk_core.dart`, and exported `api_registry`, `cloud_run`, `crewai`, `langchain` from `integrations.dart`; `labs/openai` now re-exports the canonical `integrations/openai` `OpenAILlm`; exported `ExecutionResult` from `tools.dart`.
  - Added Eventarc domain-specific publishing (`AgentProvided`, `CloudEventAttributesBinding`, `MISSING`, `OMIT`, `buildDomainSpecificTool`).
  - Completed `GeminiSTT` (session rotation, replay buffer, retry, dynamic sample rate) and `GeminiTTS` (bounded segment prefetch, WAV/PCM normalization, retry).
- **Evaluation**:
  - Added `ToolCallCountV1Evaluator`, `InferenceCallCountV1Evaluator`, `InvocationDurationV1Evaluator`, `TokenUsageV1Evaluator`, registered them in the default registry, added `registerCustomMetricsFromConfig`, and 16 kHz PCM resampling (`parseSampleRate`, `resamplePcm16`, `toLiveInput`) for `LlmAudioUserSimulator`.
  - `Interval.toJson` now emits `null` for non-finite bounds so `/metrics-info` serializes the new unbounded metrics.

## 2026.11.14

- **Upstream `adk-python` `v2.14.1` Parity (`df9f9d045..287c0b0e6`)**:
  - Updated `adkVersion` to `'2.14.1'` (`1ae967e33`) and `adkPackageVersion` to `'2026.11.14'`.
  - **Google Maps Platform Integration (`lib/src/integrations/google_maps/`)**:
    - Added `GoogleMapsToolset`, `GoogleMapsConfig`, `StreetViewResult`, `PropertyClassification`, `AddressType`, and three built-in tools (`get_street_view_image`, `validate_address`, `reverse_geocode`) with explicit API key, `MAPS_API_KEY`, and Secret Manager (`MAPS_API_KEY_SECRET_RESOURCE` + optional service-account impersonation) credential resolution, JPEG artifact persistence (`Part.fromInlineData` with `street_view_image_b64` fallback), HTTPS/SSRF validation, and bounded LRU caching (`5371bb12f`).
  - **Live Background Function Calls & Remote A2A Workflow Output**:
    - Executed every live function call in its own background task in `runLive` (and `runAsync` with `supportCfc: true`) via `launchFunctionCallsLive` and `mergeFunctionResponses` so model audio, transcriptions, and interruptions continue streaming, yielded each finished `FunctionResponse` individually in completion order, isolated live tool exceptions as error responses (`onToolErrorCallback`), left `behavior: null` declarations unset, cancelled running live tools on session restarts, drained non-streaming tools up to `10s` on normal exit, normalized `null` long-running returns, and yielded finished tool responses before rethrowing when the live connection fails (`e5dd820da`, `e237ec06c`, `1a0ddabf1`).
    - Prevented failed remote A2A tasks (`TASK_STATE_FAILED` / `failed`) from having their failure text promoted to `event.output` in `RemoteA2aAgent.promoteResponseToOutput` while preserving completed tasks carrying an `errorCode` such as `MAX_TOKENS` (`f67cc356c`).
  - **Plugins, Nested `AgentTool` State Isolation & Telemetry**:
    - Stamped `InvocationContext.parentInvocationId` on nested `AgentTool` runs (`includePlugins: true`), isolated nested/concurrent/short-circuited `AgentTool` trace stacks and stamped `attributes.adk.{parent_session_id,parent_invocation_id}` in `BigQueryAgentAnalyticsPlugin`, hardened ASCII-escape canonicalized credential sanitization (`_sanitizeSensitiveText`, `HybridContentParser`), added `BigQueryLoggerConfig.responseTextKey` (`content.text_summary`), and synced `eval_view_ctes_v1.sql` (`5ce1d0c15`).
    - Added `lib/src/utils/credential_names.dart` (`isCredentialType`, `isCredentialArgName`) and credential material masking (`maskCredentialValues`, `safeJsonSerialize`) across telemetry serialization and `AutoTracingPlugin` (`b6952874a`).
    - Traced sub-agents with unset `model` via `LlmAgent.canonicalModel` (`5112046cb`), stamped `GenerateContentSpan.endedAtMicros` to exclude tool execution runtime from fallback model call duration (`8d857f47d`), set `{inference_call}` and `{tool_call}` semconv units on `gen_ai.invoke_agent.*` metrics (`56b25c619`), recorded the 7 `gen_ai.client.inference.*` token counters/histograms in every schema version (`1` and `2`, `1de97607c`), and honored `RunConfig.telemetry` in `ModelConsultTool` advisor calls (`f9d948c58`).
  - **Multi-Run Evaluation Summaries**:
    - Added `MethodResult`, `MultiRunCaseSummary`, `EvalSetResult.multiRunCaseSummaries`, `EvaluateConfig.multiRunConfig`, and `summarizeEvalCaseResults` / `summarizeMultiRunCaseResult`, persisting cross-run verdicts, run counts (`numRuns`, `passedRuns`, `failedRuns`, `crashedRuns`, `notEvaluatedRuns`), `passRate`, `overallEvalMetricResults`, `metricMethods`, and `crossRunResults` across `LocalEvalService` and local/GCS/in-memory `EvalSetResultsManager`s (`287c0b0e6`).

## 2026.11.12

- **Upstream `adk-python` Parity (`67b217d00..df9f9d045`)**:
  - Updated `adkPackageVersion` to `'2026.11.12'`.
  - **Core, Agents, Workflows, Events, Auth, Plugins & Sessions**:
    - Added `extractLangGraphMessageText` and structured content-block parsing (`LangGraphMessage.assistantBlocks`) in `LangGraphAgent` (`079586136`).
    - Set `skipSummarization = true` on `FinishTaskTool` success so delegated `mode: 'task'` agents and `Workflow` task nodes execute agent and plugin `afterAgentCallback`s while closing immediately on live sessions or same-turn `transfer_to_agent` (`fa647fcc1`).
    - Passed `single_turn` transfer target replies downstream in `Workflow` without rerunning the target on resume (`b4126cddb`).
    - Rebuilt `FinishTaskTool`, `SingleTurnAgentTool`, and `TaskAgentTool` onto cloned `LlmAgent` instances and cloned `subAgents` without mutating caller tool lists (`61a4dc642`).
    - Scheduled service-account and OpenAPI credential exchanges off the caller's synchronous turn (`9651df04d`).
    - Left paused long-running calls (`guardedCallIds`) open on external run cancellation while sealing on explicit `abortSignal.abort()`, preserved raw text answers when `RequestInput` schemas expect strings, and cleared open interrupts sealed by error `FunctionResponse`s (`e1e231cb3`, `b989d6849`, `efc7717bf`).
    - Allowed code execution without an `artifactService` when no output files are written, added `DebugLoggingPlugin.onRunErrorCallback` to flush YAML traces and clear invocation state on unhandled run errors, pruned empty maps in `InMemorySessionService.deleteSession`, deduplicated multi-route `Workflow` targets, and named the calling node in `rerunOnResume: false` errors (`9687bae1c`, `9e549adf7`, `c0bcdaa48`, `dc7d7431a`, `ba43b4f0a`).
  - **Environments, Integrations, Models, Live, Memory & Optimization**:
    - Added optional `{Context? ctx}` and `isInitialized` across `BaseEnvironment`, `LocalEnvironment`, `DaytonaEnvironment`, `E2bEnvironment`, `OpenSandboxEnvironment`, and `AgentEngineEnvironment`, and switched `EnvironmentToolset` and `SkillToolset` to lazy tool-call-time initialization via `ensureInitialized` / `closeIfInitialized` (`1bd22e34d`, `61efa3003`).
    - Added full read/write/delete/version-metadata support (`saveArtifact`, `deleteArtifact`, `listArtifactKeys`, `listVersions`, `listArtifactVersions`, `getArtifactVersion`, Rapid GCS streaming, `artifact://` reference resolution, and rewind tombstones) to `FsspecArtifactService` (`df9f9d045`).
    - Preserved arrival order and separation of parallel streamed tool calls in `OciGenAiLlm`, reported empty non-`STOP` Claude responses as model errors in `AnthropicLlm`, emitted `cached_content_token_count` in `AntigravityAgent` turn usage events, and added `cascadeLiveClientLabel` telemetry headers on `CascadeLiveConnection` reasoning turns (`353a771d7`, `583900785`, `cd8debd2e`, `9620b4296`).
    - Split mixed-script search queries in `InMemoryMemoryService`, reused `VertexAiRagClient` instances per `Zone`, and stopped emitting property-level `required: true` inside optimization field JSON schemas (`e9f9790f9`, `112491db8`, `3bb410c90`).
  - **Tools & Evaluation**:
    - Added configurable `ToolParameterMatchEvaluator`, `ToolParameterMatchCriterion`, and `PrebuiltMetrics.toolParameterMatch` (`tool_parameter_match`) with `exact`, `inOrder`, and Kuhn-Munkres `anyOrder` matching (`04ba41209`).
    - Left `hallucinations_v1` steps with missing or unlabelled sentences unscored (`EvalStatus.notEvaluated` unless `bestCaseScore < threshold`), excluded ADK framework client calls (`adk_request_confirmation`, `adk_request_credential`) from evaluated tool calls, treated `null` and `{}` tool args identically in `TrajectoryEvaluator`, and populated `sessionDetails` on every `EvalCaseResult` (`59b0dd63c`, `825a3747e`, `6e448cf59`, `f1b1f9d96`).
    - Listed bundled `resources` (`references/`, `assets/`, `scripts/`) in `LoadSkillTool` responses, added `disableInvocationCache` on `BaseToolset` (and `useMcpResources` on `McpToolset`), preserved `ApiParameter.required` in `RestApiTool` serialization, took the first non-null union member in `removeAnyOf`, and failed fast with bounded polling timeouts on connector schema operation errors in `ConnectionsClient` (`c41bc42fb`, `b979abe57`, `b79c529b5`, `e5ffe9c9d`, `ca42dcd18`, `ab6384438`).

## 2026.11.9

- **Upstream `adk-python` Parity (`dd7161f7a..67b217d00`)**:
  - Updated `adkPackageVersion` to `'2026.11.9'`.
  - **A2A Unary Task History `finish_task` Resolution (`lib/src/agents/remote_a2a_agent.dart`, `lib/src/tools/agent_tool.dart`, `lib/src/events/event.dart`, `adk-python` `1cb926d5b`)**:
    - Added `findFinishTaskArgsFromHistory` in `RemoteA2aAgent` to resolve `finish_task` call arguments from `Task.history` in unary (non-streaming) A2A `SendMessageSuccessResponse` payloads when the completed task's final `status.message` only carries the `finish_task` `FunctionResponse`.
    - Updated `AgentTool` (`_runAgentInCurrentSession`) to honor `event.output` (`event.hasOutput`) when extracting `finish_task` tool results from `mode: 'task'` sub-agents, and updated `Event.output` setter to mark `hasOutput = true`.
  - **Synchronous Metric Evaluator Isolation & `evalClientLabel` Propagation (`lib/src/evaluation/`, `adk-python` `67b217d00`)**:
    - Updated `Evaluator.evaluateInvocations` to return `FutureOr<EvaluationResult>` and updated `LocalEvalService.evaluate` (`_evaluateMetric`) to run synchronous `Evaluator.evaluateInvocations` implementations via `Future<EvaluationResult>(() => ...)` while propagating the active `evalClientLabel` zone value (`runWithEvalClientLabel`).
    - Updated `CustomMetricEvaluator.evaluateInvocations` to schedule synchronous custom metric callbacks off the caller frame with `evalClientLabel` propagation and preserve the original `EvalMetric` (`threshold: null` only on a cloned metric passed to the custom function).
- **AI Coding Agent Skills Suite (`.agents/skills/`)**:
  - Added 6 repository-bundled AI coding agent skills (`adk-dart-setup`, `adk-dart-agent-builder`, `adk-dart-architecture`, `adk-dart-cli-and-web`, `adk-dart-debug`, `flutter-adk-ui-builder`) with verified API signatures and automated validation tests (`test/repo_agent_skills_test.dart`).

## 2026.11.8

- **Upstream `adk-python` `v2.14.0` & `adk-web` Parity (`3640e7d0c..dd7161f7a`, `dfac466d..07a07025`)**:
  - Updated `adkVersion` to `'2.14.0'` and `adkPackageVersion` to `'2026.11.8'`.
  - **Core, Agents, Workflows & Events**:
    - Added `Event.acceptConvenienceKwargs` (`author`, `text`, `thought`, `functionCall`, `functionResponse`, `customMetadata`), `LlmAgent.rejectMisplacedGenerateContentKwargs` guard (`generationConfig`/`safetySettings`/`thinkingConfig` -> `generateContentConfig`), `AuthHandler.getAuthResponseAsync` async token/state cleanup, and `FileArtifactService` exact line-ending preservation (`5bf4b5d12`, `e69e7db20`, `dd7161f7a`, `7c2b93909`).
    - Added `ReplayManager` `waitForOutput` resume guard (`_resuming` check), `Workflow` subagent recursion cycle guard, and A2A `buildA2aServerUrl` / `extractA2aTasksPath` reverse-proxy path routing (`ec3de1446`, `6ef1682d6`, `56202b36e`).
  - **Models, Plugins, Integrations & Telemetry**:
    - Added `LlmRequest.toGenerateContentBody()` (`lib/src/models/generate_content_body.dart`) for official Gemini wire-format serialization (`0622d48ca`).
    - Added `LiteLlm` system/developer prompt collapse on legacy models, `Gemini` non-empty `Part` validation, `VertexAiSessionService` empty content part pruning, `ReflectAndRetryToolPlugin` retry warning state persistence, `AgentSimulatorPlugin` multi-turn session injection, and `SqliteMemoryService` CJK bigram tokenization (`75fc85319`).
  - **Tools, MCP & Evaluation**:
    - Added `BaseTool.displayTitle` (`adk:tool_display_names` metadata), `FunctionTool` enum confirmation wire values, automatic MCP session recreation on server termination, and `OpenApiSpecParser` recursive multi-document `$ref` resolution (`b7bf023db`, `8136ca543`, `2a0866cf7`).
    - Added `pass@k` (`>= 1` pass) and `pass^k` (all `k` pass) multi-run evaluation criteria in `lib/src/evaluation/multi_run_eval.dart` (`b8a42797c`).
- **Architecture Modularization & Domain-Scoped Entrypoint Barrels**:
  - Added 9 selective domain entrypoints (`package:adk_dart/{agents,workflow,evaluation,tools,models,sessions,integrations,a2a,telemetry}.dart`) alongside `adk_dart.dart` and `adk_core.dart`.
  - Modularized `workflow.dart`, `bigquery_agent_analytics_plugin.dart`, and `lite_llm.dart` into focused `part` / `part of` library units.
- **Dependency Upgrades**:
  - Upgraded `crypto` to `^3.0.8`, `googleapis_auth` to `^2.3.7`, `postgres` to `^3.6.0`, `sqlite3` to `^3.9.0`, `archive` to `^4.6.0`, and `analyzer` to `^14.7.0`.

## 2026.10.29

- **Core, Context, Plugins & Compaction (`lib/src/agents/`, `lib/src/plugins/`, `lib/src/apps/`, `lib/src/events/`, `adk-python` `c19e10c05`, `c9c0e6c78`, `f1d8c7b7d`, `477a86b37`, `158b1f4c2`, `c5096ca52`, `3640e7d0c`)**:
  - Added `CallbackType`, `CallbackInfo`, `Context.callbackInfo`, and `runWithCallbackScope` so agent and plugin callbacks can inspect their active lifecycle stage and owning plugin name (`c19e10c05`).
  - Added `ReflectAndRetryModelPlugin` (`lib/src/plugins/reflect_retry_model_plugin.dart`) for self-healing model error recovery (`MALFORMED_FUNCTION_CALL`, reserved tool calls) and updated `ReflectAndRetryToolPlugin` to reset consecutive tool failure counters on paused/resumable turns (`c9c0e6c78`, `f1d8c7b7d`).
  - Added `applyRewinds` and `getActiveEvents` (`lib/src/events/rewind_events.dart`) to exclude rewound invocations from compaction and memory indexing, and pulled paired `FunctionCall` events into compacted content when a compaction boundary splits a call/response pair (`158b1f4c2`, `c5096ca52`).
  - Elided quote and system-instruction boundary markers (`elideQuoteMarkers`, `elideRelayedPartMarkers`) across non-text relayed `Part` payloads (`executableCode`, `codeExecutionResult`, `functionCall`, `functionResponse`) (`3640e7d0c`).
  - Encoded `/` and `%` in `InMemoryArtifactService` scope segments so `appName`, `userId`, and `sessionId` containing slashes do not collide (`27cdf7fb5`).
- **Workflows, Memory & Live Audio (`lib/src/workflow/`, `lib/src/memory/`, `lib/src/flows/llm_flows/`, `adk-python` `4e1df8bb7`, `df29b50b5`, `d509de7f2`, `519468942`, `d17cb3e24`, `98945ef1c`, `7a2835b7c`, `61d997367`, `a859a32f9`, `cf89d3e8f`)**:
  - Added `NodePathBuilder` (`lib/src/events/node_path_builder.dart`), `requireConfirmation` on `FunctionNode`, `maxParallelWorkers` on `ParallelWorker`, `validateNodeData` on `AgentNode`, task-mode agent serialization while waiting, sibling batch completion on node failure, and loop re-iteration invalidation on workflow resume (`4e1df8bb7`, `df29b50b5`, `d509de7f2`, `519468942`, `d17cb3e24`, `98945ef1c`, `7a2835b7c`, `61d997367`).
  - Filtered rewound events and stripped `thought` parts in `InMemoryMemoryService` and `SqliteMemoryService`, and preserved sessionless events (`__adk_sessionless__`) (`a859a32f9`).
  - Split `AudioCacheManager` flush into separate user and model events when trailing model audio lacks a transcription flush (`cf89d3e8f`).
- **Models, Telemetry, Skills & Sandboxes (`lib/src/models/`, `lib/src/telemetry/`, `lib/src/skills/`, `lib/src/integrations/`, `adk-python` `c1b9769d3`, `a7c454a02`, `fb9b88dc0`, `a325c6c07`, `4c22083a2`, `54dc88bd0`, `799fc9459`, `ce9a45bd7`, `a8d1a1f71`, `bc2984e6d`, `6c8f392a2`)**:
  - Normalized upper-case schema `type` values in `AnthropicLlm`, preserved non-UTF-8 function argument strings in `LiteLlm`, stripped trailing `/v1` in `GemmaLlm` vertex endpoints, and rejected empty `CustomMetadata` keys in `Gemini` (`c1b9769d3`, `a7c454a02`, `fb9b88dc0`, `a325c6c07`).
  - Recorded OpenTelemetry LLM request/response duration histograms (`gen_ai.client.operation.duration`), token usage histograms (`gen_ai.client.token.usage`), and time-to-first-chunk metrics (`gen_ai.Server.time_to_first_chunk`), and hardened `SqliteSpanExporter` against corrupt JSON rows (`4c22083a2`, `54dc88bd0`).
  - Promoted all 16 toolset and integration features (`bigQueryToolset`, `bigtableToolSettings`, `bigtableToolset`, `computerUse`, `dataAgentToolset`, `daytonaEnvironment`, `e2bEnvironment`, `gcsAdminToolset`, `gcsToolSettings`, `gcsToolset`, `mcpToolset`, `openapiToolset`, `pubsubToolConfig`, `pubsubToolset`, `spannerAdminToolset`, `spannerToolset`, `spannerToolSettings`, `spannerVectorStore`, `toolboxToolset`) to `FeatureStage.stable` (`799fc9459`).
  - Added `FeatureName.snakeCaseSkillName` (`SNAKE_CASE_SKILL_NAME`) for snake_case skill names, bundled `loadBigQuerySkill` (`bigquery-ai-ml`), added `AgentRegistry` GCP IAM connector auth binding helpers (`selectAuthProviderBinding`, `schemeFromBinding`), and isolated `DaytonaEnvironment` and `OpenSandboxEnvironment` working directories per instance (`ce9a45bd7`, `a8d1a1f71`, `bc2984e6d`, `6c8f392a2`).
- **Tools, OpenAPI & Evaluation (`lib/src/tools/`, `lib/src/evaluation/`, `adk-python` `95dd267c2`, `ae8323b6d`, `0c053dd5a`, `4d0cd985f`, `5cc364b75`, `1d81896aa`, `82fe029b8`, `3700f0d1b`, `4c66a0091`, `571670d9f`, `ce92e9247`, `047815043`)**:
  - Returned structured validation error dictionaries on `AgentTool` `inputSchema` failures, forwarded caller token-threshold compaction into nested `AgentTool` sessions, added `processArtifactNames` hook to `LoadArtifactsTool`, rejected backslashes in URL authority in `loadWebPage` and `RestApiTool`, marked `BaseRetrievalTool` `query` as required, and supported OpenAPI query parameter `style` / `explode` serialization (`95dd267c2`, `ae8323b6d`, `0c053dd5a`, `4d0cd985f`, `5cc364b75`, `1d81896aa`).
  - Added `Enum` tool argument conversion in `FunctionTool` and aliased field normalization in `SetModelResponseTool` (`82fe029b8`, `3700f0d1b`).
  - Handled fallback `is_the_agent_response_invalid` verdicts in `parseCritique`, skipped `thought` parts in `RougeEvaluator` and `ResponseEvaluator`, accepted in-memory `BaseAgent` and `App` instances in `AgentEvaluator.evaluateEvalSet`, and formatted built-in and per-agent tools in `RubricBasedMultiTurnTrajectoryEvaluator` (`4c66a0091`, `571670d9f`, `ce92e9247`, `047815043`).

## 2026.10.24

- **Upstream `adk-python` `v2.13.0` Release & Version Alignment (`lib/src/version.dart`, `adk-python` `ceb0627f1`)**:
  - Updated `adkVersion` to `'2.13.0'` and `adkPackageVersion` to `'2026.10.24'`.
- **MongoDB-Backed Memory Service (`lib/src/memory/mongodb_memory_service.dart`, `lib/src/integrations/mongodb/mongodb.dart`, `adk-python` `cbca417c4`)**:
  - Added `MongoDbMemoryService`, `MongoMemoryStore`, `InMemoryMongoMemoryStore`, `MongoDbOperationFailure`, and `extractKeywords` with Latin and CJK bigram keyword indexing, idempotent `(app_name, user_id, session_id, event_id)` upserts, keyword-overlap ranking, and response deduplication.
  - Registered `FeatureName.mongodbMemoryService` (`MONGODB_MEMORY_SERVICE`) in `lib/src/features/_feature_registry.dart` and aligned `MongoDbSessionService._ensureInitialized` index creation error handling.
- **BigQuery Agent Analytics Workflow Node Observations (`lib/src/plugins/bigquery_agent_analytics_plugin.dart`, `adk-python` `c31856d17`)**:
  - Recorded `WORKFLOW_NODE_FIRST_OBSERVED` and `WORKFLOW_NODE_OBSERVATION_SUMMARY` events during workflow runs with a per-invocation cap (`_maxTrackedWorkflowNodesPerInvocation = 1000`) and overflow counters (`untracked_node_count`, `untracked_observation_count`).
  - Reserved `_reservedTerminalQueueSlots = 16` queue slots for terminal invocation events (`INVOCATION_COMPLETED`, `INVOCATION_ERROR`, `WORKFLOW_NODE_OBSERVATION_SUMMARY`) and added `v_workflow_node_first_observed` and `v_workflow_node_observation_summary` analytics view definitions.
- **`AgentTool` Caller `temp:` State Propagation & Isolation (`lib/src/tools/agent_tool.dart`, `adk-python` `12c7bed76`)**:
  - Forwarded the caller's `temp:` state keys into the child runner's `stateDelta` with shallow copies of mutable containers (`Map`, `List`, `Set`), while excluding internal `_adk` / `temp:_adk` state keys and preventing child `temp:` writes from leaking back into parent state.
- **Connector Tool Name Disambiguation & `McpTool` OAuth2 Guard (`lib/src/tools/`, `adk-python` `f08f9d677`, `83acbc50f`)**:
  - Added `OpenAPIToolset.getToolsWithPrefix`, `IntegrationConnectorTool.entity` / `operation`, and `disambiguateToolNames` in `ApplicationIntegrationToolset` to rename colliding connector tool names using entity suffixes and numeric counters.
  - Updated `McpTool` (`_headersFromCredential`) so an `oauth2` credential with an empty `accessToken` returns empty headers instead of falling back to `credential.http`.
- **A2A Failed Task Error Events, `LiteLlm` Quoted Tool Call Masking & Firestore Empty `userId` Guard (`adk-python` `25d191710`, `6b00a3890`, `b98125006`)**:
  - Added `extractErrorCode` and `extractErrorMessage` (`lib/src/a2a/converters/utils.dart`) and populated `errorCode` and `errorMessage` on `Event` when converting failed A2A `Task` or `TaskStatusUpdateEvent` payloads.
  - Updated `LiteLlm` inline tool-call parser (`lib/src/models/lite_llm.dart`) to mask fenced code blocks, inline code spans, and closed `<think>...</think>` blocks so tool call examples quoted in prose are not executed.
  - Guarded `FirestoreSessionService.listSessions` (`lib/src/integrations/firestore/firestore.dart`) to return an empty session list immediately when `userId == ''`.

## 2026.10.23

- **MongoDB Session Service (`lib/src/sessions/mongodb_session_service.dart`, `lib/src/integrations/mongodb/mongodb.dart`, `adk-python` `983383519`)**:
  - Added `MongoDbSessionService`, `MongoSessionStore`, and `InMemoryMongoSessionStore` storing sessions, events, `app_states`, and `user_states` in separate collections with `app:` / `user:` / `temp:` state prefix routing, stale session revision checks, and cascading delete.
  - Registered `FeatureName.mongodbSessionService` (`MONGODB_SESSION_SERVICE`) and added `warnFeatureUse` helper in `lib/src/features/_feature_registry.dart`.
- **Multi-Run Evaluation & Aggregation (`lib/src/evaluation/`, `adk-python` `7f3517e43`)**:
  - Added `MultiRunAggregationMethod` (`meanOverInvocations`, `meanOfRuns`, `minOverRuns`, `passRate`) in `lib/src/evaluation/multi_run_aggregation_methods.dart`.
  - Added `EvalCaseResultMultiRunAggregator`, `AggregatedMetricResult`, `MultiRunEvalCaseResult`, and `MultiRunEvalSetResult` in `lib/src/evaluation/eval_case_result_multi_run_aggregator.dart`.
  - Updated `EvalMetric`, `EvaluateConfig`, `LocalEvalService`, and `AgentEvaluator` to support multi-run evaluation and per-metric aggregation methods.
- **Prompt Cache Creation Token Count & Anthropic MCP Error Propagation (`adk-python` `b89dda409`, `37b1ab3c2`)**:
  - Added `cacheCreationTokenCount` on `LlmResponse` and `Event`, persisted in session schema `v0`, and extracted from Anthropic `cache_creation_input_tokens` and LiteLLM `cache_creation_input_tokens`.
  - Propagated MCP tool error flag (`result['isError'] == true`) to Anthropic `tool_result` blocks as `'is_error': true` in `AnthropicLlm`.
- **Gemini Client Options & Live Validation (`lib/src/models/google_llm.dart`, `adk-python` `fb197fa39`)**:
  - Added `clientKwargs`, `buildAdkHttpOptions`, and `withAdkHttpOptions` on `Gemini` to merge ADK tracking headers without mutating caller options.
  - Added validation in `Gemini.connect` rejecting `liveConnectConfig.httpOptions` with an `ArgumentError`.
- **Compaction, Isolation Scopes, Remote A2A, Workflow & Live Audio (`adk-python` `933163849`, `471341f28`, `6c672404e`, `a9714eceb`, `9a158552`)**:
  - Added per-session compaction lock (`(appName, userId, sessionId)`) in `lib/src/apps/compaction.dart` to prevent overlapping compaction windows.
  - Treated `escalate` and error events (via `isScopeTerminalEvent`) as terminal outcomes for isolated task scopes in `Runner._findActiveTaskScope`.
  - Added `mode` (`'chat'`, `'single_turn'`, `'task'`) to `RemoteA2aAgent` and emitted an error event when a remote A2A task ends in a non-completed state in `task` mode.
  - Delegated `ParallelWorker` inner node `retryConfig` to per-item workers instead of retrying the entire fan-out batch.
  - Converted live input/output transcription events into conversation context on replay and preserved compaction summary author in `contents.dart`.
- **Cross-SDK Runtime & Plugin Parity (`adk-go`, `adk-java`, `adk-js`, `adk-kotlin`)**:
  - Added `handleFunctionCallsLive` (`lib/src/flows/llm_flows/functions.dart`) supporting live `Stream` tool execution, background `Event` forwarding, `stop_streaming` cancellation, and duplicate streaming tool call deduplication (`0355356e`, `0ee2f30b`, `3f1afd0c`).
  - Added `BigQueryDropStats`, `exactlyOnceDelivery`, `gcsUploadTimeout` with cooldown window bypass, bounded completed-invocation trace cache for late callbacks, and `popTaskAgentSpan` in `BigQueryAgentAnalyticsPlugin` (`4df7bdda`, `03e41177`, `331c9c57`, `03a62c3f`, `f7db1f4a`).
  - Added `Event.nodeName` getter (`52f2be71`), `allowSelfTransfer: true` in `_postprocessLive` (`f4d6de4c`), multi-trigger and `dynamicAuthConfig` schema filtering in `ApplicationIntegrationToolset` (`70944fe4`), and `mcpReservedToolNames` filtering on cached tools in `McpToolset` (`509d69d6`).
- **Full `adk-python` Ecosystem Module Parity (`99301fd`)**:
  - Added `SqliteMemoryService` (`lib/src/memory/sqlite_memory_service.dart`), `ToolCallIntegrityPlugin` (`lib/src/plugins/tool_call_integrity_plugin.dart`), `KmsEncryptor` (`lib/src/auth/kms_encryptor.dart`), `GEPARootAgentOptimizer` (`lib/src/optimization/gepa_root_agent_optimizer.dart`), `ScenarioGenerator` (`lib/src/evaluation/vertex_ai_scenario_generation_facade.dart`), `CloudTtsLlm` (`lib/src/evaluation/simulation/cloud_tts_llm.dart`), `A2aClientInterceptor` (`lib/src/a2a/interceptors.dart`), `AntigravityAgent` (`lib/src/labs/antigravity/`), and integrations for `Firestore`, `Redis`, `MongoDB`, `ModelArmor`, `AgentIdentity`, `ParameterManager`, `SecretManager`, `Gcs`, `E2B`, `LiveKit`, `OCI`, and `OpenAI`.
- **Dependency Upgrades**:
  - Upgraded direct and dev dependencies (`archive: ^4.5.2`, `crypto: ^3.0.7`, `googleapis_auth: ^2.3.5`, `http: ^1.6.0`, `postgres: ^3.5.20`, `sqlite3: ^3.7.1`, `unorm_dart: ^0.3.3`, `yaml: ^3.1.4`, `analyzer: ^14.6.0`, `lints: ^6.1.0`, `test: ^1.33.0`).

## 2026.10.22

- **Classifiers (`lib/src/labs/classifiers/`, `lib/src/integrations/typesafe/`)**:
  - Added `LlmClassifier` (`lib/src/labs/classifiers/llm_classifier.dart`) to evaluate `Choice`, `Binary`, and `Score` questions via structured JSON output and normalize probability distributions.
  - Added `TypesafeClassifier` (`lib/src/integrations/typesafe/typesafe_classifier.dart`) for TypeSafe Jev models (`/v1/systemone`) with automatic retry on HTTP `429`/`529`.
  - Added `classifyAll` and `classifyBatch` helpers with configurable concurrency on `BaseClassifier`.
- **Extensible Tool Argument Matcher & Model Consult Observability (`lib/src/tools/`)**:
  - Added `ToolArgsMatcher` (`lib/src/tools/tool_args_matcher/tool_args_matcher.dart`) with `ArgMatchResult`, `ToolArgsMatchResult`, `BaseArgMatcher`, `ExactArgMatcher`, `CasefoldArgMatcher`, `NumericArgMatcher`, `ContainsArgMatcher`, `IgnoreArgMatcher`, and `registerArgMatcher`.
  - Added `ModelConsultObservabilityPlugin` (`lib/src/tools/model_consult/observability_plugin.dart`) with `ModelConsultUsage`, `ModelConsultStats`, and `ModelConsultReport` to measure primary and advisor model calls, escalations, token usage, and estimated USD cost.
- **Features & Warning Suppression (`lib/src/features/`, `lib/src/utils/`)**:
  - Promoted 12 mature features (`agentConfig`, `agentState`, `authenticatedFunctionTool`, `baseAuthenticatedTool`, `googleCredentialsConfig`, `googleTool`, `jsonSchemaForFuncDecl`, `mcpGracefulErrorHandling`, `progressiveSseStreaming`, `toolConfig`, `toolConfirmation`, `pluggableAuth`) to `FeatureStage.stable` (`defaultOn: true`) and registered `FeatureName.toolArgsMatcher`.
  - Added `ADK_SUPPRESS_EXPERIMENTAL_FEATURE_WARNINGS` support via `experimentalWarningSuppressionEnvVar` and `isExperimentalWarningSuppressed()`.
- **Isolation Scope, Compaction & State (`lib/src/runners/`, `lib/src/apps/`, `lib/src/flows/llm_flows/`, `lib/src/sessions/`)**:
  - Keyed finished isolation scopes by `(scope, invocationId)` and skipped compaction events in `Runner._findActiveTaskScope`.
  - Scoped token estimation and sliding-window/token-threshold compaction by `isolationScope`, optimized compaction range subsumption and lookup to $O(N \log N)$ via `_getCompactionRanges`, and paired compacted `FunctionCall`/`FunctionResponse` events by event identity + `callId` so repeated tool call IDs recover the matching turn's call.
  - Updated `State.recordNestedWrites()` to skip nested container mutations that do not round-trip through JSON unchanged.
- **Agents, Workflow & Live Visual Frames (`lib/src/agents/`, `lib/src/workflow/`, `lib/src/live/`)**:
  - Updated `BaseAgent` to detect duplicate agent names across full sibling subtrees and against the root agent name.
  - Ignored `finish_task` when called in the same turn as a task delegation, routed the turn after a paused `single_turn` sub-agent to its delegator, and traversed `Workflow` nodes in `Runner.close()`.
  - Preserved dynamic node `route` and retried failed dynamic runs during replay interception, reserved static ancestor `runId` counters on resume, cloned `FunctionNode` inputs per retry attempt, restored dynamic child run counters on parent retry, required fresh predecessor arrivals for `JoinNode` in loops, and sealed `RouteMap` after `Edges.route()`.
  - Added `VisualFrame`, `packVisualFrames`, and `unpackVisualFrames` (`lib/src/live/visual_frames.dart`) using uncompressed `ZIP_STORED` archives, skipped `output_schema` processors in live flow, and forwarded `turnComplete`/`interrupted` events after flushing live audio blobs.
- **Auth, Models, A2A, Memory, Plugins, Telemetry & Tools**:
  - Added `credentialFromString` supporting `apiKey`, `http` bearer (rejecting `basic`), `oauth2`, and `openIdConnect`, and avoided persisting unredeemed OAuth2 auth codes in `CredentialManager`.
  - Mapped Anthropic `model_context_window_exceeded` to `MAX_TOKENS`, supported `ThinkingConfig` and streamed `thoughtSignature` preservation in `LiteLlm`, and rejected native `outputSchema` with tools on `gemini-1.*`.
  - Shared deterministic UUIDv5 `artifactEventId` across streamed A2A artifact chunks and emitted intermediate appended chunks with `partial: !update.lastChunk`.
  - Deep-copied `Part` fields in `InMemoryMemoryService` and excluded `thought` parts from memory indexing, `PreloadMemoryTool`, and `ExampleTool` via `extractTextFromContent`.
  - Added `ToolResultClassification`, `ToolResultClassifier`, `classifyToolResultError`, and `isDurableNodeError` (`lib/src/plugins/callback_helpers.dart`) across `LoggingPlugin`, `DebugLoggingPlugin`, and `BigQueryAgentAnalyticsPlugin` (plus `evalViewMode`, 403/404/stream error classification, and suffix-based credential redaction), and tracked declined HITL calls in `ReflectAndRetryToolPlugin`.
  - Added experimental grounding span attributes (`adk.experimental.grounding.*`) and preserved streaming token usage in `lib/src/telemetry/`.
  - Added SSRF protection (`allowPrivateNetworkAccess: false`) to `RestApiTool`, `viewParameters` and trusted `ToolContext` resolution to `BigtableToolset`, MCP auth header precedence & session reaping (`closeSession`), `AgentRegistry` runtime reference URI resolution, custom `name`/`description` on `VertexAiSearchTool`, isolated `Random` instances in `AgentSimulatorEngine`, sandbox state verification in `AgentEngineEnvironment`, 300s timeout in `UnsafeLocalCodeExecutor`, and lowercase MIME canonicalization in `load_artifacts_tool.dart`.

## 2026.10.15

- **Classifiers & Workflow Routing (`lib/src/labs/classifiers/`, `workflow.dart`)**:
  - Added `BaseClassifier`, `ClassifierNode`, and typed probability distribution representations (`Choice`, `Binary`, `Score`, `ChoiceAnswer`, `BinaryAnswer`, `ScoreAnswer`, `ClassifierResponse`).
  - Added out-of-order completion buffering in `ReplaySequenceBarrier`, `validateOutgoingEdges` on `BaseNode`, and `requireConfirmation` HITL gate on `FunctionNode`.
- **Live Barge-in & Realtime Caching (`lib/src/live/`, `lib/src/flows/llm_flows/`)**:
  - Implemented full barge-in interruption in `CascadeLiveConnection` with sentence boundary extraction and `LlmResponse(interrupted: true)`.
  - Renamed `AudioCacheManager` to `RealtimeCacheManager` with backward-compatible typedefs.
  - Added `activeBackgroundTools` tracking in `InvocationContext` and cancellation error cleanup in `functions.dart`.
- **Model Router & Modern Provider Features (`lib/src/models/`, `lib/src/a2a/`)**:
  - Added `RoutedLlm` (`lib/src/models/routed_llm.dart`) supporting custom router functions and automatic failure recovery failover.
  - Added Claude output schema without tools, adaptive thinking and effort configs on `AnthropicLlm`.
  - Added Gemma 4 native function calling and system instructions on `GemmaLlm`.
  - Supported `tool_call` and `tool_response` in A2A part converter, namespaced context IDs in `RemoteA2aAgent`, and added `A2aTaskState.rejected` / `unknown`.
- **Tools, Sandboxes & Environments (`lib/src/tools/`, `lib/src/integrations/`)**:
  - Added `ToolSearchToolset` with dynamic BM25 and Regex catalog search (`adk-go` parity).
  - Added `ModelConsultTool` & `ModelConsultToolset` with advisor client label attribution (`adk-python` parity).
  - Added `OpenSandboxEnvironment` and `AgentEngineEnvironment` (Vertex AI VMaaS) execution environments.
  - Added Gemini 3.x modern computer use browser actions, coordinate normalization, private network blocking, and execution serialization.
  - Added OpenAPI tool name collision disambiguation, operation-level parameter precedence, and query parameter truthiness preserving `false` and `0`.
  - Added `BigtableToolset` parameterized view execution (`execute_parameterized_view`).
  - Surfaced unresolved long-running tool calls as errors in `AgentTool`.
- **Evaluation & Optimization Enhancements (`lib/src/evaluation/`, `lib/src/optimization/`)**:
  - Supported `BaseLlm` instances in `JudgeModelOptions` and user simulation.
  - Honored metric-level `evalStatus` and split invocation duration into model, tool, and framework time.
  - Surfaced Vertex rubric verdicts and explanations in eval results and rejected empty train cases in `LocalEvalSampler`.
- **Fluent Workflow EdgesBuilder & Engine Client (`workflow/edges_builder.dart`, `vmaas/`)**:
  - Added fluent graph edge construction via `EdgesBuilder`, `EdgeChain`, `NodeGroupChain`, `RouteMap`, `RouteSet`, and `Workflow.build` factory constructor (`adk-java` parity).
  - Added `AgentEngineClient` supporting REST session creation and query invocation against Agent Engine / VMaaS endpoints (`adk-js` parity).
- **Speech Pipeline Extensions (`lib/src/live/gemini_stt.dart`, `gemini_tts.dart`)**:
  - Added `GeminiSTT` and `GeminiTTS` audio transforms for cascaded live streaming pipelines with barge-in support via `CancelSignal`.
- **Plugins & CLI Dev Server Enhancements (`lib/src/tools/`, `packages/adk`)**:
  - Added `ForceEscalationPlugin` with turn and session budgeting on `ModelConsultTool`.
  - Added `indexOpenInterrupts` and auto-resume CLI handling for paused long-running tools.
  - Added `initial_state.json` seeding in development web server session creation.
  - Aligned truthy environment variable parsing with whitespace trimming (`isEnvEnabled`) and strict GenAI enterprise check (`_isGenaiEnvEnabled`).
  - Aligned `adk eval` CLI exit code to reflect test pass/fail verdicts as a reliable CI/CD gate.
  - Excluded internal `_adk_live` artifact references from model context history and cross-agent event narration.

## 2026.10.10

- **`CascadeLive` & `ElevenLabs` Cascaded Speech Pipeline (`adk-python` `128faabb6`)**:
  - Added `CascadeLive`, `CascadeLiveConnection`, `IngressEvent` (`PartialTranscript`, `UserTurnFinished`, `UserSpeechStarted`), `EgressEvent` (`AudioChunk`, `AgentSpokenOutput`), `CancelSignal`, `LiveIngress`, and `LiveEgress` in `lib/src/live/`.
  - Added `ElevenLabsSTT`, `ElevenLabsTTS` (with sentence boundary splitting and `audio/pcm;rate=<rate>` MIME formatting), and `ElevenLabsSpeechClient` in `lib/src/integrations/eleven_labs/eleven_labs.dart`.
  - Registered `FeatureName.cascadeLive` (`CASCADE_LIVE`) and `FeatureName.elevenLabs` (`ELEVEN_LABS`), and added `sendActivityStart()` / `sendActivityEnd()` on `BaseLlmConnection`.
- **Skill Tool Telemetry & Built-in Function Constants (`c11060cca`, `cb6d67997`)**:
  - Added `TraceSpanRecord.updateName` and `formatSkillToolSpanName` so `execute_tool` spans for `load_skill`, `load_skill_resource`, and `run_skill_script` are dynamically named after the confirmed skill/resource/script.
  - Added centralized client and HITL function call constants in `lib/src/utils/function_call_names.dart`.
- **Core Runtime, Models, Tools, Auth & Session Hardening (`adk-python`, `adk-go`, `adk-java`, `adk-kotlin`, `adk-js`)**:
  - Updated `RestApiTool` (`b9308284a`) to return a structured `{error: ...}` map when a required path parameter is missing or empty.
  - Updated `FunctionTool` (`6a60d6a2e`) to preserve callable object metadata and prevent partial tool name collisions.
  - Updated `LiteLlm` (`b158f9f84`) and `ApigeeLlm` (`f5db3104c`) to preserve all assistant text parts and text sent alongside function responses.
  - Guarded concurrent lazy initialization in `ComputerUseToolset` and `EnvironmentToolset` (`15486dbb2`).
  - Added `Secret`, `ExperimentalAuthApi`, and `SecretAccess` (`lib/src/auth/secret.dart`), `NodeConfig` and `RetryConfig` defaults/validation (`lib/src/workflow/workflow.dart`), `beforeRunReplyKey` preservation (`Runner` / `RemoteA2aAgent`), `FOR UPDATE` row locking in `NetworkDatabaseSessionService.appendEvent`, and `allowUnsafeUnpickling` in `migrateSessionDatabase`.
- **Full 1:1 `adk-python` CLI Option & Subcommand Parity (`packages/adk`)**:
  - Expanded `adk create`, `adk run [query]`, `adk web`, `adk api_server`, `adk deploy` (`cloud_run`, `docker`, `agent_engine`, `gke`), `adk eval_set generate_eval_cases`, `adk migrate session --allow-unsafe-unpickling`, `adk test --rebuild -- <args>`, `adk --version`, and `adk doctor` / `adk diag`.
- **100% API Documentation & Code Examples**:
  - Completed `///` documentation comments and runnable `/// ```dart` examples across all public declarations in `adk_dart`, `packages/adk`, `packages/flutter_adk`, `packages/adk_mcp`, and `packages/adk_litertlm` with 0 analyzer issues.

## 2026.10.7

- **Upstream `adk-python` v2.11.0+ & Cross-SDK Parity**:
  - **`BaseAgent` & `InvocationContext` Callback List Normalization & Resumability**:
    - Added `canonicalBeforeAgentCallbacks` / `canonicalAfterAgentCallbacks` list normalization in `BaseAgent` to support single callbacks or lists seamlessly.
    - Enabled `BaseAgent.runAsync` and `runLive` to skip directly to sub-agents when resuming an already-populated `agentStates` invocation without re-firing `beforeAgentCallback`.
    - Reset child agent state cleanly upon completion (`resetSubAgentStates`) so `LoopAgent` and iterative workflows re-enter sub-agents fresh on subsequent iterations.
  - **`RemoteA2aAgent` & `AgentTransfer` Description Resolution**:
    - Exposed `resolvedDescription` on `RemoteA2aAgent` and updated `buildTransferTargetInfo` (`transfer_to_agent`) to prefer resolved A2A agent card descriptions when building transfer target instructions.
  - **Compaction & Context Management (`EventsCompactionConfig`)**:
    - Added pre-LLM sliding-window compaction (`runCompactionForSlidingWindow` with `skipTokenCompaction`) and exposed `appName` / `userId` on `BaseEventsSummarizer.maybeSummarizeEvents`.
    - Removed deprecated `EventCompactor` aliases and added `LlmRequest.totalTokenCount()`.
  - **Skills & Artifact Tooling (`SkillToolset`, `LoadArtifactsTool`, `GcpSkillRegistry`)**:
    - Added `saveOutputArtifacts` option to `SkillToolset` (`RunSkillScriptTool`) to automatically persist files generated in `ADK_OUTPUT_DIR` to `ArtifactService`.
    - Added binary-safe `Part.asSafePartForLlm()` placeholder formatting (`[Binary artifact: ...]`) across `LoadArtifactsTool` and `injectSessionState`.
    - Hardened `injectSessionState` regex (`_validIdentifierPattern`) so shell variables like `${VAR}` are ignored rather than treated as session state templates.
    - Added `SkillSource`, `parseSkillPath`, and path-prefix routing (`local:` vs `gcp:`) in `GcpSkillRegistry`.
    - Added `customMetadata` persistence and preservation across `InMemoryArtifactService`.
  - **Tooling & Security (`BashToolPolicy`, `McpTool`, `RestApiTool`, `PlanReActPlanner`)**:
    - Hardened `BashToolPolicy.validateCommand` with shell-tokenized command boundary matching (`_commandMatchesPrefix`) to prevent prefix-Confusion bypasses (e.g., `git statusx` vs `git status`), and updated `ExecuteBashTool` description to emit `<none>` when no prefixes are allowed.
    - Updated `McpTool` structured output handling to wrap non-Map JSON values (`{"result": parsed}`) and fall back to raw content blocks on invalid JSON.
    - Fixed `RestApiTool.fromParsedOperation` to respect explicit `shouldParseResult` flags and preserve raw HTTP response strings when parsing is disabled.
    - Updated `PlanReActPlanner` to preserve thought parts on the final model response so `thoughtSignature` metadata survives multi-turn history.
  - **Evaluation Framework (`HallucinationsV1Evaluator`, `PerTurnUserSimulatorQualityV1`)**:
    - Added `InvocationEvent.groundingMetadata` and `getGroundingMetadataAsJsonStr` to include search grounding chunks in `HallucinationsV1Evaluator` prompts, added `Label.partiallyValid` (`partially_valid`: 0.5), and disabled automatic function calling on judge requests via `buildJudgeRequestConfig`.
    - Refined `PerTurnUserSimulatorQualityV1` stop-signal detection to match `stopSignal` on whole words / non-letter boundaries rather than arbitrary substrings.
- **ADK Web UI & Built-in Agent Builder Assistant**:
  - Updated `packages/adk/lib/src/cli/browser/` with the latest `adk-web` production bundle (`main-FSTPJ7PI.js`).
  - Synced `packages/adk/lib/src/cli/built_in_agents/` with the latest upstream `adk_agent_builder_assistant`, adding `utils/_adk_symbols.py` symbol lookup and removing deprecated sub-agent stubs.
- **Examples & Quality Assurance**:
  - Added `examples/19_skills_and_output_artifacts` showcasing local skill discovery (`examples/skills`), `SkillToolset(saveOutputArtifacts: true)`, and safe binary artifact instruction injection.
  - Updated examples (`04`, `11`, `12`, `13`, `15`, `17`, `packages/adk/example`) with Dart 3.10 dot-shorthand syntax and v2.11.0+ feature demonstrations.
  - Added `test/upstream_v2_11_0_parity_test.dart` (19 new parity tests; 1,493 passing tests in `adk_dart` and 159 in `packages/adk`) with 0 analyzer issues.

## 2026.9.11

- **Upstream `adk-python` v2.9.0 Feature Parity**:
  - **`LlmAgent` & `BaseNode` / `BaseAgent` Tool Interop**:
    - Automatically adapts `BaseNode` instances passed in `LlmAgent(tools: ...)` or `tool_union` into `NodeTool(node: t, description: t.description)`.
    - Explicitly rejects `BaseAgent` instances passed into `tools` with `ArgumentError`, guiding users to invoke agents as sub-agents.
    - Preserved list object identity when no tools need adaptation to avoid shallow copy discrepancies during clone operations.
  - **`Workflow` & `NodeTool` Unwrapping & State Propagation**:
    - `buildNode` in `workflow.dart` unwraps `NodeTool` directly to its underlying `nodeLike.node` (`BaseNode`), preventing nested wrapper overhead.
    - `ToolNode.run` falls back to `invocationContext.session.state` for missing required parameters declared in tool schema.
    - `ToolNode.run` persists and merges `toolContext.actions.stateDelta` directly into `session.state`.
  - **`LoadArtifactsTool` Scope Guard & Resolution**:
    - Guarded artifact loading against untrusted model requests for out-of-scope files by cross-checking against session-listed artifact names.
    - Added user namespace auto-resolution (resolving `user:filename` when requested as `filename`, and vice-versa) while preserving requested labels in model prompt feedback.
    - Discards malformed or non-list `artifact_names` tool parameters gracefully.
  - **`Runner` State Delta on Resume without New Message**:
    - Supported applying `stateDelta` when resuming an invocation by `invocationId` with `newMessage: null`, recording an actions-only event in session event history.
  - **Workflow Failure Rehydration on Resume**:
    - Rehydrates failed nodes without output as `NodeStatus.failed` with stale outputs removed, correctly scheduling them for retry on invocation resume.
    - A succeeded retry cleanly clears prior node errors and marks the status as `NodeStatus.completed`.
  - **Streaming Control Flag Inheritance in Model Callbacks**:
    - Added `_inheritUnsetStreamingFields` in `BaseLlmFlow` so `afterModelCallback` replacements inherit `partial` and `turnComplete` flags when omitted.
  - **Agent Transfer Authorization Guard**:
    - Restricted `transfer_to_agent` execution to declared transfer targets, preventing unauthorized agent escalation and giving explicit error messages when transferring to disallowed parent or peer agents.
  - **Prune Orphaned Function Calls on Interrupted Turns**:
    - Implemented `_dropOrphanedFunctionCalls` in `contents.dart` to prune unanswered tool calls when a turn is interrupted by a user message, while properly preserving long-running tool IDs (`longRunningToolIds`).
- **Quality Assurance**:
  - Added dedicated comprehensive parity test suite `test/upstream_v2_9_parity_test.dart` (12 test cases).
  - 100% test pass rate across entire test suite (1,474 passing tests).
  - 0 analyzer warnings / 0 analyzer errors.

## 2026.9.7

- **Model Fallbacks & Resilience**:
  - Added `FallbackModel` (`lib/src/models/fallback_model.dart`): transparently retries requests across fallback models upon transient failures, rate limits, or service unavailability.
  - Added Anthropic Claude `modelVersion` metadata support in `AnthropicLlm`.
- **Workflow & Graph Orchestration**:
  - Supported direct transition from `START` node to `JoinNode` in Workflow Graph builder.
  - Enhanced graph cycle detection and topological ordering for complex multi-agent DAGs.
- **Interactions API & Streaming Parity**:
  - Added indexed delta tracking in `InteractionsLlmRequestProcessor` to ensure reliable streaming chunk sequencing and index mapping during multi-part streaming responses.
- **Tooling & MCP Enhancements**:
  - Added `skipSummarization` support on `McpTool` and `A2aClient` terminal nodes, bypassing redundant LLM summarization passes after deterministic tool executions.
  - Unified `SkillToolset` tool filtering logic (`toolFilter`) for consistent function exposure across skill namespaces.
  - Resolved `unawaited_return_in_try_block` lint warnings across sandbox code executors (`AgentEngineSandboxCodeExecutor`, `ContainerCodeExecutor`, `GkeCodeExecutor`), `GcpSkillRegistry`, `McpTool`, and `Tracing` to prevent early resource cleanup race conditions.
- **Agent Evaluation (Eval) Framework**:
  - Implemented `not_evaluated` metric reporting in `EvalSetResultsManager` and evaluation rubrics.
- **ADK Web UI & Developer Experience**:
  - Rebuilt and synced `adk-web` Angular bundle into `packages/adk/lib/src/cli/browser/`, featuring multimodal Live video response streaming, improved execution trace inspector, and updated session timelines.
- **Dependencies & Engine Stability**:
  - Upgraded dependencies: `archive: ^4.2.0`, `sqlite3: ^3.5.2`, `yaml: ^3.1.4`, `test: ^1.32.0`, `analyzer: ^14.3.0`.
  - Maintained 100% test pass rate (1,462 tests) and clean static analysis.

## 2026.8.17+3

- Updated default model baseline across `LlmAgent` to `gemini-3.7-flash`.
- Exported `LiteLlm` in `adk_core.dart` for Web-safe local LLM (Ollama / LM Studio) integration without `dart:io` dependencies.

## 2026.8.17+2

- Updated all README installation and dependency configuration sections across all ecosystem packages to `2026.8.17+2`.

## 2026.8.17+1

- **Full Decoupling & Migration of `packages/adk` CLI Toolchain**:
  - Physically migrated all CLI submodules (`lib/src/cli/`, `lib/src/dev/`, `lib/src/cli/browser/`, Angular Web UI static bundle) and 19 CLI/Dev test suites into `packages/adk`.
  - Fully purged all CLI/Dev/WebServer code and executables from `adk_dart`, establishing `adk_dart` as a 100% pure Core SDK library package.
  - Configured `packages/adk` as a standalone binary package publishable to pub.dev with direct dependency declarations.
- **100% CLI Parity with `adk-python`**:
  - Created official parity matrix documentation in `docs/architecture/cli_parity_matrix.md`.
  - Implemented `adk telemetry` (`enable`, `disable`, `status`) subcommands for telemetry preference management.
  - Implemented `adk test [folder]` for executing agent test suites.
  - Added Dart-ecosystem diagnostic command `adk doctor` / `adk diag` displaying system, SDK, architecture, and path diagnostics.
- **Examples Modernization & `gemini-3.7-flash` Upgrade**:
  - Upgraded all 18 examples in `adk_dart/examples` and CLI starter templates to use `gemini-3.7-flash` by default.
  - Applied Dart 3.8+ dot-shorthands (`.userText(...)`, `.modelText(...)`, `.user`, `.text(...)`) across all example entrypoints.
- **Quality Assurance**:
  - 100% test pass rate across all workspace packages: 1,369 tests in `adk_dart`, 159 tests in `packages/adk`, 11 tests in `flutter_adk`, 12 tests in `adk_mcp`, 5 tests in `adk_litertlm` (1,556 tests total).
  - 0 analyzer warnings / errors across `packages/adk`, `packages/flutter_adk`, `packages/adk_mcp`, `packages/adk_litertlm`, and `examples`.

## 2026.8.17

- Synced latest core features & bug fixes from `adk-python` v2.7.0, `adk-js` v1.6.0, `adk-go` v2.2.0, and `adk-kotlin` v0.7.0:
  - Added `LlmCapabilities` (`lib/src/models/capabilities.dart`) model feature capability reporting system and updated `BaseLlm.capabilities` & `Gemini.capabilities`.
  - Added `GetUserChoiceTool` (`lib/src/tools/get_user_choice_tool.dart`) with `getUserChoice` callable helper for user choice prompts.
  - Enhanced `FunctionTool` with self-correction feedback returned to the model when mandatory `required` parameters are missing.
  - Added 20MB file size guard (`maxArtifactSizeBytes = 20 * 1024 * 1024`) to `SaveFilesAsArtifactsPlugin` to protect against oversized artifact payloads.
  - Supported multimodal media extraction (`FunctionResponse.parts`) from tool execution results in `functions.dart`.
  - Added automatic orphaned `function_response` pruning (`_dropOrphanedFunctionResponses`) in `ContentsLlmRequestProcessor` (`contents.dart`).
  - Improved `InMemoryMemoryService` with tuple record keys (`(appName, userId)`) to prevent delimiter collisions when identifiers contain slashes.
  - Enhanced `StreamingResponseAggregator` to preserve `thoughtSignature` across streamed text chunk runs without premature buffer flushing.
  - Aligned Gemini EAP model detection regex in `model_name_utils.dart` (`r'^gemini-(?:[a-z0-9_]+(?:-[a-z0-9_]+)*-)?early-exp\d*$'`).
  - Added `StaleSessionError` (`lib/src/errors/stale_session_error.dart`) for optimistic concurrency write conflicts in database and SQLite session services.
  - Implemented Live API Voice Activity Detection (VAD) with `VoiceActivity`, `VoiceActivityType`, and `explicitVadSignal` in `RunConfig` and `LiveConnectConfig`.
  - Added `FunctionResponseScheduling` (`whenIdle`, `silent`, `interrupt`) and non-blocking background tool execution dispatching (`activeNonBlockingToolTasks`) in Live mode.
  - Implemented Workflow as Tool (`WorkflowTool` and `Workflow.asTool()`) allowing workflows to be invoked directly via function calling.
  - Added `EventarcToolset` and `publishEventarcMessage` for publishing structured CloudEvents 1.0 to Google Cloud Eventarc Advanced message buses.
  - Added `DaytonaEnvironment` execution environment for remote isolated cloud workspace sandboxes.
  - Implemented `LlmAudioUserSimulator` for multimodal speech/TTS conversation simulation and evaluation.
  - Added `DatabaseSessionService.prepareTables()` and `BaseSessionService.prepareTables()` for proactive table creation and migration.
  - Added `create_data_agent` tool in `DataAgentToolset`.
  - Added `memory_id` and `allowed_topics` support in `VertexAiMemoryBankService`.
  - Added Gemma 4 regex pattern matching (`gemma-(3|4).*`) in `GemmaLlm.supportedModels()`.
  - Added comprehensive parity unit test suite in `test/recent_upstream_parity_features_test.dart` (1,517 total tests passing).

## 2026.7.30

- Bumped package release versions to `2026.7.30` for `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, and `adk_litertlm`.
- Added `ReflectAndRetryModelPlugin` (`lib/src/plugins/reflect_retry_model_plugin.dart`) for framework-level LLM error recovery, self-healing reflection tool calls (`adkHandleModelError`), and retry tracking.
- Added `FunctionTool` declaration caching (`_cachedDeclaration`) to eliminate redundant parameter schema rebuilds during agent turns.
- Standardized `SessionNotFoundError` handling across session services, agent runners, and dev web server.
- Updated MCP protocol support to official specification version `2026-07-28` (`mcpLatestProtocolVersion = '2026-07-28'`).
- Added `elicitationCallback` support (`elicitation/create` and `notifications/elicitation/complete`) to `McpToolset` and `McpSessionManager` for client-side user input & OAuth challenge handling.
- Added `AdkAgentMcpServer` (`lib/src/tools/mcp_tool/agent_to_mcp.dart`) to expose any ADK `BaseAgent` as a compliant MCP server over tool interfaces.
- Implemented `LoadWebPageTool` and `EnterpriseWebSearchTool` (ported from `adk-js`) for web scraping with SSRF prevention and Vertex AI search grounding.

## 2026.7.24

- Bumped package release versions to `2026.7.24` for `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, and `adk_litertlm`.
- Synced latest core features & bug fixes from `adk-python` (`be5828f3..07455ee6`):
  - Added user labels (`labels`) support in `RunConfig` and automatic merging in `BasicLlmRequestProcessor` to propagate Vertex AI billing/attribution labels.
  - Guarded resumable invocation replay in `BaseLlmFlow` against partial streaming function-call SSE events to prevent replay loops.
  - Expanded `AnthropicLlm` `finishReason` mapping to support `pause_turn` (`STOP`) and `refusal` (`SAFETY`).
  - Fixed `VertexAiSessionService.getSession` to apply `afterTimestamp` server-side filtering alongside `numRecentEvents`.
  - Added opt-in `finalResponseToolNames` to `BigQueryAgentAnalyticsPlugin` to log final answer tool call payloads as `AGENT_RESPONSE` events.
- Added comprehensive unit test suite in `test/python_upstream_updates_test.dart` (1,105 total unit tests passing).
- Fixed nested workflow resume by yielding resolved outputs of resumed request-input nodes on resume instead of skipping them.
- Fixed `AgentNode.run` event loop to not misclassify `endOfAgent` and `agentState` checkpoint events as `finalEvent`.
- Enhanced `LoadArtifactsTool` with Gemini unsupported inline MIME type blocklist (SVG/XML image variants) to deliver them as text.
- Rebuilt and updated the bundled Web UI assets (`adk-web`) to the latest version to support nested navigation breadcrumbs, bidi streaming restarts, and usage token counts.
- Renamed the `example` folder to `examples` and reorganized all code examples into self-contained, user-friendly Dart project templates with individual `README.md` and dependency setup files in 4 languages (KO, EN, JA, ZH).
- Implemented a default HTTP completions invoker inside `LiteLlm` supporting streaming (SSE) and non-streaming requests to connect out-of-the-box with Ollama and LiteLLM servers.
- Added new local model examples: `08_local_llm_ollama_litellm` (Ollama/LiteLLM integration via `LiteLlm` client) and `09_local_llm_litert` (on-device Gemma inference via `adk_litertlm` sub-package).

## 2026.7.11

- Bumped package release versions to `2026.7.11` for `adk_dart`, `adk`, `adk_mcp`, `flutter_adk`, and `adk_litertlm`.
- Added ADK 2.0 Managed Agent support: `ManagedAgent` and `RemoteMcpServer` for server-side tool execution via the GCP Interactions API.
- Added `environmentId` propagation across `LlmResponse`, `Event`, session persistence, and telemetry tracing.
- Added `isManagedAgent` toggle to `LlmRequest` for grounding tool check bypass in managed workflows.
- Updated `InteractionsProcessor.findPreviousInteractionState` to return both `previousInteractionId` and `environmentId` for turn-to-turn chaining.
- Added `isEnterpriseModeEnabled` helper in `env_utils.dart`.
- Added ADK 2.0 Workflow & Managed Agent documentation to README (EN/KO).
- All 1,365 tests passing.

## 2026.6.6

- Bumped package release versions to `2026.6.6` for `adk_dart`, `adk`, `adk_mcp`, and `flutter_adk`.
- Updated the exported ADK runtime baseline version to `2.2.0` to match the current local `adk-python` reference baseline.
- Added broad workflow parity coverage, including workflow nodes, routed edges, dynamic run IDs, request-input helpers, retry/cancellation/concurrency handling, terminal-output ownership, replay/resume/rehydration, nested workflow events, graph serialization, and status-aware graph DOT output.
- Expanded runtime event and conversion parity with structured events, node path building, A2A part metadata preservation, Event convenience routing, and output-key callback visibility coverage.
- Added and exposed newer integration/tool surfaces, including GCP Skill Registry, BigQuery integration exports, environment tools, public skill tools, URL/load-web-page handling, Vertex RAG retrieval updates, and OpenAI labs adapter support.
- Hardened model, streaming, and tool-call behavior across Gemini schemas, Anthropic/LiteLLM/Apigee paths, REST streaming function continuations, streaming tool-call preservation, and cooperative abort handling.
- Added telemetry/plugin parity updates, including metrics instrumentation, auto tracing plugin support, BigQuery analytics hardening, and save-files-as-artifacts behavior updates.
- Refreshed `flutter_adk` example and documentation surface and consolidated repository documentation under `docs/knowledge` and `docs/worklog`.

## 2026.4.17

- Bumped package release versions to `2026.4.17` for `adk_dart`, `adk`, `adk_mcp`, and `flutter_adk`.
- Updated the exported ADK runtime baseline version to `1.31.0` to match the current `adk-python` main baseline.
- Rolled the release forward with the latest live runtime parity fixes, including reconnect control-flow hardening, `goAway` surfacing, and remaining session/runtime parity closures.

## 2026.3.21

- Bumped package release versions to `2026.3.21` for `adk_dart`, `adk`, `adk_mcp`, and `flutter_adk`.
- Added latest parity coverage for session persistence and storage safety, including stricter stale-session detection, Vertex AI session metadata round-tripping, LiteLLM Anthropic thinking-block support, and Spanner `database_role` propagation.
- Added March 18-19 parity coverage for the experimental `SpannerAdminToolset`, including admin client/runtime factories, bootstrap wiring, and regression tests.
- Added `environment_simulation` rename-compatible exports and factory aliases on top of the existing agent simulator runtime.
- Hardened Anthropic tool-result serialization so arbitrary map/list payloads are emitted as JSON instead of lossy stringified Dart map text.
- Closed the latest four-day parity tail by adding MCP sampling callback/capability wiring across `adk_mcp`, `McpSessionManager`, and `McpToolset`, with HTTP integration coverage.
- Added multi-turn evaluation metric support for task success, trajectory quality, and tool-use quality, including registry/metric-info wiring and regression tests.
- Added Slack runner, Agent Registry integration, and GCP IAM connector compatibility surfaces to close remaining 3/19 runtime gaps.
- Added latest ref parity updates for A2A action-metadata round-tripping, `toA2a(..., lifespan: ...)`, compaction safety around pending function calls, structured Discovery Engine datastore fallback, and feature-gated `snake_case` skill names.
- Added import-path compatibility exports for CrewAI and LangChain integrations under `src/integrations/...`.

## 2026.3.13

- Bumped package release versions to `2026.3.13` for `adk_dart`, `adk`, `adk_mcp`, and `flutter_adk`.
- Expanded the post-`2026.3.6` Python parity rollout across skills runtime/GCS loading, API Registry discovery, A2A resume and long-running execution, Anthropic runtime transport/streaming, GEPA root-agent optimization, and BigQuery analytics view automation.
- Added March 10-12 parity updates covering auth provider registry resolution, MCP UI widget actions, optimize CLI/local eval sampling, OpenAPI/artifact ordering fixes, Gemini live grounding metadata, LiteLLM thought signatures, and conformance SSE record/test flows.
- Aligned tail parity for agent version propagation and telemetry, context UI widget handling, Apigee reasoning token usage parsing, LiteLLM output schema with tools, positional `adk conformance record <path> [none|sse]` parsing, and MCP schema-aware function declarations.

## 2026.3.6

- Bumped package release versions to `2026.3.6` for `adk_dart`, `adk`, `adk_mcp`, and `flutter_adk`.
- Fixed nested `.adk/session.db` path creation when app directory mappings resolve to absolute agent paths.
- Applied the March Python parity batch covering temp-scoped session state visibility, `listAgents()` agent filtering, `gen_ai.agent.version` telemetry, LiteLLM `reasoning` parsing, and Bigtable cluster metadata tools.

## 2026.3.2+4

- Added Python-style positional deploy target support: `adk deploy cloud_run|agent_engine|gke` in addition to `--target`.
- Added deploy CLI regression coverage for positional target parsing and execution.

## 2026.3.2+3

- Implemented `adk conformance test --mode live` execution path so discovered conformance specs are run against the target ADK server instead of returning a placeholder failure.
- Added live-mode CLI regression coverage with an in-process ADK web server and a real `spec.yaml` case.

## 2026.3.2+2

- Fixed `adk web`/`adk api_server` project loading to use the same agent-root resolution path as `adk run`, preventing unintended fallback to demo-time responses.
- Added `/run` request support for per-request `auto_create_session`/`autoCreateSession` overrides and automatic missing-session creation when enabled.
- Added regression coverage for `/run` auto-session creation and verified search-grounding tool wrapping parity (`VertexAiSearchTool` -> `DiscoveryEngineSearchTool`) in multi-tool bypass mode.
- Completed Effective Dart API doc-comment coverage for public declarations across `adk_dart`, `adk`, `adk_mcp`, and `flutter_adk` (`lib` surfaces).

## 2026.3.2+1

- Bumped package release versions using build metadata (`2026.3.2+1`) for `adk_dart`, `adk`, `adk_mcp`, and `flutter_adk`.
- Improved `adk` CLI parity for `run`/`web`/`conformance` flows to better match `adk-python` behavior.
- Fixed `adk run .` project path resolution when running from the agent directory.
- Updated conformance client/server wiring (`/apps/.../sessions`, `/run_sse`) and replay validation/report handling, including non-zero exit on test failures.
- Hardened local `.adk` path handling and project directory validation, with expanded CLI/web regression tests.

## 2026.3.2

- Bumped package release versions to `2026.3.2`.
- Updated cross-package dependency alignment (`adk_dart` / `adk` / `adk_mcp` / `flutter_adk`) for the new release.

## 2026.3.1

- Hardened A2A push callback delivery with a persistent SQLite queue, retry/backoff policy handling, startup/background drain, and dead-letter capture.
- Added A2A delivery reliability coverage in `test/dev_web_server_test.dart`, including persisted queue replay after restart.
- Added live network backend integration tests for PostgreSQL/MySQL session services (env-gated via `ADK_TEST_POSTGRES_URL` / `ADK_TEST_MYSQL_URL`).
- Added unified runtime adapter bootstrap APIs: `configureToolRuntimeBootstrap(...)` and `resetToolRuntimeBootstrap(...)`.
- Added global default audio recognizer registration support via `AudioTranscriber.registerDefaultRecognizer(...)`.
- Added bundled default runtime clients for BigQuery, Bigtable (admin/data), and Spanner (REST-based), removing mandatory client-factory injection for core paths.
- Added token resolution fallbacks for default cloud clients (explicit oauth token, environment variables, gcloud ADC, metadata server).
- Added built-in default Spanner embedder runtime via Vertex AI predict API (with env/full-model resource fallback handling and explicit fallback guidance).
- Added built-in default Toolbox HTTP delegate (`/api/toolset/*`, `/api/tool/*/invoke`) so `ToolboxToolset` can run without pre-registered delegate wiring.
- Added built-in live HTTP/auth providers in `GcsArtifactService`, removing mandatory provider injection for direct service usage.
- Ported telemetry parity for inference span/experimental semconv paths and added regression coverage.
- Added telemetry parity worklog and aligned package release versions to `2026.3.1`.
- Updated parity tests to validate concrete default Bigtable/Spanner client availability.
- Refreshed runtime checklist and README feature matrix to reflect current implemented behavior.

## 2026.2.28

- Switched package versioning scheme to date-based `YYYY.M.D`.
- Expanded `adk web` / `adk api_server` parity surface with bundled `/dev-ui` serving and broader API route compatibility.
- Hardened MCP transport/session behavior through `adk_mcp` integration updates and related tests.
- Replaced deprecated `mysql1` runtime dependency with `mysql_client_plus` in network session backend wiring.
- Added MySQL secure-fallback connect behavior for auth plugins that require TLS (for example `caching_sha2_password`).
- Added MySQL TLS hardening options (`ssl_ca_file`, `ssl_cert_file`/`ssl_key_file`, `ssl_verify`) with fail-fast validation for invalid TLS file configuration.
- Added runtime gap audit document for remaining non-functional/default-unwired features.

## 0.1.2

- Added package topics metadata on pub.dev to improve discoverability.

## 0.1.1

- Expanded Python parity coverage across evaluator workflows and remote code executor paths.
- Added parity ports for model contracts and toolset stacks, including Google API, Pub/Sub, and OpenAPI integrations.
- Added Spanner, Bigtable, and BigQuery client/toolset parity layers with vector store and metadata/query support.
- Added session schema/migration utilities and missing shared utility modules.

## 0.1.0

- Bootstrap `adk_dart` package as an ADK core runtime port (based on `ref/adk-python`).
- Added core agent/session/event/tool/model abstractions and execution flow.
- Added `Runner` / `InMemoryRunner` with async invocation path.
- Added function-call orchestration in LLM flow.
- Added baseline tests for event behavior, session service, and runner flow.
