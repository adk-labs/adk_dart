# ADK Python Daily Change Report

- Date (UTC): 2026-12-31
- Source: `google/adk-python`
- Latest SHA: `345588edfca66298f636d6dcebcde98095ead6e0`
- Previous SHA: `0a989edfe670373689931ced651834a2ddc757b2`

## Summary

- New commits: 16

## Commits

- [345588ed](https://github.com/google/adk-python/commit/345588edfca66298f636d6dcebcde98095ead6e0) fix(sessions): restore state types on rewind when values compare equal (T Mohan Aditya, 2026-12-30)
- [3a06eaec](https://github.com/google/adk-python/commit/3a06eaece6ba96903a6fa93d6c023613f44b1b8c) docs: fix dead commit, issue and sample links in CHANGELOG (leom1919, 2026-12-30)
- [827e6ed4](https://github.com/google/adk-python/commit/827e6ed47efc2f3826c08392acab4f245377968e) fix: keep a scoped task's input when include_contents is none (Sumedh Aerram, 2026-12-30)
- [398cd23b](https://github.com/google/adk-python/commit/398cd23bfde38bd7121ca35f9482498513368ffe) fix(bigquery): set default HTTP timeout and retry deadline on metadata requests (George Weale, 2026-12-30)
- [ff01fdb2](https://github.com/google/adk-python/commit/ff01fdb2cb895c4dcf43f6e133f67e1319c7cd37) fix(environment): resolve Windows Path objects with forward slashes (syed-waleed-ahmed, 2026-12-30)
- [0808b32e](https://github.com/google/adk-python/commit/0808b32e0ad24a6d15d4a611a98794abfd5fd5f1) fix(tools): share one timeout budget across all resolved addresses (George Weale, 2026-12-30)
- [878de7ba](https://github.com/google/adk-python/commit/878de7bafa85a15d620886c5d9995e6e9dee01b3) fix: avoid the reserved agent name "user" in agent registry (Satyander Kaushik, 2026-12-30)
- [66bcdb65](https://github.com/google/adk-python/commit/66bcdb655fe2d5d865a49e97d6d0bbd42d6577e5) fix: merge http_options.extra_body into LiteLlm's extra_body (Robert Wei, 2026-12-30)
- [c74616f9](https://github.com/google/adk-python/commit/c74616f99583e3d1cb55870ddc9dad411d79ceab) fix: drop empty text chunks from aggregated streaming responses (Amogh Kulkarni, 2026-12-30)
- [c2c919ea](https://github.com/google/adk-python/commit/c2c919ea9bc0c4f7eb64e639ac9b45f754b413fb) fix: set default HTTP timeout on VertexAiRagMemoryService client (George Weale, 2026-12-30)
- [c7425267](https://github.com/google/adk-python/commit/c7425267b963666f2fabd88e95cbc1d9cc2975de) Automated rollback of changelist 1054845672: fix(workflow): close only the sealed interrupts during workflow replay (Google Team Member, 2026-12-30)
- [c59d01d6](https://github.com/google/adk-python/commit/c59d01d63b1fa5549a1637be1512047c7167d9eb) fix: hold workflow reruns until recorded joins consume the prior run (Akshay Shah, 2026-12-30)
- [709e67c6](https://github.com/google/adk-python/commit/709e67c66860e98aa13ed5aa5eca68f153ee9bae) fix: pair id-less tool results with invalid-id calls in AnthropicLlm (NUAAwqy, 2026-12-29)
- [d7a90997](https://github.com/google/adk-python/commit/d7a90997ee2da2535046957b03f07327eec98002) fix: keep every text part in non-progressive streaming aggregation (wei, 2026-12-29)
- [16cba76f](https://github.com/google/adk-python/commit/16cba76fc36b4ebdde971e68477272707ee8a4ca) fix(workflow): close only the sealed interrupts during workflow replay (Thomas Zettl, 2026-12-29)
- [5933e2d2](https://github.com/google/adk-python/commit/5933e2d280800982e883d1c4c60e62deac838cc9) test: cover the per_agent default for create_local_session_service (HyKeeper, 2026-12-29)

## Changed Files

- `M	CHANGELOG.md`
- `M	src/google/adk/environment/_base_environment.py`
- `M	src/google/adk/flows/llm_flows/context/_contents.py`
- `M	src/google/adk/integrations/agent_registry/agent_registry.py`
- `M	src/google/adk/integrations/bigquery/metadata_tool.py`
- `M	src/google/adk/memory/vertex_ai_rag_memory_service.py`
- `M	src/google/adk/models/anthropic_llm.py`
- `M	src/google/adk/models/lite_llm.py`
- `M	src/google/adk/sessions/_rewind_utils.py`
- `M	src/google/adk/tools/load_web_page.py`
- `M	src/google/adk/utils/streaming_utils.py`
- `M	src/google/adk/workflow/_workflow.py`
- `M	tests/unittests/cli/utils/test_local_storage.py`
- `M	tests/unittests/environment/test_base_environment.py`
- `M	tests/unittests/flows/llm_flows/context/test_contents_other_agent.py`
- `M	tests/unittests/integrations/agent_registry/test_agent_registry.py`
- `M	tests/unittests/integrations/bigquery/test_bigquery_metadata_tool.py`
- `M	tests/unittests/memory/test_vertex_ai_rag_memory_service.py`
- `M	tests/unittests/models/test_anthropic_llm.py`
- `M	tests/unittests/models/test_google_llm.py`
- `M	tests/unittests/models/test_litellm.py`
- `M	tests/unittests/sessions/test_rewind_utils.py`
- `M	tests/unittests/tools/test_load_web_page.py`
- `M	tests/unittests/utils/test_streaming_utils.py`
- `M	tests/unittests/workflow/test_workflow_hitl.py`
