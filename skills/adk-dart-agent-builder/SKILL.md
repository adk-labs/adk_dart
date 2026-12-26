---
name: adk-dart-agent-builder
description: >-
  Builds ADK Dart agents and workflows: LlmAgent (Agent) with Gemini, Claude,
  LiteLLM, GemmaLlm, ApigeeLlm, LiteRtLmModel, or CascadeLive (live STT/TTS via
  live.dart); FunctionTool (ISO 8601 DateTime/Duration), BaseTool, AgentTool,
  ModelConsultTool, McpToolset (asyncHeaderProvider, retries), OpenAPIToolset,
  SkillToolset, ToolSearchToolset, AgentRegistry/ApiRegistry; ADK 2.0 Workflow
  DAGs (BaseNode, FunctionNode, AgentNode, JoinNode, ClassifierNode,
  WorkflowTool, NodeTool, routed edges, ctx.runNode, RequestInput HITL);
  multi-agent Sequential/Parallel/LoopAgent, subAgents, RemoteA2aAgent, task
  mode; session state, artifacts (File, GCS V4, Fsspec), memory, callbacks,
  plugins (ToolOutputClipping, ToolCallIntegrity, Grounding), and AgentEvaluator
  (pass@k, pass^k, time_to_first_response_token_v1). Use when creating or
  modifying ADK Dart agents, tools, workflows, sessions, or eval tests. Don't
  use for Flutter UI (flutter-adk-ui-builder) or CLI setup (adk-dart-setup).
---

# ADK Dart Agent Builder

Checked against `adk_dart` `2026.12.26` (`adk-python` `2.17.1` / `229e79b64` baseline).

Read only the reference file that matches the task at hand to keep context lean:

## Reference Guides

| Task | Reference |
| --- | --- |
| First `LlmAgent` (`Agent`), running with `InMemoryRunner`, reading `Stream<Event>`, SSE streaming, multi-LLM models (`Gemini`, `AnthropicLlm` `httpOptions`, `LiteLlm`, `GemmaLlm`, `ApigeeLlm`, `LiteRtLmModel`), and live voice pipelines (`CascadeLive` via `package:adk_dart/live.dart`) | [getting-started.md](references/getting-started.md) |
| `FunctionTool` (ISO 8601 `DateTime`/`Duration` parsing), custom `BaseTool`, confirmation-gated tools, `AgentTool`, `ModelConsultTool`, `McpToolset` (`asyncHeaderProvider`, idempotent retry), `AgentRegistry` / `ApiRegistry`, `OpenAPIToolset`, `GoogleMapsToolset`, `SkillToolset`, `ToolSearchToolset`, sandboxes & classifiers | [tools-and-mcp.md](references/tools-and-mcp.md) |
| ADK 2.0 `Workflow` DAGs (`BaseNode`, `FunctionNode`, `AgentNode`, `JoinNode`, `ClassifierNode`, `WorkflowTool`, `NodeTool`, routed edges, dynamic `ctx.runNode`, HITL `RequestInput`), plus `SequentialAgent`, `ParallelAgent`, `LoopAgent`, `subAgents`, `RemoteA2aAgent`, and task mode (`mode: 'task'`) | [workflows-and-multi-agent.md](references/workflows-and-multi-agent.md) |
| `Context` / `ToolContext`, session state & `temp:` keys, `SessionService` (`InMemory`, `Sqlite`, `Database`, `MongoDb` via `mongo_dart`, `Redis`, `Firestore`, `Buffered`, `VertexAi`), `App` & `EventsCompactionConfig`, artifacts (`File`, `GCS V4`, `Fsspec`), memory, callbacks, plugins (`ToolOutputClippingPlugin`, `ToolCallIntegrityPlugin`, `GroundingPlugin`), and `AgentEvaluator` (`pass@k` / `pass^k`, `time_to_first_response_token_v1`) | [state-sessions-callbacks-eval.md](references/state-sessions-callbacks-eval.md) |
| Common pitfalls ("Rules that bite"), Web/WASM safety (`adk_core.dart` vs `adk_dart.dart`, `FUNCTION_TOOL_ARG_VALIDATION`), and unit testing with a fake `BaseLlm` | [best-practices.md](references/best-practices.md) |

---

## Coming from `adk-python` (Quick Translation Table)

| `adk-python` | `adk_dart` (`package:adk_dart/adk_dart.dart` or `package:adk/adk.dart`) |
| --- | --- |
| `Agent(name="...", model="gemini-4-hydrogen", instruction="...")` | `Agent(name: '...', model: 'gemini-4-hydrogen', instruction: '...')` |
| `FunctionTool(my_fn, require_confirmation=True)` | `FunctionTool(func: myFn, requireConfirmation: true)` |
| `tool_context.state["k"] = v` | `toolContext.state['k'] = v;` |
| `runner.run_async(user_id=..., session_id=..., new_message=...)` | `runner.runAsync(userId: ..., sessionId: ..., newMessage: Content.userText('...'))` (`Stream<Event>`) |
| `event.is_final_response()` | `event.isFinalResponse()` |
| `llm_request.to_generate_content_body()` | `llmRequest.toGenerateContentBody()` |
| `Event(author="agent", text="hello", custom_metadata={...})` | `Event(author: 'agent', text: 'hello', customMetadata: <String, dynamic>{...})` |
| `Workflow(name="wf", edges=[...])` | `Workflow.build(name: 'wf', nodes: [...], buildEdges: (EdgesBuilder g) { ... })` or `Workflow(name: 'wf', nodes: [...], edges: <Edge>[...])` |
| `FunctionNode(my_fn, name="step")` | `FunctionNode(name: 'step', function: (WorkflowContext ctx, Object? input) async => ...)` |
| `JoinNode(name="join")` | `JoinNode(name: 'join')` |
| `McpToolset(connection_params=StreamableHTTPConnectionParams(url=...))` | `McpToolset(connectionParams: StreamableHTTPConnectionParams(url: '...'))` |
| `StdioConnectionParams(command="npx", args=[...])` | `StdioConnectionParams(command: 'npx', arguments: <String>[...])` |
| `LiteLlm(model="ollama_chat/gemma2:2b")` | `LiteLlm(model: 'ollama_chat/gemma2:2b', baseUrl: 'http://localhost:11434/v1')` |
