# ADK Java Daily Change Report

- Date (UTC): 2026-12-31
- Source: `google/adk-java`
- Latest SHA: `b8c168059c5aaf52fd59817b930313f2f850f2bb`
- Previous SHA: `27a4165e255ee50641d10326af6d14bdf93a2524`

## Summary

- New commits: 10

## Commits

- [b8c16805](https://github.com/google/adk-java/commit/b8c168059c5aaf52fd59817b930313f2f850f2bb) Merge pull request #1961 from GCSimba:fix/memory-search-ten-best (Copybara-Service, 2026-12-30)
- [13bae1fc](https://github.com/google/adk-java/commit/13bae1fcc496d53886b7b61accbde1f377b8bda2) Merge pull request #2107 from iota-srijan:fix/no-user-content-in-logs (Copybara-Service, 2026-12-30)
- [9b58a677](https://github.com/google/adk-java/commit/9b58a6771f89fb7b308c0e223a28662f76ff39a4) Merge pull request #2110 from frostyhand:fix/load-artifacts-any-response-part (Copybara-Service, 2026-12-30)
- [fa797202](https://github.com/google/adk-java/commit/fa79720211164051bc9231f8d18d6de343c4ee84) test(spring-ai): use Claude Sonnet 4.6 in Anthropic integration tests (Tomek Rękawek, 2026-12-30)
- [77df81c1](https://github.com/google/adk-java/commit/77df81c1fe25c6075451f6f31d7111d01573360b) feat(mcp): retry an MCP tool call once, only when its session is lost (Google Team Member, 2026-12-29)
- [b38a2e10](https://github.com/google/adk-java/commit/b38a2e1017b118607e32256ecb077a39a0fb94e1) Merge pull request #2069 from zhangxiangnan:fix/approved-long-running-tool (Copybara-Service, 2026-12-29)
- [1a4c7a71](https://github.com/google/adk-java/commit/1a4c7a7143ce248dd33e932f1a6b76064da00ab2) fix(memory): return the ten best visible keyword matches (crown, 2026-11-30)
- [011b20a1](https://github.com/google/adk-java/commit/011b20a1a97672e0c4a6892dbc2e111e46109c72) fix(core): avoid restarting approved long-running tools on resume (zhangxiangnan, 2026-12-23)
- [094ad198](https://github.com/google/adk-java/commit/094ad19805758bfb829dc8124f69f08a3bb3df2f) fix(tools): load artifacts when load_artifacts is not the first response (Tejaswi Naidu, 2026-12-21)
- [426a0376](https://github.com/google/adk-java/commit/426a03765b48530d3e7c84ea89da06f80593ff61) fix: keep user content out of core logs (iota, 2026-12-19)

## Changed Files

- `M	core/src/main/java/com/google/adk/events/Event.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/BaseLlmFlow.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/Functions.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/RequestConfirmationLlmRequestProcessor.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/StepResume.java`
- `M	core/src/main/java/com/google/adk/memory/InMemoryMemoryService.java`
- `M	core/src/main/java/com/google/adk/models/chat/ChatCompletionsHttpClient.java`
- `M	core/src/main/java/com/google/adk/tools/LoadArtifactsTool.java`
- `M	core/src/main/java/com/google/adk/tools/mcp/AbstractMcpTool.java`
- `M	core/src/main/java/com/google/adk/tools/mcp/McpAsyncTool.java`
- `M	core/src/main/java/com/google/adk/tools/mcp/McpAsyncToolset.java`
- `A	core/src/main/java/com/google/adk/tools/mcp/McpSessionHolder.java`
- `M	core/src/main/java/com/google/adk/tools/mcp/McpSessionManager.java`
- `M	core/src/main/java/com/google/adk/tools/mcp/McpTool.java`
- `M	core/src/main/java/com/google/adk/tools/mcp/McpToolset.java`
- `M	core/src/main/java/com/google/adk/tools/mcp/McpTransportBuilder.java`
- `M	core/src/main/java/com/google/adk/tools/retrieval/VertexAiRagRetrieval.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeRunner.java`
- `M	core/src/main/java/com/google/adk/workflow/ResumeScan.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/RequestConfirmationLlmRequestProcessorTest.java`
- `M	core/src/test/java/com/google/adk/memory/InMemoryMemoryServiceTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerResumabilityTest.java`
- `M	core/src/test/java/com/google/adk/tools/LoadArtifactsToolTest.java`
- `M	core/src/test/java/com/google/adk/tools/mcp/AbstractMcpToolTest.java`
- `M	core/src/test/java/com/google/adk/tools/mcp/McpAsyncToolsetTest.java`
- `M	core/src/test/java/com/google/adk/tools/mcp/McpSessionManagerTest.java`
- `A	core/src/test/java/com/google/adk/tools/mcp/McpSessionRecoveryTest.java`
- `M	core/src/test/java/com/google/adk/tools/mcp/McpToolsetTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ResumeScanTest.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/integrations/AnthropicApiIntegrationTest.java`
