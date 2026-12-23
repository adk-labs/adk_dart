# ADK Python Daily Change Report

- Date (UTC): 2026-12-23
- Source: `google/adk-python`
- Latest SHA: `0d7728420bc1afa4f43274cde25a5edfb1451b70`
- Previous SHA: `60566084d3e4a5c0986db6168740709e6cdb8c9f`

## Summary

- New commits: 17

## Commits

- [0d772842](https://github.com/google/adk-python/commit/0d7728420bc1afa4f43274cde25a5edfb1451b70) perf: skip Interactions API debug log builders when DEBUG is off (Sheng-Wei (Ken) Peng, 2026-12-23)
- [d0a859b5](https://github.com/google/adk-python/commit/d0a859b57ec9f86fc2d8d4d0a44dcf9753b12614) chore: import pull request #8848 (Lalit Kumar, 2026-12-23)
- [08f5e50e](https://github.com/google/adk-python/commit/08f5e50e19f5e588d07be6bae3b4efcea4f0b3ce) docs(samples): fix dead LiteLLM documentation link in NVIDIA NIM example (leom1919, 2026-12-23)
- [178714e7](https://github.com/google/adk-python/commit/178714e7b48848733af714cb30dbf1af19821bb0) fix(mcp): retry MCP tool listing and session setup on wait_for timeout and suppressed cancel (Google Team Member, 2026-12-23)
- [cf1c01c6](https://github.com/google/adk-python/commit/cf1c01c6f8f9c253dcf3947413ed3674b96b6f9e) fix: install agent deps before copying source in deploy Dockerfiles (Anusha, 2026-12-23)
- [636c3bc7](https://github.com/google/adk-python/commit/636c3bc77bfd780ed293912286ab8435b07842eb) fix: keep history when the compaction summary is incomplete (HYYAlex, 2026-12-23)
- [08a2a4af](https://github.com/google/adk-python/commit/08a2a4af92fabb497ce709442b9ef5d023abe809) docs(sessions): fix minimum TTL example in VertexAiSessionService.create_session (Google Team Member, 2026-12-22)
- [f5bc04b6](https://github.com/google/adk-python/commit/f5bc04b6c885f55ff659cf16c4fb5a5b95a15537) fix: log model_output text in interactions response log (RickyBevan, 2026-12-22)
- [b970fc97](https://github.com/google/adk-python/commit/b970fc97097595c0849651cddedab5bc8738089a) feat(eval): add opt-in SSE streaming and time_to_first_response_token_v1 metric (Google Team Member, 2026-12-22)
- [62c20777](https://github.com/google/adk-python/commit/62c207772d13c789eeaf63d9a7058fdcb2f96a28) fix: preserve nullable arguments in exported MCP JSON schemas (Twiink, 2026-12-22)
- [3063223d](https://github.com/google/adk-python/commit/3063223d76c8a32b959099b7217c6e6657a58152) fix: drop echoed input steps from polled deferred interactions (Lalit Kumar, 2026-12-22)
- [31ddb1ec](https://github.com/google/adk-python/commit/31ddb1ec17f4af85d6d550eb334121a7d242b32f) fix(models): log status and error details for interactions stream events (germangerken, 2026-12-22)
- [03ff9b67](https://github.com/google/adk-python/commit/03ff9b67030473afc944e5c35f2144c3f0a6c579) fix: keep Basic auth header when username or password is empty (adityav1709, 2026-12-22)
- [57f9620d](https://github.com/google/adk-python/commit/57f9620d12a0e7c7d226e612c63bb99e84868041) fix: skip task-mode RemoteA2aAgent release events when unwinding (hyeonsang010716, 2026-12-22)
- [b663337d](https://github.com/google/adk-python/commit/b663337d519c885134964a1941a364ad023c5bd8) fix(compaction): measure tool I/O without inflating non-ASCII text (layup, 2026-12-22)
- [c32b879d](https://github.com/google/adk-python/commit/c32b879dc9ccf75c4cd0b0b26b139d2ba02b629f) fix: defer FunctionNode and _ToolNode imports in build_node (Divyansh Kulshrestha, 2026-12-22)
- [0b7a796d](https://github.com/google/adk-python/commit/0b7a796d2fe931f33cafe645f8053e94f7718409) fix: stop unbounded debug trace retention on the api server (Aarav Mittal, 2026-12-22)

## Changed Files

- `M	contributing/samples/integrations/agent_registry_agent/README.md`
- `M	contributing/samples/models/hello_world_nvidia/README.md`
- `M	src/google/adk/a2a/agent/_remote_a2a_agent.py`
- `M	src/google/adk/agents/_managed_agent.py`
- `M	src/google/adk/apps/compaction.py`
- `M	src/google/adk/apps/llm_event_summarizer.py`
- `M	src/google/adk/auth/_auth_headers.py`
- `M	src/google/adk/cli/api_server.py`
- `M	src/google/adk/cli/cli_deploy.py`
- `M	src/google/adk/cli/cli_eval.py`
- `M	src/google/adk/cli/cli_tools_click.py`
- `M	src/google/adk/cli/deployers/_dockerfile_template.py`
- `M	src/google/adk/evaluation/_efficiency_evaluators.py`
- `M	src/google/adk/evaluation/_eval_case_result_multi_run_aggregator.py`
- `A	src/google/adk/evaluation/_sse_streaming_utils.py`
- `M	src/google/adk/evaluation/agent_evaluator.py`
- `M	src/google/adk/evaluation/base_eval_service.py`
- `M	src/google/adk/evaluation/eval_case.py`
- `M	src/google/adk/evaluation/eval_config.py`
- `M	src/google/adk/evaluation/eval_metrics.py`
- `M	src/google/adk/evaluation/evaluation_generator.py`
- `M	src/google/adk/evaluation/local_eval_service.py`
- `M	src/google/adk/evaluation/metric_evaluator_registry.py`
- `M	src/google/adk/evaluation/metric_info_providers.py`
- `M	src/google/adk/models/interactions_utils.py`
- `M	src/google/adk/optimization/_grid_search_agent_optimizer.py`
- `M	src/google/adk/optimization/local_eval_sampler.py`
- `M	src/google/adk/sessions/vertex_ai_session_service.py`
- `A	src/google/adk/tools/mcp_tool/_retry_utils.py`
- `M	src/google/adk/tools/mcp_tool/conversion_utils.py`
- `M	src/google/adk/tools/mcp_tool/mcp_session_manager.py`
- `M	src/google/adk/tools/mcp_tool/mcp_tool.py`
- `M	src/google/adk/tools/mcp_tool/mcp_toolset.py`
- `M	src/google/adk/workflow/utils/_workflow_graph_utils.py`
- `M	tests/unittests/a2a/agent/test_remote_a2a_agent.py`
- `M	tests/unittests/agents/test_managed_agent.py`
- `M	tests/unittests/apps/test_compaction.py`
- `M	tests/unittests/apps/test_llm_event_summarizer.py`
- `M	tests/unittests/auth/test_auth_headers.py`
- `M	tests/unittests/cli/test_fast_api.py`
- `M	tests/unittests/cli/utils/test_cli_deploy.py`
- `M	tests/unittests/cli/utils/test_cli_deploy_to_cloud_run.py`
- `M	tests/unittests/cli/utils/test_cli_eval_pretty_print.py`
- `M	tests/unittests/cli/utils/test_cli_tools_click.py`
- `M	tests/unittests/evaluation/test_agent_evaluator.py`
- `M	tests/unittests/evaluation/test_efficiency_evaluators.py`
- `M	tests/unittests/evaluation/test_eval_case_result_multi_run_aggregator.py`
- `M	tests/unittests/evaluation/test_eval_config.py`
- `M	tests/unittests/evaluation/test_evaluation_generator.py`
- `M	tests/unittests/evaluation/test_local_eval_service.py`
- `M	tests/unittests/evaluation/test_metric_evaluator_registry.py`
- `M	tests/unittests/models/test_interactions_utils.py`
- `M	tests/unittests/optimization/grid_search_agent_optimizer_test.py`
- `M	tests/unittests/optimization/local_eval_sampler_test.py`
- `M	tests/unittests/test_import_loading.py`
- `M	tests/unittests/tools/mcp_tool/test_conversion_utils.py`
- `M	tests/unittests/tools/mcp_tool/test_mcp_session_manager.py`
- `M	tests/unittests/tools/mcp_tool/test_mcp_tool.py`
- `M	tests/unittests/tools/mcp_tool/test_mcp_toolset.py`
