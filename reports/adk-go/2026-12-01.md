# ADK Go Daily Change Report

- Date (UTC): 2026-12-01
- Source: `google/adk-go`
- Latest SHA: `c605dab7a9f4812164b342fd4dc5802b4aa0e8ba`
- Previous SHA: `43be03cae29f0096ca3f4d8f494ab57d76cc6a09`

## Summary

- New commits: 9

## Commits

- [c605dab](https://github.com/google/adk-go/commit/c605dab7a9f4812164b342fd4dc5802b4aa0e8ba) feat(plugin): add FromContext to read active runner plugins (#2709) (Guglielmo Colombo, 2026-11-30)
- [9383568](https://github.com/google/adk-go/commit/93835683d161565891f3b8af4555009a2659c203) ci: run main-to-v3 sync workflow weekly instead of daily (#2702) (Sasha, 2026-11-30)
- [a47a800](https://github.com/google/adk-go/commit/a47a800bc3508660c87c1c8369ae8a6a129fded2) fix(agenttool): share the caller's memory service with the sub-agent (#2562) (rishabh, 2026-11-30)
- [977f6a2](https://github.com/google/adk-go/commit/977f6a266340764ca96fd04d4788ee1379c15aee) fix(adka2a): redact raw run errors in failed task status by default (#2571) (Harsh Arora, 2026-11-30)
- [2f14ed7](https://github.com/google/adk-go/commit/2f14ed76b143caf4960218e5018f1917c6269234) ci: add nightly workflow to sync main into v3 (#2576) (Sasha, 2026-11-30)
- [3b05c49](https://github.com/google/adk-go/commit/3b05c4972a01f2a99249033e4ff35ec99a9dad1e) fix(agentengine): encode values the snake_case walk cannot represent with their own marshaler (#2456) (Will, 2026-11-30)
- [07a469d](https://github.com/google/adk-go/commit/07a469d220d4637bc6a973b72f631bab412fe309) feat(model/gemini): present the client certificate to Vertex AI (#2459) (wolo, 2026-11-30)
- [da88258](https://github.com/google/adk-go/commit/da88258f08ae849f7228627a51e88e9b3f0c15f3) fix(backport): skip a leftover backport branch instead of failing the run (#2022)q (João Westerberg, 2026-11-30)
- [b4904ea](https://github.com/google/adk-go/commit/b4904ea945cd63ef03c3960d820c132a2e1908ff) refactor(agentanalytics): simplify sensitive-data redaction to regexp and key patterns (#2515) (Haiyuan Cao, 2026-11-30)

## Changed Files

- `M	.github/workflows/backport.yml`
- `A	.github/workflows/sync-v3.yml`
- `M	CONTRIBUTING.md`
- `M	agent/remoteagent/v2/a2a_e2e_test.go`
- `M	agent/tool_context_wrapper.go`
- `M	auth/gcp/client.go`
- `M	auth/gcp/client_mtls_test.go`
- `M	internal/backport_script_test.go`
- `M	internal/clientcert/apioptions.go`
- `M	internal/clientcert/clientcert.go`
- `M	internal/clientcert/clientcert_test.go`
- `M	internal/googlemtls/googlemtls.go`
- `M	internal/googlemtls/googlemtls_test.go`
- `M	internal/googlemtls/googlemtlstest/googlemtlstest.go`
- `M	internal/googlemtls/handshake_test.go`
- `A	internal/memory/forwarding.go`
- `M	internal/plugininternal/plugin_manager.go`
- `M	internal/plugininternal/plugin_manager_context_test.go`
- `A	internal/sync_v3_script_test.go`
- `M	model/gemini/gemini.go`
- `A	model/gemini/main_test.go`
- `A	model/gemini/mtls_test.go`
- `M	plugin/agentanalytics/json_formatter_test.go`
- `M	plugin/agentanalytics/redaction.go`
- `D	plugin/agentanalytics/redaction_backstop.go`
- `D	plugin/agentanalytics/redaction_base_parity_test.go`
- `M	plugin/agentanalytics/redaction_keys.go`
- `D	plugin/agentanalytics/redaction_nested.go`
- `D	plugin/agentanalytics/redaction_regression_test.go`
- `D	plugin/agentanalytics/redaction_scanners.go`
- `D	plugin/agentanalytics/redaction_spans.go`
- `M	plugin/agentanalytics/redaction_test.go`
- `M	plugin/agentanalytics/redaction_uri.go`
- `D	plugin/agentanalytics/testdata/redaction_base_corpus.json`
- `A	plugin/from_context_test.go`
- `M	plugin/plugin.go`
- `M	scripts/backport.sh`
- `A	scripts/sync-v3.sh`
- `M	server/adka2a/v2/executor.go`
- `M	server/adka2a/v2/executor_test.go`
- `M	server/adka2a/v2/processor.go`
- `M	server/adka2a/v2/processor_test.go`
- `M	server/agentengine/internal/helper/emit_json.go`
- `M	server/agentengine/internal/helper/encode.go`
- `A	server/agentengine/internal/helper/encode_marshaler_test.go`
- `M	tool/agenttool/agent_tool.go`
- `A	tool/agenttool/agent_tool_memory_test.go`
