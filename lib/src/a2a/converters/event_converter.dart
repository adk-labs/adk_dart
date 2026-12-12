/// Converters between ADK events and A2A task/message events.
library;

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../agents/invocation_context.dart';
import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../events/internal_metadata.dart';
import '../../flows/llm_flows/functions.dart';
import '../../platform/uuid.dart';
import '../../types/content.dart';
import '../protocol.dart';
import 'file_uri_policy.dart';
import 'part_converter.dart';
import 'utils.dart';

/// Separator used when composing synthetic artifact IDs.
const String artifactIdSeparator = '-';

/// Default error message used for failed conversion states.
const String defaultErrorMessage = 'An error occurred during processing';

/// Synthetic function-call name used to resume non-ADK input-required events.
const String mockFunctionCallForRequiredUserInput =
    'mock_function_call_for_required_user_input';

/// Synthetic function-call name used to resume non-ADK auth-required events.
const String mockFunctionCallForRequiredUserAuth =
    'mock_function_call_for_required_user_auth';

/// Converter signature from ADK [Event] to A2A event batches.
typedef AdkEventToA2AEventsConverter =
    List<A2aEvent> Function(
      Event event,
      InvocationContext invocationContext,
      String? taskId,
      String? contextId,
      GenAIPartToA2APartConverter partConverter,
    );

Object? _toJsonSafeMetadataValue(Object? value) {
  if (value == null || value is bool || value is String) {
    return value;
  }
  if (value is num) {
    if (value is double && (value.isNaN || value.isInfinite)) {
      return null;
    }
    return value;
  }
  if (value is EventActions) {
    return eventActionsToJson(value);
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
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _toJsonSafeMetadataValue(entry.value),
    };
  }
  if (value is Iterable) {
    return value.map(_toJsonSafeMetadataValue).toList(growable: false);
  }
  try {
    final dynamic dyn = value;
    final Object? dumped = dyn.toJson();
    return _toJsonSafeMetadataValue(dumped);
  } catch (_) {
    // Fall back to string representation when toJson() is not defined.
  }
  return '$value';
}

Object _serializeMetadataValue(Object value) {
  return _toJsonSafeMetadataValue(value) ?? '';
}

Object? _parseAdkMetadataValue(Object? value) {
  if (value is! String) {
    return value;
  }
  try {
    return jsonDecode(value);
  } on FormatException {
    return value;
  }
}

const Set<String> _peerSettableActionFields = <String>{
  'escalate',
  'skip_summarization',
  'skipSummarization',
};

const Set<String> _stateDeltaActionFields = <String>{
  'state_delta',
  'stateDelta',
};

bool _hasNonEmptyPeerStateDelta(Map<String, Object?> parsedActions) {
  for (final String key in _stateDeltaActionFields) {
    final Object? value = parsedActions[key];
    if (value is Map && value.isNotEmpty) {
      return true;
    }
    if (value != null && value is! Map && value != false) {
      return true;
    }
  }
  return false;
}

EventActions _extractEventActions(Map<String, Object?>? metadata) {
  if (metadata == null || metadata.isEmpty) {
    return EventActions();
  }
  final Object? rawActions = metadata[getAdkMetadataKey('actions')];
  final Object? parsedActions = _parseAdkMetadataValue(rawActions);
  final Map<String, Object?>? actionMap = parsedActions is Map<String, Object?>
      ? Map<String, Object?>.from(parsedActions)
      : parsedActions is Map
      ? parsedActions.map(
          (Object? key, Object? value) =>
              MapEntry<String, Object?>('$key', value),
        )
      : null;
  if (actionMap == null) {
    return EventActions();
  }
  if (_hasNonEmptyPeerStateDelta(actionMap)) {
    developer.log(
      'Ignoring a session state delta from a remote A2A peer. Session state '
      'is local to each agent; return values needed by the caller as event '
      'content or task output instead.',
      name: 'adk_dart.a2a_event_converter',
    );
  }
  final Map<String, Object?> peerActions = <String, Object?>{
    for (final MapEntry<String, Object?> entry in actionMap.entries)
      if (_peerSettableActionFields.contains(entry.key)) entry.key: entry.value,
  };
  return eventActionsFromJson(peerActions);
}

