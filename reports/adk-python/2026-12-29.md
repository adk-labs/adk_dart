# ADK Python Daily Change Report

- Date (UTC): 2026-12-29
- Source: `google/adk-python`
- Latest SHA: `0a989edfe670373689931ced651834a2ddc757b2`
- Previous SHA: `964eaea3ae6be6a7130b0c68815800241f6eac6f`

## Summary

- New commits: 9

## Commits

- [0a989edf](https://github.com/google/adk-python/commit/0a989edfe670373689931ced651834a2ddc757b2) docs: explain evaluation quickstart prerequisites (Apoorv, 2026-12-29)
- [2fa33120](https://github.com/google/adk-python/commit/2fa33120ba6373e63c050a4faf638b9d04846bab) fix: preserve schema instance values during OpenAPI type sanitization (chelsealong, 2026-12-29)
- [e72d560c](https://github.com/google/adk-python/commit/e72d560cd93d51c5f7c29dfc87d22b83c797938d) fix(a2a): write new-integration extension header to service_parameters under a2a-sdk 1.x (Amogh Kulkarni, 2026-12-29)
- [aaca760c](https://github.com/google/adk-python/commit/aaca760cd9dd5f5297f2863a1960b3f74bf6bd6a) fix: allow XHIGH thinking_level in AgentConfig.json schema (George Weale, 2026-12-29)
- [5c4dcadd](https://github.com/google/adk-python/commit/5c4dcadd24484df504e8f249f41e4e1473078391) fix(artifacts): list only versioned GCS objects as artifact keys (Sumedh Aerram, 2026-12-29)
- [d8d8dd31](https://github.com/google/adk-python/commit/d8d8dd31d071a3ca0735599c9a08e3264e6ba0fd) fix(evaluation): mark non-text turns NOT_EVALUATED in PerTurnUserSimulatorQualityV1 (Aditya Singh, 2026-12-29)
- [c1ce275d](https://github.com/google/adk-python/commit/c1ce275d9aa5dcf277eb19063fbd43d908ea938c) fix(evaluation): skip unevaluated turns in PerTurnUserSimulatorQualityV1 (Aditya Singh, 2026-12-29)
- [ff720bd1](https://github.com/google/adk-python/commit/ff720bd13e5026e38b8d794e7a64f8893ac90e32) fix: strip trailing slash in OAuth2 discovery paths (He Yunhui, 2026-12-28)
- [955eb454](https://github.com/google/adk-python/commit/955eb45492ffb14d7902556399efef162091ed42) fix(sessions): resume tracking a nested container that becomes JSON again (Unknown420-alt, 2026-12-28)

## Changed Files

- `M	README.md`
- `M	scripts/generate_agent_config_schema.py`
- `M	src/google/adk/a2a/_compat.py`
- `M	src/google/adk/a2a/agent/_remote_a2a_agent.py`
- `M	src/google/adk/a2a/agent/interceptors/new_integration_extension.py`
- `M	src/google/adk/agents/config_schemas/AgentConfig.json`
- `M	src/google/adk/artifacts/gcs_artifact_service.py`
- `M	src/google/adk/auth/oauth2_discovery.py`
- `M	src/google/adk/evaluation/simulation/per_turn_user_simulator_quality_v1.py`
- `M	src/google/adk/sessions/state.py`
- `M	src/google/adk/tools/openapi_tool/openapi_spec_parser/openapi_spec_parser.py`
- `M	tests/unittests/a2a/agent/test_remote_a2a_agent.py`
- `M	tests/unittests/a2a/integration/test_client_server_v1.py`
- `M	tests/unittests/agents/test_agent_config.py`
- `M	tests/unittests/artifacts/test_artifact_service.py`
- `M	tests/unittests/auth/test_oauth2_discovery.py`
- `M	tests/unittests/evaluation/simulation/test_per_turn_user_simulation_quality_v1.py`
- `A	tests/unittests/scripts/test_generate_agent_config_schema.py`
- `M	tests/unittests/sessions/test_state.py`
- `M	tests/unittests/tools/openapi_tool/openapi_spec_parser/test_openapi_spec_parser.py`
