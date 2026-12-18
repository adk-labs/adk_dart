/// Event action models used to carry side-channel run instructions.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../auth/auth_tool.dart';
import '../tools/tool_confirmation.dart';
import '../types/content.dart';
import 'ui_widget.dart';

/// Compaction summary metadata attached to an event.
class EventCompaction {
  /// Creates event compaction metadata.
  EventCompaction({
    required this.startTimestamp,
    required this.endTimestamp,
    required this.compactedContent,
  });

  /// Start timestamp of the compacted range.
  double startTimestamp;

  /// End timestamp of the compacted range.
  double endTimestamp;

  /// Compacted content payload.
  Content compactedContent;
}

/// Mutable action payload attached to one event.
class EventActions {
  /// Creates event actions.
  EventActions({
    this.skipSummarization,
    Map<String, Object?>? stateDelta,
    Map<String, int>? artifactDelta,
    this.transferToAgent,
    this.transferReason,
    this.escalate,
    Map<String, Object>? requestedAuthConfigs,
    Map<String, Object>? requestedToolConfirmations,
    this.compaction,
    this.endOfAgent,
    this.agentState,
    this.rewindBeforeInvocationId,
    this.route,
    this.setModelResponse,
    List<UiWidget>? renderUiWidgets,
  }) : stateDelta = stateDelta ?? <String, Object?>{},
       artifactDelta = artifactDelta ?? <String, int>{},
       requestedAuthConfigs = requestedAuthConfigs ?? <String, Object>{},
       requestedToolConfirmations =
           requestedToolConfirmations ?? <String, Object>{},
       renderUiWidgets = renderUiWidgets ?? <UiWidget>[];

  /// Whether this event should be excluded from summarization.
  bool? skipSummarization;

  /// State updates produced by the event.
  Map<String, Object?> stateDelta;

  /// Artifact version deltas produced by the event.
  Map<String, int> artifactDelta;

  /// Optional target agent name for transfer.
  String? transferToAgent;

  /// The reason for transferring to the target agent.
  String? transferReason;

  /// Whether escalation was requested.
  bool? escalate;

  /// Requested auth configurations keyed by tool/operation.
  Map<String, Object> requestedAuthConfigs;

  /// Requested tool confirmations keyed by tool/operation.
  Map<String, Object> requestedToolConfirmations;

  /// Optional compaction metadata.
  EventCompaction? compaction;

  /// Whether this marks the end of the agent run.
  bool? endOfAgent;

  /// Optional serialized agent state snapshot.
  Map<String, Object?>? agentState;

  /// Optional invocation ID to rewind before replay.
  String? rewindBeforeInvocationId;

  /// Route or routes used for workflow graph edge matching.
  Object? route;

  /// Validated structured output captured by `set_model_response`.
  Object? setModelResponse;

  /// UI widgets that the client should render for this event.
  List<UiWidget> renderUiWidgets;

