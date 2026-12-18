/// In-memory implementation of the session service contract.
library;

import 'dart:typed_data';

import '../errors/already_exists_error.dart';
import '../errors/session_not_found_error.dart';
import '../events/event.dart';
import '../events/event_actions.dart';
import '../events/ui_widget.dart';
import '../features/_feature_registry.dart';
import '../platform/time.dart';
import '../types/content.dart';
import '../types/id.dart';
import 'base_session_service.dart';
import 'session.dart';
import 'session_util.dart';
import 'state.dart';

/// Session service backed by process-local maps.
///
/// ```dart
/// final sessionService = InMemorySessionService();
/// final session = await sessionService.createSession(
///   appName: 'my_app',
///   userId: 'user_1',
///   state: {'counter': 0},
/// );
/// ```
class InMemorySessionService extends BaseSessionService {
  /// Creates an in-memory session service.
  InMemorySessionService();

  final Map<String, Map<String, Map<String, Session>>> _sessions =
      <String, Map<String, Map<String, Session>>>{};

  final Map<String, Map<String, Object?>> _appState =
      <String, Map<String, Object?>>{};

  final Map<String, Map<String, Map<String, Object?>>> _userState =
      <String, Map<String, Map<String, Object?>>>{};

  /// Stored session map keyed by `appName -> userId -> sessionId`.
  Map<String, Map<String, Map<String, Session>>> get sessions => _sessions;

  /// Stored application-scoped state map keyed by `appName`.
  Map<String, Map<String, Object?>> get appState => _appState;

  /// Stored user-scoped state map keyed by `appName -> userId`.
  Map<String, Map<String, Map<String, Object?>>> get userState => _userState;

  @override
  Future<Session> createSession({
    required String appName,
    required String userId,
    Map<String, Object?>? state,
    String? sessionId,
  }) async {
    final String? trimmedSessionId =
        (sessionId != null && sessionId.trim().isNotEmpty)
        ? sessionId.trim()
        : null;
    if (trimmedSessionId != null &&
        _sessions[appName]?[userId]?[trimmedSessionId] != null) {
      throw AlreadyExistsError(
        'Session with id $trimmedSessionId already exists.',
      );
    }

    final SessionStateDelta deltas = extractStateDelta(state);

    if (deltas.app.isNotEmpty) {
      _appState
          .putIfAbsent(appName, () => <String, Object?>{})
          .addAll(_deepCopyStateMap(deltas.app));
    }

    if (deltas.user.isNotEmpty) {
      _userState
          .putIfAbsent(appName, () => <String, Map<String, Object?>>{})
          .putIfAbsent(userId, () => <String, Object?>{})
          .addAll(_deepCopyStateMap(deltas.user));
    }

    final String resolvedSessionId =
        trimmedSessionId ?? newAdkId(prefix: 'session_');

    final Session session = Session(
      id: resolvedSessionId,
      appName: appName,
      userId: userId,
      state: _deepCopyStateMap(deltas.session),
      lastUpdateTime: getTime(),
    );

    _sessions
            .putIfAbsent(appName, () => <String, Map<String, Session>>{})
            .putIfAbsent(userId, () => <String, Session>{})[resolvedSessionId] =
        session;

    return _mergeState(
      appName: appName,
      userId: userId,
      session: session.copyWith(),
    );
  }

