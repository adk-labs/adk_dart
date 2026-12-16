# ADK Python Daily Change Report

- Date (UTC): 2026-12-16
- Source: `google/adk-python`
- Latest SHA: `8e6fea92303c736635feb63da82b71d713e1bb7d`
- Previous SHA: `0505b0a8812282d2a37490708cbb0111e79cffe1`

## Summary

- New commits: 12

## Commits

- [8e6fea92](https://github.com/google/adk-python/commit/8e6fea92303c736635feb63da82b71d713e1bb7d) feat(classifiers): default GeminiDecisionsClassifier to gemini-decision-2 (Yuhan Gao, 2026-12-16)
- [e8c8a136](https://github.com/google/adk-python/commit/e8c8a136a6dc275cd537c458df10e99211702624) perf(sessions): add an opt-in event id index for append_event's duplicate check (Google Team Member, 2026-12-16)
- [038cbc26](https://github.com/google/adk-python/commit/038cbc26f4fefe3baa78a3a1ab29bdf2717646f4) fix(artifacts): reject names Windows cannot store in FileArtifactService (Drakaryz, 2026-12-16)
- [01e7c980](https://github.com/google/adk-python/commit/01e7c980c3e4ca6439282a25da543fcd42159a55) fix(mcp): detach remaining sessions and mTLS transports on close() cancellation (Google Team Member, 2026-12-16)
- [f9888fb8](https://github.com/google/adk-python/commit/f9888fb8afe70987b255d3b96d02910d6510c516) docs(bigquery): add auth, config, and guardrail rows to BigQuery README (Shobhit Singh, 2026-12-16)
- [a2facc2d](https://github.com/google/adk-python/commit/a2facc2dcff9b936a0a471cf4b8760719b8145d1) fix: replace undefined Optional annotation in model finalizer helpers (Roedy Rustam, 2026-12-16)
- [4be4c461](https://github.com/google/adk-python/commit/4be4c461bda9ae413a3c642db65ccafcddb289a2) fix: enable built-in and function tool combination on Gemini 3+ (George Weale, 2026-12-16)
- [72636a79](https://github.com/google/adk-python/commit/72636a79209fb5be4c544ebec6a5377cf33c3abf) fix: validate model-supplied Spanner embedding options (George Weale, 2026-12-16)
- [4ce0e9bb](https://github.com/google/adk-python/commit/4ce0e9bb6ee68f2c85206f3dcae1e51412b4e8a8) fix: show a readable code language in verbose debug output (Takayoshi Makabe, 2026-12-16)
- [cb2629cf](https://github.com/google/adk-python/commit/cb2629cf9065d5950f7ce7a2f5c3889ccd502a2b) fix: validate BaseTool.from_config with Pydantic (George Weale, 2026-12-16)
- [3510ebf4](https://github.com/google/adk-python/commit/3510ebf4568e172024eb65eefa72d5a3301218d0) fix(workflow): resume a RequestInput whose object schema has a field named result (Chaitanya Deshpande, 2026-12-16)
- [2459a46e](https://github.com/google/adk-python/commit/2459a46e3307eef28e8a027ae39e727d557c1521) fix(a2a): keep only user parts in A2A request messages (Google Team Member, 2026-12-16)

## Changed Files

- `M	contributing/samples/hitl/classifier_tool_gate/README.md`
- `M	contributing/samples/workflows/classifier_node/README.md`
- `M	docs/guides/a2a/executor/a2a_agent_executor/index.md`
- `M	docs/guides/labs/classifiers/gemini_decisions_classifier/index.md`
- `A	src/google/adk/a2a/converters/_user_parts.py`
- `M	src/google/adk/a2a/converters/request_converter.py`
- `M	src/google/adk/a2a/executor/a2a_agent_executor.py`
- `M	src/google/adk/a2a/executor/a2a_agent_executor_impl.py`
- `M	src/google/adk/a2a/executor/config.py`
- `M	src/google/adk/artifacts/file_artifact_service.py`
- `M	src/google/adk/features/_feature_registry.py`
- `M	src/google/adk/flows/llm_flows/core/_finalizer.py`
- `M	src/google/adk/integrations/bigquery/README.md`
- `M	src/google/adk/labs/classifiers/_gemini_decisions_classifier.py`
- `M	src/google/adk/models/google_llm.py`
- `M	src/google/adk/sessions/_session_util.py`
- `M	src/google/adk/sessions/in_memory_session_service.py`
- `M	src/google/adk/sessions/session.py`
- `M	src/google/adk/tools/base_tool.py`
- `M	src/google/adk/tools/mcp_tool/mcp_session_manager.py`
- `M	src/google/adk/tools/spanner/search_tool.py`
- `M	src/google/adk/utils/_debug_output.py`
- `A	src/google/adk/utils/_model_name_utils.py`
- `M	src/google/adk/utils/model_name_utils.py`
- `M	src/google/adk/workflow/utils/_rehydration_utils.py`
- `M	tests/unittests/a2a/converters/test_request_converter.py`
- `M	tests/unittests/a2a/executor/test_a2a_agent_executor.py`
- `M	tests/unittests/a2a/executor/test_a2a_agent_executor_impl.py`
- `M	tests/unittests/artifacts/test_artifact_service.py`
- `M	tests/unittests/flows/llm_flows/core/test_finalizer.py`
- `M	tests/unittests/labs/classifiers/test_gemini_decisions_classifier.py`
- `M	tests/unittests/models/test_google_llm.py`
- `M	tests/unittests/sessions/_conformance.py`
- `M	tests/unittests/sessions/test_session_service.py`
- `M	tests/unittests/tools/mcp_tool/test_mcp_session_manager.py`
- `M	tests/unittests/tools/spanner/test_search_tool.py`
- `M	tests/unittests/tools/test_base_tool.py`
- `M	tests/unittests/tools/test_bash_tool.py`
- `M	tests/unittests/utils/test_debug_output.py`
- `M	tests/unittests/workflow/utils/test_rehydration_utils.py`
