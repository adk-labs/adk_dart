/// Flutter and Web-safe ADK entrypoint.
///
/// This surface intentionally excludes APIs that require `dart:io`,
/// `dart:ffi`, `dart:mirrors`, local process execution, or local filesystem
/// access. Use `package:adk_dart/adk_dart.dart` for the full VM and CLI
/// surface.
///
/// ```dart
/// import 'package:adk_dart/adk_core.dart';
///
/// Future<void> runCoreAgent() async {
///   final agent = LlmAgent(
///     name: 'core_assistant',
///     model: Gemini(model: 'gemini-2.5-flash'),
///     instruction: 'Provide helpful responses.',
///   );
///
///   final runner = InMemoryRunner(agent: agent);
///   final session = await runner.sessionService.createSession(
///     appName: runner.appName,
///     userId: 'user_1',
///   );
///
///   await for (final event in runner.runAsync(
///     userId: 'user_1',
///     sessionId: session.id,
///     newMessage: Content.userText('Hi from Flutter or Web!'),
///   )) {
///     // Handle streamed events in your UI.
///   }
/// }
/// ```
library;

export 'src/agents/agent_state.dart';
export 'src/agents/abort_signal.dart';
export 'src/agents/base_agent.dart';
export 'src/agents/callback_context.dart';
export 'src/agents/context.dart';
export 'src/agents/invocation_context.dart';
export 'src/agents/llm/task/finish_task_tool.dart';
export 'src/agents/llm/task/task_models.dart';
export 'src/agents/live_request_queue.dart';
export 'src/agents/llm_agent.dart';
export 'src/agents/loop_agent.dart';
export 'src/agents/managed_agent.dart';
export 'src/agents/parallel_agent.dart';
export 'src/agents/run_config.dart';
export 'src/agents/sequential_agent.dart';

export 'src/apps/app.dart';

export 'src/artifacts/base_artifact_service.dart';
export 'src/artifacts/in_memory_artifact_service.dart';

export 'src/errors/already_exists_error.dart';
export 'src/errors/input_validation_error.dart';
export 'src/errors/invocation_not_found_error.dart';
export 'src/errors/not_found_error.dart';
export 'src/errors/session_not_found_error.dart';
export 'src/errors/session_persistence_error.dart';
export 'src/errors/stale_session_error.dart';
export 'src/errors/tool_execution_error.dart';

export 'src/evaluation/eval_case_result_multi_run_aggregator.dart';
export 'src/evaluation/eval_config.dart';
export 'src/evaluation/eval_metric.dart';
export 'src/evaluation/eval_metrics.dart';
export 'src/evaluation/eval_result.dart';

export 'src/events/abort_events.dart';
export 'src/events/event.dart';
export 'src/events/event_actions.dart';
export 'src/events/internal_metadata.dart';
export 'src/events/rewind_events.dart';
export 'src/events/node_path_builder.dart';
export 'src/events/request_input.dart';
export 'src/events/structured_events.dart';
export 'src/events/interrupts.dart';
export 'src/events/ui_widget.dart';

export 'src/memory/_utils.dart';
export 'src/memory/base_memory_service.dart';
export 'src/memory/in_memory_memory_service.dart';
export 'src/memory/memory_entry.dart';
export 'src/memory/mongodb_memory_service.dart';

export 'src/models/capabilities.dart';
export 'src/models/gemini_llm_connection.dart';
export 'src/models/llm_request.dart';
export 'src/models/llm_response.dart';
export 'src/models/base_llm.dart';
export 'src/models/anthropic_llm.dart';
export 'src/models/gemma_llm.dart';
export 'src/models/google_llm.dart';
export 'src/models/lite_llm.dart';
export 'src/models/registry.dart';
export 'src/models/routed_llm.dart';

export 'src/plugins/auto_tracing_plugin.dart';
export 'src/plugins/base_plugin.dart';
export 'src/plugins/callback_helpers.dart';
export 'src/plugins/global_instruction_plugin.dart';
export 'src/plugins/logging_plugin.dart';
export 'src/plugins/plugin_manager.dart';
export 'src/plugins/reflect_retry_model_plugin.dart';
export 'src/plugins/reflect_retry_tool_plugin.dart';
export 'src/plugins/save_files_as_artifacts_plugin.dart';
export 'src/plugins/tool_call_integrity_plugin.dart';
export 'src/plugins/tool_output_clipping_plugin.dart';

export 'src/runners/runner.dart';

export 'src/sessions/base_session_service.dart';
export 'src/sessions/buffered_session_service.dart';
export 'src/sessions/in_memory_session_service.dart';
export 'src/sessions/session_write_buffer.dart';
export 'src/sessions/mongodb_session_service.dart';
export 'src/sessions/schemas/v1.dart';
export 'src/sessions/schemas/shared.dart';
export 'src/sessions/session.dart';
export 'src/sessions/session_util.dart';
export 'src/sessions/state.dart';
export 'src/types/id.dart';

export 'src/telemetry/base_telemetry_service.dart';
export 'src/telemetry/in_memory_telemetry_service.dart';
export 'src/telemetry/metrics.dart';

export 'src/platform/random.dart';
export 'src/platform/time.dart';
export 'src/platform/uuid.dart';

export 'src/tools/_memory_entry_utils.dart';
export 'src/tools/base_tool.dart';
export 'src/tools/agent_tool.dart';
export 'src/tools/node_tool.dart';
export 'src/tools/function_tool.dart';
export 'src/tools/get_user_choice_tool.dart';
export 'src/tools/google_search_tool.dart';
export 'src/tools/load_mcp_resource_tool.dart';
export 'src/tools/load_memory_tool.dart';
export 'src/tools/preload_memory_tool.dart';
export 'src/tools/mcp_tool/mcp_session_manager.dart';
export 'src/tools/mcp_tool/mcp_tool.dart';
export 'src/tools/mcp_tool/mcp_toolset.dart';
export 'src/tools/request_input_tool.dart';
export 'src/tools/remote_mcp_server.dart';
export 'src/tools/retrieval/vertex_ai_rag_retrieval.dart';
export 'src/tools/skill_toolset.dart';
export 'src/tools/tool_args_matcher/tool_args_matcher.dart';
export 'src/tools/tool_context.dart';
export 'src/tools/model_consult/force_escalation_plugin.dart';
export 'src/tools/model_consult/model_consult_tool.dart';
export 'src/tools/model_consult/model_consult_toolset.dart';
export 'src/tools/model_consult/observability_plugin.dart';
export 'src/tools/url_context_tool.dart';
export 'src/tools/vertex_ai_search_tool.dart';
export 'src/tools/vertex_rag_retrieval_tool.dart';

export 'src/types/content.dart';
export 'src/workflow/workflow.dart';
export 'src/workflow/edges_builder.dart';
export 'src/workflow/replay_manager.dart';
export 'src/labs/classifiers/classifiers.dart';

// Web-safe skill surface:
// - Inline Skill objects are supported on all platforms.
// - Directory-based Skill loading remains unavailable on Web.
export 'src/live/live.dart';
export 'src/skills/skill_runtime.dart';
export 'src/utils/agent_info.dart';
export 'src/utils/agent_mode.dart';
export 'src/utils/function_call_names.dart';
export 'src/utils/genai_api_version.dart';
