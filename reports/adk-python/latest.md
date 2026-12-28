# ADK Python Daily Change Report

- Date (UTC): 2026-12-28
- Source: `google/adk-python`
- Latest SHA: `964eaea3ae6be6a7130b0c68815800241f6eac6f`
- Previous SHA: `580c24ee4a96436b039dbabd41f403f1719c791d`

## Summary

- New commits: 10

## Commits

- [964eaea3](https://github.com/google/adk-python/commit/964eaea3ae6be6a7130b0c68815800241f6eac6f) fix(agents): skip rewound events in LangGraphAgent history (Yufeng He, 2026-12-28)
- [2cdd8873](https://github.com/google/adk-python/commit/2cdd88730388ad66cfd8689a8be7772803385455) fix(artifacts): support file_data URI references in FileArtifactService (Yufeng He, 2026-12-28)
- [2a626188](https://github.com/google/adk-python/commit/2a6261888b88a798b9ddbf81c68bd0b6b93ea7db) fix: split keycap emoji from adjacent words in InMemoryMemoryService (Satyander Kaushik, 2026-12-28)
- [58c2ecd0](https://github.com/google/adk-python/commit/58c2ecd01c50a0ef4a6efe8a2fa89046d584c205) fix: tolerate id-less long-running calls in A2A message conversion (Vignesh Komma, 2026-12-28)
- [4f970a25](https://github.com/google/adk-python/commit/4f970a25d21ea6caf550a0483234a0457981b3fa) refactor(skills): rename `_load_skill_from_dir` to `load_skill_from_dir` in `skills/_utils.py` (Yuhan Gao, 2026-12-28)
- [084fd508](https://github.com/google/adk-python/commit/084fd508d536a1d4ccd046703cf508128ef204fd) fix: preserve LiteLlm refusal text in streaming and non-streaming modes (Lalit Kumar, 2026-12-28)
- [d1d06cd5](https://github.com/google/adk-python/commit/d1d06cd51cb4818154146342a3a7061a3fd53438) fix(memory): let newer memories win ties in InMemoryMemoryService (Akarsh K, 2026-12-28)
- [7f73f754](https://github.com/google/adk-python/commit/7f73f7542546b0beb3b3766d2d4e3f73da83098d) fix: redact exception text from SlackRunner error replies (George Weale, 2026-12-28)
- [bff36c2a](https://github.com/google/adk-python/commit/bff36c2a70865717df19f21ee4ef0405dc91734c) fix(apps): ask the compaction summary to keep exact identifiers (Divyansh Kulshrestha, 2026-12-28)
- [e5b1391b](https://github.com/google/adk-python/commit/e5b1391bf8ebadc713329f08a33295dcfa8f1438) fix(models): resolve Gemini API resource names after explicit registrations (chelsealong, 2026-12-28)

## Changed Files

- `M	docs/guides/errors/index.md`
- `M	docs/guides/memory/memory_service/index.md`
- `M	scripts/private_name_import_allowlist.txt`
- `M	src/google/adk/a2a/converters/event_converter.py`
- `M	src/google/adk/agents/langgraph_agent.py`
- `M	src/google/adk/apps/llm_event_summarizer.py`
- `M	src/google/adk/artifacts/file_artifact_service.py`
- `M	src/google/adk/integrations/slack/slack_runner.py`
- `M	src/google/adk/memory/in_memory_memory_service.py`
- `M	src/google/adk/models/lite_llm.py`
- `M	src/google/adk/models/registry.py`
- `M	src/google/adk/skills/__init__.py`
- `M	src/google/adk/skills/_utils.py`
- `M	tests/unittests/a2a/converters/test_event_converter.py`
- `M	tests/unittests/agents/test_langgraph_agent.py`
- `M	tests/unittests/apps/test_llm_event_summarizer.py`
- `M	tests/unittests/artifacts/test_artifact_service.py`
- `M	tests/unittests/integrations/slack/test_slack_runner.py`
- `M	tests/unittests/memory/test_in_memory_memory_service.py`
- `M	tests/unittests/memory/test_sqlite_memory_service.py`
- `M	tests/unittests/models/test_litellm.py`
- `M	tests/unittests/models/test_models.py`
- `M	tests/unittests/skills/test__utils.py`
