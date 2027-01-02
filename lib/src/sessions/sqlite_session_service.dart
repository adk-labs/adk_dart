/// SQLite-backed session storage implementation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import '../errors/already_exists_error.dart';
import '../errors/session_not_found_error.dart';
import '../errors/stale_session_error.dart';
import '../events/event.dart';
import '../events/event_actions.dart';
import '../events/ui_widget.dart';
import '../platform/time.dart';
import '../types/content.dart';
import '../types/id.dart';
import 'base_session_service.dart';
import 'session.dart';
import 'session_util.dart';
import 'state.dart';

const String _staleSessionErrorMessage =
    'The provided session was modified in storage. Reload the session and retry.';

const String _appStatesTableSchema = '''
CREATE TABLE IF NOT EXISTS app_states (
    app_name TEXT PRIMARY KEY,
    state TEXT NOT NULL,
    update_time REAL NOT NULL
);
''';

const String _userStatesTableSchema = '''
CREATE TABLE IF NOT EXISTS user_states (
    app_name TEXT NOT NULL,
    user_id TEXT NOT NULL,
    state TEXT NOT NULL,
    update_time REAL NOT NULL,
    PRIMARY KEY (app_name, user_id)
);
''';

const String _sessionsTableSchema = '''
CREATE TABLE IF NOT EXISTS sessions (
    app_name TEXT NOT NULL,
    user_id TEXT NOT NULL,
    id TEXT NOT NULL,
    state TEXT NOT NULL,
    create_time REAL NOT NULL,
    update_time REAL NOT NULL,
    PRIMARY KEY (app_name, user_id, id)
);
''';

const String _eventsTableSchema = '''
CREATE TABLE IF NOT EXISTS events (
    id TEXT NOT NULL,
    app_name TEXT NOT NULL,
    user_id TEXT NOT NULL,
    session_id TEXT NOT NULL,
    invocation_id TEXT NOT NULL,
    timestamp REAL NOT NULL,
    event_data TEXT NOT NULL,
    PRIMARY KEY (app_name, user_id, session_id, id),
    FOREIGN KEY (app_name, user_id, session_id) REFERENCES sessions(app_name, user_id, id) ON DELETE CASCADE
);
''';

const String _eventsLookupIndexSchema = '''
CREATE INDEX IF NOT EXISTS idx_events_app_user_session_ts_id
ON events (app_name, user_id, session_id, timestamp DESC, id DESC);
''';

/// Session service that stores sessions and events in SQLite.
///
/// ```dart
/// final sessionService = SqliteSessionService('sessions.db');
/// final session = await sessionService.createSession(
///   appName: 'my_app',
///   userId: 'user_1',
/// );
/// ```
class SqliteSessionService extends BaseSessionService {
  /// Creates a session service from a SQLite [dbPath].
  ///
  /// When [cascadeDelete] is `true`, deleting a session also cleans up orphaned
  /// `user_states` and `app_states` rows when no sessions remain for the user
  /// or application.
  SqliteSessionService(String dbPath, {bool cascadeDelete = false})
    : this._(
        _resolveStorePath(dbPath),
        dbPath,
        cascadeDelete: cascadeDelete,
      );

  /// Internal constructor with resolved path metadata.
  SqliteSessionService._(
    _ResolvedStorePath resolved,
    String originalDbPath, {
    required this.cascadeDelete,
  }) : _storePath = resolved.path,
       _connectPath = resolved.connectPath,
       _connectAsUri = resolved.connectUri,
       _readOnly = resolved.readOnly,
       _inMemory = resolved.inMemory {
    _ensureNotLegacySchema(originalDbPath);
  }

  /// Whether deleting a session also deletes orphaned user and app states.
  final bool cascadeDelete;

  final String _storePath;
  final String _connectPath;
  final bool _connectAsUri;
  final bool _readOnly;
  final bool _inMemory;

  _SqliteDatabase? _memoryDatabase;
  Future<void> _lock = Future<void>.value();

  void _ensureNotLegacySchema(String originalDbPath) {
    if (_inMemory || _storePath.isEmpty || _storePath.startsWith('file:')) {
      return;
    }
    if (!File(_storePath).existsSync()) {
      return;
    }

    _SqliteDatabase? db;
    try {
      db = _SqliteDatabase.open(
        connectPath: _connectPath,
        displayPath: _storePath,
        uri: _connectAsUri,
        readOnly: true,
      );

      final List<Map<String, Object?>> eventTableRows = db.query(
        "SELECT 1 FROM sqlite_master WHERE type='table' and name='events'",
      );
      if (eventTableRows.isEmpty) {
        return;
      }

      final List<Map<String, Object?>> columns = db.query(
        'PRAGMA table_info(events)',
      );
      final bool hasEventDataColumn = columns.any(
        (Map<String, Object?> row) => '${row['name'] ?? ''}' == 'event_data',
      );
      if (hasEventDataColumn) {
        return;
      }

      throw StateError(
        'Database $_storePath seems to use an old schema. '
        'Please run migration before using this database: '
        '`dart run adk migrate session --source_db_path "$originalDbPath"`.',
      );
    } finally {
      db?.dispose();
    }
  }

  /// Creates and persists a new session for [appName] and [userId].
  @override
  Future<Session> createSession({
    required String appName,
    required String userId,
    Map<String, Object?>? state,
    String? sessionId,
  }) {
    return _withLock<Session>(() async {
      final String requestedSessionId =
          (sessionId != null && sessionId.trim().isNotEmpty)
          ? sessionId
          : newAdkId(prefix: 'session_');
      final SessionStateDelta deltas = extractStateDelta(state);
      final Map<String, Object?> sanitizedSessionState = makeJsonSafeState(
        deltas.session,
      );
      final double now = getTime();

      return _withDatabase<Session>((_SqliteDatabase db) {
        final String resolvedSessionId = _resolveSessionId(
          db,
          appName: appName,
          userId: userId,
          sessionId: requestedSessionId,
        );
        final List<Map<String, Object?>> existing = db.query(
          'SELECT 1 FROM sessions WHERE app_name=? AND user_id=? AND id=? LIMIT 1',
          <Object?>[appName, userId, resolvedSessionId],
        );
        if (existing.isNotEmpty) {
          throw AlreadyExistsError(
            'Session with id $resolvedSessionId already exists.',
          );
        }

        _runTransaction(db, () {
          if (deltas.app.isNotEmpty) {
            _upsertAppState(
              db,
              appName: appName,
              delta: deltas.app,
              updateTime: now,
            );
          }
          if (deltas.user.isNotEmpty) {
            _upsertUserState(
              db,
              appName: appName,
              userId: userId,
              delta: deltas.user,
              updateTime: now,
            );
          }

          try {
            db.execute(
              'INSERT INTO sessions (app_name, user_id, id, state, create_time, update_time) '
              'VALUES (?, ?, ?, ?, ?, ?)',
              <Object?>[
                appName,
                userId,
                resolvedSessionId,
                jsonEncode(sanitizedSessionState),
                now,
                now,
              ],
            );
          } on FileSystemException catch (e) {
            if (_isUniqueConstraintError(e)) {
              throw AlreadyExistsError(
                'Session with id $resolvedSessionId already exists.',
              );
            }
            rethrow;
          }
        });

        final Map<String, Object?> appState = _getAppState(db, appName);
        final Map<String, Object?> userState = _getUserState(
          db,
          appName,
          userId,
        );

        return Session(
          id: resolvedSessionId,
          appName: appName,
          userId: userId,
          state: _mergeState(
            appState: appState,
            userState: userState,
            sessionState: sanitizedSessionState,
          ),
          events: <Event>[],
          lastUpdateTime: now,
          storageUpdateMarker: _storageUpdateMarker(now),
        );
      });
    });
  }

  /// Optional test hook invoked inside read transactions right before reading
  /// app state, enabling deterministic snapshot isolation tests.
  void Function()? onBeforeReadAppStateForTesting;

