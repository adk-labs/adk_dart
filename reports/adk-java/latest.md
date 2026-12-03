# ADK Java Daily Change Report

- Date (UTC): 2026-12-03
- Source: `google/adk-java`
- Latest SHA: `1d852e543f88a8e60ec26d432b467b89c1c01f60`
- Previous SHA: `13ce6e3d96ebaa9b9ad84198e50ed81e6aab14f3`

## Summary

- New commits: 10

## Commits

- [1d852e54](https://github.com/google/adk-java/commit/1d852e543f88a8e60ec26d432b467b89c1c01f60) fix(workflow): keep the node's branch for agents run inside a node (Damian Momot, 2026-12-03)
- [91eeda34](https://github.com/google/adk-java/commit/91eeda346ac1f4c46d3527f503a694b8f0f7bd68) fix(workflow): reject INTEGER outputs connected to NUMBER inputs (Mateusz Krawiec, 2026-12-03)
- [74aec1ec](https://github.com/google/adk-java/commit/74aec1ecead6916f64b9a67570fcdf33eb30ea88) fix(a2a): keep A2A data out of PartConverter exceptions (Google Team Member, 2026-12-03)
- [73404953](https://github.com/google/adk-java/commit/73404953c102ac7dd523defa226c256d731a2eae) fix(a2a): log only the exception type when JSON parsing or serializing fails (Google Team Member, 2026-12-03)
- [b0403d7f](https://github.com/google/adk-java/commit/b0403d7fdfa8d4a6fb8d87cdc0b97716f1fe6b02) fix(a2a): keep peer bytes out of the dropped-metadata debug log (Google Team Member, 2026-12-03)
- [1d60d33f](https://github.com/google/adk-java/commit/1d60d33f4ccf923fd23ae89bfa756f59f1c6a665) fix(tools): read AgentTool's result from the run's last content and error (Google Team Member, 2026-12-03)
- [4209d9d1](https://github.com/google/adk-java/commit/4209d9d12ada2cd46b0b2ad7b6cc8929c7843178) feat(workflow): let LlmAgent nodes set a retry policy and timeout (Damian Momot, 2026-12-03)
- [5038674a](https://github.com/google/adk-java/commit/5038674a6ee35afa8c1068fdb7acac2d010dcfa0) feat: support Gemini 3.x computer use actions and safety confirmation (Damian Momot, 2026-12-03)
- [c88f49f2](https://github.com/google/adk-java/commit/c88f49f2dc77c27d42251bd7de895a37ab289650) build(tokt): opt in to ADK Kotlin's workflow and live APIs with compiler flags (Mateusz Krawiec, 2026-12-02)
- [e7b74398](https://github.com/google/adk-java/commit/e7b743981424c7dcf3649f708965e2a81fe16ad9) fix(a2a): keep an update's error code when none of its parts convert (Google Team Member, 2026-12-02)

## Changed Files

- `M	a2a/src/main/java/com/google/adk/a2a/agent/RemoteA2AAgent.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/PartConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/ResponseConverter.java`
- `M	a2a/src/test/java/com/google/adk/a2a/agent/RemoteA2AAgentTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/PartConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/ResponseConverterTest.java`
- `M	core/src/main/java/com/google/adk/agents/BaseAgent.java`
- `M	core/src/main/java/com/google/adk/agents/LlmAgent.java`
- `M	core/src/main/java/com/google/adk/agents/ParallelAgent.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/Functions.java`
- `M	core/src/main/java/com/google/adk/tools/AgentTool.java`
- `M	core/src/main/java/com/google/adk/tools/computeruse/BaseComputer.java`
- `A	core/src/main/java/com/google/adk/tools/computeruse/ComputerActionQueue.java`
- `A	core/src/main/java/com/google/adk/tools/computeruse/ComputerActions.java`
- `M	core/src/main/java/com/google/adk/tools/computeruse/ComputerUseTool.java`
- `M	core/src/main/java/com/google/adk/tools/computeruse/ComputerUseToolset.java`
- `M	core/src/main/java/com/google/adk/utils/ModelNameUtils.java`
- `M	core/src/main/java/com/google/adk/workflow/PortSchemas.java`
- `M	core/src/main/java/com/google/adk/workflow/SchemaFit.java`
- `M	core/src/test/java/com/google/adk/agents/LlmAgentTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerRootNodeTest.java`
- `M	core/src/test/java/com/google/adk/tools/AgentToolTest.java`
- `A	core/src/test/java/com/google/adk/tools/computeruse/ComputerActionQueueTest.java`
- `M	core/src/test/java/com/google/adk/tools/computeruse/ComputerUseToolsetTest.java`
- `M	core/src/test/java/com/google/adk/utils/ModelNameUtilsTest.java`
- `M	core/src/test/java/com/google/adk/workflow/FunctionNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/LlmAgentAsNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/SchemaFitTest.java`
- `M	tokt/pom.xml`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/KtRunnerToJava.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/adapters/JavaLlmConnectionToKt.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/adapters/JavaModelToKt.kt`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/codecs/RunConfigCodec.kt`
- `M	tokt/src/test/kotlin/com/google/adk/tokt/KtRunnerInteropTest.kt`
- `M	tokt/src/test/kotlin/com/google/adk/tokt/adapters/JavaLlmConnectionToKtTest.kt`
