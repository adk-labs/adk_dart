/// Plugin hooks and implementations for ADK runtime pipelines.
library;

import 'dart:convert';
import 'dart:io';

import '../agents/base_agent.dart';
import '../agents/callback_context.dart';
import '../agents/invocation_context.dart';
import '../auth/auth_credential.dart';
import '../auth/auth_tool.dart';
import '../events/event.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../tools/base_tool.dart';
import '../tools/tool_context.dart';
import '../types/content.dart';
import 'base_plugin.dart';
import 'callback_helpers.dart';

const String _redacted = '[REDACTED]';
const int _maxWalkDepth = 20;

const Set<String> _sensitiveKeys = <String>{
  'access_token',
  'api_key',
  'auth_code',
  'auth_response_uri',
  'authorization',
  'client_secret',
  'code_verifier',
  'google_access_id',
  'id_token',
  'password',
  'private_key',
  'private_key_id',
  'proxy_authorization',
  'refresh_token',
  'secret',
  'sig',
  'signature',
  'token',
  'x_amz_credential',
  'x_amz_signature',
  'x_api_key',
  'x_goog_credential',
  'x_goog_security_token',
  'x_goog_signature',
};

const List<String> _sensitiveSubstrings = <String>[
  'api_key',
  'credentials',
  'passwd',
  'password',
  'private_key',
  'secret',
];

const List<String> _sensitiveSuffixes = <String>['_token'];
const List<String> _statePrefixes = <String>['app:', 'user:'];
final RegExp _camelBoundary = RegExp(
  r'(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])',
);
final RegExp _privateKeyBlock = RegExp(
  r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----.*?(-----END [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----|$)',
  dotAll: true,
);

bool _isSensitiveKey(Object? key) {
  if (key is! String) {
    return false;
  }
  String normalized = key
      .replaceAllMapped(_camelBoundary, (_) => '_')
      .toLowerCase()
      .replaceAll('-', '_');
  if (normalized.startsWith('temp:')) {
    return true;
  }
  for (final String prefix in _statePrefixes) {
    if (normalized.startsWith(prefix)) {
      normalized = normalized.substring(prefix.length);
      break;
    }
  }
  if (_sensitiveKeys.contains(normalized) ||
      _sensitiveSuffixes.any(normalized.endsWith)) {
    return true;
  }
  return _sensitiveSubstrings.any(normalized.contains);
}

String _redactString(String value) {
  return value.replaceAll(_privateKeyBlock, _redacted);
}

bool _isCredentialModel(Object? value) {
  return value is AuthCredential ||
      value is HttpAuth ||
      value is HttpCredentials ||
      value is OAuth2Auth ||
      value is ServiceAccountAuth ||
      value is ServiceAccountCredential ||
      value is AuthConfig;
}

/// One debug log entry recorded during an invocation.
class _DebugEntry {
  /// Creates a debug entry payload.
  _DebugEntry({
    required this.timestamp,
    required this.entryType,
    this.invocationId,
    this.agentName,
    Map<String, Object?>? data,
  }) : data = data ?? <String, Object?>{};

  final String timestamp;
  final String entryType;
  final String? invocationId;
  final String? agentName;
  final Map<String, Object?> data;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'timestamp': timestamp,
      'entry_type': entryType,
      if (invocationId != null) 'invocation_id': invocationId,
      if (agentName != null) 'agent_name': agentName,
      'data': data,
    };
  }
}

/// Accumulated debug state for a single invocation.
class _InvocationDebugState {
  /// Creates invocation debug state.
  _InvocationDebugState({
    required this.invocationId,
    required this.sessionId,
    required this.appName,
    required this.startTime,
    this.userId,
  });

  final String invocationId;
  final String sessionId;
  final String appName;
  final String? userId;
  final String startTime;
  final List<_DebugEntry> entries = <_DebugEntry>[];

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'invocation_id': invocationId,
      'session_id': sessionId,
      'app_name': appName,
      if (userId != null) 'user_id': userId,
      'start_time': startTime,
      'entries': entries.map((entry) => entry.toJson()).toList(growable: false),
    };
  }
}

