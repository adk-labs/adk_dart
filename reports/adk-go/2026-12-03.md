# ADK Go Daily Change Report

- Date (UTC): 2026-12-03
- Source: `google/adk-go`
- Latest SHA: `b7491dac1f7b73f57224297198669759ffcb4685`
- Previous SHA: `51d57ab694fedbef0a86ef81ab40de91d373db46`

## Summary

- New commits: 7

## Commits

- [b7491da](https://github.com/google/adk-go/commit/b7491dac1f7b73f57224297198669759ffcb4685) test(anthropicmodel): trim key-order tests to what pins the fix (#2695) (wolo, 2026-12-03)
- [b046b62](https://github.com/google/adk-go/commit/b046b629f1994cafd63fd5067c953c7f47773ed9) feat(telemetry): resolve gen_ai.provider.name from the model (#2761) (argaj, 2026-12-03)
- [bd5c6e6](https://github.com/google/adk-go/commit/bd5c6e6f3f351c0cc51acc07f0fbe6141957e4cd) fix(agentengine): require user_id on session and query methods (#2770) (ocharrez, 2026-12-03)
- [4550311](https://github.com/google/adk-go/commit/45503112d243a08ed1161b9d344d7601bdaeb2b6) chore: add typegen markers to session, model and toolconfirmation types (#2727) (Matthew Tang, 2026-12-02)
- [086cc11](https://github.com/google/adk-go/commit/086cc113b8cb7fab8f4fe5f285bfdbb0d899b2f8) feat(agentanalytics): require adk/v2 v2.9.0 and adopt plugin.FromContext (#2758) (Haiyuan Cao, 2026-12-02)
- [736713e](https://github.com/google/adk-go/commit/736713ee1bd80d8846e04a9e848b865e53e0a920) fix(adkrest): stamp a timestamp on create-session events sent without one (#2387) (msteiner-google, 2026-12-02)
- [db3673f](https://github.com/google/adk-go/commit/db3673f308dd834a51b5b7b204585686c3045a63) fix(toolsearch): keep search from ending the turn (#1946) (Leon Lei, 2026-12-02)

## Changed Files

- `M	exp/fallbackmodel/fallbackmodel.go`
- `M	exp/fallbackmodel/fallbackmodel_test.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_telemetry_test.go`
- `M	internal/telemetry/experimental_semconv.go`
- `A	internal/telemetry/genaiprovider/genaiprovider.go`
- `A	internal/telemetry/genaiprovider/resolve.go`
- `A	internal/telemetry/genaiprovider/resolve_test.go`
- `M	internal/telemetry/inference.go`
- `D	internal/telemetry/inference_test.go`
- `M	internal/telemetry/logger.go`
- `M	internal/telemetry/logger_test.go`
- `M	internal/telemetry/telemetry.go`
- `M	model/anthropicmodel/anthropicmodel.go`
- `D	model/anthropicmodel/tools_bench_test.go`
- `M	model/anthropicmodel/tools_test.go`
- `M	model/llm.go`
- `M	model/openaimodel/internal/completions/model.go`
- `M	model/openaimodel/internal/responses/model.go`
- `M	model/openaimodel/openaimodel.go`
- `M	model/openaimodel/openaimodel_test.go`
- `M	plugin/agentanalytics/bigquery_agent_analytics_plugin_test.go`
- `M	plugin/agentanalytics/doc.go`
- `M	plugin/agentanalytics/doc_test.go`
- `M	plugin/agentanalytics/events_test.go`
- `M	plugin/agentanalytics/go.mod`
- `M	plugin/agentanalytics/go.sum`
- `M	plugin/agentanalytics/trace_manager.go`
- `M	plugin/agentanalytics/trace_manager_test.go`
- `M	server/adkrest/controllers/sessions.go`
- `M	server/adkrest/controllers/sessions_test.go`
- `M	server/adkrest/sessions_integration_test.go`
- `M	server/agentengine/controllers/agent_engine.go`
- `A	server/agentengine/controllers/agent_engine_test.go`
- `M	server/agentengine/controllers/method/create_session.go`
- `M	server/agentengine/controllers/method/delete_session.go`
- `M	server/agentengine/controllers/method/get_session.go`
- `M	server/agentengine/controllers/method/list_sessions.go`
- `M	server/agentengine/controllers/method/method.go`
- `M	server/agentengine/controllers/method/stream_query.go`
- `M	server/agentengine/controllers/method/streaming_agent_run_with_events.go`
- `A	server/agentengine/controllers/method/user_id_test.go`
- `A	server/agentengine/internal/helper/errors.go`
- `M	session/session.go`
- `M	tool/toolconfirmation/tool_confirmation.go`
- `M	tool/toolsearch/toolsearch.go`
- `M	tool/toolsearch/toolsearch_test.go`
