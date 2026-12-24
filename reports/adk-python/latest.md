# ADK Python Daily Change Report

- Date (UTC): 2026-12-24
- Source: `google/adk-python`
- Latest SHA: `229e79b64a74cfabbec5672c37380e4289f97979`
- Previous SHA: `0d7728420bc1afa4f43274cde25a5edfb1451b70`

## Summary

- New commits: 5

## Commits

- [229e79b6](https://github.com/google/adk-python/commit/229e79b64a74cfabbec5672c37380e4289f97979) perf(a2a): build the A2A debug logs only when DEBUG is enabled (ecanlar, 2026-12-23)
- [d6d9008a](https://github.com/google/adk-python/commit/d6d9008a7a006c83e234d0e50f0ac12c363fc7dd) fix: avoid unconditional blocking credential refresh in ApiRegistry (Google Team Member, 2026-12-23)
- [671d9711](https://github.com/google/adk-python/commit/671d97114bdfded7ce34af99e0723f841a47d67c) fix: keep partial keyword arguments away from the model (Ankit Kumar, 2026-12-23)
- [3a4b783a](https://github.com/google/adk-python/commit/3a4b783ab83b2f9a549faae62718694ddc9227cc) fix(tools): parse ISO 8601 date and time tool arguments into the declared type (Pranesh, 2026-12-23)
- [3cd1696f](https://github.com/google/adk-python/commit/3cd1696fea4e88784780f22ae6ce5bac94703ee2) fix: return extractive answer text from DiscoveryEngineSearchTool (syed-waleed-ahmed, 2026-12-23)

## Changed Files

- `M	src/google/adk/a2a/agent/_remote_a2a_agent.py`
- `M	src/google/adk/integrations/api_registry/api_registry.py`
- `M	src/google/adk/tools/_automatic_function_calling_util.py`
- `M	src/google/adk/tools/discovery_engine_search_tool.py`
- `M	src/google/adk/tools/function_tool.py`
- `M	src/google/adk/utils/_callable_utils.py`
- `M	src/google/adk/utils/_schema_utils.py`
- `M	tests/unittests/a2a/agent/test_remote_a2a_agent.py`
- `M	tests/unittests/integrations/api_registry/test_api_registry.py`
- `M	tests/unittests/tools/test_discovery_engine_search_tool.py`
- `M	tests/unittests/tools/test_function_tool.py`
