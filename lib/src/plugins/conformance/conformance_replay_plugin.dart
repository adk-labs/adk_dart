/// Runtime plugin that replays recorded conformance tool interactions.
library;

import 'package:adk_dart/src/utils/platform_io/file_io.dart';

import 'package:adk_dart/src/agents/callback_context.dart';
import 'package:adk_dart/src/agents/context.dart';
import 'package:adk_dart/src/agents/invocation_context.dart';
import 'package:adk_dart/src/agents/readonly_context.dart';
import 'package:adk_dart/src/plugins/base_plugin.dart';
import 'package:adk_dart/src/tools/agent_tool.dart';
import 'package:adk_dart/src/tools/base_tool.dart';
import 'package:adk_dart/src/tools/tool_context.dart';
import 'package:adk_dart/src/types/content.dart';
import 'package:adk_dart/src/utils/yaml_utils.dart';
import 'conformance_recordings_schema.dart';

class _InvocationReplayState {
  _InvocationReplayState({
    required this.testCasePath,
    required this.userMessageIndex,
    required this.recordings,
  });

  final String testCasePath;
  final int userMessageIndex;
  final ConformanceRecordings recordings;
  final Map<String, int> agentToolReplayIndices = <String, int>{};
}

/// Error raised when replay configuration is invalid.
class ReplayConfigError implements Exception {
  /// Creates a replay config error.
  ReplayConfigError(this.message);

  /// Error message.
  final String message;

  @override
  String toString() => 'ReplayConfigError: $message';
}

/// Error raised when runtime behavior diverges from recordings.
class ReplayVerificationError implements Exception {
  /// Creates a replay verification error.
  ReplayVerificationError(this.message);

  /// Error message.
  final String message;

  @override
  String toString() => 'ReplayVerificationError: $message';
}

/// Replays tool responses when `_adk_replay_config` is set.
class ConformanceReplayPlugin extends BasePlugin {
  /// Creates a conformance replay plugin.
  ConformanceReplayPlugin({super.name = 'adk_conformance_replay'});

  final Map<String, _InvocationReplayState> _invocationStates =
      <String, _InvocationReplayState>{};

  @override
  Future<Content?> beforeRunCallback({
    required InvocationContext invocationContext,
  }) async {
    final CallbackContext context = CallbackContext(invocationContext);
    if (_isReplayModeOn(context)) {
      _loadInvocationState(context);
    }
    return null;
  }

