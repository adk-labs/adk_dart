# ADK Go Daily Change Report

- Date (UTC): 2026-12-15
- Source: `google/adk-go`
- Latest SHA: `7587ce36f95e18a95b4de4e065fcf728daa70d2a`
- Previous SHA: `a412439bdfcd755dc03dd97a62464b3efa879c14`

## Summary

- New commits: 15

## Commits

- [7587ce3](https://github.com/google/adk-go/commit/7587ce36f95e18a95b4de4e065fcf728daa70d2a) fix(adka2a): restore actions from Artifact.Metadata and guard nil Artifact (#2959) (Karthik Thota, 2026-12-15)
- [3fdbda5](https://github.com/google/adk-go/commit/3fdbda5a34fc2a99a7fd886888866fd270a12281) fix(adka2a): support non-object JSON values in A2A data parts (#2950) (Khanh Dinh Nguyen, 2026-12-15)
- [d3a5537](https://github.com/google/adk-go/commit/d3a55372549215478f09289e9e2ed2d8933a2fc3) feat(session/firestore): add Firestore session service (#2058) (Alisson Rosa, 2026-12-15)
- [2c01062](https://github.com/google/adk-go/commit/2c01062e11f24b801e5165a1b3e0848a726bc744) fix(compaction): redact summarizer panic values from spans and runner errors (#2947) (wangshun, 2026-12-15)
- [3fb0923](https://github.com/google/adk-go/commit/3fb092345c0500404cab1adc44ed5b3eb697e204) feat(telemetry): improve tool, agent, and workflow span lifecycle and attributes (#2884) (argaj, 2026-12-15)
- [1dcf6c3](https://github.com/google/adk-go/commit/1dcf6c3bfdf08dc7ded04221cba59f5952786578) ci(release): keep v1 and agentanalytics releases off Latest (#2906) (Jan Wojtas, 2026-12-14)
- [52a9635](https://github.com/google/adk-go/commit/52a963576a80b29c6deb5e4db8ea040080bb4093) fix(llminternal)!: stop inheriting Partial, TurnComplete and UsageMetadata on after-model replacements (#2582) (Sasha, 2026-12-14)
- [80f9af6](https://github.com/google/adk-go/commit/80f9af61e6f11e215c7b4ac4e5d48d7a69309d83) fix(telemetry): gate legacy tool content capture (#2816) (wolo, 2026-12-14)
- [f4ec5fd](https://github.com/google/adk-go/commit/f4ec5fd830ee242a98e9187c5c52058579b3221a) fix(deps): bump Go to 1.26.12 and x/net to v0.64.0 (#2940) (wolo, 2026-12-14)
- [fd57cdd](https://github.com/google/adk-go/commit/fd57cdd45b0620ddbe97912544c92be084f785cc) feat(agentregistry): label registry requests as ADK traffic (#2939) (Olivier Charrez, 2026-12-14)
- [9bbcf83](https://github.com/google/adk-go/commit/9bbcf836b1f8c78f75cf7798d85afdb644a48b7f) refactor(llminternal): extract callStreamingTool and drop liveSess from handleFunctionCalls (#2944) (Artsiom Shut, 2026-12-14)
- [f584e8d](https://github.com/google/adk-go/commit/f584e8dbeced4467dba3bccfb46133a21fd1b987) fix(agentregistry): accept A2A 0.3 embedded agent cards (#2938) (Olivier Charrez, 2026-12-14)
- [9950c6e](https://github.com/google/adk-go/commit/9950c6e6d8f16fa21632af7ea7c6b4743aed7187) docs(agentregistry): add a package overview, runnable examples and a doc coverage test (#2937) (Olivier Charrez, 2026-12-14)
- [f46016a](https://github.com/google/adk-go/commit/f46016a99d47049c5fec5287a4ab71ce713fcff8) refactor(llminternal): move live flow and session code out of base_flow.go (#2943) (Artsiom Shut, 2026-12-14)
- [78d8662](https://github.com/google/adk-go/commit/78d86621b593e2ddacc53263d170daaf668ba029) fix(triggers): retry only on a 429 written as a status (#2912) (Olivier Charrez, 2026-12-14)

## Changed Files

- `M	.github/release-please-config-v1.json`
- `M	.github/release-please-config.json`
- `M	.github/workflows/release.yml`
- `M	README.md`
- `M	agent/agent.go`
- `M	agent/agent_test.go`
- `M	agent/llmagent/llmagent.go`
- `M	agent/llmagent/llmagent_test.go`
- `M	agentregistry/doc.go`
- `A	agentregistry/doc_test.go`
- `A	agentregistry/example_test.go`
- `M	agentregistry/factory.go`
- `M	agentregistry/factory_test.go`
- `A	agentregistry/fakeregistry_test.go`
- `M	agentregistry/registry_test.go`
- `M	agentregistry/remoteagent_e2e_test.go`
- `M	agentregistry/requester.go`
- `M	agentregistry/requester_test.go`
- `M	agentregistry/resolve_test.go`
- `M	go.mod`
- `M	go.sum`
- `M	internal/compactioninternal/compactor.go`
- `M	internal/llminternal/auth_preprocessor.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_telemetry_test.go`
- `M	internal/llminternal/base_flow_test.go`
- `M	internal/llminternal/context_cache_lifecycle_test.go`
- `A	internal/llminternal/live_flow.go`
- `M	internal/llminternal/live_reconnect.go`
- `A	internal/llminternal/live_session.go`
- `M	internal/llminternal/request_confirmation_processor.go`
- `M	internal/llminternal/streaming_tool_test.go`
- `M	internal/telemetry/functionaltest/testdata/delegation/event_only-otel_semconv_1_36.json`
- `M	internal/telemetry/functionaltest/testdata/delegation/event_only-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/delegation/no_content-otel_semconv_1_36.json`
- `M	internal/telemetry/functionaltest/testdata/delegation/no_content-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/delegation/span_and_event-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/delegation/span_only-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/event_only-otel_semconv_1_36.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/event_only-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/no_content-otel_semconv_1_36.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/no_content-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/span_and_event-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/span_only-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/tool-error-event_only-otel_semconv_1_36.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/tool-error-event_only-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/tool-error-no_content-otel_semconv_1_36.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/tool-error-no_content-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/tool-error-span_and_event-otel_semconv_1_44.json`
- `M	internal/telemetry/functionaltest/testdata/toolcall/tool-error-span_only-otel_semconv_1_44.json`
- `M	internal/telemetry/instrumentation.go`
- `M	internal/telemetry/instrumentation_test.go`
- `M	internal/telemetry/telemetry.go`
- `M	internal/telemetry/telemetry_test.go`
- `M	plugin/agentanalytics/go.mod`
- `M	plugin/agentanalytics/go.sum`
- `M	runner/compaction_test.go`
- `M	runner/context_cache_test.go`
- `M	runner/runner.go`
- `M	runner/tracing_test.go`
- `M	server/adka2a/v2/events.go`
- `M	server/adka2a/v2/events_test.go`
- `M	server/adka2a/v2/metadata.go`
- `M	server/adka2a/v2/metadata_test.go`
- `M	server/adka2a/v2/parts.go`
- `M	server/adka2a/v2/parts_test.go`
- `M	server/adka2a/v2/utils.go`
- `A	server/adkrest/controllers/triggers/ratelimit_test.go`
- `M	server/adkrest/controllers/triggers/triggers.go`
- `A	session/firestore/doc.go`
- `A	session/firestore/fake_firestore_server_test.go`
- `A	session/firestore/service.go`
- `A	session/firestore/service_test.go`
- `A	session/firestore/session.go`
- `A	session/firestore/session_test.go`
