/// Session storage schema v0 models and conversion helpers.
library;

import 'dart:convert';
import 'dart:typed_data';

import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../events/ui_widget.dart';
import '../../platform/time.dart';
import '../../sessions/session.dart';
import '../../types/content.dart';
import 'shared.dart';

const Object _eventOutputSentinel = Object();

/// Session row model for schema v0.
class StorageSessionV0 {
  /// Creates a schema-v0 storage session.
  StorageSessionV0({
    required this.appName,
    required this.userId,
    required this.id,
    Map<String, Object?>? state,
    DateTime? createTime,
    DateTime? updateTime,
    List<StorageEventV0>? storageEvents,
  }) : state = state ?? <String, Object?>{},
       createTime = createTime ?? getUtcNow(),
       updateTime = updateTime ?? getUtcNow(),
       storageEvents = storageEvents ?? <StorageEventV0>[];

  /// Application name.
  final String appName;

  /// User ID.
  final String userId;

  /// Session ID.
  final String id;

  /// Session state snapshot.
  final Map<String, Object?> state;

  /// Session creation time.
  final DateTime createTime;

  /// Session update time.
  final DateTime updateTime;

  /// Stored events for this session.
  final List<StorageEventV0> storageEvents;

  /// Creates a schema-v0 storage session from JSON.
  factory StorageSessionV0.fromJson(Map<String, Object?> json) {
    final List<StorageEventV0> events = <StorageEventV0>[];
    final Object? rawEvents = json['storage_events'] ?? json['storageEvents'];
    if (rawEvents is List) {
      for (final Object? item in rawEvents) {
        if (item is Map<String, Object?>) {
          events.add(StorageEventV0.fromJson(item));
        } else if (item is Map) {
          events.add(
            StorageEventV0.fromJson(
              item.map((Object? key, Object? value) => MapEntry('$key', value)),
            ),
          );
        }
      }
    }

    return StorageSessionV0(
      appName: '${json['app_name'] ?? json['appName'] ?? ''}',
      userId: '${json['user_id'] ?? json['userId'] ?? ''}',
      id: '${json['id'] ?? ''}',
      state: _castMap(json['state']),
      createTime: _parseDateTime(json['create_time'] ?? json['createTime']),
      updateTime: _parseDateTime(json['update_time'] ?? json['updateTime']),
      storageEvents: events,
    );
  }

  /// Returns update timestamp in epoch seconds.
  double getUpdateTimestamp({bool isSqlite = false}) {
    return PreciseTimestamp.toSeconds(updateTime);
  }

  /// Converts this storage model into runtime [Session].
  Session toSession({
    Map<String, Object?>? stateOverride,
    List<Event>? events,
    bool isSqlite = false,
  }) {
    return Session(
      appName: appName,
      userId: userId,
      id: id,
      state: stateOverride ?? <String, Object?>{},
      events: events ?? <Event>[],
      lastUpdateTime: getUpdateTimestamp(isSqlite: isSqlite),
    );
  }

  /// Serializes this session row to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'app_name': appName,
      'user_id': userId,
      'id': id,
      'state': state,
      'create_time': createTime.toUtc().toIso8601String(),
      'update_time': updateTime.toUtc().toIso8601String(),
      'storage_events': storageEvents
          .map((StorageEventV0 event) => event.toJson())
          .toList(growable: false),
    };
  }
}

/// Event row model for schema v0.
class StorageEventV0 {
  /// Creates a schema-v0 storage event.
  StorageEventV0({
    required this.id,
    required this.appName,
    required this.userId,
    required this.sessionId,
    required this.invocationId,
    required this.author,
    EventActions? actions,
    NodeInfo? nodeInfo,
    Object? output = _eventOutputSentinel,
    this.longRunningToolIdsJson,
    this.branch,
    this.isolationScope,
    DateTime? timestamp,
    this.content,
    this.customMetadata,
    this.usageMetadata,
    this.cacheCreationTokenCount,
    this.citationMetadata,
    this.groundingMetadata,
    this.urlContextMetadata,
    this.partial,
    this.turnComplete,
    this.finishReason,
    this.errorCode,
    this.errorMessage,
    this.interrupted,
    this.inputTranscription,
    this.outputTranscription,
    this.modelVersion,
    this.avgLogprobs,
    this.logprobsResult,
    this.cacheMetadata,
    this.interactionId,
    this.environmentId,
    this.liveSessionId,
    this.liveSessionResumptionUpdate,
    this.goAway,
    this.voiceActivity,
    this.turnCompleteReason,
    this.interactionStatus,
    this.customFields,
  }) : actions = actions ?? EventActions(),
       nodeInfo = nodeInfo ?? NodeInfo(),
       output = identical(output, _eventOutputSentinel) ? null : output,
       hasOutput = !identical(output, _eventOutputSentinel),
       timestamp = timestamp ?? getUtcNow();

