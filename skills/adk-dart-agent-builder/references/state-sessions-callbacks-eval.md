# State, Sessions, Callbacks, Plugins & Evaluation

## 1. Session State & Key Prefixes

Read and write state through `ToolContext` / `CallbackContext` (`context.state['key'] = value`) or `outputKey` on `LlmAgent`:

| Prefix | Scope & Persistence |
| --- | --- |
| `(none)` | Session-scoped (`session.state['topic']`). Persisted for the session's lifetime. |
| `user:` | User-scoped (`session.state['user:theme']`). Shared across all sessions of the same `userId` in persistent session services. |
| `app:` | App-scoped (`session.state['app:config']`). Shared across all users of the `appName`. |
| `temp:` | Invocation-scoped (`session.state['temp:scratch']`). Visible to later steps in the same `runAsync` invocation (and forwarded to `AgentTool` child runs), then stripped before storage persistence. |

---

## 2. Session, Artifact & Memory Services

### Session Services
- **`InMemorySessionService()`**: Default zero-config in-memory store (Web-safe).
- **`SqliteSessionService('sessions.db', cascadeDelete: true)`**: Local SQLite persistence via FFI (VM-only; positional `dbPath`, monotonic `update_time` and snapshot read transactions).
- **`DatabaseSessionService('postgresql://user:pass@localhost:5432/adk')`**: PostgreSQL / MySQL / SQLite persistence (VM-only; positional `dbUrl`).
- **`MongoDbSessionService(dbUrl: 'mongodb://localhost:27017', databaseName: 'adk_sessions')`**: Backed by a real lazy `mongo_dart` (`^0.10.10`) wire-protocol driver supporting `mongodb://`, `mongodb+srv://`, multi-host replica sets, TTL indexes, and SCRAM-SHA-256 auth (Web-safe conditional stub).
- **`RedisSessionService(...)`**, **`FirestoreSessionService(...)`**, and **`BufferedSessionService(...)`**: Additional distributed/write-buffered session services.
- **`VertexAiSessionService(...)`**: Managed Google Cloud Vertex AI session persistence (`createSession` requires `ttl` >= `'86400s'` (24h minimum), mutually exclusive with ISO-8601 UTC `expireTime`).
- **`AdkStorageSessionService.custom(...)`** (`package:flutter_adk`): 2-line adapter for `SharedPreferences`, `FlutterSecureStorage`, or Hive on Flutter.

### `App`, Event Compaction & Resumability
Wrap a root agent in `App` to configure context compaction (`EventsCompactionConfig`) and invocation resumability (`ResumabilityConfig`):
```dart
final App app = App(
  name: 'support_app',
  rootAgent: rootAgent,
  resumabilityConfig: ResumabilityConfig(isResumable: true),
  eventsCompactionConfig: EventsCompactionConfig(
    compactionInterval: 10,
    overlapSize: 2,
    // Rule: tokenThreshold and eventRetentionSize MUST be set together if used:
    tokenThreshold: 64000,
    eventRetentionSize: 10,
  ),
);
```

### Opt-in SSE Streaming Evaluation & Thought Filtering
- Set `enableSseStreaming: true` on `EvalConfig` or `InferenceConfig` (requires `FeatureName.progressiveSseStreaming`; mutually exclusive with `useLive: true`) to automatically append and measure the informational lower-is-better **`time_to_first_response_token_v1`** metric (`TimeToFirstResponseTokenV1Evaluator`, formatted as `0.42s` in CLI eval, excluded from `GridSearchAgentOptimizer`).
- `JudgeModelOptions` preserves live `BaseLlm` instances in direct `LlmAsJudge<BaseCriterion>` subclasses.
- Evaluators exclude model thought parts via `getTextFromContent`, and `summarizeCrossRunCriteria` reports per-criterion multi-run means in config order.

### Artifact & Memory Services
- **Artifacts**: `InMemoryArtifactService()`, `FileArtifactService(rootDir: ...)` (preserves exact line endings and validates Windows reserved names), `GcsArtifactService(bucketName: ...)` (includes pure-Dart V4 Signed URL via `generateGcsV4SignedUrl`), and `FsspecArtifactService(...)` (GCS / S3 / local with `customMetadata`). Save/load inside tools or callbacks via `await context.saveArtifact(filename, part)` and `await context.loadArtifact(filename)`.
- **Memory**: `InMemoryMemoryService()` (guards against re-ingesting rewound events from older snapshots), `SqliteMemoryService(...)` (with Latin & CJK bigram indexing), `MongoDbMemoryService(...)` (real `mongo_dart` driver), `VertexAiMemoryBankService(...)`, `VertexAiRagMemoryService(...)`.