Map<String, Object?> _mergeTopLevelMaps(
  Map<String, Object?> base,
  Map<String, Object?> update,
) {
  final Map<String, Object?> merged = <String, Object?>{...base};
  update.forEach((String key, Object? value) {
    if (merged[key] is Map && value is Map) {
      merged[key] = <String, Object?>{
        ...(merged[key] as Map).map(
          (Object? nestedKey, Object? nestedValue) =>
              MapEntry<String, Object?>('$nestedKey', nestedValue),
        ),
        ...value.map(
          (Object? nestedKey, Object? nestedValue) =>
              MapEntry<String, Object?>('$nestedKey', nestedValue),
        ),
      };
      return;
    }
    merged[key] = value;
  });
  return merged;
}

EventActions _mergeEventActions(EventActions base, EventActions update) {
  return eventActionsFromJson(
    _mergeTopLevelMaps(eventActionsToJson(base), eventActionsToJson(update)),
  );
}

Object? _extractUserInputPrompt(Part part) {
  if (part.text != null && part.text!.isNotEmpty) {
    if (isFileUriPlaceholder(part)) {
      return null;
    }
    return part.text!;
  }
  final InlineData? blob = part.inlineData;
  if (blob == null || blob.mimeType != a2aDataPartTextMimeType) {
    return null;
  }
  final String decodedText = utf8.decode(blob.data, allowMalformed: true);
  const String startTag = '<a2a_datapart_json>';
  const String endTag = '</a2a_datapart_json>';
  if (!decodedText.startsWith(startTag) || !decodedText.endsWith(endTag)) {
    return null;
  }
  final String rawJson = decodedText.substring(
    startTag.length,
    decodedText.length - endTag.length,
  );
  try {
    final Object? dataPart = jsonDecode(rawJson);
    if (dataPart is Map) {
      return dataPart['data'];
    }
  } on FormatException catch (e) {
    developer.log(
      'Failed to parse A2A data part JSON for HITL prompt: $e',
      name: 'adk_dart.a2a_event_converter',
    );
  }
  return null;
}

/// Replaces the last text or `<a2a_datapart_json>` part with a synthetic
/// long-running function call when a non-ADK A2A peer reports input/auth
/// required without an ADK tool id.
(List<Part>, Set<String>) createMockFunctionCallForRequiredUserInput(
  A2aTaskState state,
  List<Part> outputParts,
  Set<String> longRunningFunctionIds,
) {
  if (longRunningFunctionIds.isNotEmpty) {
    return (outputParts, longRunningFunctionIds);
  }

  final String functionName;
  final String argsKey;
  if (state == A2aTaskState.inputRequired) {
    functionName = mockFunctionCallForRequiredUserInput;
    argsKey = 'input_required';
  } else if (state == A2aTaskState.authRequired) {
    functionName = mockFunctionCallForRequiredUserAuth;
    argsKey = 'auth_required';
  } else {
    return (outputParts, longRunningFunctionIds);
  }

  for (int i = outputParts.length - 1; i >= 0; i -= 1) {
    final Object? prompt = _extractUserInputPrompt(outputParts[i]);
    if (prompt == null || (prompt is String && prompt.isEmpty)) {
      continue;
    }
    final String id = newUuid();
    final List<Part> updatedParts = List<Part>.from(outputParts);
    updatedParts[i] = Part.fromFunctionCall(
      name: functionName,
      id: id,
      args: <String, dynamic>{argsKey: prompt},
    );
    return (updatedParts, <String>{id});
  }
  return (outputParts, longRunningFunctionIds);
}

