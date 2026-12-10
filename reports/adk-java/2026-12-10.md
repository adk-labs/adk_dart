# ADK Java Daily Change Report

- Date (UTC): 2026-12-10
- Source: `google/adk-java`
- Latest SHA: `35012001a177e4618cfb3ac0af2ea232706fb58e`
- Previous SHA: `84f2fb5b7a2eb8b14e087139bcbe193459aab821`

## Summary

- New commits: 10

## Commits

- [35012001](https://github.com/google/adk-java/commit/35012001a177e4618cfb3ac0af2ea232706fb58e) fix(core): preserve nested null values when deep-merging state deltas (Google Team Member, 2026-12-09)
- [59f5891c](https://github.com/google/adk-java/commit/59f5891c9cd4a003cfa7262c4748187ded9a3065) fix(tokt): preserve Java-added tools on Kotlin requests (Google Team Member, 2026-12-09)
- [036cdce4](https://github.com/google/adk-java/commit/036cdce4a9deca0094b92f29cb0da3d47d2f310e) fix(plugins): prevent BigQuery model error self-loops and preserve 0ms latency (Google Team Member, 2026-12-09)
- [8277beaa](https://github.com/google/adk-java/commit/8277beaac531d67246715149cb76e12c7ee0bb99) feat(tokt): upgrade to ADK Kotlin 2.0.0 and map code execution and response scheduling (Damian Momot, 2026-12-09)
- [0545e276](https://github.com/google/adk-java/commit/0545e2760d5e8d6e0da3052d2cf386573746603b) fix(models): use the shared StreamingResponseAggregator in Spring AI (Google Team Member, 2026-12-09)
- [72251594](https://github.com/google/adk-java/commit/722515948565c7c5a4a6486239653c6386ccc1b0) feat(codeexecutors)!: enable ContainerCodeExecutor strict sandbox by default (Marcin Dobosz, 2026-12-09)
- [280ae211](https://github.com/google/adk-java/commit/280ae211be9b3f237d7d2ee13a896df0a73dd2b5) fix(agents)!: block path traversal in config_path resolution (Marcin Dobosz, 2026-12-09)
- [e84e8cc8](https://github.com/google/adk-java/commit/e84e8cc832aedce598da3c07d06efcb9467d934c) feat(dev)!: confine CompiledAgentLoader to source-dir by default (Marcin Dobosz, 2026-12-09)
- [edfe4bdf](https://github.com/google/adk-java/commit/edfe4bdf74a69e829b923346530413490207f6a7) fix(a2a): carry thought signatures on typed data parts (Google Team Member, 2026-12-09)
- [5fe2bfb4](https://github.com/google/adk-java/commit/5fe2bfb48de8622785efd10ab3402946b0a68e50) fix(a2a): send on parts read from a peer (Google Team Member, 2026-12-09)

## Changed Files

- `M	a2a/src/main/java/com/google/adk/a2a/converters/PartConverter.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/PartConverterTest.java`
- `M	core/src/main/java/com/google/adk/agents/ConfigAgentUtils.java`
- `M	core/src/main/java/com/google/adk/codeexecutors/ContainerCodeExecutor.java`
- `M	core/src/main/java/com/google/adk/events/EventActions.java`
- `M	core/src/main/java/com/google/adk/models/StreamingResponseAggregator.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPlugin.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/TraceManager.java`
- `M	core/src/test/java/com/google/adk/agents/ConfigAgentUtilsTest.java`
- `M	core/src/test/java/com/google/adk/codeexecutors/ContainerCodeExecutorTest.java`
- `M	core/src/test/java/com/google/adk/events/EventActionsTest.java`
- `M	core/src/test/java/com/google/adk/models/StreamingResponseAggregatorTest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPluginE2ETest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPluginTest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/TraceManagerTest.java`
- `M	core/src/test/java/com/google/adk/tools/AgentToolTest.java`
- `M	dev/README.md`
- `M	dev/src/main/java/com/google/adk/web/CompiledAgentLoader.java`
- `M	dev/src/main/java/com/google/adk/web/config/AgentLoadingProperties.java`
- `M	dev/src/test/java/com/google/adk/web/CompiledAgentLoaderTest.java`
- `M	integrations/spring-ai/src/main/java/com/google/adk/models/springai/SpringAI.java`
- `M	integrations/spring-ai/src/main/java/com/google/adk/models/springai/StreamingResponseAggregator.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAITest.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/StreamingResponseAggregatorTest.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/StreamingResponseAggregatorThreadSafetyTest.java`
- `M	pom.xml`
- `M	tokt/README.md`
- `M	tokt/pom.xml`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/KotlinAdkToJava.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/KtRunnerToJava.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/adapters/JavaPluginToKt.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/adapters/JavaToolToKt.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/adapters/JavaToolsetToKt.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/adapters/ProcessLlmRequestBridge.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/codecs/GenerateContentConfigCodec.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/codecs/PartCodec.kt`
- `M	tokt/src/test/kotlin/com/google/adk/tokt/KtRunnerInteropTest.kt`
