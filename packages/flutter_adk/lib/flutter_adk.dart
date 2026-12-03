/// Flutter-facing ADK facade package.
///
/// This library re-exports the Web-safe ADK runtime surface from
/// `package:adk_dart/adk_core.dart`, plugin platform utilities, and
/// ready-to-use Flutter UI widgets and controllers.
///
/// ```dart
/// import 'package:material_ui/material_ui.dart';
/// import 'package:flutter_adk/flutter_adk.dart';
///
/// class ChatScreen extends StatelessWidget {
///   const ChatScreen({super.key, required this.agent});
///
///   final BaseAgent agent;
///
///   @override
///   Widget build(BuildContext context) {
///     return AdkChatView(
///       agent: agent,
///       title: 'ADK Assistant',
///       showAppBar: true,
///     );
///   }
/// }
/// ```
library;

import 'flutter_adk_platform_interface.dart';

export 'package:adk_dart/adk_core.dart' hide State;
export 'package:adk_dart/src/evaluation/eval_metric.dart' show EvalMetric;
export 'package:adk_dart/src/evaluation/eval_metrics.dart'
    show EvalMetricResultSpec;
export 'package:adk_dart/src/evaluation/eval_result.dart'
    show
        EvalCaseResult,
        EvalMetricResult,
        EvalSetResult,
        EvalStatus,
        MethodResult,
        MultiRunCaseSummary;

export 'src/controllers/adk_agent_logger_controller.dart';
export 'src/controllers/adk_agent_manager_controller.dart';
export 'src/controllers/adk_chat_controller.dart';
export 'src/controllers/adk_session_controller.dart';
export 'src/controllers/adk_smart_form_controller.dart';
export 'src/controllers/adk_voice_controller.dart';
export 'src/controllers/adk_workflow_controller.dart';
export 'src/models/adk_agent_metadata.dart';
export 'src/models/adk_attachment_model.dart';
export 'src/models/adk_chat_message.dart';
export 'src/models/adk_prompt_suggestion_model.dart';
export 'src/models/adk_session_info.dart';
export 'src/models/adk_token_usage_model.dart';
export 'src/models/adk_tool_call_info.dart';
export 'src/models/adk_voice_state_model.dart';
export 'src/models/adk_workflow_step_model.dart';
export 'src/storage/adk_storage.dart';
export 'src/storage/adk_storage_session_service.dart';
export 'src/theme/adk_theme.dart';
export 'src/utils/adk_ui_utils.dart';
export 'src/widgets/adk_agent_hierarchy_badge.dart';
export 'src/widgets/adk_agent_logger_view.dart';
export 'src/widgets/adk_agent_management_view.dart';
export 'src/widgets/adk_agent_persona_selector.dart';
export 'src/widgets/adk_artifact_viewer.dart';
export 'src/widgets/adk_bottom_sheet_chat.dart';
export 'src/widgets/adk_cascade_live_bar.dart';
export 'src/widgets/adk_chat_view.dart';
export 'src/widgets/adk_classifier_card.dart';
export 'src/widgets/adk_code_execution_card.dart';
export 'src/widgets/adk_compaction_summary_card.dart';
export 'src/widgets/adk_computer_action_card.dart';
export 'src/widgets/adk_confirmation_dialog.dart';
export 'src/widgets/adk_context_window_meter.dart';
export 'src/widgets/adk_dev_studio_view.dart';
export 'src/widgets/adk_event_stream_builder.dart';
export 'src/widgets/adk_file_edit_card.dart';
export 'src/widgets/adk_floating_chat_button.dart';
export 'src/widgets/adk_grounding_sources_bar.dart';
export 'src/widgets/adk_human_in_the_loop_card.dart';
export 'src/widgets/adk_inline_assistant_bar.dart';
export 'src/widgets/adk_interrupt_widgets.dart';
export 'src/widgets/adk_message_bubble.dart';
export 'src/widgets/adk_model_consult_widgets.dart';
export 'src/widgets/adk_multi_run_eval_card.dart';
export 'src/widgets/adk_prompt_suggestions_bar.dart';
export 'src/widgets/adk_reasoning_expander.dart';
export 'src/widgets/adk_reflect_retry_banner.dart';
export 'src/widgets/adk_session_drawer.dart';
export 'src/widgets/adk_shell_command_card.dart';
export 'src/widgets/adk_skill_tool_card.dart';
export 'src/widgets/adk_smart_form_view.dart';
export 'src/widgets/adk_split_pane_view.dart';
export 'src/widgets/adk_structured_data_view.dart';
export 'src/widgets/adk_token_usage_badge.dart';
export 'src/widgets/adk_tool_call_card.dart';
export 'src/widgets/adk_tool_inspector_view.dart';
export 'src/widgets/adk_typing_indicator.dart';
export 'src/widgets/adk_usage_monitor_card.dart';
export 'src/widgets/adk_voice_widgets.dart';
export 'src/widgets/adk_web_page_card.dart';
export 'src/widgets/adk_workflow_graph_view.dart';
export 'src/widgets/adk_workflow_progress_indicator.dart';

/// Provides the Flutter-facing entry point for ADK platform features.
class FlutterAdk {
  /// Creates a Flutter plugin helper for platform-specific calls.
  const FlutterAdk();

  /// The platform version reported by the active [FlutterAdkPlatform].
  Future<String?> getPlatformVersion() {
    return FlutterAdkPlatform.instance.getPlatformVersion();
  }
}