  /// Event ID.
  final String id;

  /// Application name.
  final String appName;

  /// User ID.
  final String userId;

  /// Session ID.
  final String sessionId;

  /// Invocation ID.
  final String invocationId;

  /// Author name.
  final String author;

  /// Event actions payload.
  final EventActions actions;

  /// Workflow node metadata payload.
  final NodeInfo nodeInfo;

  /// Generic workflow node output payload.
  final Object? output;

  /// Whether [output] was present in the stored event payload.
  final bool hasOutput;

  /// Serialized long-running tool IDs.
  final String? longRunningToolIdsJson;

  /// Branch identifier.
  final String? branch;

  /// Internal isolation scope identifier.
  final String? isolationScope;

  /// Event timestamp.
  final DateTime timestamp;

  /// Event content.
  final Content? content;

  /// Custom metadata.
  final Map<String, dynamic>? customMetadata;

  /// Usage metadata.
  final Object? usageMetadata;

  /// Number of tokens written into the prompt cache during this call.
  final int? cacheCreationTokenCount;

  /// Citation metadata.
  final Object? citationMetadata;

  /// Grounding metadata.
  final Object? groundingMetadata;

  /// URL context metadata.
  final Object? urlContextMetadata;

  /// Whether this event is a partial response.
  final bool? partial;

  /// Whether the model turn is complete.
  final bool? turnComplete;

  /// Finish reason.
  final String? finishReason;

  /// Error code.
  final String? errorCode;

  /// Error message.
  final String? errorMessage;

  /// Whether the turn was interrupted.
  final bool? interrupted;

  /// Input transcription payload.
  final Object? inputTranscription;

  /// Output transcription payload.
  final Object? outputTranscription;

  /// Model version.
  final String? modelVersion;

  /// Average log probabilities.
  final double? avgLogprobs;

  /// Logprobs payload.
  final Object? logprobsResult;

  /// Cache metadata.
  final Object? cacheMetadata;

  /// Interaction identifier.
  final String? interactionId;

  /// Environment identifier.
  final String? environmentId;

  /// Live session identifier.
  final String? liveSessionId;

  /// Live session resumption control payload.
  final Object? liveSessionResumptionUpdate;

  /// Live go-away control payload.
  final Object? goAway;

  /// Voice activity payload.
  final Object? voiceActivity;

  /// Turn completion reason.
  final String? turnCompleteReason;

  /// Interaction status.
  final String? interactionStatus;

  /// Extra custom fields.
  final Map<String, dynamic>? customFields;