  @override
  Future<Map<String, dynamic>?> beforeToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
  }) async {
    if (!_isReplayModeOn(toolContext)) {
      return null;
    }

    final _InvocationReplayState state =
        _getInvocationState(toolContext) ?? _loadInvocationState(toolContext);
    final ConformanceToolRecording recording =
        _verifyAndGetNextToolRecordingForAgent(
          state,
          toolContext.agentName,
          tool.name,
          toolArgs,
        );
    if (tool is! AgentTool) {
      await tool.run(args: toolArgs, toolContext: toolContext);
    }
    final ConformanceJson? toolResponse = recording.toolResponse;
    if (toolResponse == null) {
      throw ReplayVerificationError(
        'Missing recorded tool response for ${tool.name}.',
      );
    }
    switch (tool.name) {
      case 'transfer_to_agent':
        final Object? target = toolArgs['agent_name'] ?? toolArgs['agentName'];
        if (target is String) {
          toolContext.actions.transferToAgent = target;
        }
        break;
    }
    return asConformanceDynamicMap(toolResponse['response']) ??
        <String, dynamic>{};
  }

  @override
  Future<void> afterRunCallback({
    required InvocationContext invocationContext,
  }) async {
    final CallbackContext context = CallbackContext(invocationContext);
    if (_isReplayModeOn(context)) {
      _invocationStates.remove(context.invocationId);
    }
  }

  bool _isReplayModeOn(ReadonlyContext callbackContext) {
    final Object? rawConfig = callbackContext.state['_adk_replay_config'];
    if (rawConfig is! Map) {
      return false;
    }
    final ConformanceJson config = asConformanceObjectMap(rawConfig);
    return '${config['dir'] ?? ''}'.isNotEmpty &&
        config['user_message_index'] != null;
  }

  _InvocationReplayState? _getInvocationState(ReadonlyContext context) {
    return _invocationStates[context.invocationId];
  }

  _InvocationReplayState _loadInvocationState(Context context) {
    final Object? rawConfig = context.state['_adk_replay_config'];
    final ConformanceJson config = rawConfig is Map<String, Object?>
        ? rawConfig
        : asConformanceObjectMap(rawConfig);
    context.state['_adk_replay_config'] = config;
    final String caseDir = '${config['dir'] ?? ''}'.trim();
    final int userMessageIndex = asConformanceInt(config['user_message_index']);
    if (caseDir.isEmpty) {
      throw ReplayConfigError(
        'Replay parameters are missing from session state.',
      );
    }

    final String recordingsPath = '$caseDir/${_recordingsFileName(config)}';
    if (!fileExistsSync(recordingsPath)) {
      throw ReplayConfigError('Recordings file not found: $recordingsPath');
    }
    final Object? decoded = loadYamlFile(recordingsPath);
    if (decoded is! Map) {
      throw ReplayConfigError(
        'Recordings file format is invalid: $recordingsPath',
      );
    }

    final ConformanceRecordings recordings = ConformanceRecordings.fromJson(
      asConformanceObjectMap(decoded),
    );
    config['_adk_replay_recordings'] = recordings.toJson();
    config['_adk_replay_indexes'] =
        config['_adk_replay_indexes'] ?? <String, Object?>{};

    final _InvocationReplayState state = _InvocationReplayState(
      testCasePath: caseDir,
      userMessageIndex: userMessageIndex,
      recordings: recordings,
    );
    _invocationStates[context.invocationId] = state;
    return state;
  }

  ConformanceToolRecording _verifyAndGetNextToolRecordingForAgent(
    _InvocationReplayState state,
    String agentName,
    String toolName,
    Map<String, dynamic> toolArgs,
  ) {
    final int currentIndex = state.agentToolReplayIndices[agentName] ?? 0;
    final List<ConformanceToolRecording> agentRecordings = state
        .recordings
        .recordings
        .where((ConformanceRecording recording) {
          return recording.agentName == agentName &&
              recording.userMessageIndex == state.userMessageIndex &&
              recording.toolRecording != null;
        })
        .map((ConformanceRecording recording) => recording.toolRecording!)
        .toList(growable: false);

    if (currentIndex >= agentRecordings.length) {
      throw ReplayVerificationError(
        'Runtime sent more tool requests than expected for agent '
        "'$agentName' at user_message_index ${state.userMessageIndex}.",
      );
    }

    final ConformanceToolRecording expected = agentRecordings[currentIndex];
    state.agentToolReplayIndices[agentName] = currentIndex + 1;

    final ConformanceJson toolCall = expected.toolCall;
    final String recordedName = '${toolCall['name'] ?? ''}';
    final String recordedArgs = stableJsonSignature(toolCall['args']);
    final String currentArgs = stableJsonSignature(toolArgs);
    if (recordedName != toolName) {
      throw ReplayVerificationError(
        "Tool name mismatch for agent '$agentName' at index $currentIndex: "
        "recorded '$recordedName', current '$toolName'.",
      );
    }
    if (recordedArgs != currentArgs) {
      throw ReplayVerificationError(
        'Tool args mismatch for agent '
        "'$agentName' at index $currentIndex: recorded ${toolCall['args']}, current $toolArgs.",
      );
    }

    return expected;
  }

  String _recordingsFileName(ConformanceJson config) {
    final String streamingMode = '${config['streaming_mode'] ?? 'none'}';
    if (streamingMode == 'sse') {
      return 'generated-recordings-sse.yaml';
    }
    if (streamingMode == 'none') {
      return 'generated-recordings.yaml';
    }
    throw ReplayConfigError('Unsupported streaming mode: $streamingMode');
  }
}
