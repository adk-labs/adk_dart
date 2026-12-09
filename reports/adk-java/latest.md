# ADK Java Daily Change Report

- Date (UTC): 2026-12-09
- Source: `google/adk-java`
- Latest SHA: `84f2fb5b7a2eb8b14e087139bcbe193459aab821`
- Previous SHA: `0717bc7212da981da0810ba14308723bbca1e0d6`

## Summary

- New commits: 6

## Commits

- [84f2fb5b](https://github.com/google/adk-java/commit/84f2fb5b7a2eb8b14e087139bcbe193459aab821) refactor: move Spring AI and LangChain4j from contrib to integrations (Marcin Dobosz, 2026-12-08)
- [7e0aec96](https://github.com/google/adk-java/commit/7e0aec96469081643cea3bcc520f23f97a882407) fix(a2a): call the remote agent after a callback that only updates state (Google Team Member, 2026-12-08)
- [c35ee945](https://github.com/google/adk-java/commit/c35ee94528b306a0a8ff423ac774e10f5f2e23c9) fix(tools): include code and code output in AgentTool's result (Google Team Member, 2026-12-08)
- [b6ab6b47](https://github.com/google/adk-java/commit/b6ab6b479b5ced8b8ad1e2173046709bd0193fec) fix(workflow): pass a reply to a task while its delegator's call is open (Miłosz Sobczyk, 2026-12-08)
- [bbf13536](https://github.com/google/adk-java/commit/bbf13536722bfa68c1a8b591c9382b486a224ade) test(a2a): test that log calls carry no peer data (Google Team Member, 2026-12-08)
- [4fa69e93](https://github.com/google/adk-java/commit/4fa69e93aad838a8d16e93c4a96429676888e0d2) fix(workflow): don't wait on a call that an agent node's own tool answered (Miłosz Sobczyk, 2026-12-08)

## Changed Files

- `M	a2a/pom.xml`
- `M	a2a/src/main/java/com/google/adk/a2a/agent/RemoteA2AAgent.java`
- `M	a2a/src/main/java/com/google/adk/a2a/converters/EventConverter.java`
- `M	a2a/src/test/java/com/google/adk/a2a/agent/RemoteA2AAgentTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/EventConverterTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/PartConverterTest.java`
- `A	a2a/src/test/java/com/google/adk/a2a/converters/RecordingLogs.java`
- `A	a2a/src/test/java/com/google/adk/a2a/converters/RecordingLogsTest.java`
- `M	a2a/src/test/java/com/google/adk/a2a/converters/ResponseConverterTest.java`
- `M	core/src/main/java/com/google/adk/agents/InvocationContext.java`
- `M	core/src/main/java/com/google/adk/agents/LlmAgent.java`
- `M	core/src/main/java/com/google/adk/flows/llmflows/StepResume.java`
- `M	core/src/main/java/com/google/adk/tools/AgentTool.java`
- `M	core/src/main/java/com/google/adk/workflow/NodeRunner.java`
- `M	core/src/main/java/com/google/adk/workflow/ResumeScan.java`
- `M	core/src/main/java/com/google/adk/workflow/Scheduler.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerResumabilityTest.java`
- `M	core/src/test/java/com/google/adk/tools/AgentToolTest.java`
- `M	core/src/test/java/com/google/adk/workflow/AgentTransferLoopTest.java`
- `M	core/src/test/java/com/google/adk/workflow/ResumeScanTest.java`
- `M	core/src/test/java/com/google/adk/workflow/TaskContinuationTest.java`
- `M	core/src/test/java/com/google/adk/workflow/TaskDelegationTest.java`
- `R100	contrib/langchain4j/README.md	integrations/langchain4j/README.md`
- `R100	contrib/langchain4j/pom.xml	integrations/langchain4j/pom.xml`
- `R100	contrib/langchain4j/src/main/java/com/google/adk/models/langchain4j/LangChain4j.java	integrations/langchain4j/src/main/java/com/google/adk/models/langchain4j/LangChain4j.java`
- `R100	contrib/langchain4j/src/test/java/com/google/adk/models/langchain4j/LangChain4jIntegrationTest.java	integrations/langchain4j/src/test/java/com/google/adk/models/langchain4j/LangChain4jIntegrationTest.java`
- `R100	contrib/langchain4j/src/test/java/com/google/adk/models/langchain4j/LangChain4jTest.java	integrations/langchain4j/src/test/java/com/google/adk/models/langchain4j/LangChain4jTest.java`
- `R100	contrib/langchain4j/src/test/java/com/google/adk/models/langchain4j/RunLoop.java	integrations/langchain4j/src/test/java/com/google/adk/models/langchain4j/RunLoop.java`
- `R100	contrib/langchain4j/src/test/java/com/google/adk/models/langchain4j/ToolExample.java	integrations/langchain4j/src/test/java/com/google/adk/models/langchain4j/ToolExample.java`
- `R100	contrib/spring-ai/README.md	integrations/spring-ai/README.md`
- `R100	contrib/spring-ai/pom.xml	integrations/spring-ai/pom.xml`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/ConfigMapper.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/ConfigMapper.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/EmbeddingConverter.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/EmbeddingConverter.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/MessageConversionException.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/MessageConversionException.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/MessageConverter.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/MessageConverter.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/SpringAI.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/SpringAI.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/SpringAIEmbedding.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/SpringAIEmbedding.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/SpringAiTool.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/SpringAiTool.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/SpringAiToolset.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/SpringAiToolset.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/StreamingResponseAggregator.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/StreamingResponseAggregator.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/ToolConverter.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/ToolConverter.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfiguration.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfiguration.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/error/SpringAIErrorMapper.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/error/SpringAIErrorMapper.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/observability/SpringAIObservabilityHandler.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/observability/SpringAIObservabilityHandler.java`
- `R100	contrib/spring-ai/src/main/java/com/google/adk/models/springai/properties/SpringAIProperties.java	integrations/spring-ai/src/main/java/com/google/adk/models/springai/properties/SpringAIProperties.java`
- `R100	contrib/spring-ai/src/main/resources/META-INF/additional-spring-configuration-metadata.json	integrations/spring-ai/src/main/resources/META-INF/additional-spring-configuration-metadata.json`
- `R100	contrib/spring-ai/src/main/resources/META-INF/spring/org.springframework.boot.autoconfigure.AutoConfiguration.imports	integrations/spring-ai/src/main/resources/META-INF/spring/org.springframework.boot.autoconfigure.AutoConfiguration.imports`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/ConfigMapperTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/ConfigMapperTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/MessageConversionExceptionTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/MessageConversionExceptionTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/MessageConverterTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/MessageConverterTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/SpringAIConfigurationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAIConfigurationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/SpringAIIntegrationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAIIntegrationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/SpringAIRealIntegrationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAIRealIntegrationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/SpringAITest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAITest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/SpringAiToolTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAiToolTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/SpringAiToolsetTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAiToolsetTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/StreamingResponseAggregatorTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/StreamingResponseAggregatorTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/StreamingResponseAggregatorThreadSafetyTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/StreamingResponseAggregatorThreadSafetyTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/TestUtils.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/TestUtils.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/ToolConverterArgumentProcessingTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/ToolConverterArgumentProcessingTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/ToolConverterTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/ToolConverterTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfigurationBasicTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfigurationBasicTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfigurationOrderingTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfigurationOrderingTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfigurationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/autoconfigure/SpringAIAutoConfigurationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/EmbeddingApiTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/EmbeddingApiTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/EmbeddingConverterTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/EmbeddingConverterTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/EmbeddingModelDiscoveryTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/EmbeddingModelDiscoveryTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/SpringAIEmbeddingTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/embeddings/SpringAIEmbeddingTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/error/SpringAIErrorMapperTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/error/SpringAIErrorMapperTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/integrations/AnthropicApiIntegrationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/integrations/AnthropicApiIntegrationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/integrations/GeminiApiIntegrationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/integrations/GeminiApiIntegrationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/integrations/OpenAiApiIntegrationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/integrations/OpenAiApiIntegrationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/integrations/tools/WeatherTool.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/integrations/tools/WeatherTool.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/observability/SpringAIObservabilityHandlerTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/observability/SpringAIObservabilityHandlerTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/ollama/LocalModelIntegrationTest.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/ollama/LocalModelIntegrationTest.java`
- `R100	contrib/spring-ai/src/test/java/com/google/adk/models/springai/ollama/OllamaTestContainer.java	integrations/spring-ai/src/test/java/com/google/adk/models/springai/ollama/OllamaTestContainer.java`
- `M	pom.xml`