  /// Creates a schema-v0 storage event from JSON.
  factory StorageEventV0.fromJson(Map<String, Object?> json) {
    return StorageEventV0(
      id: '${json['id'] ?? ''}',
      appName: '${json['app_name'] ?? json['appName'] ?? ''}',
      userId: '${json['user_id'] ?? json['userId'] ?? ''}',
      sessionId: '${json['session_id'] ?? json['sessionId'] ?? ''}',
      invocationId: '${json['invocation_id'] ?? json['invocationId'] ?? ''}',
      author: '${json['author'] ?? ''}',
      actions: _eventActionsFromJson(_castMap(json['actions'])),
      nodeInfo: eventNodeInfoFromJson(
        _castMap(json['node_info'] ?? json['nodeInfo']),
      ),
      output: json.containsKey('output')
          ? json['output']
          : _eventOutputSentinel,
      longRunningToolIdsJson:
          json['long_running_tool_ids_json']?.toString() ??
          json['longRunningToolIdsJson']?.toString(),
      branch: json['branch']?.toString(),
      isolationScope: (json['isolation_scope'] ?? json['isolationScope'])
          ?.toString(),
      timestamp: _parseDateTime(json['timestamp']),
      content: json['content'] is Map
          ? _contentFromJson(_castMap(json['content']))
          : null,
      customMetadata: _castDynamicMap(
        json['custom_metadata'] ?? json['customMetadata'],
      ),
      usageMetadata: json['usage_metadata'] ?? json['usageMetadata'],
      cacheCreationTokenCount: _asNullableInt(
        json['cache_creation_token_count'] ?? json['cacheCreationTokenCount'],
      ),
      citationMetadata: json['citation_metadata'] ?? json['citationMetadata'],
      groundingMetadata:
          json['grounding_metadata'] ?? json['groundingMetadata'],
      urlContextMetadata:
          json['url_context_metadata'] ?? json['urlContextMetadata'],
      partial: json['partial'] as bool?,
      turnComplete: (json['turn_complete'] ?? json['turnComplete']) as bool?,
      finishReason: (json['finish_reason'] ?? json['finishReason'])?.toString(),
      errorCode: (json['error_code'] ?? json['errorCode'])?.toString(),
      errorMessage: (json['error_message'] ?? json['errorMessage'])?.toString(),
      interrupted: json['interrupted'] as bool?,
      inputTranscription:
          json['input_transcription'] ?? json['inputTranscription'],
      outputTranscription:
          json['output_transcription'] ?? json['outputTranscription'],
      modelVersion: (json['model_version'] ?? json['modelVersion'])?.toString(),
      avgLogprobs: _asNullableDouble(
        json['avg_logprobs'] ?? json['avgLogprobs'],
      ),
      logprobsResult: json['logprobs_result'] ?? json['logprobsResult'],
      cacheMetadata: json['cache_metadata'] ?? json['cacheMetadata'],
      interactionId: (json['interaction_id'] ?? json['interactionId'])
          ?.toString(),
      environmentId: (json['environment_id'] ?? json['environmentId'])
          ?.toString(),
      liveSessionId: (json['live_session_id'] ?? json['liveSessionId'])
          ?.toString(),
      liveSessionResumptionUpdate:
          json['live_session_resumption_update'] ??
          json['liveSessionResumptionUpdate'],
      goAway: json['go_away'] ?? json['goAway'],
      voiceActivity: json['voice_activity'] ?? json['voiceActivity'],
      turnCompleteReason:
          (json['turn_complete_reason'] ?? json['turnCompleteReason'])
              ?.toString(),
      interactionStatus:
          (json['interaction_status'] ?? json['interactionStatus'])?.toString(),
      customFields: _castDynamicMap(
        json['custom_fields'] ?? json['customFields'],
      ),
    );
  }

  /// Creates a schema-v0 storage event from runtime [event].
  factory StorageEventV0.fromEvent({
    required Session session,
    required Event event,
  }) {
    return StorageEventV0(
      id: event.id,
      appName: session.appName,
      userId: session.userId,
      sessionId: session.id,
      invocationId: event.invocationId,
      author: event.author,
      actions: event.actions.copyWith(),
      nodeInfo: event.nodeInfo.copyWith(),
      output: event.hasOutput ? event.output : _eventOutputSentinel,
      longRunningToolIdsJson: event.longRunningToolIds == null
          ? null
          : '[${event.longRunningToolIds!.map((String v) => '"$v"').join(',')}]',
      branch: event.branch,
      isolationScope: event.isolationScope,
      timestamp: PreciseTimestamp.fromSeconds(event.timestamp),
      content: event.content?.copyWith(),
      customMetadata: event.customMetadata == null
          ? null
          : Map<String, dynamic>.from(event.customMetadata!),
      usageMetadata: event.usageMetadata,
      cacheCreationTokenCount: event.cacheCreationTokenCount,
      citationMetadata: event.citationMetadata,
      groundingMetadata: event.groundingMetadata,
      urlContextMetadata: event.urlContextMetadata,
      partial: event.partial,
      turnComplete: event.turnComplete,
      finishReason: event.finishReason,
      errorCode: event.errorCode,
      errorMessage: event.errorMessage,
      interrupted: event.interrupted,
      inputTranscription: event.inputTranscription,
      outputTranscription: event.outputTranscription,
      modelVersion: event.modelVersion,
      avgLogprobs: event.avgLogprobs,
      logprobsResult: event.logprobsResult,
      cacheMetadata: event.cacheMetadata,
      interactionId: event.interactionId,
      environmentId: event.environmentId,
      liveSessionId: event.liveSessionId,
      liveSessionResumptionUpdate: event.liveSessionResumptionUpdate,
      goAway: event.goAway,
      voiceActivity: event.voiceActivity?.toJson(),
      turnCompleteReason: event.turnCompleteReason,
      interactionStatus: event.interactionStatus,
      customFields: event.customFields.isEmpty
          ? null
          : Map<String, dynamic>.from(event.customFields),
    );
  }