  /// Loads a session and its events for [sessionId], or returns `null`.
  @override
  Future<Session?> getSession({
    required String appName,
    required String userId,
    required String sessionId,
    GetSessionConfig? config,
  }) {
    return _withLock<Session?>(() async {
      final ({
        String resolvedSessionId,
        Object? rawState,
        Object? rawUpdateTime,
        List<Map<String, Object?>> eventRows,
        Map<String, Object?> appState,
        Map<String, Object?> userState,
      })? snapshot = _withDatabase((_SqliteDatabase db) {
        return _runReadTransaction(db, () {
          final String resolvedSessionId = _resolveSessionId(
            db,
            appName: appName,
            userId: userId,
            sessionId: sessionId,
          );
          final List<Map<String, Object?>> rows = db.query(
            'SELECT state, update_time FROM sessions WHERE app_name=? AND user_id=? AND id=?',
            <Object?>[appName, userId, resolvedSessionId],
          );
          if (rows.isEmpty) {
            return null;
          }

          final int? recentLimit = config?.numRecentEvents;
          final List<Map<String, Object?>> eventRows;
          if (recentLimit != null && recentLimit == 0) {
            eventRows = const <Map<String, Object?>>[];
          } else {
            final List<Object?> eventParams = <Object?>[
              appName,
              userId,
              resolvedSessionId,
            ];
            final StringBuffer eventQuery = StringBuffer(
              'SELECT event_data FROM events '
              'WHERE app_name=? AND user_id=? AND session_id=?',
            );
            if (config?.afterTimestamp != null) {
              eventQuery.write(' AND timestamp >= ?');
              eventParams.add(config!.afterTimestamp);
            }
            // Break timestamp ties on rowid so tied events reload in append order.
            eventQuery.write(' ORDER BY timestamp DESC, rowid DESC');
            if (recentLimit != null && recentLimit > 0) {
              eventQuery.write(' LIMIT ?');
              eventParams.add(recentLimit);
            }

            eventRows = db.query(eventQuery.toString(), eventParams);
          }

          onBeforeReadAppStateForTesting?.call();
          final Map<String, Object?> appState = _getAppState(db, appName);
          final Map<String, Object?> userState = _getUserState(
            db,
            appName,
            userId,
          );

          return (
            resolvedSessionId: resolvedSessionId,
            rawState: rows.first['state'],
            rawUpdateTime: rows.first['update_time'],
            eventRows: eventRows,
            appState: appState,
            userState: userState,
          );
        });
      });

      if (snapshot == null) {
        return null;
      }

      final Map<String, Object?> sessionState = _decodeJsonMap(
        snapshot.rawState,
      );
      final double lastUpdateTime = _asDouble(snapshot.rawUpdateTime);
      final String? storageUpdateMarker = _storageUpdateMarker(
        snapshot.rawUpdateTime,
      );
      final List<Event> events = snapshot.eventRows.reversed
          .map(
            (Map<String, Object?> row) =>
                _eventFromJson(_decodeJsonMap(row['event_data'])),
          )
          .toList();

      return Session(
        id: snapshot.resolvedSessionId,
        appName: appName,
        userId: userId,
        state: _mergeState(
          appState: snapshot.appState,
          userState: snapshot.userState,
          sessionState: sessionState,
        ),
        events: events,
        lastUpdateTime: lastUpdateTime,
        storageUpdateMarker: storageUpdateMarker,
      );
    });
  }

  /// Lists sessions for [appName], optionally filtered by [userId].
  @override
  Future<ListSessionsResponse> listSessions({
    required String appName,
    String? userId,
  }) {
    return _withLock<ListSessionsResponse>(() async {
      final ({
        List<Map<String, Object?>> rows,
        Map<String, Object?> appState,
        Map<String, Object?>? singleUserState,
        List<Map<String, Object?>> userRows,
      }) snapshot = _withDatabase((_SqliteDatabase db) {
        return _runReadTransaction(db, () {
          final List<Map<String, Object?>> rows = userId == null
              ? db.query(
                  'SELECT id, user_id, state, update_time FROM sessions '
                  'WHERE app_name=? ORDER BY update_time, user_id, id',
                  <Object?>[appName],
                )
              : db.query(
                  'SELECT id, user_id, state, update_time FROM sessions '
                  'WHERE app_name=? AND user_id=? ORDER BY update_time, id',
                  <Object?>[appName, userId],
                );

          onBeforeReadAppStateForTesting?.call();
          final Map<String, Object?> appState = _getAppState(db, appName);
          final Map<String, Object?>? singleUserState = userId != null
              ? _getUserState(db, appName, userId)
              : null;
          final List<Map<String, Object?>> userRows = userId == null
              ? db.query(
                  'SELECT user_id, state FROM user_states WHERE app_name=?',
                  <Object?>[appName],
                )
              : const <Map<String, Object?>>[];

          return (
            rows: rows,
            appState: appState,
            singleUserState: singleUserState,
            userRows: userRows,
          );
        });
      });

      final Map<String, Map<String, Object?>> userStates =
          <String, Map<String, Object?>>{};
      if (userId != null) {
        userStates[userId] =
            snapshot.singleUserState ?? const <String, Object?>{};
      } else {
        for (final Map<String, Object?> row in snapshot.userRows) {
          final String rowUserId = (row['user_id'] ?? '') as String;
          userStates[rowUserId] = _decodeJsonMap(row['state']);
        }
      }

      final List<Session> sessions = snapshot.rows
          .map((Map<String, Object?> row) {
            final String rowUserId = (row['user_id'] ?? '') as String;
            final Map<String, Object?> sessionState = _decodeJsonMap(
              row['state'],
            );
            return Session(
              id: (row['id'] ?? '') as String,
              appName: appName,
              userId: rowUserId,
              state: _mergeState(
                appState: snapshot.appState,
                userState: userStates[rowUserId],
                sessionState: sessionState,
              ),
              events: <Event>[],
              lastUpdateTime: _asDouble(row['update_time']),
              storageUpdateMarker: _storageUpdateMarker(row['update_time']),
            );
          })
          .toList(growable: false);

      return ListSessionsResponse(sessions: sessions);
    });
  }

