# ADK Python Daily Change Report

- Date (UTC): 2026-12-03
- Source: `google/adk-python`
- Latest SHA: `60cef52f992ca507f4ce3dbbae6e591627c1c0e0`
- Previous SHA: `36873b39e918038814f7ad615868f471541d269d`

## Summary

- New commits: 10

## Commits

- [60cef52f](https://github.com/google/adk-python/commit/60cef52f992ca507f4ce3dbbae6e591627c1c0e0) fix(mcp): propagate caller cancellation during SessionContext.close (Google Team Member, 2026-12-02)
- [5697bbd8](https://github.com/google/adk-python/commit/5697bbd80a05868f60754307b728345552ec5835) docs(classifiers): default classifier samples to GeminiDecisionsClassifier (Yuhan Gao, 2026-12-02)
- [5e2adeea](https://github.com/google/adk-python/commit/5e2adeea30c1ab5001092a1af3e8cecdbc71d18b) chore(scripts): format compliance_checks.py with pyink (Yi Liu, 2026-12-02)
- [8fe561f5](https://github.com/google/adk-python/commit/8fe561f577d585e6d69ac88efb3ec17000e1ea8f) fix(plugins)!: pair transfer_to_agent calls with empty function_response (Haiyuan Cao, 2026-12-02)
- [f9c5331f](https://github.com/google/adk-python/commit/f9c5331fbc5bfb86cdbdfa2ed4f88ba62e1c49f8) fix(eval): count capitalized and multi-word judge verdicts in final_response_match_v2 (Manuel Beardo Campo, 2026-12-02)
- [a60ed1b2](https://github.com/google/adk-python/commit/a60ed1b2455d0f24b266c8010ecbd02ee666e07a) fix(eval): stop failing Thai, Lao, Khmer and Myanmar answers with digits (gitgod-debug, 2026-12-02)
- [f5ace77f](https://github.com/google/adk-python/commit/f5ace77fffe140acdf4ccf3add19d03503ac909a) fix: match BigQuery schema case-insensitively and harden write retries (Haiyuan Cao, 2026-12-02)
- [8f4e7474](https://github.com/google/adk-python/commit/8f4e7474872917114040b9fe0a40901f3356024a) feat(integrations): add session and turn scoped facts and agent_names to the experimental GroundingPlugin (Google Team Member, 2026-12-02)
- [7d7a275d](https://github.com/google/adk-python/commit/7d7a275d11008c0e0c94e4ab15c5ea284d1b8a59) fix(plugins): use text_summary for custom non-inline BQAA user messages (Haiyuan Cao, 2026-12-02)
- [b1566b85](https://github.com/google/adk-python/commit/b1566b855e2f17926b2f91576c1a9fbade28d5a4) fix(telemetry): record invocation_id on workflow and node spans (Google Team Member, 2026-12-02)

## Changed Files

- `M	.agents/skills/adk-architecture/references/architecture-observability.md`
- `M	contributing/samples/hitl/classifier_tool_gate/README.md`
- `M	contributing/samples/hitl/classifier_tool_gate/agent.py`
- `M	contributing/samples/hitl/classifier_tool_gate/tool_gate.py`
- `M	contributing/samples/workflows/classifier_node/README.md`
- `M	contributing/samples/workflows/classifier_node/agent.py`
- `M	docs/guides/integrations/discovery_engine/grounding_plugin/index.md`
- `M	docs/guides/labs/classifiers/classifier_node/index.md`
- `M	docs/guides/labs/classifiers/gemini_decisions_classifier/index.md`
- `M	docs/guides/labs/classifiers/llm_classifier/index.md`
- `M	docs/guides/plugins/bigquery_agent_analytics_eval_sql/index.md`
- `M	scripts/compliance_checks.py`
- `M	src/google/adk/evaluation/final_response_match_v1.py`
- `M	src/google/adk/evaluation/final_response_match_v2.py`
- `M	src/google/adk/integrations/discovery_engine/__init__.py`
- `A	src/google/adk/integrations/discovery_engine/_fact_store.py`
- `M	src/google/adk/integrations/discovery_engine/_plugin.py`
- `M	src/google/adk/integrations/discovery_engine/_types.py`
- `M	src/google/adk/labs/classifiers/_base_classifier.py`
- `M	src/google/adk/labs/classifiers/_llm_classifier.py`
- `M	src/google/adk/plugins/bigquery_agent_analytics_plugin.py`
- `M	src/google/adk/plugins/bigquery_agent_analytics_sql/eval_view_ctes_v1.sql`
- `M	src/google/adk/runners.py`
- `M	src/google/adk/telemetry/_instrumentation.py`
- `M	src/google/adk/telemetry/node_tracing.py`
- `M	src/google/adk/tools/mcp_tool/session_context.py`
- `M	src/google/adk/workflow/_node_runner_utils.py`
- `M	tests/unittests/evaluation/test_final_response_match_v1.py`
- `M	tests/unittests/evaluation/test_final_response_match_v2.py`
- `M	tests/unittests/integrations/discovery_engine/test_plugin.py`
- `M	tests/unittests/plugins/test_bigquery_agent_analytics_plugin.py`
- `M	tests/unittests/plugins/test_bigquery_agent_analytics_sql_sync.py`
- `M	tests/unittests/telemetry/functional_goldens/agent/experimental-event-only-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/experimental-no-content-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/experimental-span-and-event-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/experimental-span-only-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/experimental-telemetry-no-capture-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/inference-error-resource-exhausted-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/inference-error-valueerror-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/inference-error-valueerror-span-and-event-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/tool-error-valueerror-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent/tool-error-valueerror-span-only-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent_tool/experimental-telemetry-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/agent_tool/experimental-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/agent_tool/no-experimental-telemetry-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/agent_tool/no-experimental-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/conversational_agent_compaction/no-experimental-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/conversational_agent_compaction/sliding-window-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/conversational_agent_compaction/token-threshold-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/conversational_agent_compaction/untriggered-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/multi_agent/experimental-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/multi_agent/no-experimental-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/nested_agents_in_workflow/experimental-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/nested_agents_in_workflow/no-experimental-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-event-only-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-event-only-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-no-content-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-no-content-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-span-and-event-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-span-and-event-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-span-only-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/node/experimental-span-only-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/node/stable-capture-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/node/stable-no-capture-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/skill/invalid-skill-resource-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/skill/invalid-skill-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/skill/skill-resource-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/skill/skill-script-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/skill/skill-telemetry-disabled-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/skill/skill-telemetry-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/streaming/experimental-event-only-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/streaming/experimental-no-content-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/streaming/experimental-span-and-event-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/streaming/experimental-span-only-schema-v2.json`
- `M	tests/unittests/telemetry/functional_goldens/workflow_compaction/sliding-window-schema-v1.json`
- `M	tests/unittests/telemetry/functional_goldens/workflow_compaction/sliding-window-schema-v2.json`
- `M	tests/unittests/telemetry/test_instrumentation.py`
- `M	tests/unittests/telemetry/test_node_tracing.py`
- `M	tests/unittests/tools/mcp_tool/test_session_context.py`
