# ADK JS Daily Change Report

- Date (UTC): 2026-12-16
- Source: `google/adk-js`
- Latest SHA: `9a9de14558eb955282c5f573e6d073b86fe5826c`
- Previous SHA: `d3f55fba94d546fe4ffe8fbccf11f10eb3d6dad5`

## Summary

- New commits: 2

## Commits

- [9a9de14](https://github.com/google/adk-js/commit/9a9de14558eb955282c5f573e6d073b86fe5826c) fix(core): isolate supportCfc, inbound parts, restored interactionIds, and LangGraph thread IDs (#1612) (adk-foundry-bot, 2026-12-16)
- [2276a61](https://github.com/google/adk-js/commit/2276a610ad3d867f7523ea51b2123eb601a73d24) fix(tools): enforce SSRF and redirect protections in RestApiTool (#1604) (adk-foundry-bot, 2026-12-16)

## Changed Files

- `M	core/src/agents/invocation_context.ts`
- `M	core/src/agents/langgraph_agent.ts`
- `M	core/src/agents/processors/code_execution_request_processor.ts`
- `M	core/src/agents/processors/interactions_request_processor.ts`
- `M	core/src/runner/runner.ts`
- `M	core/src/tools/apihub_tool/apihub_toolset.ts`
- `M	core/src/tools/application_integration_tool/application_integration_toolset.ts`
- `M	core/src/tools/google_api_tool/google_api_toolset.ts`
- `M	core/src/tools/openapi_tool/openapi_toolset.ts`
- `M	core/src/tools/openapi_tool/rest_api_tool.ts`
- `M	core/test/agents/langgraph_agent_test.ts`
- `M	core/test/agents/llm_agent_auth_integration_test.ts`
- `M	core/test/agents/processors/code_execution_request_processor_test.ts`
- `M	core/test/agents/processors/interactions_request_processor_test.ts`
- `M	core/test/auth/auth_state_boundary_test.ts`
- `M	core/test/runner/runner_test.ts`
- `M	core/test/tools/apihub_tool/apihub_toolset_test.ts`
- `M	core/test/tools/application_integration_tool/application_integration_toolset_test.ts`
- `M	core/test/tools/google_api_tool/google_api_tool_test.ts`
- `M	core/test/tools/google_api_tool/google_api_toolset_test.ts`
- `M	core/test/tools/google_api_tool/googleapi_to_openapi_converter_test.ts`
- `M	core/test/tools/openapi_tool/openapi_toolset_integration_test.ts`
- `M	core/test/tools/openapi_tool/openapi_toolset_parity_test.ts`
- `M	core/test/tools/openapi_tool/openapi_toolset_test.ts`
- `M	core/test/tools/openapi_tool/rest_api_tool_parity_test.ts`
- `M	core/test/tools/openapi_tool/rest_api_tool_test.ts`
- `M	tests/e2e/tools/rest_api_tool_auth_e2e_test.ts`
- `M	tests/integration/security/hitl_intent_binding_test.ts`
