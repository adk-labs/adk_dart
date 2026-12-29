# ADK Go Daily Change Report

- Date (UTC): 2026-12-29
- Source: `google/adk-go`
- Latest SHA: `ec3c7747bb098a469f3941611c11f25f88ab15fc`
- Previous SHA: `8a1eaaafbfc42d29aade40108af7c3efc22bb915`

## Summary

- New commits: 9

## Commits

- [ec3c774](https://github.com/google/adk-go/commit/ec3c7747bb098a469f3941611c11f25f88ab15fc) fix(adka2a): don't fail the task on a large integer in a tool result (#3256) (Zain Qureshi, 2026-12-29)
- [432da4b](https://github.com/google/adk-go/commit/432da4b5996539d057caa790d7dcdf834735a268) fix(anthropicmodel): keep whitespace-only turns from failing a session (#3155) (Ahmet Birgili, 2026-12-29)
- [6c187fc](https://github.com/google/adk-go/commit/6c187fc3e510a77916899a18f560bcb8c63a056d) test(runner,tool/toolsearch): close session databases before TempDir cleanup (#3251) (Mahesh R Madiwalar, 2026-12-29)
- [81ed7f5](https://github.com/google/adk-go/commit/81ed7f5795ab5965d4faa86d6fede2be21353f27) fix(session/vertexai): stamp zero event timestamps on AppendEvent (#3188) (Unknown420-alt, 2026-12-29)
- [0397498](https://github.com/google/adk-go/commit/03974982c8368cae64bb7a4db447c05d4a958be6) fix(tool/bigquerytoolset): create one BigQuery session for concurrent first calls (#3213) (Akhand Patel, 2026-12-29)
- [7b1c2d3](https://github.com/google/adk-go/commit/7b1c2d3dbe0a0957841e3313ffb6408c365e4345) test(remoteagent): deflake A2A cancel e2e test (#3158) (wolo, 2026-12-29)
- [0fc06f0](https://github.com/google/adk-go/commit/0fc06f0b7413984cbaf9bf63825518cc3b5cb590) fix(telemetry): record the model the request names (#3205) (Divyansh Sikarwar, 2026-12-29)
- [260144f](https://github.com/google/adk-go/commit/260144fc27e9f4b2982538a20d4f46e60d83a24e) fix(telemetry): guard legacy relay against nil and post-end responses (#3215) (Ankit Kumar Patel, 2026-12-29)
- [19e2ab4](https://github.com/google/adk-go/commit/19e2ab49a45ab47f9b8f90aed38dd6c95f352123) fix(adkgo/deploy): update Memory Bank on an existing Agent Engine (#3244) (Birajit Saikia, 2026-12-29)

## Changed Files

- `M	agent/remoteagent/v2/a2a_e2e_test.go`
- `M	cmd/adkgo/internal/deploy/agentengine/agentengine.go`
- `M	cmd/adkgo/internal/deploy/agentengine/agentengine_test.go`
- `M	exp/traced/traced.go`
- `M	exp/traced/traced_test.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_telemetry_test.go`
- `M	internal/telemetry/instrumentation.go`
- `M	internal/telemetry/instrumentation_test.go`
- `A	model/anthropicmodel/blank_text_test.go`
- `M	model/anthropicmodel/doc.go`
- `M	model/anthropicmodel/request.go`
- `M	runner/output_schema_resume_test.go`
- `M	server/adka2a/v2/executor_test.go`
- `M	server/adka2a/v2/parts.go`
- `A	session/vertexai/append_event_timestamp_test.go`
- `M	session/vertexai/service_test.go`
- `M	session/vertexai/vertexai.go`
- `M	tool/bigquerytoolset/query_test.go`
- `M	tool/bigquerytoolset/session.go`
- `M	tool/toolsearch/toolsearch_test.go`