---

## 3. Agent Callbacks & App Plugins

### Six Agent Callbacks on `LlmAgent`
- `beforeAgentCallback` / `afterAgentCallback`
- `beforeModelCallback` / `afterModelCallback`
- `beforeToolCallback` / `afterToolCallback`

Returning a non-null `Content` (from agent callbacks), `LlmResponse` (from model callbacks), or `Map<String, dynamic>` (from tool callbacks) short-circuits the underlying execution and uses that return value instead. Returning `null` proceeds normally.

### Built-in Plugins (`Runner(plugins: [...])`)
- **`ToolOutputClippingPlugin(...)`**: Web-safe plugin that clips oversized tool outputs (`headTail` strategy, optional artifact offload) before sending them back to the model.
- **`ToolCallIntegrityPlugin(secretKey)`**: HMAC-signs and verifies tool calls to detect tampering across restored session histories.
- **`GroundingPlugin(...)`**: Discovery Engine fact-checking / grounding integration.
- **`MultimodalToolResultsPlugin()`**, **`ContextFilterPlugin(...)`**, **`GlobalInstructionPlugin(...)`**, **`AutoTracingPlugin()`**: Additional lifecycle and telemetry plugins.
- **`ReflectAndRetryToolPlugin(maxRetries: 3)`**: Intercepts tool execution errors and prompts the model to self-correct arguments.
- **`ReflectAndRetryModelPlugin(maxRetries: 2)`**: Recovers from `MALFORMED_FUNCTION_CALL` and reserved tool call errors (skips streamed partial responses).
- **`SaveFilesAsArtifactsPlugin()`**: Automatically persists uploaded/generated files as session artifacts.
- **`LoggingPlugin()` / `DebugLoggingPlugin()`**: Logs lifecycle events and model/tool payloads.
- **`BigQueryAgentAnalyticsPlugin(...)`**: Streams structured invocation, tool, and workflow node observation telemetry to BigQuery.

---

## 4. Evaluation (`AgentEvaluator` & Multi-Run `pass@k` / `pass^k`)

Evaluate agent trajectories and final responses programmatically or via `adk eval`:

```dart
import 'package:adk_dart/evaluation.dart';

// 1. Run an evaluation dataset file or directory against an agent:
await AgentEvaluator.evaluate(
  rootAgent: myAgent,
  evalDatasetFilePathOrDir: 'test/evals/weather_agent.test.json',
  repeatNum: 3,
  parallelism: 4,
);

// 2. Multi-run evaluation aggregation (pass@k and pass^k):
// - pass_at_k (pass@k): Combinatorial probability of >=1 success in k samples.
// - pass_hat_k (pass^k): Combinatorial probability of all k samples succeeding.
final List<MultiRunCaseResult> multiRunResults =
    EvalCaseResultMultiRunAggregator.aggregate(
  evalCaseResultsAcrossRuns,
  multiRunConfig: MultiRunConfig(
    numRuns: 5,
    crossRunCriteria: <MultiRunCriterion>[
      PassKMultiRunCriterion(method: 'pass_at_k', k: 3, threshold: 0.8),
      PassKMultiRunCriterion(method: 'pass_hat_k', k: 3, threshold: 0.5),
    ],
  ),
);
```

### Opt-in SSE Streaming Evaluation & Thought Filtering
- Set `enableSseStreaming: true` on `EvalConfig` or `InferenceConfig` (requires `FeatureName.progressiveSseStreaming`; mutually exclusive with `useLive: true`) to automatically append and measure the informational lower-is-better **`time_to_first_response_token_v1`** metric (`TimeToFirstResponseTokenV1Evaluator`, formatted as `0.42s` in CLI eval, excluded from `GridSearchAgentOptimizer`).
- `JudgeModelOptions` preserves live `BaseLlm` instances in direct `LlmAsJudge<BaseCriterion>` subclasses.
- Evaluators exclude model thought parts via `getTextFromContent`, and `summarizeCrossRunCriteria` reports per-criterion multi-run means in config order.