  /// Deletes a persisted session identified by [sessionId].
  @override
  Future<void> deleteSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) {
    return _withLock<void>(() async {
      _withDatabase<void>((_SqliteDatabase db) {
        final String resolvedSessionId = _resolveSessionId(
          db,
          appName: appName,
          userId: userId,
          sessionId: sessionId,
        );
        _runTransaction(db, () {
          db.execute(
            'DELETE FROM events WHERE app_name=? AND user_id=? AND session_id=?',
            <Object?>[appName, userId, resolvedSessionId],
          );
          db.execute(
            'DELETE FROM sessions WHERE app_name=? AND user_id=? AND id=?',
            <Object?>[appName, userId, resolvedSessionId],
          );
          if (cascadeDelete) {
            final List<Map<String, Object?>> remainingUserSessions = db.query(
              'SELECT 1 FROM sessions WHERE app_name=? AND user_id=? LIMIT 1',
              <Object?>[appName, userId],
            );
            if (remainingUserSessions.isEmpty) {
              db.execute(
                'DELETE FROM user_states WHERE app_name=? AND user_id=?',
                <Object?>[appName, userId],
              );
            }
            final List<Map<String, Object?>> remainingAppSessions = db.query(
              'SELECT 1 FROM sessions WHERE app_name=? LIMIT 1',
              <Object?>[appName],
            );
            if (remainingAppSessions.isEmpty) {
              db.execute(
                'DELETE FROM app_states WHERE app_name=?',
                <Object?>[appName],
              );
            }
          }
        });
      });
    });
  }

  @override
  Future<Map<String, Object?>> getUserState({
    required String appName,
    required String userId,
  }) {
    return _withLock<Map<String, Object?>>(() async {
      return _withDatabase<Map<String, Object?>>((_SqliteDatabase db) {
        return Map<String, Object?>.from(_getUserState(db, appName, userId));
      });
    });
  }

  @override
  bool get supportsBatchAppendEvents => true;

  /// Appends [event] to [session] and persists derived state updates.
  @override
  Future<Event> appendEvent({required Session session, required Event event}) async {
    if (event.partial == true) {
      return event;
    }
    final List<Event> appended = await _appendEvents(
      session: session,
      events: <Event>[event],
    );
    return appended.first;
  }

  /// Appends [events] to [session] in a single SQLite transaction.
  @override
  Future<List<Event>> appendEvents({
    required Session session,
    required List<Event> events,
  }) {
    return _appendEvents(session: session, events: events);
  }

  Future<List<Event>> _appendEvents({
    required Session session,
    required List<Event> events,
  }) {
    final List<Event> stored = <Event>[
      for (final Event event in events)
        if (event.partial != true) event,
    ];
    if (stored.isEmpty) {
      return Future<List<Event>>.value(List<Event>.from(events));
    }
    return _withLock<List<Event>>(() async {

      final Map<String, Object?> appStateDelta = <String, Object?>{};
      double appUpdateTime = 0.0;
      final Map<String, Object?> userStateDelta = <String, Object?>{};
      double userUpdateTime = 0.0;
      final Map<String, Object?> sessionStateDelta = <String, Object?>{};
      final List<List<Object?>> eventRows = <List<Object?>>[];

      for (final Event event in stored) {
        final Event persistedEvent = eventForPersistence(event);
        final SessionStateDelta delta = extractStateDelta(
          persistedEvent.actions.stateDelta,
        );
        if (delta.app.isNotEmpty) {
          appStateDelta.addAll(delta.app);
          appUpdateTime = event.timestamp;
        }
        if (delta.user.isNotEmpty) {
          userStateDelta.addAll(delta.user);
          userUpdateTime = event.timestamp;
        }
        if (delta.session.isNotEmpty) {
          sessionStateDelta.addAll(delta.session);
        }
        eventRows.add(<Object?>[
          event.id,
          session.appName,
          session.userId,
          session.id,
          event.invocationId,
          event.timestamp,
          jsonEncode(makeJsonSafeValue(_eventToJson(persistedEvent))),
        ]);
      }

      final double nextUpdateTime = _withDatabase<double>((_SqliteDatabase db) {
        double computedUpdateTime = 0.0;
        _runTransaction(db, () {
          final List<Map<String, Object?>> rows = db.query(
            'SELECT update_time FROM sessions WHERE app_name=? AND user_id=? AND id=?',
            <Object?>[session.appName, session.userId, session.id],
          );
          if (rows.isEmpty) {
            throw SessionNotFoundError('Session ${session.id} not found.');
          }

          final double storedLastUpdateTime = _asDouble(
            rows.first['update_time'],
          );
          final String? storedUpdateMarker = _storageUpdateMarker(
            rows.first['update_time'],
          );
          if (session.storageUpdateMarker != null) {
            if (session.storageUpdateMarker != storedUpdateMarker) {
              throw StaleSessionError(_staleSessionErrorMessage);
            }
          } else if (storedLastUpdateTime > session.lastUpdateTime) {
            if (!_sessionMatchesStorageRevision(db, session: session)) {
              throw StaleSessionError(_staleSessionErrorMessage);
            }
          }

          double updateTime = storedLastUpdateTime;
          for (final Event event in stored) {
            if (event.timestamp.isNaN) {
              throw ArgumentError(
                'Session update time cannot be updated with NaN timestamp.',
              );
            }
            final double next = _nextAfterPositiveInfinity(updateTime);
            updateTime = event.timestamp > next ? event.timestamp : next;
            if (!updateTime.isFinite) {
              throw ArgumentError(
                'Session update time would overflow to infinity.',
              );
            }
          }
          computedUpdateTime = updateTime;

          if (appStateDelta.isNotEmpty) {
            _upsertAppState(
              db,
              appName: session.appName,
              delta: appStateDelta,
              updateTime: appUpdateTime,
            );
          }

          if (userStateDelta.isNotEmpty) {
            _upsertUserState(
              db,
              appName: session.appName,
              userId: session.userId,
              delta: userStateDelta,
              updateTime: userUpdateTime,
            );
          }

          if (sessionStateDelta.isNotEmpty) {
            final String deltaJson = jsonEncode(
              makeJsonSafeState(sessionStateDelta),
            );
            db.execute(
              'UPDATE sessions '
              'SET state=${_mergeStateSql(stateExpr: 'state', deltaExpr: '?')}, '
              'update_time=? '
              'WHERE app_name=? AND user_id=? AND id=?',
              <Object?>[
                deltaJson,
                deltaJson,
                updateTime,
                session.appName,
                session.userId,
                session.id,
              ],
            );
          } else {
            db.execute(
              'UPDATE sessions '
              'SET update_time=? '
              'WHERE app_name=? AND user_id=? AND id=?',
              <Object?>[
                updateTime,
                session.appName,
                session.userId,
                session.id,
              ],
            );
          }

          for (final List<Object?> row in eventRows) {
            db.execute(
              'INSERT INTO events '
              '(id, app_name, user_id, session_id, invocation_id, timestamp, event_data) '
              'VALUES (?, ?, ?, ?, ?, ?, ?)',
              row,
            );
          }
        });
        return computedUpdateTime;
      });

      session.lastUpdateTime = nextUpdateTime;
      session.storageUpdateMarker = _storageUpdateMarker(nextUpdateTime);
      final List<Event> processed = <Event>[];
      for (final Event event in events) {
        if (event.partial == true) {
          processed.add(event);
          continue;
        }
        processed.add(
          await super.appendEvent(session: session, event: event),
        );
      }
      return processed;
    });
  }

  @override
  Future<void> prepareTables() {
    return _withLock<void>(() async {
      _withDatabase<void>((_) {});
    });
  }

  /// Closes any persistent SQLite resources held by this service.
  Future<void> close() {
    return _withLock<void>(() async {
      _memoryDatabase?.dispose();
      _memoryDatabase = null;
    });
  }

  String _resolveSessionId(
    _SqliteDatabase db, {
    required String appName,
    required String userId,
    required String sessionId,
  }) {
    final String trimmed = sessionId.trim();
    if (sessionId.isEmpty || sessionId == trimmed) {
      return sessionId;
    }
    final List<Map<String, Object?>> existing = db.query(
      'SELECT 1 FROM sessions WHERE app_name=? AND user_id=? AND id=? LIMIT 1',
      <Object?>[appName, userId, sessionId],
    );
    if (existing.isNotEmpty) {
      return sessionId;
    }
    return trimmed;
  }

  bool _isUniqueConstraintError(FileSystemException error) {
    final String upper = error.message.toUpperCase();
    return error.message.contains('(19)') ||
        upper.contains('UNIQUE CONSTRAINT') ||
        upper.contains('PRIMARY KEY');
  }

  Future<T> _withLock<T>(Future<T> Function() action) async {
    final Completer<void> next = Completer<void>();
    final Future<void> previous = _lock;
    _lock = next.future;
    try {
      await previous;
      return await action();
    } finally {
      next.complete();
    }
  }

  T _withDatabase<T>(T Function(_SqliteDatabase db) action) {
    if (_inMemory) {
      final _SqliteDatabase db = _memoryDatabase ??= _SqliteDatabase.open(
        connectPath: _connectPath,
        displayPath: _storePath,
        uri: _connectAsUri,
        readOnly: _readOnly,
      );
      _prepareDatabase(db);
      return action(db);
    }

    _ensureWritableParentDirectory();
    final _SqliteDatabase db = _SqliteDatabase.open(
      connectPath: _connectPath,
      displayPath: _storePath,
      uri: _connectAsUri,
      readOnly: _readOnly,
    );
    try {
      _prepareDatabase(db);
      return action(db);
    } finally {
      db.dispose();
    }
  }

  bool _sessionMatchesStorageRevision(
    _SqliteDatabase db, {
    required Session session,
  }) {
    if (session.events.isEmpty) {
      final List<Map<String, Object?>> rows = db.query(
        'SELECT id FROM events WHERE app_name=? AND user_id=? AND session_id=? LIMIT 1',
        <Object?>[session.appName, session.userId, session.id],
      );
      return rows.isEmpty;
    }

    final List<Map<String, Object?>> rows = db.query(
      'SELECT id FROM events '
      'WHERE app_name=? AND user_id=? AND session_id=? '
      'ORDER BY rowid DESC LIMIT 1',
      <Object?>[session.appName, session.userId, session.id],
    );
    if (rows.isEmpty) {
      return false;
    }
    return '${rows.first['id'] ?? ''}' == session.events.last.id;
  }

  String? _storageUpdateMarker(Object? rawValue) {
    if (rawValue == null) {
      return null;
    }
    if (rawValue is DateTime) {
      return rawValue.toUtc().toIso8601String();
    }
    return '$rawValue';
  }

  void _ensureWritableParentDirectory() {
    if (_readOnly || _inMemory) {
      return;
    }
    File(_storePath).parent.createSync(recursive: true);
  }

  void _prepareDatabase(_SqliteDatabase db) {
    db.execute('PRAGMA foreign_keys = ON');
    db.execute('PRAGMA busy_timeout = 30000');
    if (_readOnly) {
      return;
    }
    db.execute(_appStatesTableSchema);
    db.execute(_userStatesTableSchema);
    db.execute(_sessionsTableSchema);
    db.execute(_eventsTableSchema);
    db.execute(_eventsLookupIndexSchema);
  }

  T _runReadTransaction<T>(_SqliteDatabase db, T Function() action) {
    db.execute('BEGIN');
    try {
      return action();
    } finally {
      try {
        db.execute('ROLLBACK');
      } catch (_) {
        // Best effort rollback only.
      }
    }
  }

  double _nextAfterPositiveInfinity(double value) {
    if (value.isNaN) {
      return double.nan;
    }
    if (value == double.infinity) {
      return double.infinity;
    }
    if (value == double.negativeInfinity) {
      return -double.maxFinite;
    }
    if (value == 0.0) {
      return double.minPositive;
    }
    final ByteData data = ByteData(8)..setFloat64(0, value, Endian.big);
    final int bits = data.getUint64(0, Endian.big);
    data.setUint64(0, value > 0 ? bits + 1 : bits - 1, Endian.big);
    return data.getFloat64(0, Endian.big);
  }

  void _runTransaction(_SqliteDatabase db, void Function() action) {
    db.execute('BEGIN IMMEDIATE');
    bool committed = false;
    try {
      action();
      db.execute('COMMIT');
      committed = true;
    } finally {
      if (!committed) {
        try {
          db.execute('ROLLBACK');
        } catch (_) {
          // Best effort rollback only.
        }
      }
    }
  }

  static String _mergeStateSql({
    required String stateExpr,
    required String deltaExpr,
  }) {
    return '('
        'SELECT json_group_object('
        'key, '
        'CASE '
        "WHEN type IN ('object','array') THEN json(value) "
        "WHEN type IN ('true','false') THEN json(type) "
        "WHEN type = 'real' THEN json("
        'CASE '
        "WHEN CAST(printf('%!.15g', value) AS REAL) = value "
        "THEN printf('%!.15g', value) "
        "ELSE printf('%!.17g', value) "
        'END) '
        'ELSE value '
        'END) '
        'FROM ('
        'SELECT key, value, type FROM json_each($deltaExpr) '
        'UNION ALL '
        'SELECT key, value, type FROM json_each($stateExpr) '
        'WHERE key NOT IN (SELECT key FROM json_each($deltaExpr))'
        ')'
        ')';
  }

  void _upsertAppState(
    _SqliteDatabase db, {
    required String appName,
    required Map<String, Object?> delta,
    required double updateTime,
  }) {
    db.execute(
      'INSERT INTO app_states (app_name, state, update_time) VALUES (?, ?, ?) '
      'ON CONFLICT(app_name) DO UPDATE '
      'SET state=${_mergeStateSql(stateExpr: 'state', deltaExpr: 'excluded.state')}, '
      'update_time=excluded.update_time',
      <Object?>[appName, jsonEncode(makeJsonSafeState(delta)), updateTime],
    );
  }

  void _upsertUserState(
    _SqliteDatabase db, {
    required String appName,
    required String userId,
    required Map<String, Object?> delta,
    required double updateTime,
  }) {
    db.execute(
      'INSERT INTO user_states (app_name, user_id, state, update_time) '
      'VALUES (?, ?, ?, ?) '
      'ON CONFLICT(app_name, user_id) DO UPDATE '
      'SET state=${_mergeStateSql(stateExpr: 'state', deltaExpr: 'excluded.state')}, '
      'update_time=excluded.update_time',
      <Object?>[
        appName,
        userId,
        jsonEncode(makeJsonSafeState(delta)),
        updateTime,
      ],
    );
  }

  Map<String, Object?> _getAppState(_SqliteDatabase db, String appName) {
    final List<Map<String, Object?>> rows = db.query(
      'SELECT state FROM app_states WHERE app_name=?',
      <Object?>[appName],
    );
    if (rows.isEmpty) {
      return <String, Object?>{};
    }
    return _decodeJsonMap(rows.first['state']);
  }

  Map<String, Object?> _getUserState(
    _SqliteDatabase db,
    String appName,
    String userId,
  ) {
    final List<Map<String, Object?>> rows = db.query(
      'SELECT state FROM user_states WHERE app_name=? AND user_id=?',
      <Object?>[appName, userId],
    );
    if (rows.isEmpty) {
      return <String, Object?>{};
    }
    return _decodeJsonMap(rows.first['state']);
  }
}