  /// Returns copied actions with optional overrides.
  EventActions copyWith({
    Object? skipSummarization = _sentinel,
    Map<String, Object?>? stateDelta,
    Map<String, int>? artifactDelta,
    Object? transferToAgent = _sentinel,
    Object? transferReason = _sentinel,
    Object? escalate = _sentinel,
    Map<String, Object>? requestedAuthConfigs,
    Map<String, Object>? requestedToolConfirmations,
    Object? compaction = _sentinel,
    Object? endOfAgent = _sentinel,
    Object? agentState = _sentinel,
    Object? rewindBeforeInvocationId = _sentinel,
    Object? route = _sentinel,
    Object? setModelResponse = _sentinel,
    List<UiWidget>? renderUiWidgets,
  }) {
    return EventActions(
      skipSummarization: identical(skipSummarization, _sentinel)
          ? this.skipSummarization
          : skipSummarization as bool?,
      stateDelta: stateDelta ?? Map<String, Object?>.from(this.stateDelta),
      artifactDelta: artifactDelta ?? Map<String, int>.from(this.artifactDelta),
      transferToAgent: identical(transferToAgent, _sentinel)
          ? this.transferToAgent
          : transferToAgent as String?,
      transferReason: identical(transferReason, _sentinel)
          ? this.transferReason
          : transferReason as String?,
      escalate: identical(escalate, _sentinel)
          ? this.escalate
          : escalate as bool?,
      requestedAuthConfigs:
          requestedAuthConfigs ??
          Map<String, Object>.from(this.requestedAuthConfigs),
      requestedToolConfirmations:
          requestedToolConfirmations ??
          Map<String, Object>.from(this.requestedToolConfirmations),
      compaction: identical(compaction, _sentinel)
          ? this.compaction
          : compaction as EventCompaction?,
      endOfAgent: identical(endOfAgent, _sentinel)
          ? this.endOfAgent
          : endOfAgent as bool?,
      agentState: identical(agentState, _sentinel)
          ? (this.agentState == null
                ? null
                : Map<String, Object?>.from(this.agentState!))
          : agentState as Map<String, Object?>?,
      rewindBeforeInvocationId: identical(rewindBeforeInvocationId, _sentinel)
          ? this.rewindBeforeInvocationId
          : rewindBeforeInvocationId as String?,
      route: identical(route, _sentinel) ? this.route : route,
      setModelResponse: identical(setModelResponse, _sentinel)
          ? this.setModelResponse
          : setModelResponse,
      renderUiWidgets:
          renderUiWidgets ??
          this.renderUiWidgets
              .map((UiWidget widget) => widget.copyWith())
              .toList(growable: false),
    );
  }

  /// Whether all action fields on this instance are unset / empty.
  bool get isEmpty =>
      skipSummarization == null &&
      stateDelta.isEmpty &&
      artifactDelta.isEmpty &&
      transferToAgent == null &&
      transferReason == null &&
      escalate == null &&
      requestedAuthConfigs.isEmpty &&
      requestedToolConfirmations.isEmpty &&
      compaction == null &&
      endOfAgent == null &&
      agentState == null &&
      rewindBeforeInvocationId == null &&
      route == null &&
      setModelResponse == null &&
      renderUiWidgets.isEmpty;

  /// Whether any action field on this instance is set / non-empty.
  bool get isNotEmpty => !isEmpty;
}

/// Serializes [actions] into a JSON-compatible map.
Map<String, Object?> eventActionsToJson(EventActions actions) {
  return <String, Object?>{
    if (actions.skipSummarization != null)
      'skipSummarization': actions.skipSummarization,
    'stateDelta': _coerceBytesMap(actions.stateDelta),
    'artifactDelta': Map<String, int>.from(actions.artifactDelta),
    if (actions.transferToAgent != null)
      'transferToAgent': actions.transferToAgent,
    if (actions.transferReason != null)
      'transferReason': actions.transferReason,
    if (actions.escalate != null) 'escalate': actions.escalate,
    if (actions.requestedAuthConfigs.isNotEmpty)
      'requestedAuthConfigs': _coerceBytesObjectMap(
        actions.requestedAuthConfigs,
      ),
    if (actions.requestedToolConfirmations.isNotEmpty)
      'requestedToolConfirmations': _coerceBytesObjectMap(
        actions.requestedToolConfirmations,
      ),
    if (actions.renderUiWidgets.isNotEmpty)
      'renderUiWidgets': actions.renderUiWidgets
          .map((UiWidget widget) => widget.toJson())
          .toList(growable: false),
    if (actions.compaction != null)
      'compaction': <String, Object?>{
        'startTimestamp': actions.compaction!.startTimestamp,
        'endTimestamp': actions.compaction!.endTimestamp,
        'compactedContent': _contentToJson(
          actions.compaction!.compactedContent,
        ),
      },
    if (actions.endOfAgent != null) 'endOfAgent': actions.endOfAgent,
    if (actions.agentState != null)
      'agentState': _coerceBytesMap(actions.agentState!),
    if (actions.rewindBeforeInvocationId != null)
      'rewindBeforeInvocationId': actions.rewindBeforeInvocationId,
    if (actions.route != null) 'route': _coerceBytesInValue(actions.route),
    if (actions.setModelResponse != null)
      'setModelResponse': _coerceBytesInValue(actions.setModelResponse),
  };
}

