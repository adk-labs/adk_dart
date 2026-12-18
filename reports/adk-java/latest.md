# ADK Java Daily Change Report

- Date (UTC): 2026-12-18
- Source: `google/adk-java`
- Latest SHA: `5089c74ad70cca5a06688a0ce8f8b7f7ff04913d`
- Previous SHA: `0ad194b2a46e4e15414392ccc2d77e5f0f8ee3d7`

## Summary

- New commits: 12

## Commits

- [5089c74a](https://github.com/google/adk-java/commit/5089c74ad70cca5a06688a0ce8f8b7f7ff04913d) Merge pull request #2102 from google:release-please--branches--main (Copybara-Service, 2026-12-18)
- [5f216fdf](https://github.com/google/adk-java/commit/5f216fdf73e86c9492812c180ce0eca2bc6fcbce) chore(main): release 2.0.1 (adk-java-releases-bot, 2026-12-18)
- [dc35c0bb](https://github.com/google/adk-java/commit/dc35c0bb30a91327b3659cae2531cd774eae0211) chore(sessions): clean up database-session-service formatting, build config, and style (Tomek Rękawek, 2026-12-18)
- [ef5a1237](https://github.com/google/adk-java/commit/ef5a1237c0a70a36d454ab387958bdd26b2fa55b) fix(sessions): fix protobuf Duration codec in PythonEventFormat (Tomek Rękawek, 2026-12-18)
- [e388bd0d](https://github.com/google/adk-java/commit/e388bd0d47589fb80b77574df3d866e8818c4e5f) fix: treat Gemini names without a version number as current models (Marcin Dobosz, 2026-12-18)
- [dfd384f9](https://github.com/google/adk-java/commit/dfd384f92ef94c3982f5bb4fb13569b2333c2af9) fix(sessions): redact DEBUG failure logs and remove hot-path store lock (Tomek Rękawek, 2026-12-18)
- [041b9023](https://github.com/google/adk-java/commit/041b9023d63908474dcd3e11389d4517147d4910) fix(sessions): fix SQLite concurrent migrate, failed V1 recovery, and lazy migrator loading (Tomek Rękawek, 2026-12-18)
- [92181083](https://github.com/google/adk-java/commit/92181083949da9bdb71a632b5815ad6913b3cdf1) fix: write few-shot examples the way ADK Python does (Google Team Member, 2026-12-18)
- [7c24a53c](https://github.com/google/adk-java/commit/7c24a53c1fb8acfd9828ec9b247cb73c4affeb04) Merge pull request #1929 from zhangxiangnan:fix/session-run-queue (Copybara-Service, 2026-12-18)
- [d9fcf81f](https://github.com/google/adk-java/commit/d9fcf81f7af1cea953aef6e7fafdc2bc7be4e039) test(tokt): stop expecting mixed function-response content to be rejected (Kamil Tomaszek, 2026-12-18)
- [4e98c7b5](https://github.com/google/adk-java/commit/4e98c7b58a5cdf627cafe8af434b15249bcb30ba) fix(sessions): fix appendEvent stale tracking, missing-session error, and delta snapshot (Tomek Rękawek, 2026-12-18)
- [f489352e](https://github.com/google/adk-java/commit/f489352e30299fa6326447b49156ed5521180bd9) fix(runner): preserve session ordering when queued runs are cancelled (zhangxiangnan, 2026-11-25)

## Changed Files

- `M	.release-please-manifest.json`
- `M	CHANGELOG.md`
- `M	README.md`
- `M	a2a/pom.xml`
- `M	contrib/database-session-service/README.md`
- `M	contrib/database-session-service/pom.xml`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseDiagnostics.java`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseDialect.java`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseSchemaMigrator.java`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseSessionService.java`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseSessionStore.java`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseTime.java`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/PythonEventFormat.java`
- `M	contrib/database-session-service/src/main/java/com/google/adk/sessions/SessionDataCodec.java`
- `M	contrib/database-session-service/src/test/consumers/spring-boot41-context/pom.xml`
- `M	contrib/database-session-service/src/test/consumers/spring-boot41-context/src/main/java/consumer/BootContextConsumer.java`
- `M	contrib/database-session-service/src/test/consumers/spring-boot41/pom.xml`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/ConsumerClasspath.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseDiagnosticsTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseDialectTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSchemaMigratorTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionContract.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionJdbcContract.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionServiceConfigurationTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionServiceIT.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionServiceTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionStoreTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/JdbcProbe.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/PythonEventFixtureTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/SessionDataCodecTest.java`
- `M	contrib/database-session-service/src/test/java/com/google/adk/sessions/consumer/ConsumerProbe.java`
- `M	contrib/database-session-service/src/test/resources/python-v1/events.json`
- `M	contrib/database-session-service/src/test/resources/python-v1/write_events.py`
- `M	contrib/firestore-session-service/README.md`
- `M	contrib/firestore-session-service/pom.xml`
- `M	contrib/planners/pom.xml`
- `M	core/pom.xml`
- `M	core/src/main/java/com/google/adk/Version.java`
- `M	core/src/main/java/com/google/adk/examples/ExampleUtils.java`
- `M	core/src/main/java/com/google/adk/models/GeminiLlmConnection.java`
- `M	core/src/main/java/com/google/adk/runner/Runner.java`
- `M	core/src/main/java/com/google/adk/tools/ExampleTool.java`
- `M	core/src/main/java/com/google/adk/utils/ModelNameUtils.java`
- `M	core/src/test/java/com/google/adk/agents/LlmAgentTest.java`
- `M	core/src/test/java/com/google/adk/codeexecutors/BuiltInCodeExecutorTest.java`
- `M	core/src/test/java/com/google/adk/examples/ExampleUtilsTest.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/FakeLiveModel.java`
- `M	core/src/test/java/com/google/adk/flows/llmflows/OutputSchemaTest.java`
- `M	core/src/test/java/com/google/adk/models/GeminiLlmConnectionTest.java`
- `M	core/src/test/java/com/google/adk/runner/RunnerTest.java`
- `M	core/src/test/java/com/google/adk/tools/ExampleToolTest.java`
- `M	core/src/test/java/com/google/adk/tools/computeruse/ComputerUseToolsetTest.java`
- `M	core/src/test/java/com/google/adk/utils/ModelNameUtilsTest.java`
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
- `M	integrations/langchain4j/pom.xml`
- `M	integrations/spring-ai/pom.xml`
- `M	maven_plugin/examples/custom_tools/pom.xml`
- `M	maven_plugin/examples/simple-agent/pom.xml`
- `M	maven_plugin/pom.xml`
- `M	pom.xml`
- `M	tokt/pom.xml`
- `M	tokt/src/test/kotlin/com/google/adk/tokt/adapters/JavaLlmConnectionToKtTest.kt`
- `M	tutorials/city-time-weather/pom.xml`
- `M	tutorials/live-audio-single-agent/pom.xml`
