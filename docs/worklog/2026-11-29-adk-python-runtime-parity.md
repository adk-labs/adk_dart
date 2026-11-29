# 2026-11-29 `adk-python` Runtime & API Parity Sync

- **Target reference**: `ref/adk-python` (`bee78e7ce`) and `ref/adk-web` (`v1.0.8` / `4b7d115`)
- **Release version**: `2026.11.29` across `adk_dart`, `adk`, `adk_mcp`, `adk_litertlm`, and `flutter_adk`.

## Work Units Completed & Verified

1. **Unit 1 — Runner, InvocationContext & Compaction** (`15f06f3f`): Aligned `Runner` parameter validation & `autoCreateSession = false` default, `InvocationContext`, `RunConfig`, event compaction, artifact utilities, and resume flow.
2. **Unit 2 — BaseLlmFlow & Processors** (`55cb7e6a`): Aligned `BaseLlmFlow`, `SingleFlow`, dynamic instruction fencing/routing, context cache, and code execution processors.
3. **Unit 3 — Tools, Confirmation, Auth & Core Agents** (`8e5218b5`): Aligned tool execution, `request_confirmation`, `set_model_response`, `BaseAgent`, `LlmAgent`, `LoopAgent`, `ParallelAgent`, `SequentialAgent`, and `agent_transfer`.
4. **Unit 4 — State, Context, Sessions & Memory** (`377c27d8`): Aligned `State`, `ReadonlyContext`/`Context`, instruction templating, persistent/buffered/Vertex session services, and memory services/tools (`loadMemoryTool`, `preloadMemoryTool`).
5. **Unit 5 — Workflow, RemoteA2aAgent & AgentConfig** (`deea362e`): Aligned event-driven workflow engine, `ReplayManager`, `RemoteA2aAgent` task scope/security, and `AgentConfig` (`Agent` alias).
6. **Unit 6 — Models** (`00f63b5d`): Aligned `LiteLlm` streaming & `responseSchema`, `FallbackModel` `statusCode` failover & live owner pinning, `Uint8List`-only base64 encoding, `LLMRegistry` routing & `provider:model` overrides, `Gemini`/`GeminiLlmConnection`/`interactions_utils`/`GeminiContextCacheManager`, `AnthropicLlm` prompt caching & signatures, `ApigeeLlm`, and `Gemma3Ollama`.
7. **Unit 7 — Evaluation** (`1d9475c1`): Aligned tokenizers, `LlmAsJudge` config & thought filtering, simulator templates, path/metric security, `LocalEvalService`, `AgentEvaluator`, efficiency metrics/schemas, and `EvalResult` serialization.
8. **Unit 8 — Artifacts, Auth, Plugins & Model Armor** (`9f2f8388`): Aligned `FileArtifactService`/`GcsArtifactService`/`InMemoryArtifactService` isolation & metadata, `AuthHandler`/`CredentialManager`/exchangers/refreshers PKCE & secret redaction, `ToolCallIntegrityPlugin`, `DebugLoggingPlugin`, `SaveFilesAsArtifactsPlugin`, `ReflectAndRetryModelPlugin`, `ModelArmorPlugin`, `ContextFilterPlugin`, and `BigQueryAgentAnalyticsPlugin`.
9. **Unit 9 — CLI, Dev Web Server & `AgentLoader`** (`7c8bfbbf`): Aligned `GoogleOidcVerifier`, multi-agent directory loading, dev-route gating, DNS-rebinding & local-client guards, HTTP error status mapping, `adk run` HITL resume & `--reload_agents`, artifact/session/run/A2A routes, CORS, and `Runner` caching.
10. **Cross-Unit Stabilization** (`fa156264`, `67e73387`): Fixed `JoinNode` loop reactivation, `VertexAiMemoryBankService.retrieveProfiles` + `VertexAiLoadProfilesTool`, `flutter_adk` `AdkWorkflowController` (`autoCreateSession: true`), `packages/adk` `App` plugin merging, `BaseLlmFlow.runLive` `UnimplementedError` fallback, and `interactions_utils.dart` `content.stop` buffer clearing.