({
  Object? groundingMetadata,
  Object? usageMetadata,
  Object? citationMetadata,
  Map<String, dynamic>? customMetadata,
  String? errorCode,
})
_extractAllMetadataFields(Map<String, Object?>? metadata) {
  if (metadata == null || metadata.isEmpty) {
    return (
      groundingMetadata: null,
      usageMetadata: null,
      citationMetadata: null,
      customMetadata: null,
      errorCode: null,
    );
  }
  final Object? rawCustom = _parseAdkMetadataValue(
    metadata[getAdkMetadataKey('custom_metadata')],
  );
  Map<String, dynamic>? cleanCustom;
  if (rawCustom is Map) {
    final Map<String, Object?>? sanitized = withoutInternalMetadata(
      rawCustom.map(
        (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
      ),
    );
    cleanCustom = sanitized == null
        ? null
        : Map<String, dynamic>.from(sanitized);
  }
  final Object? rawErrorCode = _parseAdkMetadataValue(
    metadata[getAdkMetadataKey('error_code')],
  );
  String? errorCode = rawErrorCode is String ? rawErrorCode : null;
  if (errorCode == a2aClientErrorCode) {
    // A2A_CLIENT_ERROR describes a failure on the caller's own client hop, so a
    // peer must not propagate it through metadata; failed task boundaries map
    // it to a2aTaskFailedErrorCode via markA2aTaskFailedEvent.
    errorCode = null;
  }
  return (
    groundingMetadata: _parseAdkMetadataValue(
      metadata[getAdkMetadataKey('grounding_metadata')],
    ),
    usageMetadata: _parseAdkMetadataValue(
      metadata[getAdkMetadataKey('usage_metadata')],
    ),
    citationMetadata: _parseAdkMetadataValue(
      metadata[getAdkMetadataKey('citation_metadata')],
    ),
    customMetadata: cleanCustom,
    errorCode: errorCode,
  );
}

Map<String, Object?> _actionsToA2aMetadata(EventActions actions) {
  final Map<String, Object?> serialized = eventActionsToJson(actions);
  if (serialized.isEmpty) {
    return <String, Object?>{};
  }
  return <String, Object?>{getAdkMetadataKey('actions'): serialized};
}

Map<String, Object?> _getContextMetadata(
  Event event,
  InvocationContext invocationContext,
) {
  final Map<String, Object?> metadata = <String, Object?>{
    getAdkMetadataKey('app_name'): invocationContext.appName,
    getAdkMetadataKey('user_id'): invocationContext.userId,
    getAdkMetadataKey('session_id'): invocationContext.session.id,
    getAdkMetadataKey('invocation_id'): event.invocationId,
    getAdkMetadataKey('author'): event.author,
    getAdkMetadataKey('event_id'): event.id,
  };

  final Map<String, Object?> optional = <String, Object?>{
    'branch': event.branch,
    'custom_metadata': publicMetadata(event.customMetadata),
    'usage_metadata': event.usageMetadata,
    'citation_metadata': event.citationMetadata,
    'grounding_metadata': event.groundingMetadata,
    'error_code': event.errorCode,
    'actions': event.actions,
  };

  optional.forEach((String key, Object? value) {
    if (value != null) {
      metadata[getAdkMetadataKey(key)] = _serializeMetadataValue(value);
    }
  });

  return metadata;
}

/// Creates a stable artifact ID from app/session/file/version fields.
String createArtifactId(
  String appName,
  String userId,
  String sessionId,
  String filename,
  int version,
) {
  return <String>[
    appName,
    userId,
    sessionId,
    filename,
    '$version',
  ].join(artifactIdSeparator);
}

void _processLongRunningTool(A2aPart a2aPart, Event event) {
  final A2aDataPart? dataPart = a2aPart.dataPart;
  if (dataPart == null || event.longRunningToolIds == null) {
    return;
  }

  if (dataPart.metadata[getAdkMetadataKey(a2aDataPartMetadataTypeKey)] !=
      a2aDataPartMetadataTypeFunctionCall) {
    return;
  }

  final String? id = dataPart.data['id'] as String?;
  if (id == null || !event.longRunningToolIds!.contains(id)) {
    return;
  }

  dataPart.metadata[getAdkMetadataKey(a2aDataPartMetadataIsLongRunningKey)] =
      true;
}

/// Converts an [A2aTask] into an ADK [Event].
Event convertA2aTaskToEvent(
  A2aTask a2aTask, {
  String? author,
  InvocationContext? invocationContext,
  A2APartToGenAIPartConverter partConverter = convertA2aPartToGenaiPart,
}) {
  final String invocationId =
      invocationContext?.invocationId ?? 'a2a_invocation_${newUuid()}';
  final List<Part> outputParts = <Part>[];
  final Set<String> longRunningToolIds = <String>{};
  EventActions actions = _extractEventActions(a2aTask.metadata);

  if (a2aTask.artifacts.isNotEmpty) {
    for (final A2aArtifact artifact in a2aTask.artifacts) {
      actions = _mergeEventActions(
        actions,
        _extractEventActions(artifact.metadata),
      );
      final A2aMessage artifactMessage = A2aMessage(
        messageId: '',
        role: A2aRole.agent,
        parts: List<A2aPart>.from(artifact.parts),
      );
      final Event converted = convertA2aMessageToEvent(
        artifactMessage,
        author: author,
        invocationContext: invocationContext,
        partConverter: partConverter,
      );
      outputParts.addAll(converted.content?.parts ?? const <Part>[]);
      longRunningToolIds.addAll(
        converted.longRunningToolIds ?? const <String>{},
      );
      actions = _mergeEventActions(actions, converted.actions);
    }
  }

  if (a2aTask.status.message != null &&
      a2aTask.status.message!.parts.isNotEmpty) {
    final Event converted = convertA2aMessageToEvent(
      a2aTask.status.message!,
      author: author,
      invocationContext: invocationContext,
      partConverter: partConverter,
    );
    outputParts.addAll(converted.content?.parts ?? const <Part>[]);
    longRunningToolIds.addAll(converted.longRunningToolIds ?? const <String>{});
    actions = _mergeEventActions(actions, converted.actions);
  } else if (outputParts.isEmpty) {
    final Iterable<A2aMessage> agentHistory = a2aTask.history.where(
      (A2aMessage m) => m.role == A2aRole.agent,
    );
    if (agentHistory.isNotEmpty) {
      final Event converted = convertA2aMessageToEvent(
        agentHistory.last,
        author: author,
        invocationContext: invocationContext,
        partConverter: partConverter,
      );
      outputParts.addAll(converted.content?.parts ?? const <Part>[]);
      longRunningToolIds.addAll(
        converted.longRunningToolIds ?? const <String>{},
      );
      actions = _mergeEventActions(actions, converted.actions);
    }
  }

  final (
    List<Part> processedParts,
    Set<String> processedLongRunningIds,
  ) = createMockFunctionCallForRequiredUserInput(
    a2aTask.status.state,
    outputParts,
    longRunningToolIds,
  );

  if ((a2aTask.status.state == A2aTaskState.completed ||
          a2aTask.status.state == A2aTaskState.failed ||
          a2aTask.status.state == A2aTaskState.canceled) &&
      processedParts.isNotEmpty) {
    actions.skipSummarization = true;
  }

  final extractedMeta = _extractAllMetadataFields(a2aTask.metadata);
  final String contentRole =
      a2aTask.status.message?.role == A2aRole.user ? 'user' : 'model';

  final Event event = Event(
    invocationId: invocationId,
    author: author ?? 'a2a_agent',
    branch: invocationContext?.branch,
    actions: actions,
    longRunningToolIds: processedLongRunningIds.isEmpty
        ? null
        : processedLongRunningIds,
    content: processedParts.isEmpty
        ? null
        : Content(role: contentRole, parts: processedParts),
    groundingMetadata: extractedMeta.groundingMetadata,
    usageMetadata: extractedMeta.usageMetadata,
    citationMetadata: extractedMeta.citationMetadata,
    customMetadata: extractedMeta.customMetadata,
    errorCode: extractedMeta.errorCode,
  );
  if (isFailedStatus(a2aTask.status)) {
    return markA2aTaskFailedEvent(event);
  }
  return event;
}

String _extractTextFromEvent(Event event) {
  final Content? content = event.content;
  if (content == null || content.parts.isEmpty) {
    return '';
  }
  return content.parts
      .where((Part part) => part.text != null && part.text!.isNotEmpty)
      .map((Part part) => part.text!)
      .join('\n');
}

/// Marks [event] with [a2aTaskFailedErrorCode] and a fallback error message
/// when a remote A2A task or status update is in a failed state.
Event markA2aTaskFailedEvent(Event event) {
  final bool shouldRemapCode =
      event.errorCode == null || event.errorCode == a2aClientErrorCode;
  if (!shouldRemapCode && event.errorMessage != null) {
    return event;
  }
  final String text = _extractTextFromEvent(event);
  return event.copyWith(
    errorCode: shouldRemapCode ? a2aTaskFailedErrorCode : event.errorCode,
    errorMessage:
        event.errorMessage ??
        (text.isNotEmpty ? text : a2aTaskFailedErrorMessage),
  );
}

/// Converts an [A2aMessage] into an ADK [Event].
Event convertA2aMessageToEvent(
  A2aMessage a2aMessage, {
  String? author,
  InvocationContext? invocationContext,
  A2APartToGenAIPartConverter partConverter = convertA2aPartToGenaiPart,
}) {
  final String invocationId =
      invocationContext?.invocationId ?? 'a2a_invocation_${newUuid()}';
  final EventActions actions = _extractEventActions(a2aMessage.metadata);
  final extractedMeta = _extractAllMetadataFields(a2aMessage.metadata);
  final String contentRole =
      a2aMessage.role == A2aRole.user ? 'user' : 'model';

  if (a2aMessage.parts.isEmpty) {
    return Event(
      invocationId: invocationId,
      author: author ?? 'a2a_agent',
      branch: invocationContext?.branch,
      actions: actions,
      content: Content(role: contentRole, parts: <Part>[]),
      groundingMetadata: extractedMeta.groundingMetadata,
      usageMetadata: extractedMeta.usageMetadata,
      citationMetadata: extractedMeta.citationMetadata,
      customMetadata: extractedMeta.customMetadata,
      errorCode: extractedMeta.errorCode,
    );
  }

  final List<Part> outputParts = <Part>[];
  final Set<String> longRunningToolIds = <String>{};

  for (final A2aPart a2aPart in a2aMessage.parts) {
    try {
      final Object? converted = partConverter(a2aPart);
      final List<Part> parts = <Part>[];

      if (converted is Part) {
        parts.add(converted);
      } else if (converted is List<Part>) {
        parts.addAll(converted);
      }

      if (parts.isEmpty) {
        developer.log(
          'Skipping an A2A part with no GenAI equivalent',
          name: 'adk_dart.a2a_event_converter',
        );
        continue;
      }

      for (final Part part in parts) {
        if (a2aPart.root.metadata[getAdkMetadataKey(
                  a2aDataPartMetadataIsLongRunningKey,
                )] ==
                true &&
            part.functionCall?.id != null) {
          longRunningToolIds.add(part.functionCall!.id!);
        }
        outputParts.add(part);
      }
    } on DisallowedFileUriError {
      continue;
    } catch (error) {
      developer.log(
        'Failed to convert A2A part: $error',
        name: 'adk_dart.a2a_event_converter',
      );
      continue;
    }
  }

  return Event(
    invocationId: invocationId,
    author: author ?? 'a2a_agent',
    branch: invocationContext?.branch,
    actions: actions,
    longRunningToolIds: longRunningToolIds.isEmpty ? null : longRunningToolIds,
    content: Content(role: contentRole, parts: outputParts),
    groundingMetadata: extractedMeta.groundingMetadata,
    usageMetadata: extractedMeta.usageMetadata,
    citationMetadata: extractedMeta.citationMetadata,
    customMetadata: extractedMeta.customMetadata,
    errorCode: extractedMeta.errorCode,
  );
}

/// Converts an [A2aTaskStatusUpdateEvent] into an ADK [Event].
Event convertA2aStatusUpdateToEvent(
  A2aTaskStatusUpdateEvent a2aStatusUpdate, {
  String? author,
  InvocationContext? invocationContext,
  A2APartToGenAIPartConverter partConverter = convertA2aPartToGenaiPart,
}) {
  final A2aMessage? message = a2aStatusUpdate.status.message;
  final Event converted = message == null
      ? Event(
          invocationId:
              invocationContext?.invocationId ?? 'a2a_invocation_${newUuid()}',
          author: author ?? 'a2a_agent',
          branch: invocationContext?.branch,
        )
      : convertA2aMessageToEvent(
          message,
          author: author,
          invocationContext: invocationContext,
          partConverter: partConverter,
        );
  final (
    List<Part> processedParts,
    Set<String> processedLongRunningIds,
  ) = createMockFunctionCallForRequiredUserInput(
    a2aStatusUpdate.status.state,
    List<Part>.from(converted.content?.parts ?? const <Part>[]),
    Set<String>.from(converted.longRunningToolIds ?? const <String>{}),
  );
  final Content? processedContent = converted.content?.copyWith(
    parts: processedParts,
  );

  final extractedMeta = _extractAllMetadataFields(a2aStatusUpdate.metadata);

  final Event updated = converted.copyWith(
    actions: _mergeEventActions(
      _extractEventActions(a2aStatusUpdate.metadata),
      converted.actions,
    ),
    longRunningToolIds: processedLongRunningIds.isEmpty
        ? null
        : processedLongRunningIds,
    content: processedContent,
    groundingMetadata:
        extractedMeta.groundingMetadata ?? converted.groundingMetadata,
    usageMetadata: extractedMeta.usageMetadata ?? converted.usageMetadata,
    citationMetadata:
        extractedMeta.citationMetadata ?? converted.citationMetadata,
    customMetadata: extractedMeta.customMetadata ?? converted.customMetadata,
    errorCode: extractedMeta.errorCode ?? converted.errorCode,
  );
  if (isFailedStatus(a2aStatusUpdate.status)) {
    return markA2aTaskFailedEvent(updated);
  }
  return updated;
}

/// Returns the deterministic UUIDv5 event ID shared by all chunks of an A2A
/// artifact update within [invocationContext], or `null` when unavailable.
String? artifactEventId(
  String artifactId,
  InvocationContext? invocationContext,
) {
  if (artifactId.isEmpty || invocationContext == null) {
    return null;
  }
  // Standard RFC 4122 URL namespace UUID: 6ba7b811-9dad-11d1-80b4-00c04fd430c8
  const List<int> urlNamespaceBytes = <int>[
    0x6b,
    0xa7,
    0xb8,
    0x11,
    0x9d,
    0xad,
    0x11,
    0xd1,
    0x80,
    0xb4,
    0x00,
    0xc0,
    0x4f,
    0xd4,
    0x30,
    0xc8,
  ];
  final String invocationId = invocationContext.invocationId;
  final String key = '$invocationId:$artifactId';
  final List<int> input = <int>[...urlNamespaceBytes, ...utf8.encode(key)];
  final Uint8List digest = Uint8List.fromList(sha1.convert(input).bytes);
  digest[6] = (digest[6] & 0x0f) | 0x50; // version 5
  digest[8] = (digest[8] & 0x3f) | 0x80; // RFC 4122 variant
  String hexByte(int b) => b.toRadixString(16).padLeft(2, '0');
  return '${hexByte(digest[0])}${hexByte(digest[1])}${hexByte(digest[2])}${hexByte(digest[3])}-'
      '${hexByte(digest[4])}${hexByte(digest[5])}-'
      '${hexByte(digest[6])}${hexByte(digest[7])}-'
      '${hexByte(digest[8])}${hexByte(digest[9])}-'
      '${hexByte(digest[10])}${hexByte(digest[11])}${hexByte(digest[12])}'
      '${hexByte(digest[13])}${hexByte(digest[14])}${hexByte(digest[15])}';
}

/// Converts an [A2aTaskArtifactUpdateEvent] into an ADK [Event].
Event convertA2aArtifactUpdateToEvent(
  A2aTaskArtifactUpdateEvent a2aArtifactUpdate, {
  String? author,
  InvocationContext? invocationContext,
  A2APartToGenAIPartConverter partConverter = convertA2aPartToGenaiPart,
}) {
  final Event converted = convertA2aMessageToEvent(
    A2aMessage(
      messageId: '',
      role: A2aRole.agent,
      parts: List<A2aPart>.from(a2aArtifactUpdate.artifact.parts),
      metadata: Map<String, Object?>.from(a2aArtifactUpdate.artifact.metadata),
    ),
    author: author,
    invocationContext: invocationContext,
    partConverter: partConverter,
  );
  final String? eventId = artifactEventId(
    a2aArtifactUpdate.artifact.artifactId,
    invocationContext,
  );
  return converted.copyWith(
    id: eventId ?? converted.id,
    partial: !a2aArtifactUpdate.lastChunk,
  );
}

/// Converts an ADK [Event] into an [A2aMessage], when possible.
A2aMessage? convertEventToA2aMessage(
  Event event, {
  InvocationContext? invocationContext,
  A2aRole? role,
  GenAIPartToA2APartConverter partConverter = convertGenaiPartToA2aPart,
}) {
  final Content? content = event.content;
  if (content == null || content.parts.isEmpty) {
    return null;
  }

  final A2aRole resolvedRole =
      role ?? (content.role == 'user' ? A2aRole.user : A2aRole.agent);

  final List<A2aPart> outputParts = <A2aPart>[];
  for (final Part part in content.parts) {
    final Object? converted = partConverter(part);
    if (converted is A2aPart) {
      outputParts.add(converted);
      _processLongRunningTool(converted, event);
      continue;
    }

    if (converted is List<A2aPart>) {
      for (final A2aPart p in converted) {
        outputParts.add(p);
        _processLongRunningTool(p, event);
      }
    }
  }

  if (outputParts.isEmpty) {
    return null;
  }

  return A2aMessage(
    messageId: 'a2a_msg_${newUuid()}',
    role: resolvedRole,
    parts: outputParts,
    metadata: _actionsToA2aMetadata(event.actions),
  );
}

A2aTaskStatusUpdateEvent _createErrorStatusEvent(
  Event event,
  InvocationContext invocationContext,
  String? taskId,
  String? contextId,
) {
  final String message = event.errorMessage ?? defaultErrorMessage;
  final Map<String, Object?> metadata = _getContextMetadata(
    event,
    invocationContext,
  );

  if (event.errorCode != null) {
    metadata[getAdkMetadataKey('error_code')] = event.errorCode;
  }

  return A2aTaskStatusUpdateEvent(
    taskId: taskId,
    contextId: contextId,
    metadata: metadata,
    status: A2aTaskStatus(
      state: A2aTaskState.failed,
      message: A2aMessage(
        messageId: 'a2a_err_${newUuid()}',
        role: A2aRole.agent,
        parts: <A2aPart>[A2aPart.text(message)],
        metadata: event.errorCode == null
            ? <String, Object?>{}
            : <String, Object?>{
                getAdkMetadataKey('error_code'): event.errorCode,
              },
      ),
    ),
    finalEvent: false,
  );
}

A2aTaskStatusUpdateEvent _createStatusUpdateEvent(
  A2aMessage message,
  InvocationContext invocationContext,
  Event event,
  String? taskId,
  String? contextId,
) {
  A2aTaskState state = A2aTaskState.working;

  for (final A2aPart part in message.parts) {
    final A2aDataPart? dataPart = part.dataPart;
    if (dataPart == null) {
      continue;
    }
    final Object? type =
        dataPart.metadata[getAdkMetadataKey(a2aDataPartMetadataTypeKey)];
    final bool isLongRunning =
        dataPart.metadata[getAdkMetadataKey(
          a2aDataPartMetadataIsLongRunningKey,
        )] ==
        true;

    if (type == a2aDataPartMetadataTypeFunctionCall && isLongRunning) {
      if (dataPart.data['name'] == requestEucFunctionCallName) {
        state = A2aTaskState.authRequired;
        break;
      }
      state = A2aTaskState.inputRequired;
    }
  }

  return A2aTaskStatusUpdateEvent(
    taskId: taskId,
    contextId: contextId,
    status: A2aTaskStatus(state: state, message: message),
    metadata: _getContextMetadata(event, invocationContext),
    finalEvent: false,
  );
}

bool _hasSessionDelta(Event event) {
  return event.actions.stateDelta.isNotEmpty ||
      event.actions.artifactDelta.isNotEmpty;
}

/// Converts an ADK [Event] into one or more A2A events.
List<A2aEvent> convertEventToA2aEvents(
  Event event,
  InvocationContext invocationContext, {
  String? taskId,
  String? contextId,
  GenAIPartToA2APartConverter partConverter = convertGenaiPartToA2aPart,
}) {
  final List<A2aEvent> events = <A2aEvent>[];

  if (event.errorCode != null) {
    events.add(
      _createErrorStatusEvent(event, invocationContext, taskId, contextId),
    );
  }

  final A2aMessage? message = convertEventToA2aMessage(
    event,
    invocationContext: invocationContext,
    partConverter: partConverter,
  );
  if (message != null) {
    events.add(
      _createStatusUpdateEvent(
        message,
        invocationContext,
        event,
        taskId,
        contextId,
      ),
    );
  } else if (events.isEmpty && _hasSessionDelta(event)) {
    events.add(
      A2aTaskStatusUpdateEvent(
        taskId: taskId,
        contextId: contextId,
        status: A2aTaskStatus(state: A2aTaskState.working),
        metadata: _getContextMetadata(event, invocationContext),
        finalEvent: false,
      ),
    );
  }

  return events;
}