Map<String, Object> _coerceBytesObjectMap(Map<String, Object> source) {
  return <String, Object>{
    for (final MapEntry<String, Object> entry in source.entries)
      entry.key: _coerceBytesInValue(entry.value) ?? entry.value,
  };
}

Map<String, Object?> _coerceBytesMap(Map<String, Object?> source) {
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in source.entries)
      entry.key: _coerceBytesInValue(entry.value),
  };
}

Object? _coerceBytesInValue(Object? value) {
  if (value == null || value is bool || value is String) {
    return value;
  }
  if (value is num) {
    if (value is double && (value.isNaN || value.isInfinite)) {
      return null;
    }
    return value;
  }
  if (value is DateTime) {
    return value.toIso8601String();
  }
  if (value is Uri) {
    return value.toString();
  }
  if (value is Enum) {
    return value.name;
  }
  if (value is Uint8List) {
    try {
      return utf8.decode(value);
    } on FormatException {
      return base64.encode(value);
    }
  }
  if (value is AuthConfig) {
    return _coerceBytesInValue(value.toJson());
  }
  if (value is ToolConfirmation) {
    return _coerceBytesInValue(value.toJson());
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _coerceBytesInValue(entry.value),
    };
  }
  if (value is Iterable) {
    return value.map(_coerceBytesInValue).toList(growable: false);
  }
  try {
    final dynamic dyn = value;
    final Object? dumped = dyn.toJson();
    return _coerceBytesInValue(dumped);
  } catch (_) {
    // Ignore when the object does not expose toJson().
  }
  try {
    jsonEncode(value);
    return value;
  } catch (_) {
    return '$value';
  }
}

/// Deserializes [json] into [EventActions].
EventActions eventActionsFromJson(Map<String, Object?> json) {
  EventCompaction? compaction;
  final Map<String, Object?>? compactionMap = _castMap(json['compaction']);
  if (compactionMap != null) {
    final Map<String, Object?>? compactedContentMap = _castMap(
      compactionMap['compactedContent'] ?? compactionMap['compacted_content'],
    );
    if (compactedContentMap != null) {
      compaction = EventCompaction(
        startTimestamp: _asDouble(
          compactionMap['startTimestamp'] ?? compactionMap['start_timestamp'],
        ),
        endTimestamp: _asDouble(
          compactionMap['endTimestamp'] ?? compactionMap['end_timestamp'],
        ),
        compactedContent: _contentFromJson(compactedContentMap),
      );
    }
  }

  return EventActions(
    skipSummarization:
        (json['skipSummarization'] ?? json['skip_summarization']) as bool?,
    stateDelta:
        _castMap(json['stateDelta'] ?? json['state_delta']) ??
        <String, Object?>{},
    artifactDelta: _castIntMap(
      json['artifactDelta'] ?? json['artifact_delta'],
    ),
    transferToAgent:
        (json['transferToAgent'] ?? json['transfer_to_agent']) as String?,
    transferReason:
        (json['transferReason'] ?? json['transfer_reason']) as String?,
    escalate: json['escalate'] as bool?,
    requestedAuthConfigs: _castObjectMap(
      json['requestedAuthConfigs'] ?? json['requested_auth_configs'],
    ),
    requestedToolConfirmations: _castObjectMap(
      json['requestedToolConfirmations'] ??
          json['requested_tool_confirmations'],
    ),
    renderUiWidgets: _castObjectList(
      json['renderUiWidgets'] ?? json['render_ui_widgets'],
    ).map(_uiWidgetFromJson).toList(),
    compaction: compaction,
    endOfAgent: (json['endOfAgent'] ?? json['end_of_agent']) as bool?,
    agentState: _castMap(json['agentState'] ?? json['agent_state']),
    rewindBeforeInvocationId:
        (json['rewindBeforeInvocationId'] ??
                json['rewind_before_invocation_id'])
            as String?,
    route: json['route'],
    setModelResponse: json['setModelResponse'] ?? json['set_model_response'],
  );
}

