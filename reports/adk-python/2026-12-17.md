# ADK Python Daily Change Report

- Date (UTC): 2026-12-17
- Source: `google/adk-python`
- Latest SHA: `e263c3741ef949dbd72117152e6e0164bf1e7dd3`
- Previous SHA: `8e6fea92303c736635feb63da82b71d713e1bb7d`

## Summary

- New commits: 20

## Commits

- [e263c374](https://github.com/google/adk-python/commit/e263c3741ef949dbd72117152e6e0164bf1e7dd3) feat: keep url_context_metadata on model responses (karthik-0306, 2026-12-17)
- [5c900bb8](https://github.com/google/adk-python/commit/5c900bb8b9b270902f1bb8efe4117ec5d9554309) feat(models): send the ADK session id to a LiteLLM proxy (thomaslprr, 2026-12-17)
- [cfe2828c](https://github.com/google/adk-python/commit/cfe2828c739dac6fb788d25e356e6977f863c788) refactor(events): rename _BranchPath to BranchPath with temporary alias (Thomas Zettl, 2026-12-17)
- [ad82350c](https://github.com/google/adk-python/commit/ad82350c44a63fc9f6a3ac7f62d7e1b6692062b6) fix: answer a failed task delegation with the error (burrows99, 2026-12-17)
- [69a9db47](https://github.com/google/adk-python/commit/69a9db474dc796c45f1bd25b65ce02f2f48e8f77) fix(models): normalize inline media MIME types in AnthropicLlm (HUISHEN, 2026-12-17)
- [acf67b08](https://github.com/google/adk-python/commit/acf67b0879a1d8ebb3398f08dbbd741cca5a0e0d) fix: stop plain langchain Tools from asking the model for config (Omkar Fulsundar, 2026-12-17)
- [2bc971c1](https://github.com/google/adk-python/commit/2bc971c159f31ba13f82ea0b0739fbef1f1580fb) fix: treat Gemini names without a version number as current models (George Weale, 2026-12-17)
- [88922227](https://github.com/google/adk-python/commit/8892222705c492ad2818334b9aa22c35c1652b51) fix: keep config env_vars when --api_key is set (Julia Hu, 2026-12-17)
- [8b493070](https://github.com/google/adk-python/commit/8b493070750f7b11d8f443b23ba69ab28a527061) fix: reject hierarchical name collisions in FsspecArtifactService (yifei tang, 2026-12-17)
- [c5571403](https://github.com/google/adk-python/commit/c5571403a160233a60d2d5cb39a7a78bfa869da8) fix: await the OAuth2 code exchange in RestApiTool and Google tools (yifei tang, 2026-12-17)
- [257e0ec6](https://github.com/google/adk-python/commit/257e0ec69cca24db86291d2ef4e2fc43c6ac585e) fix(tools): declare path parameters of Google API custom methods (Shreyansh Jain, 2026-12-17)
- [347840de](https://github.com/google/adk-python/commit/347840de6d4d03ac87bebd9d99e7ea8ec3f14fda) fix(mcp): unblock SessionContext.start when cancelled before first tick (Google Team Member, 2026-12-17)
- [e5d04ec4](https://github.com/google/adk-python/commit/e5d04ec4a2e760b42b572935edf803648e1f8c15) fix: declare non-string enum values as strings in the legacy fallback (hyeonsang010716, 2026-12-17)
- [8b5c4ac3](https://github.com/google/adk-python/commit/8b5c4ac342d3df0b3b8ee1d24d81a7d451f9f5ac) fix: stop the MCP connect when session creation is cancelled (Atul Joshi, 2026-12-17)
- [82d0ec4e](https://github.com/google/adk-python/commit/82d0ec4e7e4bda959e4298477dd2b2ec8cb9a203) fix: send {} instead of null for a LiteLLM function call without args (sohailshk, 2026-12-16)
- [6f2f9612](https://github.com/google/adk-python/commit/6f2f961232f4f71f123f925d4c08dc102e4e449c) chore: merge release v2.17.0 to main (Yuhan Gao, 2026-12-16)
- [24a2fcc4](https://github.com/google/adk-python/commit/24a2fcc4b7d179916656f16d8ac7277966f00868) fix(examples): escape string args in rendered example function calls (wei, 2026-12-16)
- [fb1ced5b](https://github.com/google/adk-python/commit/fb1ced5bd5eda99bee16cde0bf29019156e46a1b) perf(tools): skip redundant GetDataAgent round trip in ask_data_agent (Google Team Member, 2026-12-16)
- [f7c051fb](https://github.com/google/adk-python/commit/f7c051fb062780fac17b43168275a0ade9a2a7f9) chore(deps): raise the litellm cap to 1.109.1 (Julien Parenti, 2026-12-16)
- [6574a4fe](https://github.com/google/adk-python/commit/6574a4fe3d425fe1e73ad6583f84bf14c535fb73) fix: keep turns outside a truncated session in InMemoryMemoryService (Chaitanya Deshpande, 2026-12-16)

## Changed Files

- `M	.github/.release-please-manifest.json`
- `M	.github/release-please-config.json`
- `M	CHANGELOG.md`
- `M	docs/guides/evaluation/eval_config/index.md`
- `M	docs/guides/optimization/agent_optimizer/index.md`
- `M	docs/guides/tools/tool_args_matcher/tool_args_matcher/index.md`
- `M	pyproject.toml`
- `M	scripts/private_name_import_allowlist.txt`
- `M	src/google/adk/agents/context.py`
- `M	src/google/adk/auth/auth_handler.py`
- `M	src/google/adk/auth/credential_manager.py`
- `M	src/google/adk/cli/cli_deploy.py`
- `M	src/google/adk/evaluation/simulation/_llm_audio_user_simulator.py`
- `M	src/google/adk/evaluation/simulation/llm_backed_user_simulator.py`
- `M	src/google/adk/events/_branch_path.py`
- `M	src/google/adk/events/_isolation_scope.py`
- `M	src/google/adk/examples/example_util.py`
- `M	src/google/adk/flows/llm_flows/core/_model_call.py`
- `M	src/google/adk/integrations/fsspec/_fsspec_artifact_service.py`
- `M	src/google/adk/integrations/langchain/langchain_tool.py`
- `M	src/google/adk/memory/in_memory_memory_service.py`
- `M	src/google/adk/models/_fallback_model.py`
- `M	src/google/adk/models/anthropic_llm.py`
- `M	src/google/adk/models/google_llm.py`
- `M	src/google/adk/models/lite_llm.py`
- `M	src/google/adk/models/llm_request.py`
- `M	src/google/adk/models/llm_response.py`
- `M	src/google/adk/optimization/gepa_root_agent_prompt_optimizer.py`
- `M	src/google/adk/optimization/simple_prompt_optimizer.py`
- `M	src/google/adk/tools/_automatic_function_calling_util.py`
- `M	src/google/adk/tools/_function_parameter_parse_util.py`
- `M	src/google/adk/tools/_google_credentials.py`
- `M	src/google/adk/tools/data_agent/data_agent_tool.py`
- `M	src/google/adk/tools/environment_simulation/environment_simulation_config.py`
- `M	src/google/adk/tools/google_api_tool/googleapi_to_openapi_converter.py`
- `M	src/google/adk/tools/mcp_tool/session_context.py`
- `M	src/google/adk/tools/openapi_tool/openapi_spec_parser/tool_auth_handler.py`
- `M	src/google/adk/tools/tool_args_matcher/_semantic_arg_matcher.py`
- `M	src/google/adk/utils/_model_name_utils.py`
- `M	src/google/adk/utils/model_name_utils.py`
- `M	src/google/adk/utils/streaming_utils.py`
- `M	src/google/adk/version.py`
- `M	src/google/adk/workflow/_llm_agent_wrapper.py`
- `M	tests/unittests/auth/test_auth_handler.py`
- `M	tests/unittests/auth/test_credential_manager.py`
- `M	tests/unittests/auth/test_kms_credentials.py`
- `M	tests/unittests/cli/utils/test_cli_deploy.py`
- `M	tests/unittests/events/test_branch_path.py`
- `M	tests/unittests/examples/test_example_util.py`
- `M	tests/unittests/flows/llm_flows/test_basic_processor.py`
- `M	tests/unittests/flows/llm_flows/test_other_configs.py`
- `M	tests/unittests/integrations/fsspec/test_fsspec_artifact_service.py`
- `M	tests/unittests/integrations/google_maps/test_google_maps.py`
- `M	tests/unittests/integrations/langchain/test_langchain_tool.py`
- `M	tests/unittests/memory/test_in_memory_memory_service.py`
- `M	tests/unittests/models/test_anthropic_llm.py`
- `M	tests/unittests/models/test_google_llm.py`
- `M	tests/unittests/models/test_litellm.py`
- `M	tests/unittests/models/test_llm_response.py`
- `M	tests/unittests/tools/data_agent/test_data_agent_tool.py`
- `M	tests/unittests/tools/google_api_tool/test_googleapi_to_openapi_converter.py`
- `M	tests/unittests/tools/mcp_tool/test_mcp_session_manager.py`
- `M	tests/unittests/tools/mcp_tool/test_session_context.py`
- `M	tests/unittests/tools/openapi_tool/openapi_spec_parser/test_tool_auth_handler.py`
- `M	tests/unittests/tools/test_base_google_credentials_manager.py`
- `M	tests/unittests/tools/test_build_function_declaration.py`
- `M	tests/unittests/tools/tool_args_matcher/test_semantic_arg_matcher.py`
- `M	tests/unittests/utils/test_model_name_utils.py`
- `M	tests/unittests/utils/test_streaming_utils.py`
- `M	tests/unittests/workflow/test_task_api_e2e.py`
