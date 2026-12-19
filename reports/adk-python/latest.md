# ADK Python Daily Change Report

- Date (UTC): 2026-12-19
- Source: `google/adk-python`
- Latest SHA: `0a39bd4e642f0cb7ba9eca7706fb624653e002a5`
- Previous SHA: `68c4781dc06da9f368e94c9a6477b0c52d557a1b`

## Summary

- New commits: 15

## Commits

- [0a39bd4e](https://github.com/google/adk-python/commit/0a39bd4e642f0cb7ba9eca7706fb624653e002a5) docs: fix README steps that fail and refresh stale sections (George Weale, 2026-12-18)
- [8686dfd9](https://github.com/google/adk-python/commit/8686dfd9b56ac65b69803fed737bb6800b32b699) feat(vmaas): add pause and opt-in idle pause to AgentEngineEnvironment (Google Team Member, 2026-12-18)
- [52f714b0](https://github.com/google/adk-python/commit/52f714b036cde36550269ccda275caac4a018507) fix: preserve span links in SQLite traces (samecho, 2026-12-18)
- [d0cc51ed](https://github.com/google/adk-python/commit/d0cc51ed3d7bce13dada588f21b53c80d57569ec) fix: resolve a remote agent's card and client once across invocations (Ishan Katoch, 2026-12-18)
- [c6c15ef9](https://github.com/google/adk-python/commit/c6c15ef9b5d77b14c40d371bc9a9120acbb22152) fix: move session state write tracking out of InvocationContext (George Weale, 2026-12-18)
- [37b946ea](https://github.com/google/adk-python/commit/37b946eaeeb83ba25fa241d0f763fb4e8a732206) fix: preserve artifact custom_metadata when rewinding (Lalit Kumar, 2026-12-18)
- [7571e70e](https://github.com/google/adk-python/commit/7571e70e30b3b68b28fbe3cda142f91aa0afba44) test: cover nested AgentTool history and plugin lifetime (Sankalp Gilda, 2026-12-18)
- [2ed51748](https://github.com/google/adk-python/commit/2ed51748f2445f9a0864b9e922abbed27fd4dc27) fix: map reasoning and cached tokens in Apigee usage metadata (RichardoMrMu, 2026-12-18)
- [d46f5f47](https://github.com/google/adk-python/commit/d46f5f4781dcefd545fb439fd5ae036ccb452a6e) fix(workflow): keep JSON text as the answer for a string result field (Chaitanya Deshpande, 2026-12-18)
- [dfb5a2d8](https://github.com/google/adk-python/commit/dfb5a2d85ef3f78845101f69aa8e40bc7d3e0524) fix: keep SqliteSessionService update time strictly increasing (Suhas Aggarwal, 2026-12-18)
- [936a37f6](https://github.com/google/adk-python/commit/936a37f6290ed22f68c9411921b54f76c1c513b2) fix: refuse BUILD on globals and enum members in legacy unpickling (AMIRUL IAN, 2026-12-18)
- [4c4b1b75](https://github.com/google/adk-python/commit/4c4b1b7554daf233e64fc23cb4c60db1d68ea97d) fix: send each tool result once when one message answers several turns (Chaitanya Deshpande, 2026-12-18)
- [98f15af3](https://github.com/google/adk-python/commit/98f15af3444778561f9593ab94a968584fca3bb3) fix: read SQLite session history and state from one snapshot (WeiLiuu, 2026-12-18)
- [0cef686b](https://github.com/google/adk-python/commit/0cef686bbd5c5e250e3fa2ffdebaa10ab847986f) fix: preserve parallel scalar state write order (Lian Shun, 2026-12-18)
- [62b1abeb](https://github.com/google/adk-python/commit/62b1abebf5d49eb6e4183bbb926c7c43f7d5cfda) fix: block pydantic, fastapi, private modules, and blocked re-exports (George Weale, 2026-12-18)

## Changed Files

- `M	README.md`
- `M	docs/guides/integrations/vmaas/agent_engine_environment/index.md`
- `M	pyproject.toml`
- `M	src/google/adk/a2a/agent/_remote_a2a_agent.py`
- `A	src/google/adk/agents/_state_write_tracker.py`
- `M	src/google/adk/agents/config_agent_utils.py`
- `M	src/google/adk/agents/context.py`
- `M	src/google/adk/agents/invocation_context.py`
- `M	src/google/adk/flows/llm_flows/tools/_batch_executor.py`
- `M	src/google/adk/flows/llm_flows/tools/_caller.py`
- `M	src/google/adk/flows/llm_flows/tools/_rearranger.py`
- `M	src/google/adk/integrations/vmaas/_agent_engine_environment.py`
- `M	src/google/adk/models/apigee_llm.py`
- `M	src/google/adk/sessions/_restricted_pickle.py`
- `M	src/google/adk/sessions/_rewind_utils.py`
- `M	src/google/adk/sessions/sqlite_session_service.py`
- `M	src/google/adk/sessions/state.py`
- `M	src/google/adk/telemetry/sqlite_span_exporter.py`
- `M	src/google/adk/workflow/utils/_rehydration_utils.py`
- `M	tests/integration/integrations/vmaas/test_agent_engine_environment_live.py`
- `M	tests/unittests/a2a/agent/test_remote_a2a_agent.py`
- `M	tests/unittests/agents/test_agent_config.py`
- `M	tests/unittests/flows/llm_flows/context/test_contents.py`
- `M	tests/unittests/flows/llm_flows/tools/test_functions_parallel.py`
- `M	tests/unittests/flows/llm_flows/tools/test_rearranger.py`
- `M	tests/unittests/integrations/vmaas/test_agent_engine_environment.py`
- `M	tests/unittests/models/test_apigee_llm.py`
- `M	tests/unittests/runners/test_runner_rewind.py`
- `M	tests/unittests/sessions/test_dynamic_pickle_type.py`
- `M	tests/unittests/sessions/test_rewind_utils.py`
- `M	tests/unittests/sessions/test_session_service.py`
- `M	tests/unittests/telemetry/test_sqlite_span_exporter.py`
- `M	tests/unittests/tools/test_agent_tool.py`
- `M	tests/unittests/workflow/test_workflow_node.py`
- `M	tests/unittests/workflow/utils/test_rehydration_utils.py`
