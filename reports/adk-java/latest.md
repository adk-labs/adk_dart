# ADK Java Daily Change Report

- Date (UTC): 2026-12-08
- Source: `google/adk-java`
- Latest SHA: `0717bc7212da981da0810ba14308723bbca1e0d6`
- Previous SHA: `0239ff08a4f8e52500cecd47b91fe905b5444f26`

## Summary

- New commits: 10

## Commits

- [0717bc72](https://github.com/google/adk-java/commit/0717bc7212da981da0810ba14308723bbca1e0d6) test(workflow): test that a finished agent node reruns only for a reply meant for it (Miłosz Sobczyk, 2026-12-07)
- [05fb3ba8](https://github.com/google/adk-java/commit/05fb3ba868ba7f64729079ee02ddc91780bae2cb) fix(workflow): keep an earlier call's answer in a mode agent's history (Miłosz Sobczyk, 2026-12-07)
- [012c1f80](https://github.com/google/adk-java/commit/012c1f80ff300c0e02b888d0f104329d2b7c1313) feat(workflow): compact history per isolation scope (Miłosz Sobczyk, 2026-12-07)
- [0434e4be](https://github.com/google/adk-java/commit/0434e4be402dd9cd32c11a11c9e30197738164f3) feat(workflow): run agent trees with modes in AgentTool as workflow nodes (Miłosz Sobczyk, 2026-12-07)
- [14cb410e](https://github.com/google/adk-java/commit/14cb410e38dfcf1a045bc74f5fc765e33d0374f9) feat(workflow): run a transfer beside task delegations once the tasks answer (Miłosz Sobczyk, 2026-12-07)
- [7a246303](https://github.com/google/adk-java/commit/7a246303c2d677f92ea78a03eb67b655bd261496) feat(workflow): let a delegator go on after its task hands off (Miłosz Sobczyk, 2026-12-07)
- [6cf13c84](https://github.com/google/adk-java/commit/6cf13c84fad4e6521f76a730a4b85f12ad9ccaa4) fix(models): keep tracking headers working when getenv is denied (Google Team Member, 2026-12-07)
- [e8a88b1c](https://github.com/google/adk-java/commit/e8a88b1cd452a310bbd7baf6d0bea9e498451fb6) fix(a2a): convert server-side tool call and response parts (Google Team Member, 2026-12-07)
- [c18808cd](https://github.com/google/adk-java/commit/c18808cdbf4994da453ee127e4cd98d0a91ed8b2) fix(live): send tracking headers on connections through caller-supplied clients (Google Team Member, 2026-12-07)
- [66fcab77](https://github.com/google/adk-java/commit/66fcab77ff3ccd86787197081a851f68afcd16cf) refactor: move FileUriPolicy from the A2A module to core (Google Team Member, 2026-12-07)

## Changed Files

- `M	a2a/src/main/java/com/google/adk/a2a/agent/RemoteA2AAgent.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/A2ADataPartMetadataType.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/A2APartConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/EventConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/PartConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/ResponseConverter.java`
- `M	a2a/src/main/java/com/google/adk/a2a/executor/AgentExecutor.java`
- `M	a2a/src/main/java/com/google/adk/a2a/executor/AgentExecutorConfig.java`
- `M	a2a/src/test/java/com/google/adk/a2a/agent/RemoteA2AAgentTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/EventConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/PartConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/ResponseConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/executor/AgentExecutorTest.java`
- `M	core/src/main/java/com/google/adk/agents/LlmAgent.java`
- `M	core/src/main/java/com/google/adk/agents/SingleTurnAgentTool.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/Compaction.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/Contents.java`
- `R089	a2a/src/main/java/com/google/adk/a2a/converters/DisallowedFileUriException.java	core/src/main/java/com/google/adk/models/DisallowedFileUriException.java`
- `R092	a2a/src/main/java/com/google/adk/a2a/converters/FileUriPolicy.java	core/src/main/java/com/google/adk/models/FileUriPolicy.java`
- `M	core/src/main/java/com/google/adk/models/Gemini.java`
- `M	core/src/main/java/com/google/adk/models/TrackingHeaders.java`
- `M	core/src/main/java/com/google/adk/runner/Runner.java`
- `M	core/src/main/java/com/google/adk/summarizer/EventsCompactionConfig.java`
- `M	core/src/main/java/com/google/adk/summarizer/SlidingWindowEventCompactor.java`
- `M	core/src/main/java/com/google/adk/summarizer/TailRetentionEventCompactor.java`
- `M	core/src/main/java/com/google/adk/tools/AgentTool.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeExecutionState.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeRunner.java`
- `A	core/src/main/java/com/google/adk/workflow/NodeValidation.java`
- `M	core/src/main/java/com/google/adk/workflow/ResumeScan.java`
- `M	core/src/main/java/com/google/adk/workflow/RunNodeConfig.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/CompactionTest.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/ContentsTest.java`
- `M	core/src/test/java/com/google/adk/models/BaseUrlRuntimeTagTest.java`
- `R097	a2a/src/test/java/com/google/adk/a2a/converters/FileUriPolicyNeverSafeTest.java	core/src/test/java/com/google/adk/models/FileUriPolicyNeverSafeTest.java`
- `R099	a2a/src/test/java/com/google/adk/a2a/converters/FileUriPolicyTest.java	core/src/test/java/com/google/adk/models/FileUriPolicyTest.java`
- `M	core/src/test/java/com/google/adk/models/GeminiTrackingHeadersTest.java`
- `M	core/src/test/java/com/google/adk/models/RuntimeTagTrackingHeadersTest.java`
- `M	core/src/test/java/com/google/adk/models/TrackingHeadersTest.java`
- `M	core/src/test/java/com/google/adk/summarizer/SlidingWindowEventCompactorTest.java`
- `M	core/src/test/java/com/google/adk/summarizer/TailRetentionEventCompactorTest.java`
- `M	core/src/test/java/com/google/adk/tools/AgentToolTest.java`
- `M	core/src/test/java/com/google/adk/workflow/AgentTransferLoopTest.java`
- `M	core/src/test/java/com/google/adk/workflow/DynamicDispatchTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ResumeScanTest.java`
- `M	core/src/test/java/com/google/adk/workflow/RootAgentNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/TaskContinuationTest.java`
- `M	core/src/test/java/com/google/adk/workflow/TaskDelegationTest.java`
- `A	core/src/test/java/com/google/adk/workflow/TaskHandoffTest.java`
- `M	core/src/test/java/com/google/adk/workflow/WorkflowResumeTesting.java`
