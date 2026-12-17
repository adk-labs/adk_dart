# ADK Go Daily Change Report

- Date (UTC): 2026-12-17
- Source: `google/adk-go`
- Latest SHA: `adddb7f923555b5d11b2e3745e74bb6d26325daf`
- Previous SHA: `6ca4f5104a949aa4d2fbf5c0f9fff264f8ce94ce`

## Summary

- New commits: 13

## Commits

- [adddb7f](https://github.com/google/adk-go/commit/adddb7f923555b5d11b2e3745e74bb6d26325daf) feat(adka2a): add an option to reject tool confirmations from unauthenticated callers (#2847) (João Westerberg, 2026-12-17)
- [1a3af07](https://github.com/google/adk-go/commit/1a3af07f543b138f9d173ac54f15b78e6546c218) fix(adka2a): strip internal metadata over A2A (#2995) (wolo, 2026-12-17)
- [8690b82](https://github.com/google/adk-go/commit/8690b82b8d1e59cc6c51e79c3327163202fbb76b) fix(memory/vertexai): guard nil inputs and parse RFC3339 state timestamps (#2883) (Karthik Thota, 2026-12-17)
- [279d2bc](https://github.com/google/adk-go/commit/279d2bcc7488608d92679845a449f1c69b7bcc28) docs(skills): add adk-go-agent-builder skill (#2817) (wolo, 2026-12-17)
- [4060b49](https://github.com/google/adk-go/commit/4060b49ecc286d32c9d5d580d75cdc872053e350) docs(examples): add redaction plugin example (#2813) (wolo, 2026-12-17)
- [78d4f53](https://github.com/google/adk-go/commit/78d4f539b68f427fa5a64eef6771a687f2ca0706) test(agentregistry): cover behavior adk-python already tests (#2990) (Olivier Charrez, 2026-12-17)
- [81ae128](https://github.com/google/adk-go/commit/81ae128a27da6385b64036fd718183e47a04c27b) fix(session/vertexai): preserve sub-second precision in After filter (#2879) (Karthik Thota, 2026-12-17)
- [db196bf](https://github.com/google/adk-go/commit/db196bf2cb626465047abfc50dfce68a7ef23ed7) fix(model/anthropicmodel): move schema keywords Claude rejects into the description (#2044) (João Westerberg, 2026-12-17)
- [ca2da29](https://github.com/google/adk-go/commit/ca2da29aa44581096eadb858d360ef9d9e1c9da9) test(adkrest): wait for second live handler to exit (#2987) (indurireddy-TF, 2026-12-17)
- [2f44f8b](https://github.com/google/adk-go/commit/2f44f8b21362032e791cfb5e96012f01172a05d7) fix(adkrest): ignore closed-socket writes during live teardown (#2972) (Mangesh Raut, 2026-12-17)
- [0b78520](https://github.com/google/adk-go/commit/0b7852022a40d6d3ba8b8d1c2450443d3cb44dee) docs(agentregistry): bring the examples up to date with v2.6 and v2.9 (#2988) (Olivier Charrez, 2026-12-17)
- [8cf04b9](https://github.com/google/adk-go/commit/8cf04b9ba48b6f20d852c6b288d5213a5923e676) fix(agenttool): allow concurrent artifact saves (#2899) (ktsoator, 2026-12-17)
- [1f0d43c](https://github.com/google/adk-go/commit/1f0d43cce4913df89c788fe0beb752cf93e27998) fix(mcptoolset): adapt to MCP go-sdk v1.9.0 (#2942) (João Westerberg, 2026-12-17)

## Changed Files

- `A	.agents/skills/adk-go-agent-builder/SKILL.md`
- `A	.agents/skills/adk-go-agent-builder/references/plugins-and-callbacks.md`
- `M	CONTRIBUTING.md`
- `M	agentregistry/factory.go`
- `M	agentregistry/mcptoolset_e2e_test.go`
- `M	agentregistry/registry.go`
- `M	agentregistry/registry_test.go`
- `M	agentregistry/remoteagent_e2e_test.go`
- `M	agentregistry/resolve_test.go`
- `M	examples/agentregistry/README.md`
- `M	examples/agentregistry/bind/README.md`
- `M	examples/agentregistry/bind/main.go`
- `A	examples/redaction/README.md`
- `A	examples/redaction/main.go`
- `A	examples/redaction/main_test.go`
- `A	examples/redaction/redaction.go`
- `M	go.mod`
- `M	go.sum`
- `M	internal/artifact/forwarding.go`
- `M	internal/artifact/forwarding_test.go`
- `M	memory/vertexai/vertexai.go`
- `M	memory/vertexai/vertexai_client.go`
- `M	memory/vertexai/vertexai_test.go`
- `M	model/anthropicmodel/anthropicmodel_test.go`
- `M	model/anthropicmodel/doc.go`
- `M	model/anthropicmodel/thinking.go`
- `M	plugin/plugin.go`
- `M	server/adka2a/v2/executor.go`
- `M	server/adka2a/v2/input_required.go`
- `M	server/adka2a/v2/metadata.go`
- `M	server/adka2a/v2/metadata_test.go`
- `A	server/adka2a/v2/tool_confirmation_test.go`
- `M	server/adkrest/controllers/runtime.go`
- `M	server/adkrest/controllers/runtime_live_test.go`
- `M	session/vertexai/filter_test.go`
- `M	session/vertexai/vertexai_client.go`
- `M	tool/mcptoolset/client.go`
- `M	tool/mcptoolset/client_cancellation_test.go`
- `M	tool/mcptoolset/client_test.go`
- `M	tool/mcptoolset/redirect_test.go`
- `M	tool/mcptoolset/set.go`
- `M	tool/mcptoolset/set_test.go`