class _ResolvedStorePath {
  const _ResolvedStorePath({
    required this.path,
    required this.connectPath,
    required this.connectUri,
    required this.readOnly,
    required this.inMemory,
  });

  final String path;
  final String connectPath;
  final bool connectUri;
  final bool readOnly;
  final bool inMemory;
}

_ResolvedStorePath _resolveStorePath(String dbPath) {
  final String input = dbPath.trim();
  if (input.isEmpty) {
    throw ArgumentError('Database path must not be empty.');
  }

  final String lowerInput = input.toLowerCase();
  if (!lowerInput.startsWith('sqlite:') &&
      !lowerInput.startsWith('sqlite+aiosqlite:')) {
    return _ResolvedStorePath(
      path: input,
      connectPath: input,
      connectUri: input.startsWith('file:'),
      readOnly: false,
      inMemory: _isInMemoryStorePath(input),
    );
  }

  final RegExp shorthandMemoryUrl = RegExp(
    r'^sqlite(?:\+aiosqlite)?:\/\/:memory:(?:\?(.*))?$',
    caseSensitive: false,
  );
  final Match? shorthandMatch = shorthandMemoryUrl.firstMatch(input);
  if (shorthandMatch != null) {
    final String queryText = shorthandMatch.group(1) ?? '';
    final Map<String, List<String>> query = _parseQueryParameters(queryText);
    return _buildResolvedStorePath(
      path: ':memory:',
      query: query,
      dbPath: dbPath,
    );
  }

  final String sanitizedInput = _escapeInvalidPercents(input);
  final Uri uri;
  try {
    uri = Uri.parse(sanitizedInput);
  } on FormatException catch (e) {
    throw ArgumentError.value(
      dbPath,
      'dbPath',
      'Invalid sqlite URL: ${e.message}',
    );
  }

  final String rawPath = _extractRawSqlitePath(sanitizedInput);
  final String path = _resolveSqliteUriPath(rawPath, dbPath);

  final Map<String, List<String>> query = _parseQueryParameters(uri.query);
  return _buildResolvedStorePath(path: path, query: query, dbPath: dbPath);
}

_ResolvedStorePath _buildResolvedStorePath({
  required String path,
  required Map<String, List<String>> query,
  required String dbPath,
}) {
  if (path.isEmpty) {
    throw ArgumentError.value(
      dbPath,
      'dbPath',
      'SQLite URL must include a file path.',
    );
  }

  final bool readOnly = _parseSqliteReadOnlyMode(query);
  final bool inMemory =
      _isInMemoryStorePath(path) || _parseSqliteInMemoryMode(query);
  final String connectQuery = _buildSqliteConnectionQuery(query);

  if (connectQuery.isNotEmpty) {
    return _ResolvedStorePath(
      path: path,
      connectPath: 'file:${_encodeSqliteUriFilePath(path)}?$connectQuery',
      connectUri: true,
      readOnly: readOnly,
      inMemory: inMemory,
    );
  }

  return _ResolvedStorePath(
    path: path,
    connectPath: path,
    connectUri: path.startsWith('file:'),
    readOnly: readOnly,
    inMemory: inMemory,
  );
}

String _encodeSqliteUriFilePath(String path) {
  return path
      .replaceAll('%', '%25')
      .replaceAll('?', '%3F')
      .replaceAll('#', '%23');
}

String _resolveSqliteUriPath(String rawPath, String dbPath) {
  String path = Uri.decodeComponent(rawPath);
  if (path == ':memory:' || path == '/:memory:') {
    return ':memory:';
  }
  if (path.isEmpty || path == '/') {
    throw ArgumentError.value(
      dbPath,
      'dbPath',
      'SQLite URL must include a file path.',
    );
  }

  if (path.startsWith('//')) {
    // SQLAlchemy convention:
    // sqlite:////abs/path.db -> /abs/path.db
    path = path.substring(1);
  } else if (path.startsWith('/')) {
    // SQLAlchemy convention:
    // sqlite:///relative.db -> relative.db
    path = path.substring(1);
  }

  if (path.isEmpty) {
    throw ArgumentError.value(
      dbPath,
      'dbPath',
      'SQLite URL must include a file path.',
    );
  }
  return path;
}

String _extractRawSqlitePath(String sqliteUrl) {
  final int schemeSeparator = sqliteUrl.indexOf('://');
  if (schemeSeparator < 0) {
    return '';
  }

  String rest = sqliteUrl.substring(schemeSeparator + 3);
  final int queryIndex = rest.indexOf('?');
  final int fragmentIndex = rest.indexOf('#');
  int end = rest.length;
  if (queryIndex >= 0 && queryIndex < end) {
    end = queryIndex;
  }
  if (fragmentIndex >= 0 && fragmentIndex < end) {
    end = fragmentIndex;
  }
  rest = rest.substring(0, end);
  if (rest.isEmpty) {
    return '';
  }

  if (!rest.startsWith('/')) {
    if (rest == ':memory:') {
      return ':memory:';
    }
    final int slash = rest.indexOf('/');
    if (slash < 0) {
      return '';
    }
    return rest.substring(slash);
  }

  return rest;
}

bool _parseSqliteReadOnlyMode(Map<String, List<String>> query) {
  final List<String> modeValues = query['mode'] ?? <String>[];
  for (final String rawMode in modeValues) {
    if (rawMode.trim().toLowerCase() == 'ro') {
      return true;
    }
  }
  return false;
}

bool _parseSqliteInMemoryMode(Map<String, List<String>> query) {
  final List<String> modeValues = query['mode'] ?? <String>[];
  for (final String rawMode in modeValues) {
    if (rawMode.trim().toLowerCase() == 'memory') {
      return true;
    }
  }
  return false;
}

bool _isInMemoryStorePath(String path) {
  final String normalized = path.trim().toLowerCase();
  return normalized == ':memory:' || normalized == 'file::memory:';
}