/// Plugin that writes structured invocation debug traces to disk.
class DebugLoggingPlugin extends BasePlugin {
  /// Creates a debug logging plugin.
  DebugLoggingPlugin({
    super.name = 'debug_logging_plugin',
    String outputPath = 'adk_debug.yaml',
    bool includeSessionState = true,
    bool includeSystemInstruction = true,
    this.toolResultClassifier,
  }) : _outputFile = File(outputPath),
       _includeSessionState = includeSessionState,
       _includeSystemInstruction = includeSystemInstruction;

  final File _outputFile;
  final bool _includeSessionState;
  final bool _includeSystemInstruction;

  /// Optional classifier for tool results that report errors without throwing.
  final ToolResultClassifier? toolResultClassifier;
  final Map<String, _InvocationDebugState> _invocationStates =
      <String, _InvocationDebugState>{};

  String _getTimestamp() => DateTime.now().toIso8601String();

  Map<String, Object?>? _serializeContent(Content? content) {
    if (content == null) {
      return null;
    }

    final List<Map<String, Object?>> parts = <Map<String, Object?>>[];
    for (final Part part in content.parts) {
      final Map<String, Object?> partData = <String, Object?>{};
      if (part.text != null) {
        partData['text'] = _redactString(part.text!);
      }
      if (part.functionCall != null) {
        partData['function_call'] = <String, Object?>{
          if (part.functionCall!.id != null) 'id': part.functionCall!.id,
          'name': part.functionCall!.name,
          'args': _safeSerialize(part.functionCall!.args),
        };
      }
      if (part.functionResponse != null) {
        partData['function_response'] = <String, Object?>{
          if (part.functionResponse!.id != null)
            'id': part.functionResponse!.id,
          'name': part.functionResponse!.name,
          'response': _safeSerialize(part.functionResponse!.response),
        };
      }
      if (part.inlineData != null) {
        partData['inline_data'] = <String, Object?>{
          'mime_type': part.inlineData!.mimeType,
          if (part.inlineData!.displayName != null)
            'display_name': part.inlineData!.displayName,
          '_data_omitted': true,
        };
      }
      if (part.fileData != null) {
        partData['file_data'] = <String, Object?>{
          'file_uri': part.fileData!.fileUri,
          if (part.fileData!.mimeType != null)
            'mime_type': part.fileData!.mimeType,
          if (part.fileData!.displayName != null)
            'display_name': part.fileData!.displayName,
        };
      }
      if (part.codeExecutionResult != null) {
        partData['code_execution_result'] = _safeSerialize(
          part.codeExecutionResult,
        );
      }
      if (part.executableCode != null) {
        partData['executable_code'] = _safeSerialize(part.executableCode);
      }
      if (partData.isNotEmpty) {
        parts.add(partData);
      }
    }

    return <String, Object?>{
      if (content.role != null) 'role': content.role,
      'parts': parts,
    };
  }

  Object? _safeSerialize(Object? value, {int depth = 0}) {
    if (value == null || value is num || value is bool) {
      return value;
    }
    if (value is String) {
      return _redactString(value);
    }
    if (_isCredentialModel(value)) {
      return _redacted;
    }
    if (depth >= _maxWalkDepth) {
      return '<truncated>';
    }
    if (value is List) {
      return value
          .map((Object? item) => _safeSerialize(item, depth: depth + 1))
          .toList(growable: false);
    }
    if (value is Set) {
      return value
          .map((Object? item) => _safeSerialize(item, depth: depth + 1))
          .toList(growable: false);
    }
    if (value is Map) {
      final Map<String, Object?> result = <String, Object?>{};
      value.forEach((Object? key, Object? item) {
        final String keyStr = '$key';
        if (_isSensitiveKey(keyStr)) {
          result[keyStr] = _redacted;
        } else {
          result[keyStr] = _safeSerialize(item, depth: depth + 1);
        }
      });
      return result;
    }
    if (value is DateTime) {
      return value.toIso8601String();
    }
    return _redactString('$value');
  }