Map<String, Object?> _contentToJson(Content content) {
  return <String, Object?>{
    if (content.role != null) 'role': content.role,
    'parts': content.parts.map(_partToJson).toList(growable: false),
  };
}

Content _contentFromJson(Map<String, Object?> json) {
  final List<Part> parts = <Part>[];
  final Object? rawParts = json['parts'];
  if (rawParts is List) {
    for (final Object? item in rawParts) {
      final Map<String, Object?>? partMap = _castMap(item);
      if (partMap != null) {
        parts.add(_partFromJson(partMap));
      }
    }
  }
  return Content(role: json['role'] as String?, parts: parts);
}

Map<String, Object?> _partToJson(Part part) {
  return <String, Object?>{
    if (part.text != null) 'text': part.text,
    'thought': part.thought,
    if (part.thoughtSignature != null)
      'thoughtSignature': List<int>.from(part.thoughtSignature!),
    if (part.functionCall != null)
      'functionCall': <String, Object?>{
        'name': part.functionCall!.name,
        'args': part.functionCall!.args,
        if (part.functionCall!.id != null) 'id': part.functionCall!.id,
        if (part.functionCall!.partialArgs != null)
          'partialArgs': part.functionCall!.partialArgs
              ?.map(
                (Map<String, Object?> value) =>
                    Map<String, Object?>.from(value),
              )
              .toList(growable: false),
        if (part.functionCall!.willContinue != null)
          'willContinue': part.functionCall!.willContinue,
      },
    if (part.functionResponse != null)
      'functionResponse': <String, Object?>{
        'name': part.functionResponse!.name,
        'response': part.functionResponse!.response,
        if (part.functionResponse!.id != null) 'id': part.functionResponse!.id,
      },
    if (part.inlineData != null)
      'inlineData': <String, Object?>{
        'mimeType': part.inlineData!.mimeType,
        'data': List<int>.from(part.inlineData!.data),
        if (part.inlineData!.displayName != null)
          'displayName': part.inlineData!.displayName,
      },
    if (part.fileData != null)
      'fileData': <String, Object?>{
        'fileUri': part.fileData!.fileUri,
        if (part.fileData!.mimeType != null)
          'mimeType': part.fileData!.mimeType,
        if (part.fileData!.displayName != null)
          'displayName': part.fileData!.displayName,
      },
    if (part.executableCode != null) 'executableCode': part.executableCode,
    if (part.codeExecutionResult != null)
      'codeExecutionResult': part.codeExecutionResult,
  };
}

