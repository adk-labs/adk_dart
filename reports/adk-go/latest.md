# ADK Go Daily Change Report

- Date (UTC): 2026-12-28
- Source: `google/adk-go`
- Latest SHA: `8a1eaaafbfc42d29aade40108af7c3efc22bb915`
- Previous SHA: `a5092424ab82f18d50da45316af78bca01e15d12`

## Summary

- New commits: 19

## Commits

- [8a1eaaa](https://github.com/google/adk-go/commit/8a1eaaafbfc42d29aade40108af7c3efc22bb915) feat(artifact): add local filesystem artifact service (#3028) (Artsiom Shut, 2026-12-28)
- [a196994](https://github.com/google/adk-go/commit/a196994cdc6180979f4d74c4f6b01932b21ebcae) fix(skillregistry): skip nil skill entries in iterateDo (#3170) (Karthik Thota, 2026-12-28)
- [7164811](https://github.com/google/adk-go/commit/716481174f7baf5adad39e6b87c517e88ff86381) fix(toolauth): guard nil receiver in (*OAuthFlows).GrantType (#3162) (Karthik Thota, 2026-12-28)
- [3c17cff](https://github.com/google/adk-go/commit/3c17cffb1dbafbcd371dc3aa676aeae671eaca1c) fix(adkrest): skip logs from unsampled spans in debug telemetry (#3136) (ktsoator, 2026-12-28)
- [70badca](https://github.com/google/adk-go/commit/70badcafff54fd97d799d9bd69e6d0522064c899) fix(utils): accept Go integer types and json.Number in schema argument validation (#3033) (Nguyen Ngoc Tan, 2026-12-28)
- [99ae6a8](https://github.com/google/adk-go/commit/99ae6a83b1166b797fbb8d9fea6fcb3c67219d7e) fix(exampletool): write example call arguments as adk-python does (#3146) (Birajit Saikia, 2026-12-28)
- [f67c8ad](https://github.com/google/adk-go/commit/f67c8ad5ed57240e8743cfefbc698be61aa4a1e1) fix(adkrest): recover a panic in the /run_live reader (#3229) (Trainingcqy, 2026-12-28)
- [c6d72e7](https://github.com/google/adk-go/commit/c6d72e7b5ab879e1f70cfcd58bf09b7bccda6894) fix(auth/gcp): prevent one secret's marker from hiding another (#3224) (sunoj, 2026-12-28)
- [59412aa](https://github.com/google/adk-go/commit/59412aa137af731b72299c51143580aa3be384db) fix(telemetry): accept a resource with another schema URL (#3206) (Divyansh Sikarwar, 2026-12-28)
- [48bcf07](https://github.com/google/adk-go/commit/48bcf07f1064e814311b7bcf2d55fbdd78123ab9) fix(llminternal): recover a panic in a live run (#3191) (Trainingcqy, 2026-12-28)
- [f2bb5b9](https://github.com/google/adk-go/commit/f2bb5b9787b5fd9d8fba823cbcc89bcfc7641e2e) fix(telemetry): report tool_call for streamed tool calls (#3208) (Divyansh Sikarwar, 2026-12-28)
- [84c6bd8](https://github.com/google/adk-go/commit/84c6bd81215f7775a97647189c05aa1392ee3d92) fix(llminternal): assemble streamed function-call string args linearly and skip nil partial args (#3212) (Akhand Patel, 2026-12-28)
- [1c94a1d](https://github.com/google/adk-go/commit/1c94a1d3ca70a6550f7b4c0a4e3bb41775781f05) fix(agentanalytics): include failed tool responses in evaluation traces (#3185) (Jabrail Khalilov, 2026-12-28)
- [4f6371b](https://github.com/google/adk-go/commit/4f6371bed1e223db4213763fa098fd0981a0bb59) docs(llmagent): clarify when OutputSchema adds set_model_response (#3199) (Zhicheng He (贺治诚), 2026-12-28)
- [3df3667](https://github.com/google/adk-go/commit/3df3667327d8d32cef2e178e3da27892d54a174b) fix(telemetry): record the call ID of tool calls without a result (#3207) (Divyansh Sikarwar, 2026-12-28)
- [d8621c8](https://github.com/google/adk-go/commit/d8621c81ae8de8bff6a58922f0be357e2b8e69bd) fix(workflow): restore a handoff reply when its successor resumes (#3179) (qinruizhang001-hash, 2026-12-28)
- [670fa04](https://github.com/google/adk-go/commit/670fa04313e5c1adb75691dda3fe5e20c3483b48) fix(agentengine): run tar in the archive directory to avoid host:file (#3183) (Khanh Dinh Nguyen, 2026-12-28)
- [89a2a99](https://github.com/google/adk-go/commit/89a2a999173ccd5683965de7b0d4978076bab87d) fix(adkgo/deploy): split the entry point path with filepath on Windows (#3174) (Mahesh R Madiwalar, 2026-12-28)
- [2a29a70](https://github.com/google/adk-go/commit/2a29a70bd412a70d888ede9a51d7de0987709b5f) fix(adka2a): redact relayed remoteagent errors by default (#3102) (Harsh Arora, 2026-12-28)

## Changed Files

- `M	agent/llmagent/llmagent.go`
- `M	agent/remoteagent/v2/a2a_e2e_test.go`
- `M	agent/workflowagent/hitl_test.go`
- `A	artifact/fileartifact/doc.go`
- `M	artifact/fileartifact/internal/store/store.go`
- `M	artifact/fileartifact/internal/store/store_test.go`
- `A	artifact/fileartifact/service.go`
- `A	artifact/fileartifact/service_test.go`
- `A	artifact/fileartifact/service_unix_test.go`
- `M	artifact/service.go`
- `M	auth/gcp/client.go`
- `M	auth/gcp/client_test.go`
- `M	auth/gcp/redact.go`
- `M	auth/gcp/unescape_test.go`
- `M	cmd/adkgo/internal/deploy/agentengine/agentengine.go`
- `M	cmd/adkgo/internal/deploy/agentengine/agentengine_test.go`
- `M	cmd/adkgo/internal/deploy/cloudrun/cloudrun.go`
- `M	cmd/adkgo/internal/deploy/cloudrun/cloudrun_test.go`
- `M	cmd/launcher/web/web_test.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_live_test.go`
- `M	internal/llminternal/base_flow_telemetry_test.go`
- `M	internal/llminternal/live_flow.go`
- `M	internal/llminternal/stream_aggregator.go`
- `M	internal/llminternal/stream_aggregator_test.go`
- `M	internal/telemetry/telemetry.go`
- `M	internal/telemetry/telemetry_test.go`
- `M	internal/utils/schema_test.go`
- `M	internal/utils/schema_utils.go`
- `M	plugin/agentanalytics/config.go`
- `M	plugin/agentanalytics/views.go`
- `M	plugin/agentanalytics/views_test.go`
- `M	server/adka2a/v2/executor.go`
- `M	server/adka2a/v2/executor_test.go`
- `M	server/adka2a/v2/metadata.go`
- `M	server/adka2a/v2/processor.go`
- `M	server/adka2a/v2/processor_test.go`
- `M	server/adkrest/controllers/runtime.go`
- `M	server/adkrest/controllers/runtime_live_test.go`
- `M	server/adkrest/internal/services/debugtelemetry.go`
- `M	server/adkrest/internal/services/debugtelemetry_test.go`
- `M	telemetry/setup_otel.go`
- `M	telemetry/telemetry_test.go`
- `M	tool/agenttool/agent_tool_test.go`
- `M	tool/exampletool/tool.go`
- `M	tool/exampletool/tool_test.go`
- `M	tool/skilltoolset/skill/skillregistry/client.go`
- `M	tool/skilltoolset/skill/skillregistry/client_test.go`
- `M	tool/toolauth/auth_schemes.go`
- `M	tool/toolauth/auth_schemes_test.go`
- `M	workflow/persistence.go`
- `M	workflow/persistence_test.go`
