# ADK Java Daily Change Report

- Date (UTC): 2026-12-22
- Source: `google/adk-java`
- Latest SHA: `91aa81db4d04965eb31acbbc8af2a308e0143410`
- Previous SHA: `6f895e59ff25e05c9262e46b284fe199a5ddb893`

## Summary

- New commits: 13

## Commits

- [91aa81db](https://github.com/google/adk-java/commit/91aa81db4d04965eb31acbbc8af2a308e0143410) refactor(skills): clean up ClassPathSkillSource and add JAR caching and fragment tests (Kamil Tomaszek, 2026-12-22)
- [528623c7](https://github.com/google/adk-java/commit/528623c7f17efbfe7f9d661660b9202a5e9c4cfe) fix: preserve EventActions data deltas on empty long-running tool results (Marcin Dobosz, 2026-12-22)
- [dd2c394b](https://github.com/google/adk-java/commit/dd2c394b9168618a111643a5aae29ce608ade46b) fix: pause after approval of a confirming long-running tool until result arrives (Marcin Dobosz, 2026-12-22)
- [5d79ba04](https://github.com/google/adk-java/commit/5d79ba04b46894c904ed75d6ea2b9554a386a352) feat(summarizer): add LlmEventSummarizer.builder (Google Team Member, 2026-12-22)
- [78cd58fa](https://github.com/google/adk-java/commit/78cd58fad4413ce43f40af765cd999ad6869e440) fix: withhold end-of-agent while any long-running call is unanswered (Marcin Dobosz, 2026-12-22)
- [94d91a1b](https://github.com/google/adk-java/commit/94d91a1b1516fbc6f8bf246dd720fc3c26cad036) test(summarizer): test that truncation counts code points (Google Team Member, 2026-12-22)
- [c4e813f6](https://github.com/google/adk-java/commit/c4e813f66eede1c7c6b832aa919409f771b1f31c) fix(tokt): carry function response media across the Kotlin engine interop (Kamil Tomaszek, 2026-12-22)
- [8a884a63](https://github.com/google/adk-java/commit/8a884a6337154e54423bcf47a21cf8baaef9cb9b) Merge pull request #1962 from GCSimba:fix/summarizer-cap-tool-content (Copybara-Service, 2026-12-22)
- [b5f9e512](https://github.com/google/adk-java/commit/b5f9e512b8253725985ab89488b9714f20e3c2ff) fix: pick few-shot examples from the whole user message (Google Team Member, 2026-12-22)
- [896520d1](https://github.com/google/adk-java/commit/896520d157b5c99e1337ec288823e751c8be4f31) fix(runner): close the toolsets of parallel workflow nodes (Wiktoria Walczak, 2026-12-22)
- [850d97f0](https://github.com/google/adk-java/commit/850d97f0f4132d89163232865019ee51b77fae3a) Merge pull request #2067 from tuannx:fix/bqaa-lone-surrogates (Copybara-Service, 2026-12-22)
- [366f1ed6](https://github.com/google/adk-java/commit/366f1ed6b7ae883b73a1d922f9e0f8f43df31c67) fix(plugins): replace lone surrogates in BigQuery Agent Analytics text (Tony Nguyen, 2026-11-20)
- [736a6210](https://github.com/google/adk-java/commit/736a62109e89b7d535b52f6264d518298b2e2e68) fix(summarizer): cap tool arguments and responses in the compaction prompt (crown, 2026-11-30)

## Changed Files

- `M	a2a/src/main/java/com/google/adk/a2a/executor/AgentExecutor.java`
- `M	a2a/src/test/java/com/google/adk/a2a/executor/AgentExecutorTest.java`
- `M	core/src/main/java/com/google/adk/agents/InvocationContext.java`
- `M	core/src/main/java/com/google/adk/agents/LlmAgent.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/BaseLlmFlow.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/Functions.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/StepResume.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPlugin.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/JsonFormatter.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/Parser.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/PluginState.java`
- `M	core/src/main/java/com/google/adk/runner/Runner.java`
- `M	core/src/main/java/com/google/adk/skills/ClassPathSkillSource.java`
- `M	core/src/main/java/com/google/adk/summarizer/LlmEventSummarizer.java`
- `M	core/src/main/java/com/google/adk/tools/ExampleTool.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeRunner.java`
- `M	core/src/test/java/com/google/adk/agents/InvocationContextTest.java`
- `M	core/src/test/java/com/google/adk/agents/LlmAgentTest.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/FunctionsTest.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/StepResumeTest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPluginTest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/JsonFormatterTest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/ParserTest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/PluginStateTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerResumabilityTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerRootNodeTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerTest.java`
- `M	core/src/test/java/com/google/adk/skills/ClassPathSkillSourceTest.java`
- `M	core/src/test/java/com/google/adk/summarizer/LlmEventSummarizerTest.java`
- `M	core/src/test/java/com/google/adk/tools/ExampleToolTest.java`
- `M	core/src/test/java/com/google/adk/tools/LongRunningFunctionToolTest.java`
- `M	core/src/test/java/com/google/adk/workflow/LlmAgentAsNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/TaskDelegationTest.java`
- `M	pom.xml`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/codecs/PartCodec.kt`
- `M	tokt/src/test/kotlin/com/google/adk/tokt/KtRunnerInteropTest.kt`
