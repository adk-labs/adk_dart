# ADK Python Daily Change Report

- Date (UTC): 2026-12-04
- Source: `google/adk-python`
- Latest SHA: `b454d287d4695307b3584bbc8361eb686f157241`
- Previous SHA: `60cef52f992ca507f4ce3dbbae6e591627c1c0e0`

## Summary

- New commits: 11

## Commits

- [b454d287](https://github.com/google/adk-python/commit/b454d287d4695307b3584bbc8361eb686f157241) fix(workflow): preserve item rerun_on_resume across Node.model_copy (Thomas Zettl, 2026-12-04)
- [b2073691](https://github.com/google/adk-python/commit/b207369167d22d59c8c4e4f5b355335959e1fbf6) fix: restore single-turn node input when resuming a workflow (George Weale, 2026-12-04)
- [80e438b6](https://github.com/google/adk-python/commit/80e438b638319959a295c2a0c23238a1aaab6c44) fix: store Agent Engine sandbox bindings in process (George Weale, 2026-12-04)
- [a14064c4](https://github.com/google/adk-python/commit/a14064c4bcce3c4c28dd5b7fffa36668e611fb89) fix(models): read the streamed function result call id from its step (George Weale, 2026-12-04)
- [416c5e03](https://github.com/google/adk-python/commit/416c5e03fcc64bae21648d0583c5e310ccfe9022) fix(live): use the Gemini 3 Live handling for Gemini 4 and later Live models (George Weale, 2026-12-04)
- [d7a9a0a3](https://github.com/google/adk-python/commit/d7a9a0a39b15ec56718ea96c9c3fdf950c926c95) feat(environment): add BaseEnvironment.release() (Liang Wu, 2026-12-04)
- [84e103b7](https://github.com/google/adk-python/commit/84e103b7993417a21ff3c00729db4f074cf24883) fix(workflow): do not replay failed attempt result on resume (Google Team Member, 2026-12-03)
- [62dc17e1](https://github.com/google/adk-python/commit/62dc17e1d5c68179d5cc0a9a259c743899f585cd) fix(mcp): skip mTLS transport for non-HTTPS URLs (Google Team Member, 2026-12-03)
- [4f33be6e](https://github.com/google/adk-python/commit/4f33be6e192fec729d9d2b9ad37766950fbdf45a) chore: merge release v2.16.0 to main (adk-bot, 2026-12-03)
- [a863b006](https://github.com/google/adk-python/commit/a863b006f1929234b39b1675c4824b0184c50473) fix: replace leftover Optional annotations in live modules (George Weale, 2026-12-03)
- [7f577eb7](https://github.com/google/adk-python/commit/7f577eb737ca4093691d96338f9fafd3dcf86994) fix: drop malformed streamed function calls in interactions (George Weale, 2026-12-03)

## Changed Files

- `M	.github/.release-please-manifest.json`
- `M	.github/release-please-config.json`
- `M	CHANGELOG.md`
- `M	docs/guides/environment/base_environment/index.md`
- `M	scripts/private_name_import_allowlist.txt`
- `M	src/google/adk/code_executors/agent_engine_sandbox_code_executor.py`
- `M	src/google/adk/environment/_base_environment.py`
- `M	src/google/adk/environment/_environment_scope.py`
- `M	src/google/adk/flows/llm_flows/basic.py`
- `M	src/google/adk/live/_cascade_live_connection.py`
- `M	src/google/adk/live/_live_llm_flow.py`
- `M	src/google/adk/models/gemini_llm_connection.py`
- `M	src/google/adk/models/interactions_utils.py`
- `M	src/google/adk/tools/mcp_tool/mcp_session_manager.py`
- `M	src/google/adk/utils/model_name_utils.py`
- `M	src/google/adk/version.py`
- `M	src/google/adk/workflow/_llm_agent_wrapper.py`
- `M	src/google/adk/workflow/_node.py`
- `M	src/google/adk/workflow/utils/_rehydration_utils.py`
- `M	src/google/adk/workflow/utils/_replay_manager.py`
- `M	tests/unittests/code_executors/test_agent_engine_sandbox_code_executor.py`
- `M	tests/unittests/environment/test_base_environment.py`
- `M	tests/unittests/flows/llm_flows/test_basic_processor.py`
- `M	tests/unittests/live/test_cascade_live_connection.py`
- `M	tests/unittests/models/test_gemini_llm_connection.py`
- `M	tests/unittests/models/test_interactions_utils.py`
- `M	tests/unittests/tools/mcp_tool/test_mcp_session_manager.py`
- `M	tests/unittests/utils/test_model_name_utils.py`
- `M	tests/unittests/workflow/test_llm_agent_as_node.py`
- `M	tests/unittests/workflow/test_workflow_failures.py`
- `M	tests/unittests/workflow/test_workflow_node.py`
- `M	tests/unittests/workflow/utils/test_rehydration_utils.py`
- `M	tests/unittests/workflow/utils/test_replay_manager.py`