Map<String, List<String>> _parseQueryParameters(String query) {
  if (query.isEmpty) {
    return <String, List<String>>{};
  }

  final Map<String, List<String>> parsed = <String, List<String>>{};
  for (final String pair in query.split('&')) {
    if (pair.isEmpty) {
      continue;
    }
    final int separator = pair.indexOf('=');
    final String keyPart = separator < 0 ? pair : pair.substring(0, separator);
    final String valuePart = separator < 0 ? '' : pair.substring(separator + 1);
    final String key = Uri.decodeQueryComponent(keyPart);
    final String value = Uri.decodeQueryComponent(valuePart);
    parsed.putIfAbsent(key, () => <String>[]).add(value);
  }
  return parsed;
}

String _buildSqliteConnectionQuery(Map<String, List<String>> query) {
  if (query.isEmpty) {
    return '';
  }

  final List<String> encodedPairs = <String>[];

  query.forEach((String key, List<String> values) {
    if (values.isEmpty) {
      return;
    }

    for (final String value in values) {
      encodedPairs.add(
        '${Uri.encodeQueryComponent(key)}=${Uri.encodeQueryComponent(value)}',
      );
    }
  });

  return encodedPairs.join('&');
}

String _escapeInvalidPercents(String input) {
  final StringBuffer escaped = StringBuffer();
  for (int index = 0; index < input.length; index++) {
    final String char = input[index];
    if (char != '%') {
      escaped.write(char);
      continue;
    }

    if (index + 2 < input.length &&
        _isHexDigit(input.codeUnitAt(index + 1)) &&
        _isHexDigit(input.codeUnitAt(index + 2))) {
      escaped.write(char);
      continue;
    }
    escaped.write('%25');
  }
  return escaped.toString();
}

bool _isHexDigit(int codeUnit) {
  return (codeUnit >= 48 && codeUnit <= 57) ||
      (codeUnit >= 65 && codeUnit <= 70) ||
      (codeUnit >= 97 && codeUnit <= 102);
}

Map<String, Object?> _mergeState({
  required Map<String, Object?>? appState,
  required Map<String, Object?>? userState,
  required Map<String, Object?> sessionState,
}) {
  final Map<String, Object?> merged = Map<String, Object?>.from(sessionState);
  if (appState != null) {
    appState.forEach((String key, Object? value) {
      merged['${State.appPrefix}$key'] = value;
    });
  }
  if (userState != null) {
    userState.forEach((String key, Object? value) {
      merged['${State.userPrefix}$key'] = value;
    });
  }
  return merged;
}

Map<String, Object?> _decodeJsonMap(Object? value) {
  if (value is Map) {
    return _castMap(value);
  }
  if (value is String && value.trim().isNotEmpty) {
    try {
      final Object? decoded = jsonDecode(value);
      if (decoded is Map) {
        return _castMap(decoded);
      }
    } catch (_) {
      return <String, Object?>{};
    }
  }
  return <String, Object?>{};
}

Map<String, Object?> _eventToJson(Event event) {
  return <String, Object?>{
    'invocationId': event.invocationId,
    'author': event.author,
    'id': event.id,
    'timestamp': event.timestamp,
    'actions': _eventActionsToJson(event.actions),
    if (!event.nodeInfo.isEmpty)
      'nodeInfo': eventNodeInfoToJson(event.nodeInfo),
    if (event.hasOutput)
      'output': event.output is Uint8List
          ? base64Url.encode(event.output as Uint8List)
          : event.output,
    if (event.longRunningToolIds != null)
      'longRunningToolIds': event.longRunningToolIds!.toList(),
    if (event.branch != null) 'branch': event.branch,
    if (event.isolationScope != null) 'isolationScope': event.isolationScope,
    if (event.modelVersion != null) 'modelVersion': event.modelVersion,
    if (event.content != null) 'content': _contentToJson(event.content!),
    if (event.partial != null) 'partial': event.partial,
    if (event.turnComplete != null) 'turnComplete': event.turnComplete,
    if (event.finishReason != null) 'finishReason': event.finishReason,
    if (event.errorCode != null) 'errorCode': event.errorCode,
    if (event.errorMessage != null) 'errorMessage': event.errorMessage,
    if (event.interrupted != null) 'interrupted': event.interrupted,
    if (event.customMetadata != null) 'customMetadata': event.customMetadata,
    if (event.usageMetadata != null) 'usageMetadata': event.usageMetadata,
    if (event.cacheCreationTokenCount != null)
      'cacheCreationTokenCount': event.cacheCreationTokenCount,
    if (event.inputTranscription != null)
      'inputTranscription': event.inputTranscription,
    if (event.outputTranscription != null)
      'outputTranscription': event.outputTranscription,
    if (event.avgLogprobs != null) 'avgLogprobs': event.avgLogprobs,
    if (event.logprobsResult != null) 'logprobsResult': event.logprobsResult,
    if (event.cacheMetadata != null) 'cacheMetadata': event.cacheMetadata,
    if (event.citationMetadata != null)
      'citationMetadata': event.citationMetadata,
    if (event.groundingMetadata != null)
      'groundingMetadata': event.groundingMetadata,
    if (event.urlContextMetadata != null)
      'urlContextMetadata': event.urlContextMetadata,
    if (event.interactionId != null) 'interactionId': event.interactionId,
    if (event.environmentId != null) 'environmentId': event.environmentId,
    if (event.liveSessionId != null) 'liveSessionId': event.liveSessionId,
    if (event.liveSessionResumptionUpdate != null)
      'liveSessionResumptionUpdate': event.liveSessionResumptionUpdate,
    if (event.goAway != null) 'goAway': event.goAway,
    if (event.voiceActivity != null)
      'voiceActivity': event.voiceActivity!.toJson(),
    if (event.turnCompleteReason != null)
      'turnCompleteReason': event.turnCompleteReason,
    if (event.interactionStatus != null)
      'interactionStatus': event.interactionStatus,
    if (event.customFields.isNotEmpty) 'customFields': event.customFields,
  };
}

Event _eventFromJson(Map<String, Object?> json) {
  final Object? rawVoiceActivity = json['voiceActivity'];
  final VoiceActivity? voiceActivity = rawVoiceActivity is VoiceActivity
      ? rawVoiceActivity
      : (rawVoiceActivity is Map
            ? VoiceActivity.fromJson(
                Map<String, dynamic>.from(rawVoiceActivity),
              )
            : null);
  final Event event = Event(
    invocationId: (json['invocationId'] ?? '') as String,
    author: (json['author'] ?? '') as String,
    id: (json['id'] ?? '') as String,
    timestamp: _asDouble(json['timestamp']),
    actions: _eventActionsFromJson(_castMap(json['actions'])),
    nodeInfo: eventNodeInfoFromJson(
      _castMap(json['nodeInfo'] ?? json['node_info']),
    ),
    longRunningToolIds: _asStringSet(json['longRunningToolIds']),
    branch: json['branch'] as String?,
    isolationScope:
        (json['isolationScope'] ?? json['isolation_scope']) as String?,
    modelVersion: json['modelVersion'] as String?,
    content: json['content'] is Map
        ? _contentFromJson(_castMap(json['content']))
        : null,
    partial: json['partial'] as bool?,
    turnComplete: json['turnComplete'] as bool?,
    finishReason: json['finishReason'] as String?,
    errorCode: json['errorCode'] as String?,
    errorMessage: json['errorMessage'] as String?,
    interrupted: json['interrupted'] as bool?,
    customMetadata: _castDynamicMap(json['customMetadata']),
    usageMetadata: json['usageMetadata'],
    cacheCreationTokenCount: (json['cacheCreationTokenCount'] as num?)?.toInt(),
    inputTranscription: json['inputTranscription'],
    outputTranscription: json['outputTranscription'],
    avgLogprobs: _asNullableDouble(json['avgLogprobs']),
    logprobsResult: json['logprobsResult'],
    cacheMetadata: json['cacheMetadata'],
    citationMetadata: json['citationMetadata'],
    groundingMetadata: json['groundingMetadata'],
    urlContextMetadata:
        json['urlContextMetadata'] ?? json['url_context_metadata'],
    interactionId: json['interactionId'] as String?,
    environmentId: json['environmentId'] as String?,
    liveSessionId: json['liveSessionId'] as String?,
    liveSessionResumptionUpdate: json['liveSessionResumptionUpdate'],
    goAway: json['goAway'],
    voiceActivity: voiceActivity,
    turnCompleteReason: json['turnCompleteReason'] as String?,
    interactionStatus: json['interactionStatus'] as String?,
  );
  final Map<String, dynamic>? customFields = _castDynamicMap(
    json['customFields'],
  );
  if (customFields != null && customFields.isNotEmpty) {
    event.customFields.addAll(customFields);
  }
  if (json.containsKey('output')) {
    event.output = json['output'];
    event.hasOutput = true;
  }
  return event;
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
    if (actions.renderUiWidgets.isNotEmpty)
      'renderUiWidgets': actions.renderUiWidgets
          .map((widget) => widget.toJson())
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
    if (actions.agentState != null) 'agentState': actions.agentState,
    if (actions.rewindBeforeInvocationId != null)
      'rewindBeforeInvocationId': actions.rewindBeforeInvocationId,
    if (actions.route != null) 'route': actions.route,
  };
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
    renderUiWidgets: _castObjectList(
      json['renderUiWidgets'],
    ).map(_uiWidgetFromJson).toList(growable: false),
    compaction: compaction,
    endOfAgent: json['endOfAgent'] as bool?,
    agentState: _castMap(json['agentState']),
    rewindBeforeInvocationId: json['rewindBeforeInvocationId'] as String?,
    route: json['route'],
  );
}

