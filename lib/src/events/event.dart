/// Event model used by runners, sessions, and streaming APIs.
library;

import '../models/llm_response.dart';
import '../platform/time.dart';
import '../types/content.dart';
import '../types/id.dart';
import '../utils/schema_utils.dart';
import 'event_actions.dart';
import 'node_path_builder.dart';

/// Key in [Event.customMetadata] storing a mapping of tool names to display titles.
const String toolDisplayNamesMetadataKey = 'adk:tool_display_names';

/// One runtime event emitted during an invocation.
///
/// ```dart
/// final event = Event(
///   invocationId: 'inv_1',
///   author: 'weather_agent',
///   content: Content.modelText('Sunny and 22°C.'),
/// );
/// print(event.isFinalResponse()); // true
/// ```
class Event extends LlmResponse {
  /// Creates an event.
  Event({
    this.invocationId = '',
    this.author = '',
    EventActions? actions,
    NodeInfo? nodeInfo,
    Object? message,
    Object? state,
    Object? route,
    String? nodePath,
    Object? output = _sentinel,
    this.longRunningToolIds,
    this.branch,
    this.isolationScope,
    String? id,
    double? timestamp,
    Map<String, Object?>? modelFields,
    Map<String, Object?>? extraData,
    super.modelVersion,
    super.content,
    super.partial,
    super.turnComplete,
    super.turnCompleteReason,
    super.interactionStatus,
    super.finishReason,
    super.errorCode,
    super.errorMessage,
    super.interrupted,
    super.customMetadata,
    super.usageMetadata,
    super.cacheCreationTokenCount,
    super.inputTranscription,
    super.outputTranscription,
    super.avgLogprobs,
    super.logprobsResult,
    super.cacheMetadata,
    super.citationMetadata,
    super.groundingMetadata,
    super.urlContextMetadata,
    super.interactionId,
    super.environmentId,
    super.liveSessionId,
    super.liveSessionResumptionUpdate,
    super.goAway,
    super.voiceActivity,
  }) : actions = actions ?? EventActions(),
       nodeInfo = nodeInfo ?? NodeInfo(),
       _output = identical(output, _sentinel) ? null : output,
       hasOutput = !identical(output, _sentinel),
       id = (id == null || id.isEmpty) ? Event.newId() : id,
       timestamp = timestamp ?? getTime() {
    final Set<String> subclassInputKeys = modelFields == null
        ? const <String>{}
        : topLevelInputKeys(modelFields);
    if (message != null && !subclassInputKeys.contains('message')) {
      if (content != null) {
        throw ArgumentError(
          "'message' and 'content' are mutually exclusive. Use one or the other.",
        );
      }
      final Content? coerced = _coerceConvenienceMessage(message);
      if (coerced != null) {
        content = coerced;
      }
    }
    if (state != null && !subclassInputKeys.contains('state')) {
      if (state is Map) {
        this.actions.stateDelta = state.map<String, Object?>(
          (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
        );
      }
    }
    if (route != null && !subclassInputKeys.contains('route')) {
      this.actions.route = route;
    }
    if (nodePath != null &&
        !subclassInputKeys.contains('node_path') &&
        !subclassInputKeys.contains('nodePath')) {
      this.nodeInfo.path = nodePath;
    }

    if (modelFields != null) {
      final Map<String, Object?> rawInputs = <String, Object?>{
        'message': ?message,
        'state': ?state,
        'route': ?route,
        'node_path': ?nodePath,
        'nodePath': ?nodePath,
        ...?extraData,
      };
      for (final MapEntry<String, Object?> entry in modelFields.entries) {
        final (bool matched, Object? value) = resolveFieldInputValue(
          entry.key,
          entry.value,
          rawInputs,
        );
        if (matched) {
          customFields[entry.key] = value;
        }
      }
    }
  }

  /// Subclass custom fields resolved via `modelFields` and validation aliases.
  final Map<String, Object?> customFields = <String, Object?>{};

  static Content? _coerceConvenienceMessage(Object? message) {
    if (message is Content) {
      return message;
    }
    if (message is String) {
      return Content(parts: <Part>[Part.text(message)]);
    }
    if (message is Part) {
      return Content(parts: <Part>[message]);
    }
    if (message is List<Part>) {
      return Content(parts: message);
    }
    if (message is List && message.every((Object? item) => item is Part)) {
      return Content(parts: message.cast<Part>());
    }
    return null;
  }

  /// Pre-processes convenience kwargs (`message`, `state`, `route`, `node_path`)
  /// while honoring any top-level keys claimed by subclass [modelFields].
  static Map<String, Object?> acceptConvenienceKwargs(
    Map<String, Object?> data, {
    Map<String, Object?>? modelFields,
  }) {
    final Map<String, Object?> result = Map<String, Object?>.from(data);
    final Set<String> subclassInputKeys = modelFields == null
        ? const <String>{}
        : topLevelInputKeys(modelFields);
    if (result.containsKey('message') &&
        !subclassInputKeys.contains('message')) {
      if (result.containsKey('content') && result['content'] != null) {
        throw ArgumentError(
          "'message' and 'content' are mutually exclusive. Use one or the other.",
        );
      }
      final Object? rawMessage = result.remove('message');
      result['content'] = _coerceConvenienceMessage(rawMessage) ?? rawMessage;
    }
    final bool hasCustomState = subclassInputKeys.contains('state');
    final bool hasCustomRoute = subclassInputKeys.contains('route');
    if ((!hasCustomState && result.containsKey('state')) ||
        (!hasCustomRoute && result.containsKey('route'))) {
      final Object? rawActions = result['actions'];
      if (rawActions is Map) {
        final Map<String, Object?> actionsMap = rawActions
            .map<String, Object?>((Object? k, Object? v) => MapEntry('$k', v));
        if (!hasCustomState && result.containsKey('state')) {
          final Object? rawState = result.remove('state');
          if (rawState is Map) {
            actionsMap['stateDelta'] = rawState.map<String, Object?>(
              (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
            );
          }
        }
        if (!hasCustomRoute && result.containsKey('route')) {
          actionsMap['route'] = result.remove('route');
        }
        result['actions'] = actionsMap;
      } else {
        final EventActions actions = rawActions is EventActions
            ? rawActions.copyWith()
            : EventActions();
        if (!hasCustomState && result.containsKey('state')) {
          final Object? rawState = result.remove('state');
          if (rawState is Map) {
            actions.stateDelta = rawState.map<String, Object?>(
              (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
            );
          }
        }
        if (!hasCustomRoute && result.containsKey('route')) {
          actions.route = result.remove('route');
        }
        result['actions'] = actions;
      }
    }
    if (result.containsKey('node_path') &&
        !subclassInputKeys.contains('node_path')) {
      final Object? nodePath = result.remove('node_path');
      final Object? rawNodeInfo = result['node_info'] ?? result['nodeInfo'];
      if (rawNodeInfo is Map) {
        final Map<String, Object?> nodeInfoMap = rawNodeInfo
            .map<String, Object?>((Object? k, Object? v) => MapEntry('$k', v));
        if (nodePath is String) {
          nodeInfoMap['path'] = nodePath;
        }
        result['node_info'] = nodeInfoMap;
      } else {
        final NodeInfo nodeInfo = rawNodeInfo is NodeInfo
            ? rawNodeInfo.copyWith()
            : NodeInfo();
        if (nodePath is String) {
          nodeInfo.path = nodePath;
        }
        result['node_info'] = nodeInfo;
      }
    }
    return result;
  }

  /// Invocation ID that produced this event.
  String invocationId;

  /// Author label, such as `user`, `model`, or agent name.
  String author;

  /// Side-channel actions associated with this event.
  EventActions actions;

  /// Workflow node metadata associated with this event.
  NodeInfo nodeInfo;

  Object? _output;

  /// Generic workflow node output associated with this event.
  Object? get output => _output;

  set output(Object? value) {
    _output = value;
    hasOutput = true;
  }

  /// Whether [output] was explicitly provided.
  bool hasOutput;

  /// Long-running tool IDs associated with this event.
  Set<String>? longRunningToolIds;

  /// Optional branch identifier for branching conversations.
  String? branch;

  /// Internal logical scope tag used to isolate task-agent conversation views.
  String? isolationScope;

  /// Event identifier.
  String id;

  /// Event timestamp in seconds since epoch.
  double timestamp;

  /// Alias for [content], matching Python's `Event.message` convenience field.
  Content? get message => content;

  set message(Content? value) {
    content = value;
  }

  /// Name of the workflow node that produced this event, or `null` for
  /// internal state-tracking events or non-node events.
  String? get nodeName {
    if (actions.agentState != null || actions.endOfAgent == true) {
      return null;
    }
    final String name = nodeInfo.name;
    return name.isEmpty ? null : name;
  }

  /// Whether this event should be treated as a final user-visible response.
  bool isFinalResponse() {
    if (actions.skipSummarization == true ||
        (longRunningToolIds != null && longRunningToolIds!.isNotEmpty)) {
      return true;
    }
    if (errorCode != null &&
        errorCode!.isNotEmpty &&
        partial != true &&
        getFunctionCalls().isEmpty) {
      return true;
    }
    return getFunctionCalls().isEmpty &&
        getFunctionResponses().isEmpty &&
        partial != true &&
        !hasTrailingCodeExecutionResult();
  }

  /// Returns function-call parts embedded in [content].
  @override
  List<FunctionCall> getFunctionCalls() {
    final Content? value = content;
    if (value == null) {
      return const <FunctionCall>[];
    }

    final List<FunctionCall> calls = <FunctionCall>[];
    for (final Part part in value.parts) {
      if (part.functionCall != null) {
        calls.add(part.functionCall!);
      }
    }
    return calls;
  }

  /// Returns function-response parts embedded in [content].
  @override
  List<FunctionResponse> getFunctionResponses() {
    final Content? value = content;
    if (value == null) {
      return const <FunctionResponse>[];
    }

    final List<FunctionResponse> responses = <FunctionResponse>[];
    for (final Part part in value.parts) {
      if (part.functionResponse != null) {
        responses.add(part.functionResponse!);
      }
    }
    return responses;
  }

  /// Whether the last content part is a code-execution result.
  bool hasTrailingCodeExecutionResult() {
    final Content? value = content;
    if (value == null || value.parts.isEmpty) {
      return false;
    }
    return value.parts.last.codeExecutionResult != null;
  }

  @override
  Event copyWith({
    Object? invocationId = _sentinel,
    Object? author = _sentinel,
    EventActions? actions,
    NodeInfo? nodeInfo,
    Object? output = _sentinel,
    Object? longRunningToolIds = _sentinel,
    Object? branch = _sentinel,
    Object? isolationScope = _sentinel,
    Object? id = _sentinel,
    Object? timestamp = _sentinel,
    Object? modelVersion = _sentinel,
    Object? content = _sentinel,
    Object? partial = _sentinel,
    Object? turnComplete = _sentinel,
    Object? turnCompleteReason = _sentinel,
    Object? interactionStatus = _sentinel,
    Object? finishReason = _sentinel,
    Object? errorCode = _sentinel,
    Object? errorMessage = _sentinel,
    Object? interrupted = _sentinel,
    Object? customMetadata = _sentinel,
    Object? usageMetadata = _sentinel,
    Object? cacheCreationTokenCount = _sentinel,
    Object? inputTranscription = _sentinel,
    Object? outputTranscription = _sentinel,
    Object? avgLogprobs = _sentinel,
    Object? logprobsResult = _sentinel,
    Object? cacheMetadata = _sentinel,
    Object? citationMetadata = _sentinel,
    Object? groundingMetadata = _sentinel,
    Object? urlContextMetadata = _sentinel,
    Object? interactionId = _sentinel,
    Object? environmentId = _sentinel,
    Object? liveSessionId = _sentinel,
    Object? liveSessionResumptionUpdate = _sentinel,
    Object? goAway = _sentinel,
    Object? voiceActivity = _sentinel,
  }) {
    final bool nextHasOutput = identical(output, _sentinel) ? hasOutput : true;
    return Event(
      invocationId: identical(invocationId, _sentinel)
          ? this.invocationId
          : invocationId as String,
      author: identical(author, _sentinel) ? this.author : author as String,
      actions: actions ?? this.actions.copyWith(),
      nodeInfo: nodeInfo ?? this.nodeInfo.copyWith(),
      output: nextHasOutput
          ? (identical(output, _sentinel) ? this.output : output)
          : _sentinel,
      longRunningToolIds: identical(longRunningToolIds, _sentinel)
          ? longRunningToolIds == null
                ? null
                : this.longRunningToolIds == null
                ? null
                : Set<String>.from(this.longRunningToolIds!)
          : longRunningToolIds as Set<String>?,
      branch: identical(branch, _sentinel) ? this.branch : branch as String?,
      isolationScope: identical(isolationScope, _sentinel)
          ? this.isolationScope
          : isolationScope as String?,
      id: identical(id, _sentinel) ? this.id : id as String,
      timestamp: identical(timestamp, _sentinel)
          ? this.timestamp
          : timestamp as double,
      modelVersion: identical(modelVersion, _sentinel)
          ? this.modelVersion
          : modelVersion as String?,
      content: identical(content, _sentinel)
          ? this.content?.copyWith()
          : content as Content?,
      partial: identical(partial, _sentinel) ? this.partial : partial as bool?,
      turnComplete: identical(turnComplete, _sentinel)
          ? this.turnComplete
          : turnComplete as bool?,
      turnCompleteReason: identical(turnCompleteReason, _sentinel)
          ? this.turnCompleteReason
          : turnCompleteReason as String?,
      interactionStatus: identical(interactionStatus, _sentinel)
          ? this.interactionStatus
          : interactionStatus as String?,
      finishReason: identical(finishReason, _sentinel)
          ? this.finishReason
          : finishReason as String?,
      errorCode: identical(errorCode, _sentinel)
          ? this.errorCode
          : errorCode as String?,
      errorMessage: identical(errorMessage, _sentinel)
          ? this.errorMessage
          : errorMessage as String?,
      interrupted: identical(interrupted, _sentinel)
          ? this.interrupted
          : interrupted as bool?,
      customMetadata: identical(customMetadata, _sentinel)
          ? this.customMetadata == null
                ? null
                : Map<String, dynamic>.from(this.customMetadata!)
          : customMetadata as Map<String, dynamic>?,
      usageMetadata: identical(usageMetadata, _sentinel)
          ? this.usageMetadata
          : usageMetadata,
      cacheCreationTokenCount: identical(cacheCreationTokenCount, _sentinel)
          ? this.cacheCreationTokenCount
          : cacheCreationTokenCount as int?,
      inputTranscription: identical(inputTranscription, _sentinel)
          ? this.inputTranscription
          : inputTranscription,
      outputTranscription: identical(outputTranscription, _sentinel)
          ? this.outputTranscription
          : outputTranscription,
      avgLogprobs: identical(avgLogprobs, _sentinel)
          ? this.avgLogprobs
          : avgLogprobs as double?,
      logprobsResult: identical(logprobsResult, _sentinel)
          ? this.logprobsResult
          : logprobsResult,
      cacheMetadata: identical(cacheMetadata, _sentinel)
          ? this.cacheMetadata
          : cacheMetadata,
      citationMetadata: identical(citationMetadata, _sentinel)
          ? this.citationMetadata
          : citationMetadata,
      groundingMetadata: identical(groundingMetadata, _sentinel)
          ? this.groundingMetadata
          : groundingMetadata,
      urlContextMetadata: identical(urlContextMetadata, _sentinel)
          ? this.urlContextMetadata
          : urlContextMetadata,
      interactionId: identical(interactionId, _sentinel)
          ? this.interactionId
          : interactionId as String?,
      environmentId: identical(environmentId, _sentinel)
          ? this.environmentId
          : environmentId as String?,
      liveSessionId: identical(liveSessionId, _sentinel)
          ? this.liveSessionId
          : liveSessionId as String?,
      liveSessionResumptionUpdate:
          identical(liveSessionResumptionUpdate, _sentinel)
          ? this.liveSessionResumptionUpdate
          : liveSessionResumptionUpdate,
      goAway: identical(goAway, _sentinel) ? this.goAway : goAway,
      voiceActivity: identical(voiceActivity, _sentinel)
          ? this.voiceActivity?.copyWith()
          : voiceActivity as VoiceActivity?,
    )..customFields.addAll(customFields);
  }

  /// Creates a new runtime event identifier.
  static String newId() => newAdkId(prefix: 'evt_');
}

/// Workflow node metadata attached to an [Event].
class NodeInfo {
  /// Creates workflow node metadata.
  NodeInfo({this.path = '', List<String>? outputFor, this.messageAsOutput})
    : outputFor = outputFor == null ? null : List<String>.from(outputFor);

  /// The path of the workflow node that generated the event.
  String path;

  /// Node paths whose output this event represents.
  List<String>? outputFor;

  /// Whether this event's [Event.content] should be treated as node output.
  bool? messageAsOutput;

  /// Whether this metadata contains no meaningful fields.
  bool get isEmpty =>
      path.isEmpty &&
      (outputFor == null || outputFor!.isEmpty) &&
      messageAsOutput == null;

  /// The run ID parsed from the final path segment.
  String get runId => NodePathBuilder.fromString(path).runId ?? '';

  /// The run ID parsed from the parent path segment, if present.
  String? get parentRunId {
    return NodePathBuilder.fromString(path).parent?.runId;
  }

  /// The node name parsed from the final path segment.
  String get name => NodePathBuilder.fromString(path).nodeName;

  /// Returns copied node metadata with optional overrides.
  NodeInfo copyWith({
    String? path,
    List<String>? outputFor,
    Object? messageAsOutput = _sentinel,
  }) {
    return NodeInfo(
      path: path ?? this.path,
      outputFor: outputFor ?? this.outputFor,
      messageAsOutput: identical(messageAsOutput, _sentinel)
          ? this.messageAsOutput
          : messageAsOutput as bool?,
    );
  }
}

/// Serializes [nodeInfo] into a JSON-compatible map.
Map<String, Object?> eventNodeInfoToJson(
  NodeInfo nodeInfo, {
  bool snakeCase = false,
}) {
  final Map<String, Object?> json = <String, Object?>{};
  if (nodeInfo.path.isNotEmpty) {
    json['path'] = nodeInfo.path;
  }
  if (nodeInfo.outputFor != null) {
    json[snakeCase ? 'output_for' : 'outputFor'] = List<String>.from(
      nodeInfo.outputFor!,
    );
  }
  if (nodeInfo.messageAsOutput != null) {
    json[snakeCase ? 'message_as_output' : 'messageAsOutput'] =
        nodeInfo.messageAsOutput;
  }
  return json;
}

/// Deserializes [json] into workflow [NodeInfo].
NodeInfo eventNodeInfoFromJson(Map<String, Object?> json) {
  return NodeInfo(
    path: '${json['path'] ?? ''}',
    outputFor: _stringListFromObject(json['outputFor'] ?? json['output_for']),
    messageAsOutput:
        (json['messageAsOutput'] ?? json['message_as_output']) as bool?,
  );
}

List<String>? _stringListFromObject(Object? value) {
  if (value is! List) {
    return null;
  }
  return value.map((Object? item) => '$item').toList(growable: false);
}

const Object _sentinel = Object();
