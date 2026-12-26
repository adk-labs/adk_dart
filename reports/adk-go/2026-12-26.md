# ADK Go Daily Change Report

- Date (UTC): 2026-12-26
- Source: `google/adk-go`
- Latest SHA: `0a94e739cc8bf7d86e1d1db07dcb4464ce96f36a`
- Previous SHA: `6b958d337e23abb78155f7f48628609de98b3359`

## Summary

- New commits: 6

## Commits

- [0a94e73](https://github.com/google/adk-go/commit/0a94e739cc8bf7d86e1d1db07dcb4464ce96f36a) test(sqlitememory): open the test database with a valid file URI on Windows (#3193) (Mahesh R Madiwalar, 2026-12-26)
- [909da05](https://github.com/google/adk-go/commit/909da05b26240ac24c552f05d1d76410885c2b34) fix(llminternal): record a tool's recovered panic on a span (#2797) (Sandeep Vijayarao, 2026-12-26)
- [1532af8](https://github.com/google/adk-go/commit/1532af8ca70891fe1dfa155854ea236ec727ac1d) fix(model): send nullable as a JSON Schema null (#3110) (Gangavarapu Vivek, 2026-12-26)
- [1036283](https://github.com/google/adk-go/commit/1036283522b7361bd5bb1ac07168ab40bf088980) test(adkrest): pin the plugin panic redaction on both /run_live close paths (#3096) (Sandeep Vijayarao, 2026-12-26)
- [977b937](https://github.com/google/adk-go/commit/977b937b39c268d546b02243e0960f2b5e08e198) fix(llmagent): accept non-object OutputSchema in nodes and artifacts (#3126) (Jykroo, 2026-12-26)
- [e4c7683](https://github.com/google/adk-go/commit/e4c768354f74924862416daed68863f0e2dac211) fix(compaction): binary-search per-part cap when shrink pass overshoots (#3091) (Ankit Kumar Patel, 2026-12-26)

## Changed Files

- `M	agent/llmagent/llm_agent_wrapper.go`
- `M	agent/llmagent/llmagent.go`
- `M	agent/llmagent/llmagent_output_schema_state_test.go`
- `M	internal/llminternal/base_flow.go`
- `A	internal/llminternal/tool_panic_telemetry_test.go`
- `M	internal/llminternal/tool_streams.go`
- `M	internal/plugininternal/plugin_manager_panic_test.go`
- `M	internal/schemautil/schemautil.go`
- `M	internal/schemautil/schemautil_test.go`
- `M	internal/utils/schema_test.go`
- `M	internal/utils/schema_utils.go`
- `M	memory/sqlitememory/store_test.go`
- `M	model/anthropicmodel/anthropicmodel_test.go`
- `M	model/anthropicmodel/doc.go`
- `M	model/anthropicmodel/thinking.go`
- `M	model/anthropicmodel/tools.go`
- `M	model/anthropicmodel/tools_test.go`
- `M	model/openaimodel/internal/completions/request.go`
- `M	model/openaimodel/internal/completions/request_test.go`
- `M	model/openaimodel/internal/responses/request.go`
- `M	model/openaimodel/internal/responses/request_test.go`
- `M	model/openaimodel/internal/shared/schema.go`
- `M	model/openaimodel/internal/shared/schema_test.go`
- `A	server/adkrest/runlive_panic_redaction_integration_test.go`
- `M	session/compaction/llm_summarizer.go`
- `M	session/compaction/llm_summarizer_test.go`
- `A	tool/agenttool/nested_panic_span_test.go`
