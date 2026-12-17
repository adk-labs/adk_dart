# ADK Java Daily Change Report

- Date (UTC): 2026-12-17
- Source: `google/adk-java`
- Latest SHA: `0ad194b2a46e4e15414392ccc2d77e5f0f8ee3d7`
- Previous SHA: `06703dc8fcaeb727b9458d4e6443e4aed649c095`

## Summary

- New commits: 8

## Commits

- [0ad194b2](https://github.com/google/adk-java/commit/0ad194b2a46e4e15414392ccc2d77e5f0f8ee3d7) fix(sessions): retry Flyway baselineOnMigrate history-table creation race (Tomek Rękawek, 2026-12-17)
- [e932a951](https://github.com/google/adk-java/commit/e932a9519eb75ed9bdf5e806f40113aa51fdb6b9) fix(tokt): keep name-derived live capabilities on Java models (Kamil Tomaszek, 2026-12-17)
- [b7258957](https://github.com/google/adk-java/commit/b7258957bc07ebdb1a76fa3b714cde1fc79bdbe6) Merge pull request #1913 from zhangxiangnan:fix/spring-ai-reasoning-metadata (Copybara-Service, 2026-12-17)
- [ec3f06ae](https://github.com/google/adk-java/commit/ec3f06ae68358f7add56bb2561c83efffb253610) Merge pull request #1982 from Amansingh0807:fix-mcp-async-stdio (Copybara-Service, 2026-12-17)
- [a538a984](https://github.com/google/adk-java/commit/a538a9843a9f10f554676ec8ea58d96be26ca6f2) Merge pull request #1793 from appsatori:feat/database-session-service (Copybara-Service, 2026-12-16)
- [a4cab42d](https://github.com/google/adk-java/commit/a4cab42d3a09446fb5421aa9bae5eb066062c6b7) fix(spring-ai): preserve reasoning content across model turns (zhangxiangnan, 2026-11-24)
- [91efd223](https://github.com/google/adk-java/commit/91efd223f27432f4a6a9425a07eed609a965dc37) feat(sessions): add a JDBC DatabaseSessionService for PostgreSQL, MySQL, MariaDB and SQLite (lucas, 2026-11-12)
- [1c504ec2](https://github.com/google/adk-java/commit/1c504ec26606ab953962ef7d20f6e39a18fbdaee) fix(mcp): unwrap StdioConnectionParameters and preserve requestTimeout in initializeAsyncSession (Aman Singh, 2026-12-01)

## Changed Files

- `A	.github/workflows/database-session-service.yml`
- `A	contrib/database-session-service/README.md`
- `A	contrib/database-session-service/pom.xml`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseDiagnostics.java`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseDialect.java`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseSchemaMigrator.java`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseSessionService.java`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseSessionStore.java`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/DatabaseTime.java`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/PythonEventFormat.java`
- `A	contrib/database-session-service/src/main/java/com/google/adk/sessions/SessionDataCodec.java`
- `A	contrib/database-session-service/src/main/resources/com/google/adk/sessions/migration/mariadb/V1__create_session_schema.sql`
- `A	contrib/database-session-service/src/main/resources/com/google/adk/sessions/migration/mysql/V1__create_session_schema.sql`
- `A	contrib/database-session-service/src/main/resources/com/google/adk/sessions/migration/postgresql/V1__create_session_schema.sql`
- `A	contrib/database-session-service/src/main/resources/com/google/adk/sessions/migration/sqlite/V1__create_session_schema.sql`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41-context/invoker.properties`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41-context/pom.xml`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41-context/src/main/java/consumer/BootContextConsumer.java`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41-context/src/main/resources/application/V1__application.sql`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41/invoker.properties`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41/pom.xml`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41/src/main/java/consumer/BootBomConsumer.java`
- `A	contrib/database-session-service/src/test/consumers/spring-boot41/src/main/resources/application/V1__application.sql`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/ConsumerClasspath.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/ConsumerClasspathTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseDiagnosticsTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseDialectTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSchemaMigratorTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionContract.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionJdbcContract.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionServiceConfigurationTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionServiceIT.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionServiceTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionStoreTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/DatabaseSessionValidationTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/JdbcProbe.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/PythonEventFixtureTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/SessionDataCodecTest.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/SessionServiceContract.java`
- `A	contrib/database-session-service/src/test/java/com/google/adk/sessions/consumer/ConsumerProbe.java`
- `A	contrib/database-session-service/src/test/resources/db/migration/V1__application.sql`
- `A	contrib/database-session-service/src/test/resources/python-v1/events.json`
- `A	contrib/database-session-service/src/test/resources/python-v1/write_events.py`
- `M	core/src/main/java/com/google/adk/tools/mcp/McpSessionManager.java`
- `A	core/src/test/java/com/google/adk/tools/mcp/McpSessionManagerTest.java`
- `M	integrations/spring-ai/src/main/java/com/google/adk/models/springai/MessageConverter.java`
- `M	integrations/spring-ai/src/main/java/com/google/adk/models/springai/SpringAI.java`
- `M	integrations/spring-ai/src/main/java/com/google/adk/models/springai/StreamingResponseAggregator.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/MessageConverterTest.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAIIntegrationTest.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/SpringAITest.java`
- `M	integrations/spring-ai/src/test/java/com/google/adk/models/springai/StreamingResponseAggregatorTest.java`
- `M	pom.xml`
- `M	release-please-config.json`
- `M	tokt/src/main/kotlin/com/google/adk/tokt/adapters/JavaModelToKt.kt`
- `M	tokt/src/test/kotlin/com/google/adk/tokt/JavaModelToKtTest.kt`
