# ADK Go Daily Change Report

- Date (UTC): 2026-12-10
- Source: `google/adk-go`
- Latest SHA: `23dc06614b2c3f1e0ca0c0be7b0200a4936fe2e1`
- Previous SHA: `0e63aaaf44a301766bec36e720892ecffd72c2a5`

## Summary

- New commits: 9

## Commits

- [23dc066](https://github.com/google/adk-go/commit/23dc06614b2c3f1e0ca0c0be7b0200a4936fe2e1) fix(openaimodel): point the RetryOptions error at option.WithMaxRetries (#2453) (Karthik Thota, 2026-12-10)
- [4e58335](https://github.com/google/adk-go/commit/4e583350d811b203e6c05e0e9d97196243dd1c4f) fix(launcher/console): deliver final prompt when stdin ends without newline (#2198) (Abhinav Maurya, 2026-12-09)
- [a7cae28](https://github.com/google/adk-go/commit/a7cae28c01732c8364bfb32bd6bf155460df3ec7) fix(llminternal,runner): deep-clone LiveRunConfig before starting RunLive (#2890) (Artsiom Shut, 2026-12-09)
- [b24e7d5](https://github.com/google/adk-go/commit/b24e7d567dd45980e91660276fc12f4fbdafda02) fix(llminternal): skip OutputSchema in live runs (#2886) (Artsiom Shut, 2026-12-09)
- [a72a9dc](https://github.com/google/adk-go/commit/a72a9dc6367a3e070b69e36d54f4e08f0ee84b00) fix(gemini)!: default projects/ model names to Vertex AI (#2887) (Artsiom Shut, 2026-12-09)
- [395f39c](https://github.com/google/adk-go/commit/395f39c6a219217591f77cd2e0fdb247ced9c1da) fix(llminternal)!: forward GenerateContentConfig sampling and safety settings to LiveConnectConfig (#2892) (Artsiom Shut, 2026-12-09)
- [0759cf3](https://github.com/google/adk-go/commit/0759cf309ff654fa6425f046e5ab6041b9c210d8) fix(adka2a)!: check file URIs in A2A parts against a FileURIPolicy (#2901) (Olivier Charrez, 2026-12-09)
- [5b0ecee](https://github.com/google/adk-go/commit/5b0ecee34c9504147941a6c3d22380459c4c7f45) fix: skip nil parts in the console launcher and logging plugin (#2782) (Olivier Charrez, 2026-12-09)
- [595fac7](https://github.com/google/adk-go/commit/595fac7b9e82ed1d43adb64181fe776a6c746a79) docs: update pull request template with checkable description fields (#2845) (Sasha, 2026-12-09)

## Changed Files

- `M	.agents/skills/adk-go-self-review/SKILL.md`
- `M	.github/pull_request_template.md`
- `M	CONTRIBUTING.md`
- `M	agent/live.go`
- `M	agent/llmagent/llmagent.go`
- `M	agent/llmagent/output_schema_capabilities_test.go`
- `M	agent/remoteagent/a2a_agent.go`
- `A	agent/remoteagent/fileuri_compat_test.go`
- `M	agent/remoteagent/v2/a2a_agent.go`
- `M	agent/remoteagent/v2/a2a_agent_run_processor_test.go`
- `M	agent/remoteagent/v2/a2a_agent_test.go`
- `A	agent/remoteagent/v2/fileuri.go`
- `A	agent/remoteagent/v2/fileuri_test.go`
- `M	cmd/launcher/console/console.go`
- `A	cmd/launcher/console/console_nil_part_test.go`
- `A	cmd/launcher/console/console_test.go`
- `M	cmd/launcher/console/hitl.go`
- `M	cmd/launcher/console/hitl_test.go`
- `M	cmd/launcher/web/a2a/a2a.go`
- `A	cmd/launcher/web/a2a/fileuri_test.go`
- `A	internal/fileuriinternal/fileuriinternal.go`
- `A	internal/fileuriinternal/fileuriinternal_test.go`
- `M	internal/llminternal/base_flow.go`
- `M	internal/llminternal/base_flow_live_config_test.go`
- `M	internal/llminternal/basic_processor.go`
- `M	internal/llminternal/basic_processor_test.go`
- `M	internal/llminternal/outputschema_processor.go`
- `M	internal/llminternal/outputschema_processor_test.go`
- `M	model/gemini/gemini.go`
- `M	model/gemini/gemini_test.go`
- `M	model/openaimodel/internal/shared/config.go`
- `M	model/openaimodel/internal/shared/config_test.go`
- `M	plugin/loggingplugin/logging_plugin.go`
- `M	plugin/loggingplugin/logging_plugin_test.go`
- `M	runner/live_runner_test.go`
- `M	runner/runner.go`
- `M	server/adka2a/conversions.go`
- `M	server/adka2a/executor.go`
- `M	server/adka2a/v2/events.go`
- `M	server/adka2a/v2/executor.go`
- `A	server/adka2a/v2/executor_fileuri_test.go`
- `A	server/adka2a/v2/fileuri.go`
- `A	server/adka2a/v2/fileuri_test.go`
- `M	server/adka2a/v2/parts.go`
- `M	server/adka2a/v2/parts_test.go`
- `A	server/fileuri/policy.go`
- `A	server/fileuri/policy_test.go`