  @override
  Future<Session?> getSession({
    required String appName,
    required String userId,
    required String sessionId,
    GetSessionConfig? config,
  }) async {
    final String trimmedSessionId = sessionId.trim();
    final Session? session = _sessions[appName]?[userId]?[trimmedSessionId];
    if (session == null) {
      return null;
    }

    final bool lightCopy = isFeatureEnabled(
      FeatureName.inMemorySessionServiceLightCopy,
    );

    if (config == null) {
      if (lightCopy) {
        final Session shallow = Session(
          id: session.id,
          appName: session.appName,
          userId: session.userId,
          state: _deepCopyStateMap(session.state),
          events: List<Event>.from(session.events),
          lastUpdateTime: session.lastUpdateTime,
          storageUpdateMarker: session.storageUpdateMarker,
        );
        return _mergeState(appName: appName, userId: userId, session: shallow);
      }
      return _mergeState(
        appName: appName,
        userId: userId,
        session: session.copyWith(),
      );
    }

    List<Event> events = session.events;
    if (config.afterTimestamp != null) {
      events = events
          .where((Event event) => event.timestamp >= config.afterTimestamp!)
          .toList();
    }

    if (config.numRecentEvents != null && config.numRecentEvents! == 0) {
      events = <Event>[];
    } else if (config.numRecentEvents != null && config.numRecentEvents! > 0) {
      final int count = config.numRecentEvents!;
      if (events.length > count) {
        events = events.sublist(events.length - count);
      }
    }

    final Session copied = lightCopy
        ? Session(
            id: session.id,
            appName: session.appName,
            userId: session.userId,
            state: _deepCopyStateMap(session.state),
            events: List<Event>.from(events),
            lastUpdateTime: session.lastUpdateTime,
            storageUpdateMarker: session.storageUpdateMarker,
          )
        : session.copyWith(
            events: events.map((Event event) => event.copyWith()).toList(),
          );
    return _mergeState(appName: appName, userId: userId, session: copied);
  }

  @override
  Future<ListSessionsResponse> listSessions({
    required String appName,
    String? userId,
  }) async {
    final Map<String, Map<String, Session>>? appSessions = _sessions[appName];
    if (appSessions == null) {
      return ListSessionsResponse();
    }

    final List<Session> sessions = <Session>[];

    if (userId == null) {
      for (final MapEntry<String, Map<String, Session>> userEntry
          in appSessions.entries) {
        for (final Session session in userEntry.value.values) {
          final Session copied = session.copyWith(events: <Event>[]);
          sessions.add(
            _mergeState(
              appName: appName,
              userId: userEntry.key,
              session: copied,
            ),
          );
        }
      }
    } else {
      final Map<String, Session>? userSessions = appSessions[userId];
      if (userSessions == null) {
        return ListSessionsResponse();
      }

      for (final Session session in userSessions.values) {
        final Session copied = session.copyWith(events: <Event>[]);
        sessions.add(
          _mergeState(appName: appName, userId: userId, session: copied),
        );
      }
    }

    sessions.sort((Session a, Session b) {
      final int timeCmp = a.lastUpdateTime.compareTo(b.lastUpdateTime);
      if (timeCmp != 0) {
        return timeCmp;
      }
      final int userCmp = a.userId.compareTo(b.userId);
      if (userCmp != 0) {
        return userCmp;
      }
      return a.id.compareTo(b.id);
    });

    return ListSessionsResponse(sessions: sessions);
  }