UiWidget _uiWidgetFromJson(Object? value) {
  if (value is Map<String, Object?>) {
    return UiWidget.fromJson(value);
  }
  if (value is Map) {
    return UiWidget.fromJson(
      value.map((Object? key, Object? item) => MapEntry('$key', item)),
    );
  }
  return UiWidget(id: '', provider: '');
}

Map<String, Object?> _contentToJson(Content content) {
  return <String, Object?>{
    if (content.role != null) 'role': content.role,
    'parts': content.parts.map((Part value) => _partToJson(value)).toList(),
  };
}

Content _contentFromJson(Map<String, Object?> json) {
  final List<Part> parts = <Part>[];
  final Object? rawParts = json['parts'];
  if (rawParts is List) {
    for (final Object? item in rawParts) {
      if (item is Map) {
        parts.add(_partFromJson(_castMap(item)));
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
    final Map<String, Object?> functionMap = _castMap(json['functionCall']);
    functionCall = FunctionCall(
      name: (functionMap['name'] ?? '') as String,
      args: _castDynamicMap(functionMap['args']) ?? <String, dynamic>{},
      id: functionMap['id'] as String?,
      partialArgs: _castMapList(
        functionMap['partialArgs'] ?? functionMap['partial_args'],
      ),
      willContinue: _asNullableBool(
        functionMap['willContinue'] ?? functionMap['will_continue'],
      ),
    );
  }

  FunctionResponse? functionResponse;
  if (json['functionResponse'] is Map) {
    final Map<String, Object?> functionMap = _castMap(json['functionResponse']);
    functionResponse = FunctionResponse(
      name: (functionMap['name'] ?? '') as String,
      response: _castDynamicMap(functionMap['response']) ?? <String, dynamic>{},
      id: functionMap['id'] as String?,
    );
  }

  InlineData? inlineData;
  if (json['inlineData'] is Map) {
    final Map<String, Object?> inlineMap = _castMap(json['inlineData']);
    final Object? rawData = inlineMap['data'];
    final List<int> bytes = <int>[];
    if (rawData is List) {
      for (final Object? item in rawData) {
        if (item is num) {
          bytes.add(item.toInt());
        }
      }
    }
    inlineData = InlineData(
      mimeType: (inlineMap['mimeType'] ?? '') as String,
      data: bytes,
      displayName: inlineMap['displayName'] as String?,
    );
  }

  FileData? fileData;
  if (json['fileData'] is Map) {
    final Map<String, Object?> fileMap = _castMap(json['fileData']);
    fileData = FileData(
      fileUri: (fileMap['fileUri'] ?? '') as String,
      mimeType: fileMap['mimeType'] as String?,
      displayName: fileMap['displayName'] as String?,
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
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

Map<String, int> _castIntMap(Object? value) {
  final Map<String, int> map = <String, int>{};
  if (value is Map) {
    value.forEach((Object? key, Object? raw) {
      if (raw is num) {
        map['$key'] = raw.toInt();
      }
    });
  }
  return map;
}

List<Object?> _castObjectList(Object? value) {
  if (value is List) {
    return List<Object?>.from(value);
  }
  return const <Object?>[];
}

Map<String, Object> _castObjectMap(Object? value) {
  final Map<String, Object> map = <String, Object>{};
  if (value is Map) {
    value.forEach((Object? key, Object? raw) {
      if (raw != null) {
        map['$key'] = raw;
      }
    });
  }
  return map;
}

Map<String, dynamic>? _castDynamicMap(Object? value) {
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return null;
}

List<int>? _castNullableIntList(Object? value) {
  if (value is! List) {
    return null;
  }
  final List<int> output = <int>[];
  for (final Object? item in value) {
    if (item is num) {
      output.add(item.toInt());
    }
  }
  if (output.isEmpty) {
    return null;
  }
  return output;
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

Set<String>? _asStringSet(Object? value) {
  if (value is List) {
    return value.whereType<String>().toSet();
  }
  return null;
}

double _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  return 0;
}

double? _asNullableDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  return null;
}

final class _Sqlite3Handle extends Opaque {}

final class _Sqlite3Statement extends Opaque {}

const int _sqliteOk = 0;
const int _sqliteRow = 100;
const int _sqliteDone = 101;

const int _sqliteInteger = 1;
const int _sqliteFloat = 2;
const int _sqliteText = 3;
const int _sqliteBlob = 4;
const int _sqliteNull = 5;

const int _sqliteOpenReadOnly = 0x00000001;
const int _sqliteOpenReadWrite = 0x00000002;
const int _sqliteOpenCreate = 0x00000004;
const int _sqliteOpenUri = 0x00000040;
const int _sqliteOpenFullMutex = 0x00010000;

class _SqliteDatabase {
  _SqliteDatabase._({
    required this._bindings,
    required this._handle,
    required this._displayPath,
  });

  factory _SqliteDatabase.open({
    required String connectPath,
    required String displayPath,
    required bool uri,
    required bool readOnly,
  }) {
    final _SqliteBindings bindings = _SqliteBindings.instance;
    final Pointer<Pointer<_Sqlite3Handle>> dbOut = _NativeMemory.allocate(
      sizeOf<Pointer<_Sqlite3Handle>>(),
    ).cast<Pointer<_Sqlite3Handle>>();
    dbOut.value = nullptr;

    final _NativeString path = _NativeString.fromDart(connectPath);
    final int flags =
        (readOnly
            ? _sqliteOpenReadOnly
            : (_sqliteOpenReadWrite | _sqliteOpenCreate)) |
        (uri ? _sqliteOpenUri : 0) |
        _sqliteOpenFullMutex;

    final int resultCode;
    try {
      resultCode = bindings.sqlite3OpenV2(
        path.pointer,
        dbOut,
        flags,
        nullptr.cast<Uint8>(),
      );
    } finally {
      path.dispose();
    }

    final Pointer<_Sqlite3Handle> handle = dbOut.value;
    _NativeMemory.free(dbOut.cast<Void>());

    if (resultCode != _sqliteOk) {
      String message = 'Failed to open SQLite database.';
      if (handle != nullptr) {
        message = _decodeCString(bindings.sqlite3Errmsg(handle));
        bindings.sqlite3CloseV2(handle);
      }
      throw FileSystemException(
        'SQLite open error ($resultCode): $message',
        displayPath,
      );
    }

    return _SqliteDatabase._(
      bindings: bindings,
      handle: handle,
      displayPath: displayPath,
    );
  }

  final _SqliteBindings _bindings;
  final Pointer<_Sqlite3Handle> _handle;
  final String _displayPath;
  bool _disposed = false;

  void dispose() {
    if (_disposed) {
      return;
    }
    _bindings.sqlite3CloseV2(_handle);
    _disposed = true;
  }

  void execute(String sql, [List<Object?> params = const <Object?>[]]) {
    _ensureOpen();
    final _PreparedStatement statement = _prepare(sql);
    try {
      _bindParameters(statement, params);
      int stepCode = _bindings.sqlite3Step(statement.handle);
      while (stepCode == _sqliteRow) {
        stepCode = _bindings.sqlite3Step(statement.handle);
      }
      if (stepCode != _sqliteDone) {
        _throwSqliteError(operation: 'execute', code: stepCode);
      }
    } finally {
      statement.dispose();
    }
  }

  List<Map<String, Object?>> query(
    String sql, [
    List<Object?> params = const <Object?>[],
  ]) {
    _ensureOpen();
    final _PreparedStatement statement = _prepare(sql);
    try {
      _bindParameters(statement, params);
      final List<Map<String, Object?>> rows = <Map<String, Object?>>[];

      while (true) {
        final int stepCode = _bindings.sqlite3Step(statement.handle);
        if (stepCode == _sqliteDone) {
          break;
        }
        if (stepCode != _sqliteRow) {
          _throwSqliteError(operation: 'query', code: stepCode);
        }

        final int columnCount = _bindings.sqlite3ColumnCount(statement.handle);
        final Map<String, Object?> row = <String, Object?>{};
        for (int index = 0; index < columnCount; index++) {
          final String name = _decodeCString(
            _bindings.sqlite3ColumnName(statement.handle, index),
          );
          row[name] = _readColumn(statement.handle, index);
        }
        rows.add(row);
      }

      return rows;
    } finally {
      statement.dispose();
    }
  }

  _PreparedStatement _prepare(String sql) {
    final _NativeString sqlString = _NativeString.fromDart(sql);
    final Pointer<Pointer<_Sqlite3Statement>> stmtOut = _NativeMemory.allocate(
      sizeOf<Pointer<_Sqlite3Statement>>(),
    ).cast<Pointer<_Sqlite3Statement>>();
    stmtOut.value = nullptr;

    final int resultCode;
    try {
      resultCode = _bindings.sqlite3PrepareV2(
        _handle,
        sqlString.pointer,
        -1,
        stmtOut,
        nullptr.cast<Pointer<Uint8>>(),
      );
    } finally {
      sqlString.dispose();
    }

    final Pointer<_Sqlite3Statement> statement = stmtOut.value;
    _NativeMemory.free(stmtOut.cast<Void>());

    if (resultCode != _sqliteOk) {
      if (statement != nullptr) {
        _bindings.sqlite3Finalize(statement);
      }
      _throwSqliteError(operation: 'prepare', code: resultCode);
    }

    return _PreparedStatement(_bindings, statement);
  }

  void _bindParameters(_PreparedStatement statement, List<Object?> params) {
    for (int index = 0; index < params.length; index++) {
      final Object? value = params[index];
      final int parameterIndex = index + 1;
      int resultCode;

      if (value == null) {
        resultCode = _bindings.sqlite3BindNull(
          statement.handle,
          parameterIndex,
        );
      } else if (value is bool) {
        resultCode = _bindings.sqlite3BindInt(
          statement.handle,
          parameterIndex,
          value ? 1 : 0,
        );
      } else if (value is int) {
        resultCode = _bindings.sqlite3BindInt64(
          statement.handle,
          parameterIndex,
          value,
        );
      } else if (value is double) {
        resultCode = _bindings.sqlite3BindDouble(
          statement.handle,
          parameterIndex,
          value,
        );
      } else if (value is num) {
        resultCode = _bindings.sqlite3BindDouble(
          statement.handle,
          parameterIndex,
          value.toDouble(),
        );
      } else {
        final _NativeString textValue = _NativeString.fromDart('$value');
        statement.registerOwnedString(textValue);
        resultCode = _bindings.sqlite3BindText(
          statement.handle,
          parameterIndex,
          textValue.pointer,
          -1,
          nullptr.cast<NativeFunction<_SqliteDestructorNative>>(),
        );
      }

      if (resultCode != _sqliteOk) {
        _throwSqliteError(operation: 'bind', code: resultCode);
      }
    }
  }

  Object? _readColumn(Pointer<_Sqlite3Statement> statement, int index) {
    final int type = _bindings.sqlite3ColumnType(statement, index);
    switch (type) {
      case _sqliteNull:
        return null;
      case _sqliteInteger:
        return _bindings.sqlite3ColumnInt64(statement, index);
      case _sqliteFloat:
        return _bindings.sqlite3ColumnDouble(statement, index);
      case _sqliteText:
        return _decodeCString(_bindings.sqlite3ColumnText(statement, index));
      case _sqliteBlob:
        final int length = _bindings.sqlite3ColumnBytes(statement, index);
        if (length <= 0) {
          return Uint8List(0);
        }
        final Pointer<Void> blobPointer = _bindings.sqlite3ColumnBlob(
          statement,
          index,
        );
        if (blobPointer == nullptr) {
          return Uint8List(0);
        }
        return Uint8List.fromList(
          blobPointer.cast<Uint8>().asTypedList(length),
        );
      default:
        return null;
    }
  }

  void _ensureOpen() {
    if (_disposed) {
      throw StateError('SQLite database connection is already closed.');
    }
  }

  Never _throwSqliteError({required String operation, required int code}) {
    final String message = _decodeCString(_bindings.sqlite3Errmsg(_handle));
    throw FileSystemException(
      'SQLite $operation error ($code): $message',
      _displayPath,
    );
  }
}

class _PreparedStatement {
  _PreparedStatement(this._bindings, this.handle);

  final _SqliteBindings _bindings;
  final Pointer<_Sqlite3Statement> handle;
  final List<_NativeString> _ownedStrings = <_NativeString>[];
  bool _disposed = false;

  void registerOwnedString(_NativeString value) {
    _ownedStrings.add(value);
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _bindings.sqlite3Finalize(handle);
    for (final _NativeString string in _ownedStrings) {
      string.dispose();
    }
    _ownedStrings.clear();
    _disposed = true;
  }
}

class _SqliteBindings {
  _SqliteBindings._(DynamicLibrary library)
    : sqlite3OpenV2 = library
          .lookupFunction<_SqliteOpenV2Native, _SqliteOpenV2Dart>(
            'sqlite3_open_v2',
          ),
      sqlite3CloseV2 = library
          .lookupFunction<_SqliteCloseV2Native, _SqliteCloseV2Dart>(
            'sqlite3_close_v2',
          ),
      sqlite3Errmsg = library
          .lookupFunction<_SqliteErrmsgNative, _SqliteErrmsgDart>(
            'sqlite3_errmsg',
          ),
      sqlite3PrepareV2 = library
          .lookupFunction<_SqlitePrepareV2Native, _SqlitePrepareV2Dart>(
            'sqlite3_prepare_v2',
          ),
      sqlite3Step = library.lookupFunction<_SqliteStepNative, _SqliteStepDart>(
        'sqlite3_step',
      ),
      sqlite3Finalize = library
          .lookupFunction<_SqliteFinalizeNative, _SqliteFinalizeDart>(
            'sqlite3_finalize',
          ),
      sqlite3BindNull = library
          .lookupFunction<_SqliteBindNullNative, _SqliteBindNullDart>(
            'sqlite3_bind_null',
          ),
      sqlite3BindInt = library
          .lookupFunction<_SqliteBindIntNative, _SqliteBindIntDart>(
            'sqlite3_bind_int',
          ),
      sqlite3BindInt64 = library
          .lookupFunction<_SqliteBindInt64Native, _SqliteBindInt64Dart>(
            'sqlite3_bind_int64',
          ),
      sqlite3BindDouble = library
          .lookupFunction<_SqliteBindDoubleNative, _SqliteBindDoubleDart>(
            'sqlite3_bind_double',
          ),
      sqlite3BindText = library
          .lookupFunction<_SqliteBindTextNative, _SqliteBindTextDart>(
            'sqlite3_bind_text',
          ),
      sqlite3ColumnCount = library
          .lookupFunction<_SqliteColumnCountNative, _SqliteColumnCountDart>(
            'sqlite3_column_count',
          ),
      sqlite3ColumnName = library
          .lookupFunction<_SqliteColumnNameNative, _SqliteColumnNameDart>(
            'sqlite3_column_name',
          ),
      sqlite3ColumnType = library
          .lookupFunction<_SqliteColumnTypeNative, _SqliteColumnTypeDart>(
            'sqlite3_column_type',
          ),
      sqlite3ColumnInt64 = library
          .lookupFunction<_SqliteColumnInt64Native, _SqliteColumnInt64Dart>(
            'sqlite3_column_int64',
          ),
      sqlite3ColumnDouble = library
          .lookupFunction<_SqliteColumnDoubleNative, _SqliteColumnDoubleDart>(
            'sqlite3_column_double',
          ),
      sqlite3ColumnText = library
          .lookupFunction<_SqliteColumnTextNative, _SqliteColumnTextDart>(
            'sqlite3_column_text',
          ),
      sqlite3ColumnBlob = library
          .lookupFunction<_SqliteColumnBlobNative, _SqliteColumnBlobDart>(
            'sqlite3_column_blob',
          ),
      sqlite3ColumnBytes = library
          .lookupFunction<_SqliteColumnBytesNative, _SqliteColumnBytesDart>(
            'sqlite3_column_bytes',
          );

  static final _SqliteBindings instance = _SqliteBindings._(
    _openSqliteLibrary(),
  );

  final _SqliteOpenV2Dart sqlite3OpenV2;
  final _SqliteCloseV2Dart sqlite3CloseV2;
  final _SqliteErrmsgDart sqlite3Errmsg;
  final _SqlitePrepareV2Dart sqlite3PrepareV2;
  final _SqliteStepDart sqlite3Step;
  final _SqliteFinalizeDart sqlite3Finalize;
  final _SqliteBindNullDart sqlite3BindNull;
  final _SqliteBindIntDart sqlite3BindInt;
  final _SqliteBindInt64Dart sqlite3BindInt64;
  final _SqliteBindDoubleDart sqlite3BindDouble;
  final _SqliteBindTextDart sqlite3BindText;
  final _SqliteColumnCountDart sqlite3ColumnCount;
  final _SqliteColumnNameDart sqlite3ColumnName;
  final _SqliteColumnTypeDart sqlite3ColumnType;
  final _SqliteColumnInt64Dart sqlite3ColumnInt64;
  final _SqliteColumnDoubleDart sqlite3ColumnDouble;
  final _SqliteColumnTextDart sqlite3ColumnText;
  final _SqliteColumnBlobDart sqlite3ColumnBlob;
  final _SqliteColumnBytesDart sqlite3ColumnBytes;
}

class _NativeMemory {
  static final DynamicLibrary _library = _openCLibrary();

  static final Pointer<Void> Function(int) _malloc = _library
      .lookupFunction<
        Pointer<Void> Function(IntPtr),
        Pointer<Void> Function(int)
      >('malloc');

  static final void Function(Pointer<Void>) _free = _library
      .lookupFunction<
        Void Function(Pointer<Void>),
        void Function(Pointer<Void>)
      >('free');

  static Pointer<Void> allocate(int byteCount) {
    final Pointer<Void> pointer = _malloc(byteCount);
    if (pointer == nullptr) {
      throw StateError('Native allocation failed.');
    }
    return pointer;
  }

  static void free(Pointer<Void> pointer) {
    if (pointer == nullptr) {
      return;
    }
    _free(pointer);
  }
}

class _NativeString {
  _NativeString._(this.pointer);

  final Pointer<Uint8> pointer;

  factory _NativeString.fromDart(String value) {
    final List<int> bytes = utf8.encode(value);
    final Pointer<Uint8> buffer = _NativeMemory.allocate(
      bytes.length + 1,
    ).cast<Uint8>();
    final Uint8List nativeBytes = buffer.asTypedList(bytes.length + 1);
    nativeBytes.setRange(0, bytes.length, bytes);
    nativeBytes[bytes.length] = 0;
    return _NativeString._(buffer);
  }

  void dispose() {
    _NativeMemory.free(pointer.cast<Void>());
  }
}

String _decodeCString(Pointer<Uint8> pointer) {
  if (pointer == nullptr) {
    return '';
  }

  int length = 0;
  while (pointer[length] != 0) {
    length += 1;
  }

  if (length == 0) {
    return '';
  }

  return utf8.decode(pointer.asTypedList(length), allowMalformed: true);
}

DynamicLibrary _openSqliteLibrary() {
  if (Platform.isMacOS) {
    return DynamicLibrary.open('/usr/lib/libsqlite3.dylib');
  }
  if (Platform.isLinux) {
    try {
      return DynamicLibrary.open('libsqlite3.so.0');
    } catch (_) {
      return DynamicLibrary.open('libsqlite3.so');
    }
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open('sqlite3.dll');
  }
  return DynamicLibrary.process();
}

DynamicLibrary _openCLibrary() {
  if (Platform.isMacOS) {
    return DynamicLibrary.open('/usr/lib/libSystem.B.dylib');
  }
  if (Platform.isLinux) {
    return DynamicLibrary.open('libc.so.6');
  }
  if (Platform.isWindows) {
    return DynamicLibrary.open('msvcrt.dll');
  }
  return DynamicLibrary.process();
}

typedef _SqliteDestructorNative = Void Function(Pointer<Void>);

typedef _SqliteOpenV2Native =
    Int32 Function(
      Pointer<Uint8> filename,
      Pointer<Pointer<_Sqlite3Handle>> db,
      Int32 flags,
      Pointer<Uint8> vfs,
    );

typedef _SqliteOpenV2Dart =
    int Function(
      Pointer<Uint8> filename,
      Pointer<Pointer<_Sqlite3Handle>> db,
      int flags,
      Pointer<Uint8> vfs,
    );

typedef _SqliteCloseV2Native = Int32 Function(Pointer<_Sqlite3Handle> db);
typedef _SqliteCloseV2Dart = int Function(Pointer<_Sqlite3Handle> db);

typedef _SqliteErrmsgNative =
    Pointer<Uint8> Function(Pointer<_Sqlite3Handle> db);
typedef _SqliteErrmsgDart = Pointer<Uint8> Function(Pointer<_Sqlite3Handle> db);

typedef _SqlitePrepareV2Native =
    Int32 Function(
      Pointer<_Sqlite3Handle> db,
      Pointer<Uint8> sql,
      Int32 byteCount,
      Pointer<Pointer<_Sqlite3Statement>> statement,
      Pointer<Pointer<Uint8>> tail,
    );

typedef _SqlitePrepareV2Dart =
    int Function(
      Pointer<_Sqlite3Handle> db,
      Pointer<Uint8> sql,
      int byteCount,
      Pointer<Pointer<_Sqlite3Statement>> statement,
      Pointer<Pointer<Uint8>> tail,
    );

typedef _SqliteStepNative =
    Int32 Function(Pointer<_Sqlite3Statement> statement);
typedef _SqliteStepDart = int Function(Pointer<_Sqlite3Statement> statement);

typedef _SqliteFinalizeNative =
    Int32 Function(Pointer<_Sqlite3Statement> statement);
typedef _SqliteFinalizeDart =
    int Function(Pointer<_Sqlite3Statement> statement);

typedef _SqliteBindNullNative =
    Int32 Function(Pointer<_Sqlite3Statement> statement, Int32 index);
typedef _SqliteBindNullDart =
    int Function(Pointer<_Sqlite3Statement> statement, int index);

typedef _SqliteBindIntNative =
    Int32 Function(
      Pointer<_Sqlite3Statement> statement,
      Int32 index,
      Int32 value,
    );
typedef _SqliteBindIntDart =
    int Function(Pointer<_Sqlite3Statement> statement, int index, int value);

typedef _SqliteBindInt64Native =
    Int32 Function(
      Pointer<_Sqlite3Statement> statement,
      Int32 index,
      Int64 value,
    );
typedef _SqliteBindInt64Dart =
    int Function(Pointer<_Sqlite3Statement> statement, int index, int value);

typedef _SqliteBindDoubleNative =
    Int32 Function(
      Pointer<_Sqlite3Statement> statement,
      Int32 index,
      Double value,
    );
typedef _SqliteBindDoubleDart =
    int Function(Pointer<_Sqlite3Statement> statement, int index, double value);

typedef _SqliteBindTextNative =
    Int32 Function(
      Pointer<_Sqlite3Statement> statement,
      Int32 index,
      Pointer<Uint8> value,
      Int32 length,
      Pointer<NativeFunction<_SqliteDestructorNative>> destructor,
    );

typedef _SqliteBindTextDart =
    int Function(
      Pointer<_Sqlite3Statement> statement,
      int index,
      Pointer<Uint8> value,
      int length,
      Pointer<NativeFunction<_SqliteDestructorNative>> destructor,
    );

typedef _SqliteColumnCountNative =
    Int32 Function(Pointer<_Sqlite3Statement> statement);
typedef _SqliteColumnCountDart =
    int Function(Pointer<_Sqlite3Statement> statement);

typedef _SqliteColumnNameNative =
    Pointer<Uint8> Function(Pointer<_Sqlite3Statement> statement, Int32 column);
typedef _SqliteColumnNameDart =
    Pointer<Uint8> Function(Pointer<_Sqlite3Statement> statement, int column);

typedef _SqliteColumnTypeNative =
    Int32 Function(Pointer<_Sqlite3Statement> statement, Int32 column);
typedef _SqliteColumnTypeDart =
    int Function(Pointer<_Sqlite3Statement> statement, int column);

typedef _SqliteColumnInt64Native =
    Int64 Function(Pointer<_Sqlite3Statement> statement, Int32 column);
typedef _SqliteColumnInt64Dart =
    int Function(Pointer<_Sqlite3Statement> statement, int column);

typedef _SqliteColumnDoubleNative =
    Double Function(Pointer<_Sqlite3Statement> statement, Int32 column);
typedef _SqliteColumnDoubleDart =
    double Function(Pointer<_Sqlite3Statement> statement, int column);

typedef _SqliteColumnTextNative =
    Pointer<Uint8> Function(Pointer<_Sqlite3Statement> statement, Int32 column);
typedef _SqliteColumnTextDart =
    Pointer<Uint8> Function(Pointer<_Sqlite3Statement> statement, int column);

typedef _SqliteColumnBlobNative =
    Pointer<Void> Function(Pointer<_Sqlite3Statement> statement, Int32 column);
typedef _SqliteColumnBlobDart =
    Pointer<Void> Function(Pointer<_Sqlite3Statement> statement, int column);

typedef _SqliteColumnBytesNative =
    Int32 Function(Pointer<_Sqlite3Statement> statement, Int32 column);
typedef _SqliteColumnBytesDart =
    int Function(Pointer<_Sqlite3Statement> statement, int column);