  /// Returns long-running tool IDs parsed from serialized JSON.
  Set<String> get longRunningToolIds {
    final String? raw = longRunningToolIdsJson;
    if (raw == null || raw.isEmpty) {
      return <String>{};
    }
    final Object? decoded = DynamicJson.decode(raw);
    if (decoded is List) {
      return decoded.map((Object? item) => '$item').toSet();
    }
    return <String>{};
  }

  /// Converts this storage model into runtime [Event].
  Event toEvent() {
    final VoiceActivity? parsedVoiceActivity = voiceActivity is VoiceActivity
        ? voiceActivity as VoiceActivity
        : (voiceActivity is Map
              ? VoiceActivity.fromJson(
                  Map<String, dynamic>.from(voiceActivity as Map),
                )
              : null);
    final Event event = Event(
      id: id,
      invocationId: invocationId,
      author: author,
      branch: branch,
      isolationScope: isolationScope,
      actions: actions.copyWith(),
      nodeInfo: nodeInfo.copyWith(),
      timestamp: PreciseTimestamp.toSeconds(timestamp),
      longRunningToolIds: longRunningToolIds,
      partial: partial,
      turnComplete: turnComplete,
      finishReason: finishReason,
      errorCode: errorCode,
      errorMessage: errorMessage,
      interrupted: interrupted,
      customMetadata: customMetadata == null
          ? null
          : Map<String, dynamic>.from(customMetadata!),
      content: content?.copyWith(),
      usageMetadata: usageMetadata,
      cacheCreationTokenCount: cacheCreationTokenCount,
      citationMetadata: citationMetadata,
      groundingMetadata: groundingMetadata,
      urlContextMetadata: urlContextMetadata,
      inputTranscription: inputTranscription,
      outputTranscription: outputTranscription,
      modelVersion: modelVersion,
      avgLogprobs: avgLogprobs,
      logprobsResult: logprobsResult,
      cacheMetadata: cacheMetadata,
      interactionId: interactionId,
      environmentId: environmentId,
      liveSessionId: liveSessionId,
      liveSessionResumptionUpdate: liveSessionResumptionUpdate,
      goAway: goAway,
      voiceActivity: parsedVoiceActivity,
      turnCompleteReason: turnCompleteReason,
      interactionStatus: interactionStatus,
    );
    if (customFields != null && customFields!.isNotEmpty) {
      event.customFields.addAll(customFields!);
    }
    if (hasOutput) {
      event.output = output;
      event.hasOutput = true;
    }
    return event;
  }