  @override
  Future<void> deleteSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    final String trimmedSessionId = sessionId.trim();
    final Map<String, Map<String, Session>>? appSessions = _sessions[appName];
    if (appSessions == null) {
      return;
    }
    final Map<String, Session>? userSessions = appSessions[userId];
    if (userSessions == null || !userSessions.containsKey(trimmedSessionId)) {
      return;
    }
    userSessions.remove(trimmedSessionId);
    if (userSessions.isEmpty) {
      appSessions.remove(userId);
    }
    if (appSessions.isEmpty) {
      _sessions.remove(appName);
    }
  }

  @override
  Future<Map<String, Object?>> getUserState({
    required String appName,
    required String userId,
  }) async {
    return _deepCopyStateMap(
      _userState[appName]?[userId] ?? <String, Object?>{},
    );
  }

  @override
  Future<Event> appendEvent({
    required Session session,
    required Event event,
  }) async {
    if (event.partial == true) {
      return event;
    }

    final Session? stored =
        _sessions[session.appName]?[session.userId]?[session.id];
    if (stored == null) {
      throw SessionNotFoundError('Session with id ${session.id} not found.');
    }

    _StoredEventIds? storedIds;
    if (isFeatureEnabled(FeatureName.inMemorySessionServiceEventIdIndex)) {
      storedIds = _storedEventIdsFor(stored);
    } else if (_cachedEventIds(stored)?.events != null) {
      // Drop the index when the flag is off so toggling it back on cannot
      // read IDs missing events appended while the index was bypassed.
      _storedEventIdsBySession[stored] = null;
    }

    if (storedIds == null || storedIds.ids.contains(event.id)) {
      Event? persistedCandidate;
      for (final Event existing in stored.events) {
        if (existing.id == event.id) {
          persistedCandidate ??= eventForPersistence(event);
          if (_eventsEqual(existing, event) ||
              _eventsEqual(existing, persistedCandidate)) {
            return event;
          }
        }
      }
    }

    final Event appended = await super.appendEvent(
      session: session,
      event: event,
    );
    session.lastUpdateTime = appended.timestamp;

    final Event storedCopy = appended.copyWith(
      actions: appended.actions.copyWith(
        stateDelta: _deepCopyStateMap(appended.actions.stateDelta),
      ),
    );
    if (identical(stored, session)) {
      stored.events[stored.events.length - 1] = storedCopy;
    } else {
      stored.events.add(storedCopy);
      stored.lastUpdateTime = appended.timestamp;
    }
    if (storedIds != null &&
        identical(storedIds.events, stored.events) &&
        stored.events.length == storedIds.length + 1) {
      storedIds.ids.add(storedCopy.id);
      storedIds.length += 1;
      storedIds.last = storedCopy;
    }

    if (appended.actions.stateDelta.isNotEmpty) {
      final SessionStateDelta delta = extractStateDelta(
        appended.actions.stateDelta,
      );

      if (delta.app.isNotEmpty) {
        _appState
            .putIfAbsent(session.appName, () => <String, Object?>{})
            .addAll(_deepCopyStateMap(delta.app));
      }

      if (delta.user.isNotEmpty) {
        _userState
            .putIfAbsent(
              session.appName,
              () => <String, Map<String, Object?>>{},
            )
            .putIfAbsent(session.userId, () => <String, Object?>{})
            .addAll(_deepCopyStateMap(delta.user));
      }

      if (delta.session.isNotEmpty) {
        stored.state.addAll(_deepCopyStateMap(delta.session));
      }
    }

    return appended;
  }

  Session _mergeState({
    required String appName,
    required String userId,
    required Session session,
  }) {
    session.state = _deepCopyStateMap(session.state);
    final Map<String, Object?>? appState = _appState[appName];
    if (appState != null) {
      appState.forEach((String key, Object? value) {
        session.state['${State.appPrefix}$key'] = _deepCopyStateValue(value);
      });
    }

    final Map<String, Object?>? userState = _userState[appName]?[userId];
    if (userState != null) {
      userState.forEach((String key, Object? value) {
        session.state['${State.userPrefix}$key'] = _deepCopyStateValue(value);
      });
    }

    return session;
  }
}

Map<String, Object?> _deepCopyStateMap(Map<String, Object?> source) {
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in source.entries)
      entry.key: _deepCopyStateValue(entry.value),
  };
}

Object? _deepCopyStateValue(Object? value) {
  if (value is Uint8List) {
    return Uint8List.fromList(value);
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _deepCopyStateValue(entry.value),
    };
  }
  if (value is List) {
    return <Object?>[
      for (final Object? item in value) _deepCopyStateValue(item),
    ];
  }
  if (value is Set) {
    return <Object?>{
      for (final Object? item in value) _deepCopyStateValue(item),
    };
  }
  return value;
}