  void _addEntry(
    String invocationId,
    String entryType, {
    String? agentName,
    Map<String, Object?>? data,
  }) {
    final _InvocationDebugState? state = _invocationStates[invocationId];
    if (state == null) {
      return;
    }
    final Map<String, Object?>? serializedData = data == null
        ? null
        : _safeSerialize(data) as Map<String, Object?>?;
    state.entries.add(
      _DebugEntry(
        timestamp: _getTimestamp(),
        entryType: entryType,
        invocationId: invocationId,
        agentName: agentName,
        data: serializedData,
      ),
    );
  }

  /// Records the incoming user message.
  @override
  Future<Content?> onUserMessageCallback({
    required InvocationContext invocationContext,
    required Content userMessage,
  }) async {
    _addEntry(
      invocationContext.invocationId,
      'user_message',
      data: <String, Object?>{'content': _serializeContent(userMessage)},
    );
    return null;
  }

  /// Initializes per-invocation debug state.
  @override
  Future<Content?> beforeRunCallback({
    required InvocationContext invocationContext,
  }) async {
    final _InvocationDebugState state = _InvocationDebugState(
      invocationId: invocationContext.invocationId,
      sessionId: invocationContext.session.id,
      appName: invocationContext.session.appName,
      userId: invocationContext.userId,
      startTime: _getTimestamp(),
    );
    _invocationStates[invocationContext.invocationId] = state;

    _addEntry(
      invocationContext.invocationId,
      'invocation_start',
      agentName: invocationContext.agent.name,
      data: <String, Object?>{'branch': invocationContext.branch},
    );
    return null;
  }

  /// Records emitted events into invocation debug state.
  @override
  Future<Event?> onEventCallback({
    required InvocationContext invocationContext,
    required Event event,
  }) async {
    final Map<String, Object?> eventData = <String, Object?>{
      'event_id': event.id,
      'author': event.author,
      'content': _serializeContent(event.content),
      'is_final_response': event.isFinalResponse(),
      'partial': event.partial,
      'turn_complete': event.turnComplete,
      'branch': event.branch,
      'actions': _safeSerialize(<String, Object?>{
        'state_delta': event.actions.stateDelta,
        'artifact_delta': event.actions.artifactDelta,
        'transfer_to_agent': event.actions.transferToAgent,
        'escalate': event.actions.escalate,
        'requested_auth_configs': event.actions.requestedAuthConfigs.length,
      }),
      'error_code': event.errorCode,
      'error_message': event.errorMessage,
      'long_running_tool_ids': event.longRunningToolIds?.toList(),
      'has_grounding_metadata': event.groundingMetadata != null,
      if (event.usageMetadata != null)
        'usage_metadata': _safeSerialize(event.usageMetadata),
    };
    final NodeInfo nodeInfo = event.nodeInfo;
    if (nodeInfo.path.isNotEmpty) {
      eventData['node_path'] = nodeInfo.path;
      if (event.partial != true) {
        if (event.output != null && nodeInfo.messageAsOutput != true) {
          eventData['node_output'] = _safeSerialize(event.output);
        }
        if (isDurableNodeError(event)) {
          eventData['node_error'] = <String, Object?>{
            'error_code': event.errorCode,
            'error_message': event.errorMessage,
          };
        }
      }
    }
    _addEntry(
      invocationContext.invocationId,
      'event',
      agentName: event.author,
      data: eventData,
    );
    return null;
  }

  /// Flushes invocation debug state to the configured output file.
  @override
  Future<void> afterRunCallback({
    required InvocationContext invocationContext,
  }) async {
    await _flushInvocation(invocationContext);
  }

