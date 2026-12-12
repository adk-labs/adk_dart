# ADK Go Daily Change Report

- Date (UTC): 2026-12-12
- Source: `google/adk-go`
- Latest SHA: `a412439bdfcd755dc03dd97a62464b3efa879c14`
- Previous SHA: `6b5d14f8ae3b67ea092c7ccd244cef447d874eae`

## Summary

- New commits: 6

## Commits

- [a412439](https://github.com/google/adk-go/commit/a412439bdfcd755dc03dd97a62464b3efa879c14) fix(adkrest): keep client state out of app- and user-scoped state (#2820) (João Westerberg, 2026-12-11)
- [02e26aa](https://github.com/google/adk-go/commit/02e26aa07541437622045cc8c088c00e66ca6acd) fix(plugin/functioncallmodifier): add arguments to ParametersJsonSchema declarations (#2439) (Karthik Thota, 2026-12-11)
- [25764b7](https://github.com/google/adk-go/commit/25764b7ef853ea9e5560425acd6b96bc68a3d636) fix(workflow): rerun a resumed node with the input that triggered it (#2329) (Melon, 2026-12-11)
- [72aa35b](https://github.com/google/adk-go/commit/72aa35b47a106a93d87d9c67dcbcf413e5cf03c9) fix(llminternal)!: harden live audio cache and align flush order with adk-python (#2888) (Artsiom Shut, 2026-12-11)
- [6442b20](https://github.com/google/adk-go/commit/6442b200514c3a418a22450af409bdd7746b0a41) fix(workflow): wait for detached dynamic children, as adk-python does (#2493) (João Westerberg, 2026-12-11)
- [594af66](https://github.com/google/adk-go/commit/594af665e4aae3b57ea387b003a42fb68c9d1887) fix(server)!: check caller file URIs on REST and Agent Engine (#2915) (Olivier Charrez, 2026-12-11)

## Changed Files

- `M	cmd/launcher/launcher.go`
- `M	cmd/launcher/web/api/api.go`
- `M	cmd/launcher/web/api/api_test.go`
- `A	internal/fileuriinternal/content.go`
- `A	internal/fileuriinternal/content_test.go`
- `M	internal/fileuriinternal/fileuriinternal.go`
- `M	internal/llminternal/audio_cache_manager.go`
- `M	internal/llminternal/audio_cache_manager_test.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_live_test.go`
- `A	internal/schemautil/schemautil.go`
- `A	internal/schemautil/schemautil_test.go`
- `M	plugin/functioncallmodifier/plugin.go`
- `M	plugin/functioncallmodifier/plugin_test.go`
- `M	runner/workflow_function_response_test.go`
- `A	server/adka2a/v2/workflow_trigger_test.go`
- `M	server/adkrest/controllers/runtime.go`
- `M	server/adkrest/controllers/runtime_live_test.go`
- `M	server/adkrest/controllers/runtime_test.go`
- `M	server/adkrest/controllers/sessions.go`
- `M	server/adkrest/controllers/sessions_test.go`
- `M	server/adkrest/handler.go`
- `A	server/adkrest/scoped_state_integration_test.go`
- `M	server/agentengine/controllers/method/stream_query.go`
- `M	server/agentengine/controllers/method/streaming_agent_run_with_events.go`
- `M	server/fileuri/policy.go`
- `A	server/fileuri/servers_test.go`
- `M	tool/mcptoolset/conversion.go`
- `M	tool/mcptoolset/conversion_test.go`
- `A	workflow/detached.go`
- `A	workflow/detached_test.go`
- `M	workflow/dynamic_node.go`
- `M	workflow/dynamic_scheduler.go`
- `M	workflow/function_node.go`
- `M	workflow/persistence.go`
- `M	workflow/persistence_test.go`
- `M	workflow/resume.go`
- `M	workflow/scheduler.go`
- `M	workflow/workflow.go`
- `M	workflow/workflow_node.go`