bool _eventsEqual(Event a, Event b) {
  if (identical(a, b)) {
    return true;
  }
  return a.id == b.id &&
      a.invocationId == b.invocationId &&
      a.author == b.author &&
      a.timestamp == b.timestamp &&
      a.branch == b.branch &&
      a.isolationScope == b.isolationScope &&
      a.modelVersion == b.modelVersion &&
      a.partial == b.partial &&
      a.turnComplete == b.turnComplete &&
      a.turnCompleteReason == b.turnCompleteReason &&
      a.interactionStatus == b.interactionStatus &&
      a.finishReason == b.finishReason &&
      a.errorCode == b.errorCode &&
      a.errorMessage == b.errorMessage &&
      a.interrupted == b.interrupted &&
      a.avgLogprobs == b.avgLogprobs &&
      a.interactionId == b.interactionId &&
      a.environmentId == b.environmentId &&
      a.liveSessionId == b.liveSessionId &&
      a.cacheCreationTokenCount == b.cacheCreationTokenCount &&
      a.hasOutput == b.hasOutput &&
      (!a.hasOutput || _dynamicEquals(a.output, b.output)) &&
      _setEquals(a.longRunningToolIds, b.longRunningToolIds) &&
      _nodeInfoEquals(a.nodeInfo, b.nodeInfo) &&
      _contentEquals(a.content, b.content) &&
      _actionsEquals(a.actions, b.actions) &&
      _dynamicEquals(a.customMetadata, b.customMetadata) &&
      _dynamicEquals(a.usageMetadata, b.usageMetadata) &&
      _dynamicEquals(a.inputTranscription, b.inputTranscription) &&
      _dynamicEquals(a.outputTranscription, b.outputTranscription) &&
      _dynamicEquals(a.logprobsResult, b.logprobsResult) &&
      _dynamicEquals(a.cacheMetadata, b.cacheMetadata) &&
      _dynamicEquals(a.citationMetadata, b.citationMetadata) &&
      _dynamicEquals(a.groundingMetadata, b.groundingMetadata) &&
      _dynamicEquals(a.urlContextMetadata, b.urlContextMetadata) &&
      _dynamicEquals(
        a.liveSessionResumptionUpdate,
        b.liveSessionResumptionUpdate,
      ) &&
      _dynamicEquals(a.goAway, b.goAway) &&
      _dynamicEquals(a.voiceActivity, b.voiceActivity) &&
      _dynamicEquals(a.customFields, b.customFields);
}

bool _nodeInfoEquals(NodeInfo a, NodeInfo b) {
  if (identical(a, b)) {
    return true;
  }
  return a.path == b.path &&
      a.messageAsOutput == b.messageAsOutput &&
      _dynamicEquals(a.outputFor, b.outputFor);
}

bool _setEquals(Set<String>? a, Set<String>? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null || a.length != b.length) {
    return false;
  }
  return a.containsAll(b);
}

bool _contentEquals(Content? a, Content? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null) {
    return false;
  }
  if (a.role != b.role || a.parts.length != b.parts.length) {
    return false;
  }
  for (int i = 0; i < a.parts.length; i += 1) {
    if (!_partEquals(a.parts[i], b.parts[i])) {
      return false;
    }
  }
  return true;
}

bool _partEquals(Part a, Part b) {
  if (identical(a, b)) {
    return true;
  }
  return a.text == b.text &&
      a.thought == b.thought &&
      _dynamicEquals(a.thoughtSignature, b.thoughtSignature) &&
      _functionCallEquals(a.functionCall, b.functionCall) &&
      _functionResponseEquals(a.functionResponse, b.functionResponse) &&
      _inlineDataEquals(a.inlineData, b.inlineData) &&
      _fileDataEquals(a.fileData, b.fileData) &&
      _dynamicEquals(a.executableCode, b.executableCode) &&
      _dynamicEquals(a.codeExecutionResult, b.codeExecutionResult);
}

bool _functionCallEquals(FunctionCall? a, FunctionCall? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null) {
    return false;
  }
  return a.name == b.name &&
      a.id == b.id &&
      a.willContinue == b.willContinue &&
      _dynamicEquals(a.args, b.args) &&
      _dynamicEquals(a.partialArgs, b.partialArgs);
}