  /// Flushes invocation debug state and clears in-memory state when an
  /// unhandled error escapes runner execution.
  @override
  Future<void> onRunErrorCallback({
    required InvocationContext invocationContext,
    required Object error,
  }) async {
    if (!_invocationStates.containsKey(invocationContext.invocationId)) {
      return;
    }
    await _flushInvocation(invocationContext, error: error);
  }

  Future<void> _flushInvocation(
    InvocationContext invocationContext, {
    Object? error,
  }) async {
    final String invocationId = invocationContext.invocationId;
    final _InvocationDebugState? state = _invocationStates[invocationId];
    if (state == null) {
      return;
    }

    if (_includeSessionState) {
      _addEntry(
        invocationId,
        'session_state_snapshot',
        data: <String, Object?>{
          'state':
              _safeSerialize(invocationContext.session.state)
                  as Map<String, Object?>?,
          'event_count': invocationContext.session.events.length,
        },
      );
    }

    if (error == null) {
      _addEntry(invocationId, 'invocation_end');
    } else {
      _addEntry(
        invocationId,
        'invocation_error',
        data: <String, Object?>{
          'error_type': error.runtimeType.toString(),
          'error_message': '$error',
        },
      );
    }
    try {
      final Map<String, Object?> outputData = state.toJson();
      final JsonEncoder encoder = const JsonEncoder.withIndent('  ');
      await _outputFile.parent.create(recursive: true);
      if (!await _outputFile.exists()) {
        await _outputFile.create();
      }
      if (!Platform.isWindows) {
        try {
          Process.runSync('chmod', <String>['600', _outputFile.path]);
        } catch (_) {}
      }
      await _outputFile.writeAsString(
        '---\n${encoder.convert(outputData)}\n',
        mode: FileMode.append,
        flush: true,
      );
    } catch (writeError) {
      stderr.writeln('Failed to write debug data: $writeError');
    } finally {
      _invocationStates.remove(invocationId);
    }
  }

