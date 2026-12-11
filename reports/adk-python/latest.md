# ADK Python Daily Change Report

- Date (UTC): 2026-12-11
- Source: `google/adk-python`
- Latest SHA: `4fcf00dab6b8b7ae099399bdb245818ff72277ae`
- Previous SHA: `e54d6a9d90195aa2d1fd251f4a65b1787e2c821d`

## Summary

- New commits: 17

## Commits

- [4fcf00da](https://github.com/google/adk-python/commit/4fcf00dab6b8b7ae099399bdb245818ff72277ae) fix: log finalized LLM_REQUEST after before_model_callbacks in BQAA plugin (Haiyuan Cao, 2026-12-10)
- [87bf5921](https://github.com/google/adk-python/commit/87bf5921c256ea7df4451fa0656b678bfb36e7e0) fix: skip empty event buckets when converting a session to eval cases (Mohit Sharma, 2026-12-10)
- [3a5027d8](https://github.com/google/adk-python/commit/3a5027d8d5265a4600507834b09a46135b810e51) fix: keep metadata-only A2A messages in convert_a2a_message_to_event (danieldutu, 2026-12-10)
- [50d22fcc](https://github.com/google/adk-python/commit/50d22fcc54f1c5c453ac0f3b8fbc06715562eb53) fix(memory): keep combining marks in words in InMemoryMemoryService search (uo278036, 2026-12-10)
- [6d44e796](https://github.com/google/adk-python/commit/6d44e796578b88b12d380b259132f125145470d0) feat(firestore): add ADK client info to default Firestore clients (Google Team Member, 2026-12-10)
- [aebfa18a](https://github.com/google/adk-python/commit/aebfa18aa3e6a841f0b27eb0f1052b05220f3a82) fix: tell the model when a RestApiTool response body is empty (elmaroun07-hub, 2026-12-10)
- [99e8524b](https://github.com/google/adk-python/commit/99e8524bbb1f9d06b270abd0d8d3e88fa76955fa) fix: stop dropping state and artifact deltas in legacy A2A converter (Atul Joshi, 2026-12-10)
- [da232f88](https://github.com/google/adk-python/commit/da232f88be93d5f3351562daac5fbbaffe1febfc) fix: update GkeCodeExecutor sandbox mode for k8s-agent-sandbox >= 0.5 (Aizaz Ansari, 2026-12-10)
- [c30a93cd](https://github.com/google/adk-python/commit/c30a93cd67cad4165d19ed2f3a8e8fabe3703a56) chore: merge release v2.16.1 to main (Xuan Yang, 2026-12-10)
- [5035d67b](https://github.com/google/adk-python/commit/5035d67b41aaa128f24609145ced8f3f7dec32be) chore(a2a): deprecate `a2a_experimental` flag (Xuan Yang, 2026-12-10)
- [c1326e0f](https://github.com/google/adk-python/commit/c1326e0f1a76bf79a45793c5f090613b4ac198b3) fix: use final text when a finish_task response has no matching call (mangeshraut712, 2026-12-10)
- [083cbfaf](https://github.com/google/adk-python/commit/083cbfaf693d372eab11b96e72f672b0d5a2a1cf) fix: serialize non-JSON tool values in eval judge prompts (Aditya Singh, 2026-12-10)
- [c3578d2d](https://github.com/google/adk-python/commit/c3578d2d1e2a1fd3480ef1b204f4422aefc654a0) fix(artifacts): write every GCS bucket type with one pipe_file call (Yonghui Li, 2026-12-10)
- [e3231dc5](https://github.com/google/adk-python/commit/e3231dc5e5850d992377f55bce67b79481c67f07) feat(artifacts): require gcsfs 2026.12.0 or newer for GCS saves (Yonghui Li, 2026-12-10)
- [f56cef22](https://github.com/google/adk-python/commit/f56cef22cc58cf1d1bfdc2b8cc9995502f73b3c1) fix(sessions): let an idle BufferedSessionService's closed event loop be garbage collected (Google Team Member, 2026-12-10)
- [6bcd96fd](https://github.com/google/adk-python/commit/6bcd96fdcd302bcfdba26008e3895372d6dc1bbc) test(mcp): extract _SlowExitMockClient helper in test_session_context (Google Team Member, 2026-12-09)
- [85690f8b](https://github.com/google/adk-python/commit/85690f8b052989204fce7b1791a8b1c8e5342b4e) fix(mcp): use asyncio.wait in SessionContext.close for clean cancellation (Google Team Member, 2026-12-09)

## Changed Files

- `M	.github/.release-please-manifest.json`
- `M	CHANGELOG.md`
- `M	docs/guides/a2a/executor/a2a_agent_executor/index.md`
- `M	docs/guides/agents/remote_a2a_agent/task.md`
- `M	pyproject.toml`
- `M	src/google/adk/a2a/agent/_remote_a2a_agent.py`
- `M	src/google/adk/a2a/converters/event_converter.py`
- `M	src/google/adk/a2a/converters/to_adk_event.py`
- `M	src/google/adk/a2a/executor/task_result_aggregator.py`
- `M	src/google/adk/a2a/experimental.py`
- `M	src/google/adk/code_executors/gke_code_executor.py`
- `M	src/google/adk/evaluation/evaluation_generator.py`
- `M	src/google/adk/evaluation/hallucinations_v1.py`
- `M	src/google/adk/evaluation/rubric_based_multi_turn_trajectory_evaluator.py`
- `M	src/google/adk/integrations/_google_sdk.py`
- `A	src/google/adk/integrations/firestore/_client.py`
- `M	src/google/adk/integrations/firestore/firestore_memory_service.py`
- `M	src/google/adk/integrations/firestore/firestore_session_service.py`
- `M	src/google/adk/integrations/fsspec/_backends.py`
- `M	src/google/adk/memory/_sqlite_memory_service.py`
- `M	src/google/adk/memory/_utils.py`
- `M	src/google/adk/memory/in_memory_memory_service.py`
- `M	src/google/adk/plugins/bigquery_agent_analytics_plugin.py`
- `M	src/google/adk/sessions/_session_write_buffer.py`
- `M	src/google/adk/tools/mcp_tool/session_context.py`
- `M	src/google/adk/tools/openapi_tool/openapi_spec_parser/rest_api_tool.py`
- `M	src/google/adk/version.py`
- `M	tests/unittests/a2a/agent/test_remote_a2a_agent.py`
- `M	tests/unittests/a2a/converters/test_event_converter.py`
- `M	tests/unittests/a2a/converters/test_to_adk.py`
- `M	tests/unittests/a2a/executor/test_a2a_agent_executor.py`
- `M	tests/unittests/a2a/executor/test_task_result_aggregator.py`
- `M	tests/unittests/a2a/test_experimental.py`
- `M	tests/unittests/code_executors/test_gke_code_executor.py`
- `M	tests/unittests/evaluation/test_evaluation_generator.py`
- `M	tests/unittests/evaluation/test_hallucinations_v1.py`
- `M	tests/unittests/evaluation/test_rubric_based_multi_turn_trajectory_evaluator.py`
- `M	tests/unittests/integrations/firestore/test_firestore_memory_service.py`
- `M	tests/unittests/integrations/firestore/test_firestore_session_service.py`
- `M	tests/unittests/integrations/fsspec/test_fsspec_artifact_service.py`
- `A	tests/unittests/integrations/test_google_sdk.py`
- `M	tests/unittests/memory/test_in_memory_memory_service.py`
- `A	tests/unittests/memory/test_memory_utils.py`
- `M	tests/unittests/plugins/test_bigquery_agent_analytics_plugin.py`
- `M	tests/unittests/sessions/test_buffered_session_service.py`
- `M	tests/unittests/tools/mcp_tool/test_session_context.py`
- `M	tests/unittests/tools/openapi_tool/openapi_spec_parser/test_rest_api_tool.py`
