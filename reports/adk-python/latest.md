# ADK Python Daily Change Report

- Date (UTC): 2026-12-08
- Source: `google/adk-python`
- Latest SHA: `e8503aac111da688cf577351b92fe5a5b64f713f`
- Previous SHA: `b454d287d4695307b3584bbc8361eb686f157241`

## Summary

- New commits: 12

## Commits

- [e8503aac](https://github.com/google/adk-python/commit/e8503aac111da688cf577351b92fe5a5b64f713f) fix: preserve hard-linked output files in ContainerCodeExecutor (Okan Tiktas, 2026-12-07)
- [0172246c](https://github.com/google/adk-python/commit/0172246c88ac351861c94c95e1b61306080b038a) fix(live): propagate caller cancellation during send_task teardown (Google Team Member, 2026-12-07)
- [d42044e5](https://github.com/google/adk-python/commit/d42044e59059c5e60403ab89450bd79b821f5a42) fix: serialize rich Python types in to_user_content (George Weale, 2026-12-07)
- [11def2b3](https://github.com/google/adk-python/commit/11def2b3aa905ca97fb96d6a95f2c9324ee95a4f) feat: update live system instructions and tools when state changes or a turn ends (Jason Zhang, 2026-12-07)
- [4f978079](https://github.com/google/adk-python/commit/4f9780792182156887ad2b3e6dbd4cac73d17073) fix(cache): prevent inflated cache sizing on multi-hop continuations (Google Team Member, 2026-12-07)
- [f17b433b](https://github.com/google/adk-python/commit/f17b433b6b7e436486836df3d0140fb2296b6285) fix: read every page of an MCP server's tool list (George Weale, 2026-12-07)
- [372c89a1](https://github.com/google/adk-python/commit/372c89a1aabff5dfd03a3a25c00e74877b443e9a) fix: return None from plugin callbacks that did not handle the event (George Weale, 2026-12-07)
- [70ea6496](https://github.com/google/adk-python/commit/70ea6496bd5b061181668b1b015bb973410c6f89) fix(auth): validate and pin server-issued OAuth2 state on resume (Yuhan Gao, 2026-12-07)
- [f0e4338a](https://github.com/google/adk-python/commit/f0e4338a1f716729fe97827c5d362a23e5b7d393) refactor(live): rename the live translate flag on GeminiLlmConnection (Liang Wu, 2026-12-07)
- [c6e23e1e](https://github.com/google/adk-python/commit/c6e23e1e79444b4d6958646dc655c6af5ad2104c) fix(a2a): stop passing caller-chosen file URIs to the model (Google Team Member, 2026-12-07)
- [cd370b4d](https://github.com/google/adk-python/commit/cd370b4d6071ca27b52a2a292bef02e02a843701) feat(a2a): add FileUriPolicy to control which A2A file URIs reach the model (Google Team Member, 2026-12-07)
- [2fbd38df](https://github.com/google/adk-python/commit/2fbd38dfb5bba53e8433bfbbe8724c317a086842) fix: validate a graph passed to Workflow directly (hyeonsang010716, 2026-12-06)

## Changed Files

- `M	contributing/samples/mcp/mcp_toolset_auth/main.py`
- `M	docs/guides/README.md`
- `M	docs/guides/a2a/agent/config/index.md`
- `A	docs/guides/a2a/converters/file_uri_policy/index.md`
- `M	docs/guides/a2a/executor/a2a_agent_executor/index.md`
- `M	docs/guides/agents/run_config/index.md`
- `M	docs/guides/auth/tool_auth/index.md`
- `A	docs/guides/live/context_updates/index.md`
- `M	docs/guides/live/live_request_queue/index.md`
- `M	src/google/adk/a2a/_compat.py`
- `M	src/google/adk/a2a/agent/_remote_a2a_agent.py`
- `M	src/google/adk/a2a/agent/config.py`
- `M	src/google/adk/a2a/converters/__init__.py`
- `A	src/google/adk/a2a/converters/_file_uri_policy.py`
- `M	src/google/adk/a2a/converters/event_converter.py`
- `M	src/google/adk/a2a/converters/part_converter.py`
- `M	src/google/adk/a2a/converters/request_converter.py`
- `M	src/google/adk/a2a/converters/to_adk_event.py`
- `M	src/google/adk/a2a/executor/a2a_agent_executor.py`
- `M	src/google/adk/a2a/executor/a2a_agent_executor_impl.py`
- `M	src/google/adk/a2a/executor/config.py`
- `M	src/google/adk/agents/run_config.py`
- `M	src/google/adk/auth/_auth_resume.py`
- `M	src/google/adk/auth/auth_preprocessor.py`
- `M	src/google/adk/code_executors/container_code_executor.py`
- `M	src/google/adk/dependencies/_mcp.py`
- `M	src/google/adk/flows/llm_flows/context/_cache.py`
- `A	src/google/adk/live/_context_updater.py`
- `M	src/google/adk/live/_live_llm_flow.py`
- `M	src/google/adk/models/gemini_llm_connection.py`
- `M	src/google/adk/plugins/multimodal_tool_results_plugin.py`
- `M	src/google/adk/plugins/save_files_as_artifacts_plugin.py`
- `M	src/google/adk/tools/mcp_tool/mcp_toolset.py`
- `M	src/google/adk/utils/content_utils.py`
- `M	src/google/adk/workflow/_function_node.py`
- `M	src/google/adk/workflow/_tool_node.py`
- `M	src/google/adk/workflow/_workflow.py`
- `M	src/google/adk/workflow/utils/_workflow_hitl_utils.py`
- `A	tests/unittests/a2a/converters/test_file_uri_policy.py`
- `M	tests/unittests/a2a/converters/test_part_converter.py`
- `M	tests/unittests/auth/test_auth_preprocessor.py`
- `M	tests/unittests/auth/test_auth_resume.py`
- `M	tests/unittests/code_executors/test_container_code_executor.py`
- `M	tests/unittests/flows/llm_flows/context/test_cache.py`
- `M	tests/unittests/flows/llm_flows/test_base_llm_flow.py`
- `M	tests/unittests/flows/llm_flows/test_base_llm_flow_realtime.py`
- `M	tests/unittests/flows/llm_flows/test_live_model_callbacks.py`
- `M	tests/unittests/flows/llm_flows/tools/test_caller.py`
- `M	tests/unittests/flows/llm_flows/tools/test_functions_request_euc.py`
- `A	tests/unittests/live/test_context_updater.py`
- `M	tests/unittests/live/test_live_llm_flow.py`
- `M	tests/unittests/models/test_gemini_llm_connection.py`
- `M	tests/unittests/plugins/test_multimodal_tool_results_plugin.py`
- `M	tests/unittests/plugins/test_save_files_as_artifacts.py`
- `M	tests/unittests/tools/mcp_tool/test_mcp_toolset.py`
- `M	tests/unittests/utils/test_content_utils.py`
- `M	tests/unittests/workflow/test_llm_agent_as_node.py`
- `M	tests/unittests/workflow/test_tool_node.py`
- `M	tests/unittests/workflow/test_workflow.py`
- `M	tests/unittests/workflow/test_workflow_routes.py`
- `M	tests/unittests/workflow/utils/test_workflow_hitl_utils.py`