  /// Records agent start.
  @override
  Future<Content?> beforeAgentCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
  }) async {
    _addEntry(
      callbackContext.invocationId,
      'agent_start',
      agentName: callbackContext.agentName,
      data: <String, Object?>{
        'branch': callbackContext.invocationContext.branch,
      },
    );
    return null;
  }

  /// Records agent completion.
  @override
  Future<Content?> afterAgentCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
  }) async {
    _addEntry(
      callbackContext.invocationId,
      'agent_end',
      agentName: callbackContext.agentName,
    );
    return null;
  }

  /// Records outbound model request details.
  @override
  Future<LlmResponse?> beforeModelCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
  }) async {
    final Map<String, Object?> requestData = <String, Object?>{
      'model': llmRequest.model,
      'content_count': llmRequest.contents.length,
      'contents': llmRequest.contents
          .map(_serializeContent)
          .toList(growable: false),
    };
    if (llmRequest.toolsDict.isNotEmpty) {
      requestData['tools'] = llmRequest.toolsDict.keys.toList();
    }

    final Map<String, Object?> configData = <String, Object?>{};
    final String? systemInstruction = llmRequest.config.systemInstruction;
    if (systemInstruction != null) {
      if (_includeSystemInstruction) {
        configData['system_instruction'] = systemInstruction;
      } else {
        configData['system_instruction_length'] = systemInstruction.length;
      }
    }
    if (llmRequest.config.thinkingConfig != null) {
      configData['thinking_config'] = _safeSerialize(
        llmRequest.config.thinkingConfig,
      );
    }
    if (llmRequest.config.responseMimeType != null) {
      configData['response_mime_type'] = llmRequest.config.responseMimeType;
    }
    if (llmRequest.config.responseSchema != null) {
      configData['has_response_schema'] = true;
    }
    if (llmRequest.config.temperature != null) {
      configData['temperature'] = llmRequest.config.temperature;
    }
    if (llmRequest.config.topP != null) {
      configData['top_p'] = llmRequest.config.topP;
    }
    if (llmRequest.config.topK != null) {
      configData['top_k'] = llmRequest.config.topK;
    }
    if (llmRequest.config.maxOutputTokens != null) {
      configData['max_output_tokens'] = llmRequest.config.maxOutputTokens;
    }
    if (configData.isNotEmpty) {
      requestData['config'] = configData;
    }

    _addEntry(
      callbackContext.invocationId,
      'llm_request',
      agentName: callbackContext.agentName,
      data: requestData,
    );
    return null;
  }

  /// Records inbound model response details.
  @override
  Future<LlmResponse?> afterModelCallback({
    required CallbackContext callbackContext,
    required LlmResponse llmResponse,
  }) async {
    final bool isFinal = llmResponse.partial != true;
    _addEntry(
      callbackContext.invocationId,
      'llm_response',
      agentName: callbackContext.agentName,
      data: <String, Object?>{
        'content': _serializeContent(llmResponse.content),
        'partial': llmResponse.partial,
        'turn_complete': llmResponse.turnComplete,
        'error_code': isFinal ? llmResponse.errorCode : null,
        'error_message': isFinal ? llmResponse.errorMessage : null,
        'usage_metadata': _safeSerialize(llmResponse.usageMetadata),
        'finish_reason': isFinal ? llmResponse.finishReason : null,
        'model_version': llmResponse.modelVersion,
      },
    );
    return null;
  }

  /// Records model errors.
  @override
  Future<LlmResponse?> onModelErrorCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
    required Exception error,
  }) async {
    _addEntry(
      callbackContext.invocationId,
      'llm_error',
      agentName: callbackContext.agentName,
      data: <String, Object?>{
        'error_type': error.runtimeType.toString(),
        'error_message': '$error',
        'model': llmRequest.model,
      },
    );
    return null;
  }

  /// Records tool-call inputs.
  @override
  Future<Map<String, dynamic>?> beforeToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
  }) async {
    _addEntry(
      toolContext.invocationId,
      'tool_call',
      agentName: toolContext.agentName,
      data: <String, Object?>{
        'tool_name': tool.name,
        'function_call_id': toolContext.functionCallId,
        'args': _safeSerialize(toolArgs) as Map<String, Object?>?,
      },
    );
    return null;
  }

  /// Records tool-call outputs, or the failure its result reports.
  @override
  Future<Map<String, dynamic>?> afterToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Map<String, dynamic> result,
  }) async {
    if (popToolErrorRecorded(this, toolContext)) {
      return null;
    }
    final String? errorMessage = classifyToolResultError(
      tool: tool,
      toolArgs: toolArgs,
      toolContext: toolContext,
      result: result,
      toolResultClassifier: toolResultClassifier,
    );
    if (errorMessage != null) {
      _addEntry(
        toolContext.invocationId,
        'tool_error',
        agentName: toolContext.agentName,
        data: <String, Object?>{
          'tool_name': tool.name,
          'function_call_id': toolContext.functionCallId,
          'args': _safeSerialize(toolArgs) as Map<String, Object?>?,
          'result': _safeSerialize(result) as Map<String, Object?>?,
          'error_message': errorMessage,
        },
      );
      return null;
    }
    _addEntry(
      toolContext.invocationId,
      'tool_response',
      agentName: toolContext.agentName,
      data: <String, Object?>{
        'tool_name': tool.name,
        'function_call_id': toolContext.functionCallId,
        'result': _safeSerialize(result) as Map<String, Object?>?,
      },
    );
    return null;
  }

  /// Records tool-call errors.
  @override
  Future<Map<String, dynamic>?> onToolErrorCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Exception error,
  }) async {
    final Map<String, Object?> entryData = <String, Object?>{
      'tool_name': tool.name,
      'function_call_id': toolContext.functionCallId,
      'args': _safeSerialize(toolArgs) as Map<String, Object?>?,
      'error_type': error.runtimeType.toString(),
      'error_message': '$error',
    };
    markToolErrorRecorded(this, toolContext);
    _addEntry(
      toolContext.invocationId,
      'tool_error',
      agentName: toolContext.agentName,
      data: entryData,
    );
    return null;
  }
}
