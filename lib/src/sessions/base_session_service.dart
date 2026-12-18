/// Base abstractions for session storage services.
library;

import 'dart:typed_data';

import '../events/event.dart';
import 'session.dart';
import 'state.dart';

/// Options for narrowing session retrieval results.
class GetSessionConfig {
  /// Creates session query options.
  GetSessionConfig({int? numRecentEvents, this.afterTimestamp}) {
    if (numRecentEvents != null) {
      this.numRecentEvents = numRecentEvents;
    }
  }

  int? _numRecentEvents;

  /// Maximum number of most recent events to return.
  int? get numRecentEvents => _numRecentEvents;
  set numRecentEvents(int? value) {
    if (value != null && value < 0) {
      throw ArgumentError(
        'num_recent_events must be greater than or equal to 0.',
      );
    }
    _numRecentEvents = value;
  }

  /// Minimum event timestamp (seconds since epoch) to include.
  double? afterTimestamp;
}

/// Response model for session list operations.
class ListSessionsResponse {
  /// Creates a session list response.
  ListSessionsResponse({List<Session>? sessions})
    : sessions = sessions ?? <Session>[];

  /// Sessions returned by the list query.
  List<Session> sessions;
}

/// Contract for session lifecycle and event persistence operations.
abstract class BaseSessionService {
  /// Creates a session service.
  BaseSessionService();

  /// Creates and returns a new session.
  Future<Session> createSession({
    required String appName,
    required String userId,
    Map<String, Object?>? state,
    String? sessionId,
  });

  /// Returns a single session when it exists, otherwise `null`.
  Future<Session?> getSession({
    required String appName,
    required String userId,
    required String sessionId,
    GetSessionConfig? config,
  });

  /// Returns sessions for [appName], optionally scoped to [userId].
  Future<ListSessionsResponse> listSessions({
    required String appName,
    String? userId,
  });

  /// Deletes one session identified by app, user, and session IDs.
  Future<void> deleteSession({
    required String appName,
    required String userId,
    required String sessionId,
  });

  /// Returns raw user-scoped state for [appName] and [userId].
  ///
  /// Returned keys do not include the `user:` prefix. Implementations that
  /// cannot read user state independently of a session should throw
  /// [UnimplementedError].
  Future<Map<String, Object?>> getUserState({
    required String appName,
    required String userId,
  }) async {
    throw UnimplementedError(
      '$runtimeType does not support getUserState. '
      'Enumerate sessions and call getSession to read merged user state.',
    );
  }

  /// Commits [event] to the in-memory [session], updating state and appending it to events.
  Event commitEventToSession({required Session session, required Event event}) {
    final List<String> writtenKeys = event.actions.stateDelta.keys.toList(
      growable: false,
    );
    _updateSessionState(session: session, event: event);
    final Event persisted = eventForPersistence(event);
    session.events.add(persisted);
    if (writtenKeys.isNotEmpty) {
      recordCommittedStateWriteKeys(session.state, writtenKeys);
    }
    return persisted;
  }

  /// Appends [event] to [session] and updates persisted session state.
  Future<Event> appendEvent({
    required Session session,
    required Event event,
  }) async {
    if (event.partial == true) {
      return event;
    }

    return commitEventToSession(session: session, event: event);
  }

  /// Appends [events] to [session], in order.
  ///
  /// The default calls [appendEvent] for each event. A service that overrides
  /// this method must store all of the events or none of them, in order, with
  /// the same effect on [session] and the store as calling [appendEvent] for
  /// each event, so `BufferedSessionService` can send a session's queued events
  /// in one call.
  Future<List<Event>> appendEvents({
    required Session session,
    required List<Event> events,
  }) async {
    final List<Event> appended = <Event>[];
    for (final Event event in events) {
      appended.add(await appendEvent(session: session, event: event));
    }
    return appended;
  }

  /// Whether this service provides a custom atomic [appendEvents] override.
  ///
  /// Subclasses that override [appendEvents] to batch writes should override
  /// this getter to return `true` so `BufferedSessionService` enables batching.
  bool get supportsBatchAppendEvents => false;

  /// Whether this service buffers per-session writes and supports
  /// [flushSession].
  bool get supportsSessionFlush => false;

  /// Flushes buffered events for session services that batch writes.
  ///
  /// Non-buffering implementations can keep this no-op default.
  Future<void> flush() async {}

  /// Flushes any buffered events for one session.
  ///
  /// The default calls [flush]. A buffering implementation can override this to
  /// wait only for the named session's writes.
  Future<void> flushSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    await flush();
  }

  /// Eagerly prepares and initializes underlying database tables/schemas.
  ///
  /// Database-backed implementations can create tables and indexes proactively
  /// before processing incoming user requests.
  Future<void> prepareTables() async {}

  /// Returns the persistable form of [event].
  ///
  /// Transient `temp:` keys stay visible in the live session state during the
  /// current invocation, but must not be written into stored event history.
  Event eventForPersistence(Event event) {
    final Event copied = event.copyWith();
    if (copied.actions.stateDelta.isEmpty) {
      return copied;
    }

    final Map<String, Object?> persistedDelta = <String, Object?>{
      for (final MapEntry<String, Object?> entry
          in copied.actions.stateDelta.entries)
        if (!entry.key.startsWith(State.tempPrefix))
          entry.key: _deepCopySessionValue(entry.value),
    };
    return copied.copyWith(
      actions: copied.actions.copyWith(stateDelta: persistedDelta),
    );
  }

  void _updateSessionState({required Session session, required Event event}) {
    if (event.actions.stateDelta.isEmpty) {
      return;
    }

    event.actions.stateDelta.forEach((String key, Object? value) {
      session.state[key] = _deepCopySessionValue(value);
    });
  }
}

Object? _deepCopySessionValue(Object? value) {
  if (value is Uint8List) {
    return Uint8List.fromList(value);
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _deepCopySessionValue(entry.value),
    };
  }
  if (value is List) {
    return <Object?>[
      for (final Object? item in value) _deepCopySessionValue(item),
    ];
  }
  if (value is Set) {
    return <Object?>{
      for (final Object? item in value) _deepCopySessionValue(item),
    };
  }
  return value;
}
