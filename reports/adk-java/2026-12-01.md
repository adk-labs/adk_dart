# ADK Java Daily Change Report

- Date (UTC): 2026-12-01
- Source: `google/adk-java`
- Latest SHA: `1af971890998ed14f65854d944047a019178d26f`
- Previous SHA: `aa183f8b80f4bf19c7e3cc66061d5cede6674251`

## Summary

- New commits: 12

## Commits

- [1af97189](https://github.com/google/adk-java/commit/1af971890998ed14f65854d944047a019178d26f) feat(a2a): allow file URIs that point at the session's own artifacts (Google Team Member, 2026-11-30)
- [4c7ff26c](https://github.com/google/adk-java/commit/4c7ff26c6a4a968533a8999efa29aefb2bc60348) feat(a2a): let agents choose which file URIs reach the model (Google Team Member, 2026-11-30)
- [f876bbfe](https://github.com/google/adk-java/commit/f876bbfe6d0039fc8c6aa9c9cf2e5459aabe9757) feat(a2a): add a policy for which file URIs reach the model (Google Team Member, 2026-11-30)
- [c55c035b](https://github.com/google/adk-java/commit/c55c035be0dc8906bf6b207b0ce0d22c1d8ca4d1) Merge pull request #1964 from google:release-please--branches--main (Copybara-Service, 2026-11-30)
- [950f6d70](https://github.com/google/adk-java/commit/950f6d708b27595bd9ef3cf6a523b38dab55690d) chore(main): release 1.16.1-SNAPSHOT (adk-java-releases-bot, 2026-11-30)
- [2dca93da](https://github.com/google/adk-java/commit/2dca93da299d9ec444e9d0c9767e3714592b4614) Merge pull request #1857 from google:release-please--branches--main (Copybara-Service, 2026-11-30)
- [b8874c98](https://github.com/google/adk-java/commit/b8874c98d1b4c7881c3bff0cec67729b9a4033a7) chore(main): release 1.16.0 (adk-java-releases-bot, 2026-11-30)
- [9c53730c](https://github.com/google/adk-java/commit/9c53730cb8da602bac7f527a38f6443377e8d298) fix(workflow): stop a node attempt's work before the attempt ends (Mateusz Krawiec, 2026-11-30)
- [748a8fc7](https://github.com/google/adk-java/commit/748a8fc7dba3a142288402aecdccae5938db6eb3) fix(agents): start the next sub-agent only after the previous one is persisted (Damian Osadczuk, 2026-11-30)
- [64621971](https://github.com/google/adk-java/commit/64621971b7af781f305e930ef648b2031f08c0e4) fix(a2a): read ADK metadata where ADK Python writes it (Google Team Member, 2026-11-30)
- [a2c45f3e](https://github.com/google/adk-java/commit/a2c45f3e951a82c57211fe3836f8779601f23da6) perf(models): join streamed string arguments once (Google Team Member, 2026-11-30)
- [a25c3061](https://github.com/google/adk-java/commit/a25c3061531f9fb24a6004d51292fefddf601dad) fix: prevent ComputerUseToolset from registering every computer action twice (Damian Momot, 2026-11-30)

## Changed Files

- `M	.release-please-manifest.json`
- `M	CHANGELOG.md`
- `M	README.md`
- `M	a2a/pom.xml`
- `M	a2a/src/main/java/com/google/adk/a2a/agent/RemoteA2AAgent.java`
- `A	a2a/src/main/java/com/google/adk/a2a/converters/A2APartConverter.java`
- `A	a2a/src/main/java/com/google/adk/a2a/converters/DisallowedFileUriException.java`
- `A	a2a/src/main/java/com/google/adk/a2a/converters/FileUriPolicy.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/PartConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/ResponseConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/executor/AgentExecutor.java`
- `M	a2a/src/main/java/com/google/adk/a2a/executor/AgentExecutorConfig.java`
- `M	a2a/src/test/java/com/google/adk/a2a/agent/RemoteA2AAgentTest.java`
- `A	a2a/src/test/java/com/google/adk/a2a/converters/FileUriPolicyNeverSafeTest.java`
- `A	a2a/src/test/java/com/google/adk/a2a/converters/FileUriPolicyTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/PartConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/ResponseConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/executor/AgentExecutorTest.java`
- `M	contrib/firestore-session-service/README.md`
- `M	contrib/firestore-session-service/pom.xml`
- `M	contrib/langchain4j/pom.xml`
- `M	contrib/planners/pom.xml`
- `M	contrib/spring-ai/pom.xml`
- `M	core/pom.xml`
- `M	core/src/main/java/com/google/adk/Version.java`
- `M	core/src/main/java/com/google/adk/agents/BaseAgent.java`
- `M	core/src/main/java/com/google/adk/agents/Context.java`
- `M	core/src/main/java/com/google/adk/agents/InvocationContext.java`
- `M	core/src/main/java/com/google/adk/agents/LoopAgent.java`
- `M	core/src/main/java/com/google/adk/agents/SequentialAgent.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/BaseLlmFlow.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/Functions.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/PersistBarrier.java`
- `M	core/src/main/java/com/google/adk/models/StreamingResponseAggregator.java`
- `M	core/src/main/java/com/google/adk/runner/Runner.java`
- `M	core/src/main/java/com/google/adk/tools/computeruse/BaseComputer.java`
- `M	core/src/main/java/com/google/adk/tools/computeruse/ComputerUseTool.java`
- `M	core/src/main/java/com/google/adk/tools/computeruse/ComputerUseToolset.java`
- `A	core/src/main/java/com/google/adk/workflow/ActivationScope.java`
- `M	core/src/main/java/com/google/adk/workflow/FunctionNode.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeBody.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeConfig.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeExecutionState.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeRunner.java`
- `M	core/src/main/java/com/google/adk/workflow/ParallelWorkers.java`
- `M	core/src/main/java/com/google/adk/workflow/ToolNodes.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/LiveModelCallbacksTest.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/PersistBarrierTest.java`
- `M	core/src/test/java/com/google/adk/models/StreamingResponseAggregatorTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerTest.java`
- `M	core/src/test/java/com/google/adk/tools/computeruse/ComputerUseToolsetTest.java`
- `M	core/src/test/java/com/google/adk/workflow/AgentTransferLoopTest.java`
- `M	core/src/test/java/com/google/adk/workflow/DynamicDispatchTest.java`
- `M	core/src/test/java/com/google/adk/workflow/FunctionNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ParallelWorkersTest.java`
- `M	core/src/test/java/com/google/adk/workflow/SchedulerTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ToolNodesTest.java`
- `M	core/src/test/java/com/google/adk/workflow/WorkflowResumeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/WorkflowRetryTest.java`
- `M	dev/pom.xml`
- `M	examples/a2a_basic/pom.xml`
- `M	examples/a2a_server/pom.xml`
- `M	examples/configagent/pom.xml`
- `M	examples/contextcaching/pom.xml`
- `M	examples/helloworld/pom.xml`
- `M	examples/mcpfilesystem/pom.xml`
- `M	examples/mcpfullresult/pom.xml`
- `M	examples/pom.xml`
- `M	examples/spring_chat/pom.xml`
- `M	examples/spring_chat_advanced/pom.xml`
- `M	examples/workflows/pom.xml`
- `M	maven_plugin/examples/custom_tools/pom.xml`
- `M	maven_plugin/examples/simple-agent/pom.xml`
- `M	maven_plugin/pom.xml`
- `M	pom.xml`
- `M	tokt/pom.xml`
- `M	tutorials/city-time-weather/pom.xml`
- `M	tutorials/live-audio-single-agent/pom.xml`
