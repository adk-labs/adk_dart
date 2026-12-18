# ADK Go Daily Change Report

- Date (UTC): 2026-12-18
- Source: `google/adk-go`
- Latest SHA: `4e860f2787b95c3d09311819e1a93fb1c436433c`
- Previous SHA: `adddb7f923555b5d11b2e3745e74bb6d26325daf`

## Summary

- New commits: 10

## Commits

- [4e860f2](https://github.com/google/adk-go/commit/4e860f2787b95c3d09311819e1a93fb1c436433c) feat(artifact): add filesystem store package for fileartifact (#2985) (Artsiom Shut, 2026-12-18)
- [fe46fa6](https://github.com/google/adk-go/commit/fe46fa6593e1abcf21729b9d62e1455073062110) chore(main): release 2.11.0 (#2976) (ADK Go Bot, 2026-12-18)
- [df61cf5](https://github.com/google/adk-go/commit/df61cf5ee9ab9e633707a60a3df7895a50ba3e3f) Merge commit from fork (Olivier Charrez, 2026-12-18)
- [c01653c](https://github.com/google/adk-go/commit/c01653c1636ed5e63ae73b419065a4cd6de349d0) fix(agentregistry): keep the request query out of transport errors (#3010) (Olivier Charrez, 2026-12-18)
- [83bc2a0](https://github.com/google/adk-go/commit/83bc2a050c8b3cdb1ac6c9f5581387dafcbc462f) fix(agentregistry): leave the response body out of APIError.Error (#3009) (Olivier Charrez, 2026-12-18)
- [79ed65a](https://github.com/google/adk-go/commit/79ed65af99c4e59a47f5341dc93fd696862d86ad) chore(deps): bump the go-minor-patch group across 1 directory with 24 updates (#2993) (dependabot[bot], 2026-12-18)
- [65fa1c4](https://github.com/google/adk-go/commit/65fa1c445ede28fa52f6468cd83414b472afd6fc) fix: adapt to google.golang.org/genai v1.82.0 (#2999) (João Westerberg, 2026-12-18)
- [b843b3e](https://github.com/google/adk-go/commit/b843b3e90e3170099065b768deb2498c42ee0a79) fix(model): recognize Gemini model names without a numeric version as current models (#3004) (João Westerberg, 2026-12-18)
- [782b310](https://github.com/google/adk-go/commit/782b310ff7627bb126d5d5e68c4cf55a6ed520fc) test(mcptoolset): end elicit handler with test (#3011) (wolo, 2026-12-18)
- [dd18db7](https://github.com/google/adk-go/commit/dd18db7076d2dd6dcd79ed1737905fd2a338ef36) refactor(telemetry): extract internal/telemetry/metrics subpackage (#2989) (argaj, 2026-12-17)

## Changed Files

- `M	.github/.release-please-manifest.json`
- `M	CHANGELOG.md`
- `M	agentregistry/doc.go`
- `M	agentregistry/requester.go`
- `M	agentregistry/requester_test.go`
- `A	agentregistry/requester_urlerror_test.go`
- `A	artifact/fileartifact/internal/store/fs.go`
- `A	artifact/fileartifact/internal/store/fs_test.go`
- `A	artifact/fileartifact/internal/store/fs_unix_test.go`
- `A	artifact/fileartifact/internal/store/store.go`
- `A	artifact/fileartifact/internal/store/store_test.go`
- `A	artifact/gcsartifact/MIGRATION.md`
- `M	artifact/gcsartifact/gcs_client.go`
- `M	artifact/gcsartifact/gcs_client_test.go`
- `A	artifact/gcsartifact/gcs_http_test.go`
- `M	artifact/gcsartifact/gcs_test.go`
- `A	artifact/gcsartifact/legacy_test.go`
- `A	artifact/gcsartifact/names_test.go`
- `A	artifact/gcsartifact/review_test.go`
- `M	artifact/gcsartifact/service.go`
- `A	artifact/gcsartifact/testdata/object_names.json`
- `M	examples/agentregistry/a2a/main.go`
- `M	examples/agentregistry/bind/main.go`
- `M	examples/agentregistry/discover/README.md`
- `M	examples/agentregistry/discover/main.go`
- `M	go.mod`
- `M	go.sum`
- `M	internal/llminternal/base_flow_live_config_test.go`
- `M	internal/llminternal/contents_processor.go`
- `M	internal/llminternal/googlellm/live_connection.go`
- `M	internal/llminternal/googlellm/live_connection_test.go`
- `M	internal/llminternal/googlellm/variant.go`
- `M	internal/llminternal/googlellm/variant_test.go`
- `M	internal/llminternal/live_flow.go`
- `D	internal/telemetry/agent_metrics.go`
- `M	internal/telemetry/agent_metrics_test.go`
- `M	internal/telemetry/experimental_semconv.go`
- `M	internal/telemetry/instrumentation.go`
- `M	internal/telemetry/instrumentation_test.go`
- `A	internal/telemetry/metric_helpers_test.go`
- `A	internal/telemetry/metrics/agent.go`
- `A	internal/telemetry/metrics/agent_test.go`
- `R084	internal/telemetry/inference_metrics.go	internal/telemetry/metrics/inference.go`
- `R089	internal/telemetry/inference_metrics_test.go	internal/telemetry/metrics/inference_test.go`
- `R089	internal/telemetry/metrics.go	internal/telemetry/metrics/metrics.go`
- `R074	internal/telemetry/metrics_test.go	internal/telemetry/metrics/metrics_test.go`
- `M	internal/telemetry/node_tracing.go`
- `M	internal/telemetry/override_test.go`
- `M	internal/telemetry/telemetry.go`
- `M	internal/telemetry/telemetry_test.go`
- `M	internal/version/version.go`
- `M	model/anthropicmodel/anthropicmodel_test.go`
- `M	model/anthropicmodel/config.go`
- `M	model/anthropicmodel/doc.go`
- `M	model/gemini/gemini.go`
- `M	model/gemini/gemini_test.go`
- `M	server/fileuri/policy.go`
- `M	server/fileuri/policy_test.go`
- `M	tool/mcptoolset/client_test.go`