  /// Serializes this event row to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'id': id,
      'app_name': appName,
      'user_id': userId,
      'session_id': sessionId,
      'invocation_id': invocationId,
      'author': author,
      'actions': _eventActionsToJson(actions),
      if (!nodeInfo.isEmpty)
        'node_info': eventNodeInfoToJson(nodeInfo, snakeCase: true),
      if (hasOutput)
        'output': output is Uint8List
            ? base64Url.encode(output as Uint8List)
            : output,
      if (longRunningToolIdsJson != null)
        'long_running_tool_ids_json': longRunningToolIdsJson,
      if (branch != null) 'branch': branch,
      if (isolationScope != null) 'isolation_scope': isolationScope,
      'timestamp': timestamp.toUtc().toIso8601String(),
      if (content != null) 'content': _contentToJson(content!),
      if (customMetadata != null) 'custom_metadata': customMetadata,
      if (usageMetadata != null) 'usage_metadata': usageMetadata,
      if (cacheCreationTokenCount != null)
        'cache_creation_token_count': cacheCreationTokenCount,
      if (citationMetadata != null) 'citation_metadata': citationMetadata,
      if (groundingMetadata != null) 'grounding_metadata': groundingMetadata,
      if (urlContextMetadata != null)
        'url_context_metadata': urlContextMetadata,
      if (partial != null) 'partial': partial,
      if (turnComplete != null) 'turn_complete': turnComplete,
      if (finishReason != null) 'finish_reason': finishReason,
      if (errorCode != null) 'error_code': errorCode,
      if (errorMessage != null) 'error_message': errorMessage,
      if (interrupted != null) 'interrupted': interrupted,
      if (inputTranscription != null) 'input_transcription': inputTranscription,
      if (outputTranscription != null)
        'output_transcription': outputTranscription,
      if (modelVersion != null) 'model_version': modelVersion,
      if (avgLogprobs != null) 'avg_logprobs': avgLogprobs,
      if (logprobsResult != null) 'logprobs_result': logprobsResult,
      if (cacheMetadata != null) 'cache_metadata': cacheMetadata,
      if (interactionId != null) 'interaction_id': interactionId,
      if (environmentId != null) 'environment_id': environmentId,
      if (liveSessionId != null) 'live_session_id': liveSessionId,
      if (liveSessionResumptionUpdate != null)
        'live_session_resumption_update': liveSessionResumptionUpdate,
      if (goAway != null) 'go_away': goAway,
      if (voiceActivity != null) 'voice_activity': voiceActivity,
      if (turnCompleteReason != null)
        'turn_complete_reason': turnCompleteReason,
      if (interactionStatus != null) 'interaction_status': interactionStatus,
      if (customFields != null) 'custom_fields': customFields,
    };
  }
}

/// Application-level state row model for schema v0.
class StorageAppStateV0 {
  /// Creates an application-state row.
  StorageAppStateV0({
    required this.appName,
    Map<String, Object?>? state,
    DateTime? updateTime,
  }) : state = state ?? <String, Object?>{},
       updateTime = updateTime ?? getUtcNow();

  /// App name that owns this persisted state row.
  final String appName;

  /// Persisted application state payload.
  final Map<String, Object?> state;

  /// Last update timestamp.
  final DateTime updateTime;

  /// Creates application-state row from JSON.
  factory StorageAppStateV0.fromJson(Map<String, Object?> json) {
    return StorageAppStateV0(
      appName: '${json['app_name'] ?? json['appName'] ?? ''}',
      state: _castMap(json['state']),
      updateTime: _parseDateTime(json['update_time'] ?? json['updateTime']),
    );
  }

  /// Serializes application-state row to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'app_name': appName,
      'state': state,
      'update_time': updateTime.toUtc().toIso8601String(),
    };
  }
}

/// User-level state row model for schema v0.
class StorageUserStateV0 {
  /// Creates a user-state row.
  StorageUserStateV0({
    required this.appName,
    required this.userId,
    Map<String, Object?>? state,
    DateTime? updateTime,
  }) : state = state ?? <String, Object?>{},
       updateTime = updateTime ?? getUtcNow();

  /// App name that owns this persisted state row.
  final String appName;

  /// User id for this persisted state row.
  final String userId;

  /// Persisted user state payload.
  final Map<String, Object?> state;

  /// Last update timestamp.
  final DateTime updateTime;

  /// Creates user-state row from JSON.
  factory StorageUserStateV0.fromJson(Map<String, Object?> json) {
    return StorageUserStateV0(
      appName: '${json['app_name'] ?? json['appName'] ?? ''}',
      userId: '${json['user_id'] ?? json['userId'] ?? ''}',
      state: _castMap(json['state']),
      updateTime: _parseDateTime(json['update_time'] ?? json['updateTime']),
    );
  }

