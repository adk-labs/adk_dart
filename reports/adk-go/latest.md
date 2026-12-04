# ADK Go Daily Change Report

- Date (UTC): 2026-12-04
- Source: `google/adk-go`
- Latest SHA: `ba8e3db31a9cf81f69c8d8969671a528423eefd9`
- Previous SHA: `b7491dac1f7b73f57224297198669759ffcb4685`

## Summary

- New commits: 19

## Commits

- [ba8e3db](https://github.com/google/adk-go/commit/ba8e3db31a9cf81f69c8d8969671a528423eefd9) fix(mcptoolset): show the body of a 401 or 403 response to the model (#2713) (João Westerberg, 2026-12-04)
- [df7f02d](https://github.com/google/adk-go/commit/df7f02ddbb91a79305d1b8b2e08b9dab04bdd476) fix(adka2a)!: take the ADK user ID only from an authenticated A2A caller (#2766) (Tejaswi Suresh, 2026-12-04)
- [657024a](https://github.com/google/adk-go/commit/657024af08f9d43928ebdfce22352e08ce0a620c) fix(skilltoolset): reject symlinks in skill resource paths (#1776) (zahra, 2026-12-04)
- [8aa22e4](https://github.com/google/adk-go/commit/8aa22e4e638e260b15fa49acd3bf75db10e98312) fix(sqlitememory): normalize Python content during search (#2593) (wangshun, 2026-12-04)
- [ca97c13](https://github.com/google/adk-go/commit/ca97c1394ebc11ea10d4ed7c8a2faf0bb9cd14ac) fix(workflow): normalize dependentRequired property order in canonical schema JSON (#2731) (噜噜, 2026-12-04)
- [5e164dd](https://github.com/google/adk-go/commit/5e164dd7a7243e3beb06c0954b31bc4267fa1dfa) fix(remoteagent): use configured UUID provider for A2A message ID (#2496) (Harsh Arora, 2026-12-04)
- [6b69042](https://github.com/google/adk-go/commit/6b69042c2a7a2835d5923d37323ba18e98fd649f) fix(agentanalytics): keep a second worker under its launcher (#2552) (wangshun, 2026-12-04)
- [dee1a0d](https://github.com/google/adk-go/commit/dee1a0dc0e64b247d026f248b191cd02028b5100) fix(llminternal): copy time.Time by value when cloning a config (#2586) (Anton Chernov, 2026-12-04)
- [f01c9ff](https://github.com/google/adk-go/commit/f01c9ffdaf7e4cffef158a9c185c07eb6606d610) fix(configurable): omit raw values from MCP config errors (#2594) (ktsoator, 2026-12-04)
- [33587c7](https://github.com/google/adk-go/commit/33587c74970ec76cbb7a3fc696e8d77f351891b9) fix(anthropicmodel): keep only latest thinking when merging assistant turns (#1997) (NingLin Liu, 2026-12-04)
- [fd82b3d](https://github.com/google/adk-go/commit/fd82b3d88a2479c042d7d505ca0c4676ab098f0a) feat(tool/bigquerytoolset): add write mode and KMS key (#2449) (Gangavarapu Vivek, 2026-12-04)
- [9113a92](https://github.com/google/adk-go/commit/9113a92d67e90caefdf0f854e07dbb0077e9d3ce) fix(apigee): report the proxy's Google backend (#2590) (Gangavarapu Vivek, 2026-12-04)
- [179139b](https://github.com/google/adk-go/commit/179139bd9ba8fe66284aa2542dcd547a5b70c83a) fix(anthropicmodel): replay empty-text thinking blocks as thinking, not redacted_thinking (#2488) (Hafiar, 2026-12-04)
- [a65fcd6](https://github.com/google/adk-go/commit/a65fcd67fbf8e909c0a2abb036ca72363c98583f) fix(session): apply After before NumRecentEvents in in-memory Get (#2514) (rishabh, 2026-12-04)
- [6efbcf2](https://github.com/google/adk-go/commit/6efbcf27df716ee7cdea4100ae7ffc6e55ba21c9) fix(adka2a): collect long-running calls only from complete events (#2584) (Karthik Thota, 2026-12-04)
- [f526ae7](https://github.com/google/adk-go/commit/f526ae7f189ad134f570a603ea1c22ca2a3c840e) fix(workflow): keep tool panic text out of run errors (#2187) (PratikDhanave, 2026-12-04)
- [027a3f5](https://github.com/google/adk-go/commit/027a3f53973af8e695985677902662580e952a2a) fix(model/anthropicmodel): mark failed tool calls as is_error in tool_result (#2441) (Karthik Thota, 2026-12-04)
- [95086b3](https://github.com/google/adk-go/commit/95086b3656383f5a22b03f47e2c2eef103ef5558) fix(llminternal): run the tool callbacks for streaming tools (#2485) (Sandeep Vijayarao, 2026-12-04)
- [f28d6cf](https://github.com/google/adk-go/commit/f28d6cff60f436297043782471b14ccc07aa93eb) fix(llminternal): close a streamed function call on its end chunk (#2462) (Payal Lenka, 2026-12-04)

## Changed Files

- `M	agent/llmagent/llmagent_test.go`
- `M	agent/remoteagent/v2/a2a_agent.go`
- `M	agent/remoteagent/v2/a2a_agent_run_processor.go`
- `M	agent/remoteagent/v2/a2a_agent_run_processor_test.go`
- `M	agent/remoteagent/v2/utils_test.go`
- `M	client/agentengine/jsonl.go`
- `M	internal/configurable/configurable_utils.go`
- `M	internal/configurable/configurable_utils_test.go`
- `A	internal/genaijson/content.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/basic_processor.go`
- `M	internal/llminternal/clone_test.go`
- `M	internal/llminternal/copy_equivalence_test.go`
- `M	internal/llminternal/stream_aggregator.go`
- `M	internal/llminternal/stream_aggregator_test.go`
- `M	internal/llminternal/streaming_tool_test.go`
- `M	internal/telemetry/node_tracing.go`
- `M	internal/telemetry/telemetry_test.go`
- `M	internal/toolinternal/tool.go`
- `M	internal/toolinternal/tool_test.go`
- `M	internal/utils/schema_canonical.go`
- `A	internal/utils/schema_dependency_test.go`
- `M	memory/sqlitememory/search.go`
- `M	memory/sqlitememory/search_test.go`
- `M	model/anthropicmodel/anthropicmodel_test.go`
- `M	model/anthropicmodel/doc.go`
- `M	model/anthropicmodel/request.go`
- `M	model/anthropicmodel/response.go`
- `A	model/anthropicmodel/tool_result_is_error_test.go`
- `M	model/apigee/apigee.go`
- `M	model/apigee/apigee_test.go`
- `M	model/gemini/context_cache.go`
- `M	model/gemini/context_cache_test.go`
- `M	model/gemini/gemini.go`
- `M	model/gemini/gemini_test.go`
- `M	plugin/agentanalytics/trace_manager.go`
- `M	plugin/agentanalytics/trace_manager_test.go`
- `M	server/adka2a/v2/executor_context.go`
- `M	server/adka2a/v2/input_required.go`
- `M	server/adka2a/v2/metadata.go`
- `M	server/adka2a/v2/processor_test.go`
- `A	server/adka2a/v2/user_id_test.go`
- `M	session/inmemory.go`
- `M	session/inmemory_internal_test.go`
- `M	session/inmemory_test.go`
- `A	session/vertexai/part_metadata_persistence_test.go`
- `M	session/vertexai/vertexai_client.go`
- `M	tool/bigquerytoolset/config.go`
- `A	tool/bigquerytoolset/descriptions/execute_sql_write_mode.txt`
- `M	tool/bigquerytoolset/doc.go`
- `M	tool/bigquerytoolset/query.go`
- `M	tool/bigquerytoolset/query_test.go`
- `M	tool/bigquerytoolset/toolset.go`
- `M	tool/mcptoolset/client.go`
- `A	tool/mcptoolset/httpstatus.go`
- `A	tool/mcptoolset/httpstatus_test.go`
- `M	tool/mcptoolset/set.go`
- `M	tool/mcptoolset/transport_config_test.go`
- `M	tool/skilltoolset/skill/filesystem_source.go`
- `M	tool/skilltoolset/skill/filesystem_source_test.go`
- `M	workflow/node_span.go`
- `M	workflow/scheduler.go`
- `M	workflow/scheduler_test.go`
- `M	workflow/tool_node.go`
- `M	workflow/tool_node_test.go`
