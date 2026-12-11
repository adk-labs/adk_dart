# ADK Go Daily Change Report

- Date (UTC): 2026-12-11
- Source: `google/adk-go`
- Latest SHA: `6b5d14f8ae3b67ea092c7ccd244cef447d874eae`
- Previous SHA: `23dc06614b2c3f1e0ca0c0be7b0200a4936fe2e1`

## Summary

- New commits: 10

## Commits

- [6b5d14f](https://github.com/google/adk-go/commit/6b5d14f8ae3b67ea092c7ccd244cef447d874eae) fix: use the stable OpenTelemetry logger provider API (#2712) (Robert Pająk, 2026-12-10)
- [4262c2f](https://github.com/google/adk-go/commit/4262c2f00fc2eb0d24877fa1c532b30294c5e412) fix(skilltoolset): accept SKILL.md frontmatter keys outside the spec set (#1958) (Quentin Bisson, 2026-12-10)
- [16a226f](https://github.com/google/adk-go/commit/16a226f93c263d9e29f6238e4c1f6873f1e929ab) fix(compaction): stop the tool-content cap truncating the rolling summary (#1434) (João Westerberg, 2026-12-10)
- [7fcd1d5](https://github.com/google/adk-go/commit/7fcd1d5492454ee6bdf5886d4d26861fad7b3218) feat(remoteagent): add DisallowEscalate option to ignore peer escalate metadata (#2910) (Yaroslav, 2026-12-10)
- [1ddb4c3](https://github.com/google/adk-go/commit/1ddb4c3cc698f40aa0860d39cb63dce6fd86c53d) fix(session/vertexai): validate session before AppendEvent RPC (#2881) (Karthik Thota, 2026-12-10)
- [3f58616](https://github.com/google/adk-go/commit/3f586165f76b55d81448fd954d7b72e113c9de6d) feat(adkgo): add --secret flag to deploy agentengine (#2040) (Khanh Dinh Nguyen, 2026-12-10)
- [5f4f02a](https://github.com/google/adk-go/commit/5f4f02ae0855282722e1e255caf4cc138486f077) perf(compaction): scan only later records for subsumption (#2506) (moodbased, 2026-12-10)
- [022e251](https://github.com/google/adk-go/commit/022e251ba92d096e2d20e2b69e604a514c07d9e4) feat(agent)!: add LiveRunConfig fields and make EnableAffectiveDialog *bool (#2891) (Artsiom Shut, 2026-12-10)
- [ec41a57](https://github.com/google/adk-go/commit/ec41a57532238e48569aa01ac63accc287b2738b) feat(model/gemini)!: default Live API client to v1alpha on Gemini API and v1beta1 on Vertex AI (#2885) (Artsiom Shut, 2026-12-10)
- [c2e2205](https://github.com/google/adk-go/commit/c2e22052976445aad15ed823fceba1f57776d3f3) fix(triggers): drop a throttled attempt's events from the retry result (#2780) (Olivier Charrez, 2026-12-10)

## Changed Files

- `M	agent/live.go`
- `M	agent/remoteagent/a2a_agent.go`
- `M	agent/remoteagent/a2a_agent_compat_test.go`
- `M	agent/remoteagent/v2/a2a_agent.go`
- `M	agent/remoteagent/v2/a2a_agent_test.go`
- `M	cmd/adkgo/internal/deploy/agentengine/agentengine.go`
- `M	cmd/adkgo/internal/deploy/agentengine/agentengine_test.go`
- `A	examples/compactionrecall/README.md`
- `M	examples/compactionrecall/main.go`
- `M	internal/compactioninternal/apply.go`
- `M	internal/compactioninternal/apply_test.go`
- `M	internal/compactioninternal/window.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_live_config_test.go`
- `M	internal/llminternal/base_flow_telemetry_test.go`
- `M	internal/telemetry/logger.go`
- `M	model/gemini/gemini.go`
- `M	model/gemini/gemini_test.go`
- `A	model/gemini/live_client_test.go`
- `M	server/adka2a/conversions.go`
- `M	server/adka2a/v2/events.go`
- `M	server/adkrest/controllers/triggers/triggers.go`
- `A	server/adkrest/controllers/triggers/triggers_test.go`
- `M	session/compaction/compaction.go`
- `M	session/compaction/llm_summarizer.go`
- `M	session/compaction/llm_summarizer_test.go`
- `M	session/vertexai/service_test.go`
- `M	session/vertexai/vertexai.go`
- `M	telemetry/telemetry.go`
- `M	tool/skilltoolset/skill/frontmatter.go`
- `M	tool/skilltoolset/skill/frontmatter_test.go`