  /// Serializes user-state row to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'app_name': appName,
      'user_id': userId,
      'state': state,
      'update_time': updateTime.toUtc().toIso8601String(),
    };
  }
}

EventActions _eventActionsFromJson(Map<String, Object?> json) {
  EventCompaction? compaction;
  if (json['compaction'] is Map) {
    final Map<String, Object?> compactionMap = _castMap(json['compaction']);
    compaction = EventCompaction(
      startTimestamp: _asDouble(compactionMap['startTimestamp']),
      endTimestamp: _asDouble(compactionMap['endTimestamp']),
      compactedContent: _contentFromJson(
        _castMap(compactionMap['compactedContent']),
      ),
    );
  }

  return EventActions(
    skipSummarization: json['skipSummarization'] as bool?,
    stateDelta: _castMap(json['stateDelta']),
    artifactDelta: _castIntMap(json['artifactDelta']),
    transferToAgent: json['transferToAgent'] as String?,
    escalate: json['escalate'] as bool?,
    requestedAuthConfigs: _castObjectMap(json['requestedAuthConfigs']),
    requestedToolConfirmations: _castObjectMap(
      json['requestedToolConfirmations'],
    ),
    compaction: compaction,
    endOfAgent: json['endOfAgent'] as bool?,
    agentState: _castMap(json['agentState']),
    rewindBeforeInvocationId: json['rewindBeforeInvocationId'] as String?,
    route: json['route'],
    renderUiWidgets: _parseUiWidgets(
      json['renderUiWidgets'] ?? json['render_ui_widgets'],
    ),
  );
}

List<UiWidget> _parseUiWidgets(Object? raw) {
  if (raw is! List) {
    return const <UiWidget>[];
  }
  final List<UiWidget> widgets = <UiWidget>[];
  for (final Object? item in raw) {
    if (item is Map) {
      widgets.add(UiWidget.fromJson(Map<String, Object?>.from(item)));
    }
  }
  return widgets;
}

