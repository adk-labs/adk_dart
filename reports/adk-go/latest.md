# ADK Go Daily Change Report

- Date (UTC): 2026-12-31
- Source: `google/adk-go`
- Latest SHA: `a1febbfa2147edb91f0ac581960d9911c74f602e`
- Previous SHA: `ec3c7747bb098a469f3941611c11f25f88ab15fc`

## Summary

- New commits: 11

## Commits

- [a1febbf](https://github.com/google/adk-go/commit/a1febbfa2147edb91f0ac581960d9911c74f602e) fix(mcptoolset): preserve nullable parameters when exporting tools to MCP (#3271) (ktsoator, 2026-12-30)
- [b771d0f](https://github.com/google/adk-go/commit/b771d0f02bd5e1092931120440d87eca073c5df6) fix(anthropicmodel): turn thinking off on Claude Sonnet 5.5 (#3309) (Sukhmanpreet Singh Aulakh, 2026-12-30)
- [3ca2e94](https://github.com/google/adk-go/commit/3ca2e9434d95093d4312631485bd69dc65284341) fix(memory): split keycap emoji from adjacent words in in-memory search (#3324) (C-byChloe, 2026-12-30)
- [b48f6b2](https://github.com/google/adk-go/commit/b48f6b2f438370e2baf9d88bba0c6a06cb99d078) fix(launcher/console): skip thought parts when printing agent replies (#3240) (ktsoator, 2026-12-30)
- [9d539fe](https://github.com/google/adk-go/commit/9d539fe41181a5af90d32881ecd4d713c8e43baf) fix(llminternal): pair a function response with the call it answers (#3317) (Birajit Saikia, 2026-12-30)
- [ca97e7d](https://github.com/google/adk-go/commit/ca97e7d96849d76ee5459cce69d433e7a9f75e51) fix(agentanalytics): exclude HITL requests from tool counts and loops (#3231) (Jabrail Khalilov, 2026-12-30)
- [4ec53a6](https://github.com/google/adk-go/commit/4ec53a6827a4489c075481fcc6b2dd5bf045fa90) fix(workflow): hand on the answer when the asker failed before it asked (#3311) (Birajit Saikia, 2026-12-30)
- [fb0f402](https://github.com/google/adk-go/commit/fb0f402945385abdcd61498dcee8de7b1acaf268) fix(console): delete whole characters on Backspace at the prompt (#2790) (PratikDhanave, 2026-12-30)
- [8de13b5](https://github.com/google/adk-go/commit/8de13b5bf864a4cfd8f3eb567f2eced416567fad) fix(session/vertexai): keep model response metadata via raw_event (#3307) (Jykroo, 2026-12-30)
- [8d55c91](https://github.com/google/adk-go/commit/8d55c91f65583cf860a035a46de7abc6f4fc5994) fix(llminternal): let the model retry a rejected structured answer (#3273) (Mantaka Mahir, 2026-12-30)
- [e043cd8](https://github.com/google/adk-go/commit/e043cd82552a78e4ff6c9c44627da3660c182e9b) fix(llminternal): give each streamed event its own deltas (#3286) (Trainingcqy, 2026-12-30)

## Changed Files

- `M	agent/llmagent/model_callback_artifact_test.go`
- `M	cmd/launcher/console/compaction_test.go`
- `M	cmd/launcher/console/console.go`
- `M	cmd/launcher/console/console_test.go`
- `M	cmd/launcher/console/hitl.go`
- `A	cmd/launcher/console/input.go`
- `A	cmd/launcher/console/input_test.go`
- `A	cmd/launcher/console/input_unix_test.go`
- `M	go.mod`
- `M	go.sum`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/contents_processor.go`
- `M	internal/llminternal/contents_processor_internal_test.go`
- `M	internal/llminternal/handle_function_calls_async_test.go`
- `M	internal/llminternal/outputschema_processor.go`
- `M	internal/llminternal/outputschema_processor_test.go`
- `M	internal/schemautil/schemautil.go`
- `M	internal/schemautil/schemautil_test.go`
- `M	memory/inmemory.go`
- `M	memory/inmemory_search_test.go`
- `M	model/anthropicmodel/anthropicmodel_test.go`
- `M	model/anthropicmodel/doc.go`
- `M	model/anthropicmodel/request.go`
- `M	model/anthropicmodel/thinking.go`
- `M	plugin/agentanalytics/views.go`
- `M	plugin/agentanalytics/views_test.go`
- `M	runner/workflow_join_resume_test.go`
- `M	session/vertexai/service_test.go`
- `M	session/vertexai/vertexai_client.go`
- `M	session/vertexai/vertexai_test.go`
- `M	tool/mcptoolset/conversion.go`
- `M	tool/mcptoolset/conversion_test.go`
- `M	workflow/agent_node_output_schema_test.go`
- `M	workflow/persistence.go`
