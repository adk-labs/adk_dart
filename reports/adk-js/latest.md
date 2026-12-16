# ADK JS Daily Change Report

- Date (UTC): 2026-12-16
- Source: `google/adk-js`
- Latest SHA: `d3f55fba94d546fe4ffe8fbccf11f10eb3d6dad5`
- Previous SHA: `9ac46ee72548aa7d14dbe82c9ed0b194e38af310`

## Summary

- New commits: 4

## Commits

- [d3f55fb](https://github.com/google/adk-js/commit/d3f55fba94d546fe4ffe8fbccf11f10eb3d6dad5) feat(cli): add --url_prefix and ADK_DISABLE_LOAD_DOTENV support (#1647) (adk-foundry-bot, 2026-12-15)
- [5e2ecd0](https://github.com/google/adk-js/commit/5e2ecd0d287022092804e287acc82775a9b29d20) fix(integrations): harden BigQuery, Spanner, and Bigtable resource and model validation (#1606) (adk-foundry-bot, 2026-12-15)
- [3667bfb](https://github.com/google/adk-js/commit/3667bfb8fe44e993424ff0c28c0c149290598966) feat(core): add FileUriPolicy and inbound user-part validators (#1607) (adk-foundry-bot, 2026-12-15)
- [227df99](https://github.com/google/adk-js/commit/227df9979d62653a7d479700b80546b453b97c93) feat(core): add Runner.runDebug and A2A customMetadata propagation (#1641) (adk-foundry-bot, 2026-12-15)

## Changed Files

- `M	core/src/a2a/agent_executor.ts`
- `M	core/src/a2a/index.ts`
- `M	core/src/a2a/request_converter_utils.ts`
- `M	core/src/cli/utils/envs.ts`
- `M	core/src/common.ts`
- `M	core/src/internal.ts`
- `M	core/src/runner/runner.ts`
- `A	core/src/utils/file_uri_policy.ts`
- `M	core/test/a2a/agent_executor_test.ts`
- `M	core/test/a2a/agent_to_a2a_test.ts`
- `M	core/test/a2a/remote_agent_utils_test.ts`
- `M	core/test/a2a/request_converter_utils_test.ts`
- `M	core/test/a2a/request_metadata_test.ts`
- `M	core/test/cli/utils/envs_test.ts`
- `M	core/test/runner/resume_invocation_test.ts`
- `A	core/test/runner/runner_debug_test.ts`
- `A	core/test/utils/file_uri_policy_test.ts`
- `M	dev/src/cli/cli.ts`
- `M	dev/src/cli/service_registry.ts`
- `M	dev/src/server/adk_api_server.ts`
- `M	dev/src/server/path_validation_utils.ts`
- `M	dev/test/cli/cli_test.ts`
- `M	dev/test/cli/service_registry_test.ts`
- `M	dev/test/server/adk_api_server_test.ts`
- `M	docs/guides/README.md`
- `M	docs/guides/a2a/index.md`
- `M	docs/guides/cli/index.md`
- `M	docs/guides/runners/index.md`
- `M	integrations/src/bigquery/data_insights_tool.ts`
- `M	integrations/src/bigtable/client.ts`
- `M	integrations/src/spanner/search_tool.ts`
- `M	integrations/test/bigquery/bigquery_data_insights_tool_test.ts`
- `M	integrations/test/bigtable/bigtable_client_test.ts`
- `M	integrations/test/spanner/spanner_search_tool_test.ts`
- `M	samples/cli/README.md`