Map<String, Object?> _eventActionsToJson(EventActions actions) {
  return <String, Object?>{
    if (actions.skipSummarization != null)
      'skipSummarization': actions.skipSummarization,
    'stateDelta': actions.stateDelta,
    'artifactDelta': actions.artifactDelta,
    if (actions.transferToAgent != null)
      'transferToAgent': actions.transferToAgent,
    if (actions.escalate != null) 'escalate': actions.escalate,
    if (actions.requestedAuthConfigs.isNotEmpty)
      'requestedAuthConfigs': actions.requestedAuthConfigs,
    if (actions.requestedToolConfirmations.isNotEmpty)
      'requestedToolConfirmations': actions.requestedToolConfirmations,
    if (actions.compaction != null)
      'compaction': <String, Object?>{
        'startTimestamp': actions.compaction!.startTimestamp,
        'endTimestamp': actions.compaction!.endTimestamp,
        'compactedContent': _contentToJson(
          actions.compaction!.compactedContent,
        ),
      },
    if (actions.endOfAgent != null) 'endOfAgent': actions.endOfAgent,
    if (actions.agentState != null) 'agentState': actions.agentState,
    if (actions.rewindBeforeInvocationId != null)
      'rewindBeforeInvocationId': actions.rewindBeforeInvocationId,
    if (actions.route != null) 'route': actions.route,
    if (actions.renderUiWidgets.isNotEmpty)
      'renderUiWidgets': actions.renderUiWidgets
          .map((UiWidget w) => w.toJson())
          .toList(),
  };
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
      if (item is Map<String, Object?>) {
        parts.add(_partFromJson(item));
      } else if (item is Map) {
        parts.add(
          _partFromJson(
            item.map((Object? key, Object? value) => MapEntry('$key', value)),
          ),
        );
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
        'data': part.inlineData!.data,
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
  if (json['functionCall'] is Map) {
    final Map<String, Object?> map = _castMap(json['functionCall']);
    functionCall = FunctionCall(
      name: '${map['name'] ?? ''}',
      args: _castDynamicMap(map['args']) ?? <String, dynamic>{},
      id: map['id'] as String?,
      partialArgs: _castMapList(map['partialArgs'] ?? map['partial_args']),
      willContinue: _asNullableBool(
        map['willContinue'] ?? map['will_continue'],
      ),
    );
  }

  FunctionResponse? functionResponse;
  if (json['functionResponse'] is Map) {
    final Map<String, Object?> map = _castMap(json['functionResponse']);
    functionResponse = FunctionResponse(
      name: '${map['name'] ?? ''}',
      response: _castDynamicMap(map['response']) ?? <String, dynamic>{},
      id: map['id'] as String?,
    );
  }

  InlineData? inlineData;
  if (json['inlineData'] is Map) {
    final Map<String, Object?> map = _castMap(json['inlineData']);
    inlineData = InlineData(
      mimeType: '${map['mimeType'] ?? ''}',
      data: _castIntList(map['data']),
      displayName: map['displayName'] as String?,
    );
  }

  FileData? fileData;
  if (json['fileData'] is Map) {
    final Map<String, Object?> map = _castMap(json['fileData']);
    fileData = FileData(
      fileUri: '${map['fileUri'] ?? ''}',
      mimeType: map['mimeType'] as String?,
      displayName: map['displayName'] as String?,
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

Map<String, Object?> _castMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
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
  if (value is Map) {
    final Map<String, Object> casted = <String, Object>{};
    value.forEach((Object? key, Object? item) {
      if (item != null) {
        casted['$key'] = item;
      }
    });
    return casted;
  }
  return <String, Object>{};
}

Map<String, int> _castIntMap(Object? value) {
  if (value is Map<String, int>) {
    return Map<String, int>.from(value);
  }
  if (value is Map) {
    final Map<String, int> casted = <String, int>{};
    value.forEach((Object? key, Object? item) {
      if (item is int) {
        casted['$key'] = item;
      } else if (item is num) {
        casted['$key'] = item.toInt();
      }
    });
    return casted;
  }
  return <String, int>{};
}

List<int> _castIntList(Object? value) {
  if (value is List<int>) {
    return List<int>.from(value);
  }
  if (value is List) {
    return value
        .whereType<num>()
        .map((num item) => item.toInt())
        .toList(growable: false);
  }
  return <int>[];
}

List<int>? _castNullableIntList(Object? value) {
  if (value == null) {
    return null;
  }
  final List<int> casted = _castIntList(value);
  if (casted.isEmpty) {
    return null;
  }
  return casted;
}

List<Map<String, Object?>>? _castMapList(Object? value) {
  if (value is! List) {
    return null;
  }
  final List<Map<String, Object?>> output = <Map<String, Object?>>[];
  for (final Object? item in value) {
    if (item is Map<String, Object?>) {
      output.add(Map<String, Object?>.from(item));
      continue;
    }
    if (item is Map) {
      output.add(
        item.map((Object? key, Object? entry) => MapEntry('$key', entry)),
      );
    }
  }
  if (output.isEmpty) {
    return null;
  }
  return output;
}

bool? _asNullableBool(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is String) {
    final String normalized = value.trim().toLowerCase();
    if (normalized == 'true' || normalized == '1') {
      return true;
    }
    if (normalized == 'false' || normalized == '0') {
      return false;
    }
  }
  if (value is num) {
    if (value == 1) {
      return true;
    }
    if (value == 0) {
      return false;
    }
  }
  return null;
}

DateTime _parseDateTime(Object? value) {
  if (value is DateTime) {
    return value.toUtc();
  }
  if (value is num) {
    return PreciseTimestamp.fromSeconds(value);
  }
  if (value is String) {
    final DateTime? parsed = DateTime.tryParse(value);
    if (parsed != null) {
      return parsed.toUtc();
    }
    final double? asDouble = double.tryParse(value);
    if (asDouble != null) {
      return PreciseTimestamp.fromSeconds(asDouble);
    }
  }
  return getUtcNow();
}

double _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value) ?? 0;
  }
  return 0;
}

double? _asNullableDouble(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

int? _asNullableInt(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}
