# ADK Go Daily Change Report

- Date (UTC): 2026-12-22
- Source: `google/adk-go`
- Latest SHA: `b3394585c0eaccf27dad42dcbac88392edf6c849`
- Previous SHA: `c5f7594dd9b67b33eb5a075f8627490440745bfb`

## Summary

- New commits: 19

## Commits

- [b339458](https://github.com/google/adk-go/commit/b3394585c0eaccf27dad42dcbac88392edf6c849) fix(model): preserve literal values during schema conversion (#2928) (ktsoator, 2026-12-22)
- [bad2379](https://github.com/google/adk-go/commit/bad2379db801484e0daaa12f514b57252077336a) fix(plugininternal): turn a plugin callback panic into an error (#2732) (Sandeep Vijayarao, 2026-12-22)
- [bcb258b](https://github.com/google/adk-go/commit/bcb258b302c0c2538cf8c072f0adbe6ba34c7eab) refactor(llminternal): register live streaming tools after after-tool callbacks (#3066) (Artsiom Shut, 2026-12-22)
- [b0d7da6](https://github.com/google/adk-go/commit/b0d7da6d64309ce04cca5add0597db00eca959e3) fix(llminternal,context): track live resumption handle per connection instead of on InvocationContext (#3065) (Artsiom Shut, 2026-12-22)
- [b80b7d8](https://github.com/google/adk-go/commit/b80b7d8bc5662cc8caf1ebd676c196fe2e0ce2a3) fix(llminternal): join live connection pumps on close and buffer all terminal errors (#3064) (Artsiom Shut, 2026-12-22)
- [dfb5f05](https://github.com/google/adk-go/commit/dfb5f0552718149564283d55460ec488260aaf35) fix(adkrest): expose public event metadata (#3085) (RIYA KUSHWAHA, 2026-12-22)
- [f403f85](https://github.com/google/adk-go/commit/f403f85c9efb56b62b1310fa4bbc3a40970f32f4) fix(adka2a): keep only user parts from a caller (#3088) (Gangavarapu Vivek, 2026-12-22)
- [a6f3e8b](https://github.com/google/adk-go/commit/a6f3e8bce7cfd7cdd79cec5427efb011096f89eb) fix(compaction): choose the longest run past a blocked head (#3031) (daierenao, 2026-12-22)
- [116588f](https://github.com/google/adk-go/commit/116588fae29ffffbc54d1131f8261f55d4cdbebe) fix(workflow): preserve declared result fields on resume (#3083) (ktsoator, 2026-12-22)
- [ad54db7](https://github.com/google/adk-go/commit/ad54db76aa5acca7ffcee41bde3589b003e520b9) fix(llminternal): send each tool result once (#3074) (Gangavarapu Vivek, 2026-12-22)
- [d523d5b](https://github.com/google/adk-go/commit/d523d5b88bae257635e4cd9f69a950abe4667c0e) fix(mcptoolset): stop on a repeated list cursor (#3081) (Gangavarapu Vivek, 2026-12-22)
- [8747d7f](https://github.com/google/adk-go/commit/8747d7ff3eafbd98fa015231e00768d477f04b5c) fix(utils): validate anyOf and null schemas (#2752) (Karmanya, 2026-12-21)
- [0ce7b74](https://github.com/google/adk-go/commit/0ce7b74624e67ae8ff27c25894c193a2e4ce51ff) fix(llmagent): store parsed OutputSchema value under OutputKey (#2801) (wangshun, 2026-12-22)
- [e4dd9e0](https://github.com/google/adk-go/commit/e4dd9e083aefbbe9ccdd157822eff56dd550d197) feat(exp/traced): name a wrapped model's provider (#3084) (wolo, 2026-12-22)
- [f9b08df](https://github.com/google/adk-go/commit/f9b08df5a730174a0a9dbc9ee3fe06bd21207384) fix(llminternal): keep empty streamed arguments (#3079) (Gangavarapu Vivek, 2026-12-22)
- [7272066](https://github.com/google/adk-go/commit/7272066f5e7ed1b94e387062f1b6fb39bad544e8) fix(gcsartifact): keep the artifact display name (#3080) (Gangavarapu Vivek, 2026-12-22)
- [4dba6e4](https://github.com/google/adk-go/commit/4dba6e4b76b84824282d0fe23f110d8b849e035f) fix(utils): give repeated call IDs a fresh ID (#3075) (Gangavarapu Vivek, 2026-12-22)
- [c0d3c68](https://github.com/google/adk-go/commit/c0d3c6843e665a3eb5bd91aaacfb8023a4f0fdbf) docs(workflow): clarify which samples require a Gemini API key (#3026) (Zain Qureshi, 2026-12-22)
- [43516c8](https://github.com/google/adk-go/commit/43516c80070ca3579e0dd9b937f307fdd7876ae3) fix(converters): keep a large integer exact on the A2A wire (#3047) (Sandeep Vijayarao, 2026-12-21)

## Changed Files

- `M	agent/agent.go`
- `M	agent/llmagent/llm_agent_wrapper_test.go`
- `M	agent/llmagent/llmagent.go`
- `A	agent/llmagent/llmagent_output_schema_state_test.go`
- `M	agent/llmagent/llmagent_saveoutput_test.go`
- `M	agent/workflowagent/hitl_test.go`
- `M	artifact/gcsartifact/gcs_test.go`
- `M	artifact/gcsartifact/service.go`
- `M	examples/workflow/README.md`
- `M	exp/traced/traced.go`
- `M	exp/traced/traced_test.go`
- `M	internal/agent/state.go`
- `M	internal/compactioninternal/helpers_test.go`
- `M	internal/compactioninternal/tail_retention_test.go`
- `M	internal/compactioninternal/window.go`
- `M	internal/compactioninternal/window_test.go`
- `M	internal/context/context_test.go`
- `M	internal/context/identity_concurrency_test.go`
- `M	internal/context/invocation_context.go`
- `M	internal/converters/map_structure.go`
- `A	internal/converters/map_structure_test.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_live_test.go`
- `M	internal/llminternal/contents_processor.go`
- `M	internal/llminternal/contents_processor_internal_test.go`
- `M	internal/llminternal/handle_function_calls_async_test.go`
- `M	internal/llminternal/live_flow.go`
- `M	internal/llminternal/live_reconnect_test.go`
- `M	internal/llminternal/live_session.go`
- `M	internal/llminternal/parallel_function_call_hitl_test.go`
- `M	internal/llminternal/stream_aggregator.go`
- `M	internal/llminternal/stream_aggregator_test.go`
- `M	internal/llminternal/streaming_tool_test.go`
- `M	internal/llminternal/tool_streams.go`
- `M	internal/plugininternal/plugin_manager.go`
- `A	internal/plugininternal/plugin_manager_panic_test.go`
- `M	internal/schemautil/schemautil.go`
- `M	internal/schemautil/schemautil_test.go`
- `M	internal/toolinternal/tool.go`
- `M	internal/toolinternal/tool_test.go`
- `M	internal/utils/schema_test.go`
- `M	internal/utils/schema_utils.go`
- `M	internal/utils/utils.go`
- `M	internal/utils/utils_test.go`
- `M	internal/workflowinternal/finish_task_tool.go`
- `M	internal/workflowinternal/finish_task_tool_test.go`
- `M	model/anthropicmodel/anthropicmodel_test.go`
- `M	model/anthropicmodel/thinking.go`
- `M	model/anthropicmodel/tools.go`
- `M	model/anthropicmodel/tools_test.go`
- `M	model/openaimodel/internal/shared/schema.go`
- `M	model/openaimodel/internal/shared/schema_test.go`
- `M	model/openaimodel/openaimodel.go`
- `M	plugin/plugin.go`
- `A	runner/plugin_panic_test.go`
- `M	runner/run_node_test.go`
- `M	runner/tracing_test.go`
- `M	server/adka2a/v2/executor.go`
- `A	server/adka2a/v2/user_parts.go`
- `A	server/adka2a/v2/user_parts_test.go`
- `M	server/adkrest/internal/models/event.go`
- `A	server/adkrest/internal/models/event_metadata_test.go`
- `A	server/adkrest/plugin_panic_redaction_integration_test.go`
- `M	tool/agenttool/agent_tool_test.go`
- `A	tool/agenttool/plugin_panic_test.go`
- `M	tool/mcptoolset/client.go`
- `M	tool/mcptoolset/set_test.go`
- `M	workflow/persistence.go`