bool _functionResponseEquals(FunctionResponse? a, FunctionResponse? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null) {
    return false;
  }
  return a.name == b.name &&
      a.id == b.id &&
      _dynamicEquals(a.response, b.response);
}

bool _inlineDataEquals(InlineData? a, InlineData? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null) {
    return false;
  }
  return a.mimeType == b.mimeType &&
      a.displayName == b.displayName &&
      _dynamicEquals(a.data, b.data);
}

bool _fileDataEquals(FileData? a, FileData? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null) {
    return false;
  }
  return a.fileUri == b.fileUri &&
      a.mimeType == b.mimeType &&
      a.displayName == b.displayName;
}

bool _actionsEquals(EventActions a, EventActions b) {
  if (identical(a, b)) {
    return true;
  }
  if (a.skipSummarization != b.skipSummarization ||
      a.transferToAgent != b.transferToAgent ||
      a.escalate != b.escalate ||
      a.endOfAgent != b.endOfAgent ||
      a.rewindBeforeInvocationId != b.rewindBeforeInvocationId ||
      !_dynamicEquals(a.stateDelta, b.stateDelta) ||
      !_dynamicEquals(a.artifactDelta, b.artifactDelta) ||
      !_dynamicEquals(a.requestedAuthConfigs, b.requestedAuthConfigs) ||
      !_dynamicEquals(
        a.requestedToolConfirmations,
        b.requestedToolConfirmations,
      ) ||
      !_dynamicEquals(a.agentState, b.agentState) ||
      !_dynamicEquals(a.route, b.route)) {
    return false;
  }
  if (a.renderUiWidgets.length != b.renderUiWidgets.length) {
    return false;
  }
  for (int i = 0; i < a.renderUiWidgets.length; i += 1) {
    final UiWidget wa = a.renderUiWidgets[i];
    final UiWidget wb = b.renderUiWidgets[i];
    if (wa.id != wb.id ||
        wa.provider != wb.provider ||
        !_dynamicEquals(wa.payload, wb.payload)) {
      return false;
    }
  }
  final EventCompaction? ca = a.compaction;
  final EventCompaction? cb = b.compaction;
  if (!identical(ca, cb)) {
    if (ca == null || cb == null) {
      return false;
    }
    if (ca.startTimestamp != cb.startTimestamp ||
        ca.endTimestamp != cb.endTimestamp ||
        !_contentEquals(ca.compactedContent, cb.compactedContent)) {
      return false;
    }
  }
  return true;
}

bool _dynamicEquals(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i += 1) {
      if (!_dynamicEquals(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<Object?, Object?> entry in a.entries) {
      if (!b.containsKey(entry.key) ||
          !_dynamicEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is Set && b is Set) {
    if (a.length != b.length) {
      return false;
    }
    for (final Object? item in a) {
      if (!b.any((Object? other) => _dynamicEquals(item, other))) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

class _StoredEventIds {
  _StoredEventIds({
    required this.events,
    required this.length,
    required this.last,
    required this.ids,
  });

  final List<Event> events;
  int length;
  Event? last;
  final Set<String> ids;
}

final Expando<_StoredEventIds> _storedEventIdsBySession =
    Expando<_StoredEventIds>('inMemorySessionStoredEventIds');

_StoredEventIds? _cachedEventIds(Session session) {
  return _storedEventIdsBySession[session];
}

_StoredEventIds _storedEventIdsFor(Session session) {
  final List<Event> events = session.events;
  final _StoredEventIds? cached = _storedEventIdsBySession[session];
  if (cached != null &&
      identical(cached.events, events) &&
      cached.length == events.length &&
      (events.isEmpty || identical(events.last, cached.last))) {
    return cached;
  }
  final _StoredEventIds fresh = _StoredEventIds(
    events: events,
    length: events.length,
    last: events.isEmpty ? null : events.last,
    ids: <String>{for (final Event e in events) e.id},
  );
  _storedEventIdsBySession[session] = fresh;
  return fresh;
}
