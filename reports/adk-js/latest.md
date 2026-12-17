# ADK JS Daily Change Report

- Date (UTC): 2026-12-17
- Source: `google/adk-js`
- Latest SHA: `215d7a409c81c8d8cf10e9533e17ad96729e9de3`
- Previous SHA: `9a9de14558eb955282c5f573e6d073b86fe5826c`

## Summary

- New commits: 6

## Commits

- [215d7a4](https://github.com/google/adk-js/commit/215d7a409c81c8d8cf10e9533e17ad96729e9de3) fix(utils): keep thought signatures in streamed responses and add a YAML file loader (#1657) (adk-foundry-bot, 2026-12-17)
- [31929d7](https://github.com/google/adk-js/commit/31929d70795a8f03c2419e47f784d1ee791af06d) feat(integrations): add BigQuery maximumBytesBilled config and job labels (#1650) (adk-foundry-bot, 2026-12-17)
- [2086f8d](https://github.com/google/adk-js/commit/2086f8d25bb9ea8e25babe552d4cad8252f16d92) feat(sessions): add SqliteSessionService and update session tests (#1653) (adk-foundry-bot, 2026-12-17)
- [032f490](https://github.com/google/adk-js/commit/032f490ad97da3598769934a775a74f12b37a685) feat(features): add experimental and stable feature decorators and harden registry (#1654) (adk-foundry-bot, 2026-12-17)
- [bc54dae](https://github.com/google/adk-js/commit/bc54dae1b3398700c2938bd68bea2387e456b6b2) fix(core): include RestApiTool HTTP status codes and required parameter defaults (#1652) (adk-foundry-bot, 2026-12-17)
- [a080cf7](https://github.com/google/adk-js/commit/a080cf72e30a5f4afb3b2b8d2346e13cda5516a9) feat(artifacts): scope FileArtifactService by app with atomic staging and refs (#1648) (adk-foundry-bot, 2026-12-17)

## Changed Files

- `M	core/src/artifacts/file_artifact_service.ts`
- `M	core/src/common.ts`
- `A	core/src/features/feature_decorator.ts`
- `M	core/src/features/feature_registry.ts`
- `M	core/src/index.ts`
- `M	core/src/internal.ts`
- `M	core/src/sessions/database_session_service.ts`
- `A	core/src/sessions/persistent_session_utils.ts`
- `A	core/src/sessions/sqlite_session_service.ts`
- `M	core/src/tools/openapi_tool/rest_api_tool.ts`
- `M	core/src/utils/experimental.ts`
- `M	core/src/utils/streaming_utils.ts`
- `A	core/src/utils/yaml_utils.ts`
- `M	core/test/artifacts/file_artifact_service_test.ts`
- `M	core/test/auth/oauth2/oauth2_utils_test.ts`
- `A	core/test/features/feature_decorator_test.ts`
- `M	core/test/features/feature_registry_test.ts`
- `M	core/test/sessions/database_session_service_test.ts`
- `M	core/test/sessions/in_memory_session_service_test.ts`
- `A	core/test/sessions/sqlite_session_service_test.ts`
- `M	core/test/sessions/vertex_ai_session_service_test.ts`
- `M	core/test/tools/openapi_tool/rest_api_tool_test.ts`
- `M	core/test/utils/streaming_utils_test.ts`
- `A	core/test/utils/yaml_utils_test.ts`
- `M	docs/guides/README.md`
- `M	docs/guides/artifacts/index.md`
- `M	docs/guides/integrations/bigquery/index.md`
- `M	docs/guides/runners/index.md`
- `M	docs/guides/sessions/index.md`
- `M	docs/guides/tools/openapi_tool/index.md`
- `M	integrations/src/bigquery/bigquery_toolset.ts`
- `M	integrations/src/bigquery/client.ts`
- `M	integrations/src/bigquery/config.ts`
- `M	integrations/src/bigquery/query_tool.ts`
- `M	integrations/test/bigquery/bigquery_metadata_and_query_tool_test.ts`
- `M	integrations/test/bigquery/bigquery_tool_config_test.ts`
- `M	integrations/test/bigquery/bigquery_toolset_test.ts`
- `M	samples/integrations/bigquery/README.md`
- `M	samples/integrations/bigquery/agent.ts`
- `M	tests/integration/lazy_load_heavy_deps/lazy_load_heavy_deps_test.ts`
- `M	typedoc.json`
