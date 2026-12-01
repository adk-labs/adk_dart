# ADK Python Daily Change Report

- Date (UTC): 2026-12-01
- Source: `google/adk-python`
- Latest SHA: `30737fa45f087c4aaf4a1678b09bffd74779e278`
- Previous SHA: `bee78e7ce1bc1bfd16cccb0d0f8190ca6d401871`

## Summary

- New commits: 9

## Commits

- [30737fa4](https://github.com/google/adk-python/commit/30737fa45f087c4aaf4a1678b09bffd74779e278) chore: Update dataclasses to be more consistent (Matthew Tang, 2026-11-30)
- [6700fc9c](https://github.com/google/adk-python/commit/6700fc9cc2e3b017e585e9fb6cbd253d568d7c9f) fix(artifacts): preserve display names for URI-backed artifacts (Twiink, 2026-11-30)
- [cd867daa](https://github.com/google/adk-python/commit/cd867daa9b817967f5276dbba51a61062ba2e2fc) fix: preserve empty-text signed thinking blocks in LiteLlm (George Weale, 2026-11-30)
- [2ab3d63c](https://github.com/google/adk-python/commit/2ab3d63c878ef032d3450d5d9401ea6fe4e4e285) test(cli): stop deploy tests leaving a fake agentplatform in the shim (George Weale, 2026-11-30)
- [9f0ed1f8](https://github.com/google/adk-python/commit/9f0ed1f8316627df29903ce64553f4ca8f0bfd2a) fix(compaction): use initial_prompt_token_count for token-threshold checks (Google Team Member, 2026-11-30)
- [a4929329](https://github.com/google/adk-python/commit/a4929329cdcbb9d3a5224425cbe2aaf6dfd86ee1) fix: limit the default A2A task store and scope tasks to their creator (George Weale, 2026-11-30)
- [ea8927ee](https://github.com/google/adk-python/commit/ea8927ee9b6d7987d26961f20b153404e40e43a4) test(telemetry): mock _fetch_project in _gcp_resource too (Jason Zhang, 2026-11-30)
- [d1d78328](https://github.com/google/adk-python/commit/d1d7832839f922d411c1f61ef680970b93f6da8e) refactor(auth): use X | None, X | Y, and builtin generics in type hints (Yuhan Gao, 2026-11-29)
- [0cbbe7ca](https://github.com/google/adk-python/commit/0cbbe7ca4bcfe4b91391e7a63e7d75855c25deca) fix(eval): stop detail printing from discarding the eval result (Vishal Bulbule, 2026-11-29)

## Changed Files

- `M	docs/guides/a2a/utils/agent_to_a2a/index.md`
- `M	docs/guides/cli/fast_api/index.md`
- `A	src/google/adk/a2a/utils/_bounded_task_store.py`
- `M	src/google/adk/a2a/utils/agent_to_a2a.py`
- `M	src/google/adk/apps/compaction.py`
- `M	src/google/adk/artifacts/gcs_artifact_service.py`
- `M	src/google/adk/auth/auth_credential.py`
- `M	src/google/adk/auth/auth_schemes.py`
- `M	src/google/adk/auth/auth_tool.py`
- `M	src/google/adk/auth/credential_manager.py`
- `M	src/google/adk/auth/credential_service/base_credential_service.py`
- `M	src/google/adk/auth/credential_service/in_memory_credential_service.py`
- `M	src/google/adk/auth/credential_service/session_state_credential_service.py`
- `M	src/google/adk/auth/exchanger/base_credential_exchanger.py`
- `M	src/google/adk/auth/exchanger/credential_exchanger_registry.py`
- `M	src/google/adk/auth/exchanger/oauth2_credential_exchanger.py`
- `M	src/google/adk/auth/oauth2_credential_util.py`
- `M	src/google/adk/auth/oauth2_discovery.py`
- `M	src/google/adk/auth/refresher/base_credential_refresher.py`
- `M	src/google/adk/auth/refresher/credential_refresher_registry.py`
- `M	src/google/adk/auth/refresher/oauth2_credential_refresher.py`
- `M	src/google/adk/cli/fast_api.py`
- `M	src/google/adk/cli/service_registry.py`
- `M	src/google/adk/cli/utils/service_factory.py`
- `M	src/google/adk/code_executors/base_code_executor.py`
- `M	src/google/adk/evaluation/agent_evaluator.py`
- `M	src/google/adk/events/event.py`
- `M	src/google/adk/events/event_actions.py`
- `M	src/google/adk/events/ui_widget.py`
- `M	src/google/adk/integrations/fsspec/_backends.py`
- `M	src/google/adk/integrations/fsspec/_fsspec_artifact_service.py`
- `M	src/google/adk/models/cache_metadata.py`
- `M	src/google/adk/models/lite_llm.py`
- `M	src/google/adk/models/llm_response.py`
- `M	src/google/adk/plugins/_callback_helpers.py`
- `M	src/google/adk/plugins/auto_tracing_plugin.py`
- `M	src/google/adk/plugins/base_plugin.py`
- `M	src/google/adk/plugins/context_filter_plugin.py`
- `M	src/google/adk/plugins/global_instruction_plugin.py`
- `M	src/google/adk/plugins/logging_plugin.py`
- `M	src/google/adk/plugins/multimodal_tool_results_plugin.py`
- `M	src/google/adk/plugins/plugin_manager.py`
- `M	src/google/adk/plugins/reflect_retry_tool_plugin.py`
- `M	src/google/adk/plugins/save_files_as_artifacts_plugin.py`
- `M	src/google/adk/sessions/session.py`
- `M	src/google/adk/tools/tool_confirmation.py`
- `M	tests/unittests/a2a/utils/test_agent_to_a2a.py`
- `A	tests/unittests/a2a/utils/test_bounded_task_store.py`
- `M	tests/unittests/apps/test_compaction.py`
- `M	tests/unittests/artifacts/test_artifact_service.py`
- `M	tests/unittests/auth/exchanger/test_credential_exchanger_registry.py`
- `M	tests/unittests/auth/test_oauth2_credential_util.py`
- `M	tests/unittests/auth/test_toolset_auth.py`
- `M	tests/unittests/cli/test_service_registry.py`
- `M	tests/unittests/cli/utils/test_cli_deploy.py`
- `M	tests/unittests/cli/utils/test_cli_deploy_ignore.py`
- `M	tests/unittests/cli/utils/test_service_factory.py`
- `M	tests/unittests/evaluation/test_agent_evaluator.py`
- `M	tests/unittests/integrations/fsspec/test_fsspec_artifact_service.py`
- `M	tests/unittests/models/test_litellm.py`
- `M	tests/unittests/plugins/test_debug_logging_plugin.py`
- `M	tests/unittests/plugins/test_logging_plugin.py`
- `M	tests/unittests/plugins/test_notification_error_callbacks.py`
- `M	tests/unittests/telemetry/test_google_cloud.py`