Part _partFromJson(Map<String, Object?> json) {
  FunctionCall? functionCall;
  final Map<String, Object?>? functionCallMap = _castMap(json['functionCall']);
  if (functionCallMap != null) {
    functionCall = FunctionCall(
      name: '${functionCallMap['name'] ?? ''}',
      args: _castDynamicMap(functionCallMap['args']) ?? <String, dynamic>{},
      id: functionCallMap['id'] as String?,
      partialArgs: _castMapList(
        functionCallMap['partialArgs'] ?? functionCallMap['partial_args'],
      ),
      willContinue: _asNullableBool(
        functionCallMap['willContinue'] ?? functionCallMap['will_continue'],
      ),
    );
  }

  FunctionResponse? functionResponse;
  final Map<String, Object?>? functionResponseMap = _castMap(
    json['functionResponse'],
  );
  if (functionResponseMap != null) {
    functionResponse = FunctionResponse(
      name: '${functionResponseMap['name'] ?? ''}',
      response:
          _castDynamicMap(functionResponseMap['response']) ??
          <String, dynamic>{},
      id: functionResponseMap['id'] as String?,
    );
  }

  InlineData? inlineData;
  final Map<String, Object?>? inlineDataMap = _castMap(json['inlineData']);
  if (inlineDataMap != null) {
    inlineData = InlineData(
      mimeType: '${inlineDataMap['mimeType'] ?? ''}',
      data: _castIntList(inlineDataMap['data']),
      displayName: inlineDataMap['displayName'] as String?,
    );
  }

  FileData? fileData;
  final Map<String, Object?>? fileDataMap = _castMap(json['fileData']);
  if (fileDataMap != null) {
    fileData = FileData(
      fileUri: '${fileDataMap['fileUri'] ?? ''}',
      mimeType: fileDataMap['mimeType'] as String?,
      displayName: fileDataMap['displayName'] as String?,
    );
  }

  return Part(
    text: json['text'] as String?,
    thought: (json['thought'] as bool?) ?? false,
    thoughtSignature: _castNullableIntList(
      json['thoughtSignature'] ?? json['thought_signature'],
    ),
    functionCall: functionCall,
    functionResponse: functionResponse,
    inlineData: inlineData,
    fileData: fileData,
    executableCode: json['executableCode'],
    codeExecutionResult: json['codeExecutionResult'],
  );
}

UiWidget _uiWidgetFromJson(Object? value) {
  final Map<String, Object?>? json = _castMap(value);
  if (json == null) {
    return UiWidget(id: '', provider: '');
  }
  return UiWidget.fromJson(json);
}

Map<String, Object?>? _castMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return null;
}

Map<String, dynamic>? _castDynamicMap(Object? value) {
  if (value is Map<String, dynamic>) {
    return Map<String, dynamic>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return null;
}

Map<String, Object> _castObjectMap(Object? value) {
  if (value is Map<String, Object>) {
    return Map<String, Object>.from(value);
  }
  if (value is! Map) {
    return <String, Object>{};
  }
  final Map<String, Object> result = <String, Object>{};
  value.forEach((Object? key, Object? item) {
    if (item != null) {
      result['$key'] = item;
    }
  });
  return result;
}

Map<String, int> _castIntMap(Object? value) {
  if (value is Map<String, int>) {
    return Map<String, int>.from(value);
  }
  if (value is! Map) {
    return <String, int>{};
  }
  return value.map((Object? key, Object? item) {
    final int parsed = item is int ? item : int.tryParse('$item') ?? 0;
    return MapEntry('$key', parsed);
  });
}

List<Object?> _castObjectList(Object? value) {
  if (value is List<Object?>) {
    return List<Object?>.from(value);
  }
  if (value is List) {
    return List<Object?>.from(value);
  }
  return const <Object?>[];
}

List<Map<String, Object?>>? _castMapList(Object? value) {
  if (value is! List) {
    return null;
  }
  final List<Map<String, Object?>> result = <Map<String, Object?>>[];
  for (final Object? item in value) {
    final Map<String, Object?>? map = _castMap(item);
    if (map != null) {
      result.add(map);
    }
  }
  return result;
}

List<int> _castIntList(Object? value) {
  if (value is List<int>) {
    return List<int>.from(value);
  }
  if (value is String) {
    try {
      return base64.decode(value);
    } on FormatException {
      return utf8.encode(value);
    }
  }
  if (value is! List) {
    return const <int>[];
  }
  return value
      .map((Object? item) => item is int ? item : int.parse('$item'))
      .toList();
}

List<int>? _castNullableIntList(Object? value) {
  if (value == null) {
    return null;
  }
  return _castIntList(value);
}

double _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  return double.parse('${value ?? 0}');
}

bool? _asNullableBool(Object? value) {
  return value is bool ? value : null;
}

const Object _sentinel = Object();
