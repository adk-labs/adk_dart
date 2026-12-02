# ADK Java Daily Change Report

- Date (UTC): 2026-12-02
- Source: `google/adk-java`
- Latest SHA: `13ce6e3d96ebaa9b9ad84198e50ed81e6aab14f3`
- Previous SHA: `1af971890998ed14f65854d944047a019178d26f`

## Summary

- New commits: 12

## Commits

- [13ce6e3d](https://github.com/google/adk-java/commit/13ce6e3d96ebaa9b9ad84198e50ed81e6aab14f3) feat(models): tag the hosting runtime in tracking headers to Google APIs (Google Team Member, 2026-12-02)
- [76f41139](https://github.com/google/adk-java/commit/76f4113981aa3f960579b6e1fdb86e63d7b61501) refactor(models): keep the finish message in StreamingResponseAggregator (Google Team Member, 2026-12-02)
- [111f9a74](https://github.com/google/adk-java/commit/111f9a74d5f2c4817590de1b79b2242ff7a53edd) Merge pull request #1915 from 100lalitahegde-eng:fix-1893-yaml-skill-mime (Copybara-Service, 2026-12-01)
- [0a0c6177](https://github.com/google/adk-java/commit/0a0c617754e3d7e65762fc3c111c9772c717a677) fix(a2a): resume a paused remote task on a text reply (Google Team Member, 2026-12-01)
- [d455a4b2](https://github.com/google/adk-java/commit/d455a4b2712b28a9287dd49d8c1b06c5da6d219c) feat(workflow): scope a task root node's run to its task (Miłosz Sobczyk, 2026-12-01)
- [9153d344](https://github.com/google/adk-java/commit/9153d34488d45d57abb67d00aa07bb763bb34ef0) fix(tools): return a sub-agent's error message from AgentTool (Google Team Member, 2026-12-01)
- [055eeead](https://github.com/google/adk-java/commit/055eeeade8119cdf6533567cfffb22b847f606f3) feat(workflow): resume a paused task under a root agent through the agent that delegated it (Miłosz Sobczyk, 2026-12-01)
- [76be5807](https://github.com/google/adk-java/commit/76be5807b5370e60f82211d1ada865ed8a9f488d) feat(workflow): run an `LlmAgent` passed as the app's root node as a workflow node (Miłosz Sobczyk, 2026-12-01)
- [5a246ce4](https://github.com/google/adk-java/commit/5a246ce414b0adfc671e4ffe965b8e75c6c16441) fix(a2a): stop passing caller-chosen file URIs to the model by default (Google Team Member, 2026-12-01)
- [4157f4ab](https://github.com/google/adk-java/commit/4157f4ab705eb475ce6c1b0cd449169bb5feb583) fix(skills): treat YAML and UTF-8 skill resources as text (Lalita Hegade, 2026-12-01)
- [904ca71f](https://github.com/google/adk-java/commit/904ca71f278035b902a35da03a989de46950a85a) refactor(dev): simplify AdkWebServer startup (Mateusz Krawiec, 2026-12-01)
- [015d2c8f](https://github.com/google/adk-java/commit/015d2c8fd956796ecd022dc0a653a88f122accd9) fix(tools): let set_model_response retry a value outside its enum (Damian Momot, 2026-12-01)

## Changed Files

- `M	a2a/src/main/java/com/google/adk/a2a/agent/RemoteA2AAgent.java`
- `M	a2a/src/main/java/com/google/adk/a2a/common/A2AClientError.java`
- `M	a2a/src/main/java/com/google/adk/a2a/common/A2AMetadata.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/EventConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/FileUriPolicy.java`
- `M	a2a/src/test/java/com/google/adk/a2a/agent/RemoteA2AAgentTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/FileUriPolicyNeverSafeTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/FileUriPolicyTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/PartConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/ResponseConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/executor/AgentExecutorTest.java`
- `M	core/pom.xml`
- `M	core/src/main/java/com/google/adk/SchemaUtils.java`
- `M	core/src/main/java/com/google/adk/agents/InvocationContext.java`
- `M	core/src/main/java/com/google/adk/agents/LlmAgent.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/Contents.java`
- `M	core/src/main/java/com/google/adk/models/ApigeeLlm.java`
- `M	core/src/main/java/com/google/adk/models/Claude.java`
- `M	core/src/main/java/com/google/adk/models/Gemini.java`
- `M	core/src/main/java/com/google/adk/models/StreamingResponseAggregator.java`
- `M	core/src/main/java/com/google/adk/models/TrackingHeaders.java`
- `M	core/src/main/java/com/google/adk/runner/Runner.java`
- `M	core/src/main/java/com/google/adk/summarizer/EventsCompactionConfig.java`
- `M	core/src/main/java/com/google/adk/tools/AgentTool.java`
- `M	core/src/main/java/com/google/adk/tools/SetModelResponseTool.java`
- `M	core/src/main/java/com/google/adk/tools/skills/LoadSkillResourceTool.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeExecutionState.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeRunner.java`
- `M	core/src/main/java/com/google/adk/workflow/ResumeScan.java`
- `M	core/src/main/java/com/google/adk/workflow/Scheduler.java`
- `M	core/src/main/java/com/google/adk/workflow/TransferTarget.java`
- `M	core/src/test/java/com/google/adk/SchemaUtilsTest.java`
- `M	core/src/test/java/com/google/adk/models/ApigeeLlmTest.java`
- `A	core/src/test/java/com/google/adk/models/BaseUrlRuntimeTagTest.java`
- `M	core/src/test/java/com/google/adk/models/ClaudeTest.java`
- `M	core/src/test/java/com/google/adk/models/GeminiTrackingHeadersTest.java`
- `A	core/src/test/java/com/google/adk/models/LocalModelServer.java`
- `A	core/src/test/java/com/google/adk/models/RuntimeTagTrackingHeadersTest.java`
- `M	core/src/test/java/com/google/adk/models/StreamingResponseAggregatorTest.java`
- `M	core/src/test/java/com/google/adk/models/TrackingHeadersTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerResumabilityTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerTest.java`
- `M	core/src/test/java/com/google/adk/tools/AgentToolTest.java`
- `M	core/src/test/java/com/google/adk/tools/SetModelResponseToolTest.java`
- `M	core/src/test/java/com/google/adk/tools/skills/LoadSkillResourceToolTest.java`
- `M	core/src/test/java/com/google/adk/workflow/AgentTransferLoopTest.java`
- `M	core/src/test/java/com/google/adk/workflow/LlmAgentAsNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/LlmAgentModeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/LlmAgentTaskModeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/NodeExecutionStateTest.java`
- `A	core/src/test/java/com/google/adk/workflow/RootAgentNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/WorkflowResumeTesting.java`
- `M	dev/src/main/java/com/google/adk/web/AdkWebServer.java`
