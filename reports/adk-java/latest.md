# ADK Java Daily Change Report

- Date (UTC): 2026-12-04
- Source: `google/adk-java`
- Latest SHA: `0239ff08a4f8e52500cecd47b91fe905b5444f26`
- Previous SHA: `1d852e543f88a8e60ec26d432b467b89c1c01f60`

## Summary

- New commits: 10

## Commits

- [0239ff08](https://github.com/google/adk-java/commit/0239ff08a4f8e52500cecd47b91fe905b5444f26) fix(a2a): keep streamed chunks' metadata on the merged event (Google Team Member, 2026-12-04)
- [daa5eba5](https://github.com/google/adk-java/commit/daa5eba5a383006f1d638adbb0a2190d2b21e8a0) feat: upgrade google-genai to 2.7.0 (Google Team Member, 2026-12-04)
- [218b66da](https://github.com/google/adk-java/commit/218b66daaa49bf383c1d2c07444e35f322105347) fix(workflow): stop rerunning finished waitForOutput nodes on every resume (Damian Momot, 2026-12-04)
- [5ac733ae](https://github.com/google/adk-java/commit/5ac733ae1be34766d473168393a9f7c90fc1a21e) refactor(a2a): fold dataPartToA2A into PartConverter.fromGenaiPart (Google Team Member, 2026-12-04)
- [2bef167f](https://github.com/google/adk-java/commit/2bef167f9531aaf0ac68df88c5009cc38bb2997f) Merge pull request #1771 from caps-xia:fix/wrapper-chatmodel-options-cce (Copybara-Service, 2026-12-04)
- [d91f273e](https://github.com/google/adk-java/commit/d91f273e895a709eb8bacef7bcf79310dfcc2086) Merge pull request #1916 from Amansingh0807:fix-artifact-service-concurrency (Copybara-Service, 2026-12-04)
- [75d4c629](https://github.com/google/adk-java/commit/75d4c6291e3c2a0d21939e6b79a2eecb8451c261) fix(plugins): close BigQuery llm_request spans in live and short-circuited runs (Google Team Member, 2026-12-03)
- [1e3840a9](https://github.com/google/adk-java/commit/1e3840a9a0f1399afa66fd12c70c54e93670ffbf) fix(workflow): read a small whole number in a message's JSON as an Integer (Mateusz Krawiec, 2026-12-03)
- [cc2afc0e](https://github.com/google/adk-java/commit/cc2afc0e66493f3042bc9f088616893850df4740) fix(artifacts): ensure thread safety in InMemoryArtifactService under concurrent access (Aman Singh, 2026-11-24)
- [805b4bd1](https://github.com/google/adk-java/commit/805b4bd1256730ddeeb58f7399e6b1e2921aa0bf) fix(spring-ai): warn when a ChatModel's default options are not ToolCallingChatOptions (jixing.xia, 2026-10-30)

## Changed Files

- `M	a2a/src/main/java/com/google/adk/a2a/agent/RemoteA2AAgent.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/PartConverter.java`
- `M	a2a/src/test/java/com/google/adk/a2a/agent/RemoteA2AAgentTest.java`
- `M	contrib/spring-ai/pom.xml`
- `M	contrib/spring-ai/src/main/java/com/google/adk/models/springai/MessageConverter.java`
- `M	contrib/spring-ai/src/test/java/com/google/adk/models/springai/MessageConverterTest.java`
- `M	core/pom.xml`
- `M	core/src/main/java/com/google/adk/artifacts/InMemoryArtifactService.java`
- `M	core/src/main/java/com/google/adk/models/ApigeeLlm.java`
- `M	core/src/main/java/com/google/adk/models/Gemini.java`
- `M	core/src/main/java/com/google/adk/models/GeminiContextCacheManager.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPlugin.java`
- `M	core/src/main/java/com/google/adk/plugins/agentanalytics/TraceManager.java`
- `M	core/src/main/java/com/google/adk/workflow/FunctionNode.java`
- `M	core/src/main/java/com/google/adk/workflow/MessageReader.java`
- `M	core/src/main/java/com/google/adk/workflow/Node.java`
- `M	core/src/main/java/com/google/adk/workflow/PortCodec.java`
- `M	core/src/main/java/com/google/adk/workflow/ResumeScan.java`
- `M	core/src/main/java/com/google/adk/workflow/SchemaValues.java`
- `M	core/src/test/java/com/google/adk/artifacts/InMemoryArtifactServiceTest.java`
- `M	core/src/test/java/com/google/adk/models/FakeGeminiApi.java`
- `A	core/src/test/java/com/google/adk/models/GeminiApiVersionTest.java`
- `M	core/src/test/java/com/google/adk/models/GeminiContextCacheManagerTest.java`
- `M	core/src/test/java/com/google/adk/models/LocalModelServer.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPluginE2ETest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/BigQueryAgentAnalyticsPluginTest.java`
- `M	core/src/test/java/com/google/adk/plugins/agentanalytics/TraceManagerTest.java`
- `M	core/src/test/java/com/google/adk/workflow/FunctionNodeTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ParallelWorkersTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ResumeScanTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ToolNodesTest.java`
- `M	core/src/test/java/com/google/adk/workflow/WorkflowHitlTest.java`
- `M	core/src/test/java/com/google/adk/workflow/WorkflowResumeTest.java`
- `M	pom.xml`
