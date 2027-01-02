import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

class _FakeVertexAiSessionApiClient implements VertexAiSessionApiClient {
  int _sessionCounter = 1;
  int _eventCounter = 1;
  final Map<String, Map<String, Object?>> _sessionsById =
      <String, Map<String, Object?>>{};
  final Map<String, List<Map<String, Object?>>> _eventsBySessionId =
      <String, List<Map<String, Object?>>>{};

  @override
  Future<Map<String, Object?>?> createSession({
    required String reasoningEngineId,
    required String userId,
    required Map<String, Object?> config,
  }) async {
    final String? requestedId = config['session_id'] as String?;
    final String id = requestedId != null && requestedId.trim().isNotEmpty
        ? requestedId.trim()
        : 'session_${_sessionCounter++}';
    final String now = DateTime.now().toUtc().toIso8601String();
    final Map<String, Object?> session = <String, Object?>{
      'name': 'reasoningEngines/$reasoningEngineId/sessions/$id',
      'user_id': userId,
      'session_state': _asObjectMap(config['session_state']),
      'update_time': now,
      'create_time': now,
    };
    _sessionsById[id] = Map<String, Object?>.from(session);
    _eventsBySessionId[id] = <Map<String, Object?>>[];
    return Map<String, Object?>.from(session);
  }

  @override
  Future<Map<String, Object?>?> getSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {
    final Map<String, Object?>? session = _sessionsById[sessionId];
    if (session == null) {
      return null;
    }
    return Map<String, Object?>.from(session);
  }

  @override
  Stream<Map<String, Object?>> listSessions({
    required String reasoningEngineId,
    String? userId,
  }) async* {
    for (final Map<String, Object?> row in _sessionsById.values) {
      final String name = '${row['name'] ?? ''}';
      if (!name.startsWith('reasoningEngines/$reasoningEngineId/sessions/')) {
        continue;
      }
      if (userId != null && '${row['user_id'] ?? ''}' != userId) {
        continue;
      }
      yield Map<String, Object?>.from(row);
    }
  }

  @override
  Future<void> deleteSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {
    _sessionsById.remove(sessionId);
    _eventsBySessionId.remove(sessionId);
  }

  @override
  Stream<Map<String, Object?>> listEvents({
    required String reasoningEngineId,
    required String sessionId,
    double? afterTimestamp,
  }) async* {
    final List<Map<String, Object?>> rows =
        _eventsBySessionId[sessionId] ?? <Map<String, Object?>>[];
    for (final Map<String, Object?> row in rows) {
      if (afterTimestamp != null) {
        final DateTime? parsed = DateTime.tryParse('${row['timestamp'] ?? ''}');
        if (parsed != null &&
            parsed.toUtc().millisecondsSinceEpoch / 1000 < afterTimestamp) {
          continue;
        }
      }
      yield Map<String, Object?>.from(row);
    }
  }

  Future<void> Function({
    required String reasoningEngineId,
    required String sessionId,
    required String author,
    required String invocationId,
    required double timestamp,
    required Map<String, Object?> config,
  })? onAppendEvent;

  @override
  Future<void> appendEvent({
    required String reasoningEngineId,
    required String sessionId,
    required String author,
    required String invocationId,
    required double timestamp,
    required Map<String, Object?> config,
  }) async {
    if (onAppendEvent != null) {
      await onAppendEvent!(
        reasoningEngineId: reasoningEngineId,
        sessionId: sessionId,
        author: author,
        invocationId: invocationId,
        timestamp: timestamp,
        config: config,
      );
      return;
    }
    final Map<String, Object?>? session = _sessionsById[sessionId];
    if (session == null) {
      throw StateError('Session $sessionId not found.');
    }

    final String eventId = 'evt_${_eventCounter++}';
    final Map<String, Object?> event = <String, Object?>{
      'name':
          'reasoningEngines/$reasoningEngineId/sessions/$sessionId/events/$eventId',
      'invocation_id': invocationId,
      'author': author,
      'timestamp': DateTime.fromMillisecondsSinceEpoch(
        (timestamp * 1000).round(),
        isUtc: true,
      ).toIso8601String(),
      if (config['content'] != null) 'content': config['content'],
      if (config['actions'] != null) 'actions': config['actions'],
      if (config['event_metadata'] != null)
        'event_metadata': config['event_metadata'],
      if (config['error_code'] != null) 'error_code': config['error_code'],
      if (config['error_message'] != null)
        'error_message': config['error_message'],
      if (config['raw_event'] != null) 'raw_event': config['raw_event'],
    };
    _eventsBySessionId
        .putIfAbsent(sessionId, () => <Map<String, Object?>>[])
        .add(event);

    final Map<String, Object?> actions = _asObjectMap(config['actions']);
    final Map<String, Object?> stateDelta = _asObjectMap(
      actions['state_delta'],
    );
    final Map<String, Object?> state = _asObjectMap(session['session_state']);
    state.addAll(stateDelta);
    session['session_state'] = state;
    session['update_time'] = event['timestamp']!;
  }
}

Map<String, Object?> _asObjectMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

Future<void> _ensureDatabasePortReachableOrSkip({
  required String dbUrl,
  required int defaultPort,
  required String label,
}) async {
  final Uri uri = Uri.parse(dbUrl.trim());
  final String host = uri.host.isEmpty ? 'localhost' : uri.host;
  final int port = uri.hasPort ? uri.port : defaultPort;
  try {
    final Socket socket = await Socket.connect(
      host,
      port,
      timeout: const Duration(seconds: 1),
    );
    await socket.close();
  } catch (_) {
    markTestSkipped(
      '$label integration test skipped: cannot reach $host:$port',
    );
  }
}

String? _readSqliteIndexSql(String dbPath, String indexName) {
  final sqlite.Database database = sqlite.sqlite3.open(dbPath);
  try {
    final rows = database.select(
      'SELECT sql FROM sqlite_master WHERE type = ? AND name = ?',
      <Object?>['index', indexName],
    );
    if (rows.isEmpty) {
      return null;
    }
    return '${rows.first['sql'] ?? ''}';
  } finally {
    database.close();
  }
}

void main() {
  group('InMemorySessionService', () {
    test(
      'appendEvent throws SessionNotFoundError when session does not exist',
      () async {
        final InMemorySessionService service = InMemorySessionService();
        final Session session = await service.createSession(
          appName: 'app',
          userId: 'u1',
        );
        await service.deleteSession(
          appName: 'app',
          userId: 'u1',
          sessionId: session.id,
        );

        final Event event = Event(
          invocationId: 'inv_missing',
          author: 'agent',
          content: Content.modelText('hello'),
        );

        expect(
          () => service.appendEvent(session: session, event: event),
          throwsA(isA<SessionNotFoundError>()),
        );
      },
    );
  });

  group('SqliteSessionService', () {
    test('persists event isolationScope through sqlite roundtrip', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_isolation_scope_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final SqliteSessionService service = SqliteSessionService(
        '${dir.path}/sessions.db',
      );
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await service.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv_scope',
          author: 'agent',
          isolationScope: 'call_scope_1',
          content: Content.modelText('scoped'),
        ),
      );

      final Session? reloaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
      );

      expect(reloaded, isNotNull);
      expect(reloaded!.events.single.isolationScope, 'call_scope_1');
    });

    test('creates latest events lookup index for new sqlite stores', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_index_create_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final String dbPath = '${dir.path}/sessions.db';
      final SqliteSessionService service = SqliteSessionService(dbPath);
      await service.createSession(appName: 'app', userId: 'u1');

      final String? indexSql = _readSqliteIndexSql(
        dbPath,
        'idx_events_app_user_session_ts_id',
      );
      expect(indexSql, isNotNull);
      expect(
        indexSql,
        contains(
          'ON events (app_name, user_id, session_id, timestamp DESC, id DESC)',
        ),
      );
    });

    test(
      'recreates missing events lookup index for existing sqlite stores',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_index_recreate_',
        );
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final String dbPath = '${dir.path}/sessions.db';
        final SqliteSessionService service = SqliteSessionService(dbPath);
        await service.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        );

        final sqlite.Database database = sqlite.sqlite3.open(dbPath);
        try {
          database.execute('DROP INDEX idx_events_app_user_session_ts_id');
        } finally {
          database.close();
        }
        expect(
          _readSqliteIndexSql(dbPath, 'idx_events_app_user_session_ts_id'),
          isNull,
        );

        final SqliteSessionService reopened = SqliteSessionService(dbPath);
        final Session? session = await reopened.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        );

        expect(session, isNotNull);
        expect(
          _readSqliteIndexSql(dbPath, 'idx_events_app_user_session_ts_id'),
          isNotNull,
        );
      },
    );

    test('persists sessions and events to disk', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_service_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final String dbPath = '${dir.path}/sessions.db';
      final SqliteSessionService service = SqliteSessionService(dbPath);
      final Session created = await service.createSession(
        appName: 'app',
        userId: 'u1',
        state: <String, Object?>{
          '${State.appPrefix}locale': 'ko',
          '${State.userPrefix}plan': 'pro',
          'turn': 1,
        },
      );
      expect(created.state['${State.appPrefix}locale'], 'ko');
      expect(created.state['${State.userPrefix}plan'], 'pro');
      expect(created.state['turn'], 1);

      final Event event = Event(
        invocationId: 'inv1',
        author: 'agent',
        content: Content.modelText('hello'),
        actions: EventActions(
          stateDelta: <String, Object?>{
            'score': 99,
            '${State.userPrefix}tier': 'gold',
            '${State.tempPrefix}scratch': 'tmp',
          },
        ),
      );
      await service.appendEvent(session: created, event: event);
      expect(created.state['score'], 99);
      expect(created.state['${State.userPrefix}tier'], 'gold');
      expect(created.state['${State.tempPrefix}scratch'], 'tmp');
      expect(
        created.events.single.actions.stateDelta.containsKey(
          '${State.tempPrefix}scratch',
        ),
        isFalse,
      );

      final RandomAccessFile sqliteFile = await File(dbPath).open();
      final List<int> header = await sqliteFile.read(16);
      await sqliteFile.close();
      expect(String.fromCharCodes(header.take(15)), 'SQLite format 3');

      final SqliteSessionService reopened = SqliteSessionService(dbPath);
      final Session? loaded = await reopened.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: created.id,
      );
      expect(loaded, isNotNull);
      expect(loaded!.events, hasLength(1));
      expect(loaded.state['score'], 99);
      expect(loaded.state['${State.userPrefix}tier'], 'gold');
      expect(loaded.state.containsKey('${State.tempPrefix}scratch'), isFalse);
      expect(
        loaded.events.single.actions.stateDelta.containsKey(
          '${State.tempPrefix}scratch',
        ),
        isFalse,
      );
      expect(loaded.events.first.content?.parts.first.text, 'hello');

      final Map<String, Object?> userState = await reopened.getUserState(
        appName: 'app',
        userId: 'u1',
      );
      expect(userState, <String, Object?>{'plan': 'pro', 'tier': 'gold'});
      userState['plan'] = 'mutated';
      final Map<String, Object?> copiedUserState = await reopened.getUserState(
        appName: 'app',
        userId: 'u1',
      );
      expect(copiedUserState['plan'], 'pro');
      expect(copiedUserState.containsKey('${State.appPrefix}locale'), isFalse);
      expect(copiedUserState.containsKey('score'), isFalse);
    });

    test('persists renderUiWidgets in sqlite event actions', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_widgets_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final SqliteSessionService service = SqliteSessionService(
        '${dir.path}/widgets.db',
      );
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await service.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv_widget',
          author: 'agent',
          actions: EventActions(
            renderUiWidgets: <UiWidget>[
              UiWidget(
                id: 'call_widget',
                provider: 'mcp',
                payload: <String, Object?>{'resource_uri': 'ui://widget/echo'},
              ),
            ],
          ),
        ),
      );

      final Session? loaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
      );
      expect(loaded, isNotNull);
      expect(loaded!.events, hasLength(1));
      expect(loaded.events.single.actions.renderUiWidgets, hasLength(1));
      expect(
        loaded.events.single.actions.renderUiWidgets.single.id,
        'call_widget',
      );
      expect(
        loaded
            .events
            .single
            .actions
            .renderUiWidgets
            .single
            .payload['resource_uri'],
        'ui://widget/echo',
      );
    });

    test('persists workflow nodeInfo in sqlite event payload', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_node_info_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final SqliteSessionService service = SqliteSessionService(
        '${dir.path}/node_info.db',
      );
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await service.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv_node_info',
          author: 'node',
          output: 'done',
          nodeInfo: NodeInfo(
            path: 'workflow@1/node@3',
            outputFor: <String>['workflow@1/node@3'],
            messageAsOutput: false,
          ),
        ),
      );

      final Session? loaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
      );
      expect(loaded, isNotNull);
      expect(loaded!.events.single.nodeInfo.path, 'workflow@1/node@3');
      expect(loaded.events.single.nodeInfo.outputFor, <String>[
        'workflow@1/node@3',
      ]);
      expect(loaded.events.single.nodeInfo.messageAsOutput, isFalse);
      expect(loaded.events.single.output, 'done');
    });

    test(
      'persists live session control fields in sqlite event payload',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_live_session_',
        );
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final SqliteSessionService service = SqliteSessionService(
          '${dir.path}/live_session.db',
        );
        final Session session = await service.createSession(
          appName: 'app',
          userId: 'u1',
        );
        await service.appendEvent(
          session: session,
          event: Event(
            invocationId: 'inv_live_session',
            author: 'agent',
            liveSessionId: 'live_session_1',
            liveSessionResumptionUpdate: <String, Object?>{
              'new_handle': 'resume-handle',
            },
            goAway: <String, Object?>{'reason': 'server_restart'},
            content: Content.modelText('hello'),
          ),
        );

        final Session? loaded = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(loaded, isNotNull);
        expect(loaded!.events, hasLength(1));
        expect(loaded.events.single.liveSessionId, 'live_session_1');
        expect(
          loaded.events.single.liveSessionResumptionUpdate,
          <String, Object?>{'new_handle': 'resume-handle'},
        );
        expect(loaded.events.single.goAway, <String, Object?>{
          'reason': 'server_restart',
        });
      },
    );

    test('enforces stale-session protection when appending events', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_stale_check_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final String dbPath = '${dir.path}/stale_check.db';
      final SqliteSessionService service = SqliteSessionService(dbPath);
      final Session original = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Session fresh = (await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: original.id,
      ))!;

      final Event first = Event(
        invocationId: 'inv_stale_1',
        author: 'agent',
        timestamp: original.lastUpdateTime + 10,
        actions: EventActions(stateDelta: <String, Object?>{'a': 1}),
      );
      await service.appendEvent(session: fresh, event: first);

      final Event staleAppend = Event(
        invocationId: 'inv_stale_2',
        author: 'agent',
        timestamp: first.timestamp + 1,
        actions: EventActions(stateDelta: <String, Object?>{'b': 2}),
      );
      await expectLater(
        () => service.appendEvent(session: original, event: staleAppend),
        throwsA(
          isA<StateError>().having(
            (StateError error) => error.message,
            'message',
            contains('modified in storage'),
          ),
        ),
      );

      final Session? loaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: original.id,
      );
      expect(loaded, isNotNull);
      expect(loaded!.events, hasLength(1));
      expect(loaded.state['a'], 1);
      expect(loaded.state.containsKey('b'), isFalse);
    });

    test(
      'markerless sessions allow timestamp drift when storage revision matches',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_markerless_current_',
        );
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final SqliteSessionService service = SqliteSessionService(
          '${dir.path}/markerless_current.db',
        );
        final Session session = await service.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        );

        final Event first = Event(
          invocationId: 'inv_marker_1',
          author: 'agent',
          timestamp: session.lastUpdateTime + 10,
        );
        await service.appendEvent(session: session, event: first);

        session.storageUpdateMarker = null;
        session.lastUpdateTime -= 0.0001;

        final Event second = Event(
          invocationId: 'inv_marker_2',
          author: 'agent',
          timestamp: first.timestamp + 10,
        );
        await service.appendEvent(session: session, event: second);

        final Session? loaded = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(loaded, isNotNull);
        expect(
          loaded!.events.map((Event event) => event.invocationId).toList(),
          <String>['inv_marker_1', 'inv_marker_2'],
        );
      },
    );

    test('applies GetSessionConfig filters for persisted events', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_event_filters_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final SqliteSessionService service = SqliteSessionService(
        '${dir.path}/filters.db',
      );
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );

      final double base = session.lastUpdateTime + 100;
      for (int i = 1; i <= 5; i += 1) {
        await service.appendEvent(
          session: session,
          event: Event(
            invocationId: 'inv_filter_$i',
            author: 'agent',
            timestamp: base + i,
            actions: EventActions(stateDelta: <String, Object?>{'k$i': 'v$i'}),
          ),
        );
      }

      final Session? recent = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
        config: GetSessionConfig(numRecentEvents: 3),
      );
      expect(recent, isNotNull);
      expect(recent!.events, hasLength(3));
      expect(
        recent.events.map((Event event) => event.timestamp).toList(),
        <double>[base + 3, base + 4, base + 5],
      );

      final Session? none = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
        config: GetSessionConfig(numRecentEvents: 0),
      );
      expect(none, isNotNull);
      expect(none!.events, isEmpty);

      final Session? after = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
        config: GetSessionConfig(afterTimestamp: base + 4),
      );
      expect(after, isNotNull);
      expect(after!.events, hasLength(2));
      expect(
        after.events.map((Event event) => event.timestamp).toList(),
        <double>[base + 4, base + 5],
      );

      final Session? combined = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
        config: GetSessionConfig(afterTimestamp: base + 4, numRecentEvents: 3),
      );
      expect(combined, isNotNull);
      expect(combined!.events, hasLength(2));
      expect(
        combined.events.map((Event event) => event.timestamp).toList(),
        <double>[base + 4, base + 5],
      );
    });

    test('lists merged state and deletes persisted sessions', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_list_delete_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final SqliteSessionService service = SqliteSessionService(
        '${dir.path}/list_delete.db',
      );
      final Session user1 = await service.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        state: <String, Object?>{
          '${State.appPrefix}locale': 'ko',
          '${State.userPrefix}plan': 'pro',
          'turn': 1,
        },
      );
      await service.createSession(
        appName: 'app',
        userId: 'u2',
        sessionId: 's2',
      );

      await service.appendEvent(
        session: user1,
        event: Event(
          invocationId: 'inv_list',
          author: 'agent',
          actions: EventActions(
            stateDelta: <String, Object?>{
              '${State.appPrefix}theme': 'dark',
              '${State.userPrefix}tier': 'gold',
              'score': 42,
            },
          ),
        ),
      );

      final ListSessionsResponse all = await service.listSessions(
        appName: 'app',
      );
      expect(all.sessions, hasLength(2));
      final Map<String, Session> byId = <String, Session>{
        for (final Session value in all.sessions) value.id: value,
      };
      expect(byId['s1'], isNotNull);
      expect(byId['s2'], isNotNull);
      expect(byId['s1']!.state['${State.appPrefix}locale'], 'ko');
      expect(byId['s1']!.state['${State.appPrefix}theme'], 'dark');
      expect(byId['s1']!.state['${State.userPrefix}plan'], 'pro');
      expect(byId['s1']!.state['${State.userPrefix}tier'], 'gold');
      expect(byId['s1']!.state['score'], 42);
      expect(byId['s2']!.state['${State.appPrefix}locale'], 'ko');
      expect(byId['s2']!.state['${State.appPrefix}theme'], 'dark');
      expect(byId['s2']!.state.containsKey('${State.userPrefix}plan'), isFalse);
      expect(byId['s2']!.state.containsKey('${State.userPrefix}tier'), isFalse);

      await service.deleteSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );

      final Session? deleted = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      expect(deleted, isNull);

      final Session? remaining = await service.getSession(
        appName: 'app',
        userId: 'u2',
        sessionId: 's2',
      );
      expect(remaining, isNotNull);
      expect(remaining!.id, 's2');
    });

    test('accepts sqlite URL relative and absolute path forms', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_url_paths_',
      );
      final Directory originalCwd = Directory.current;
      Directory.current = dir;
      addTearDown(() async {
        Directory.current = originalCwd;
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final SqliteSessionService relativeAio = SqliteSessionService(
        'sqlite+aiosqlite:///./sessions.db',
      );
      await relativeAio.createSession(appName: 'app', userId: 'u1');
      expect(File('${dir.path}/sessions.db').existsSync(), isTrue);

      final SqliteSessionService relativeSqlite = SqliteSessionService(
        'sqlite:///./sessions2.db',
      );
      await relativeSqlite.createSession(appName: 'app', userId: 'u1');
      expect(File('${dir.path}/sessions2.db').existsSync(), isTrue);

      final String absolutePath = '${dir.path}/absolute.db';
      final String normalizedAbsolutePath = absolutePath.replaceAll('\\', '/');
      final String absoluteUrl = normalizedAbsolutePath.startsWith('/')
          ? 'sqlite:////${normalizedAbsolutePath.substring(1)}'
          : 'sqlite:///$normalizedAbsolutePath';
      final SqliteSessionService absolute = SqliteSessionService(absoluteUrl);
      await absolute.createSession(appName: 'app', userId: 'u1');
      expect(File(absolutePath).existsSync(), isTrue);
    });

    test(
      'treats sqlite:/// and sqlite+aiosqlite:/// paths as relative by SQLAlchemy convention',
      () async {
        final Directory cwd = await Directory.systemTemp.createTemp(
          'adk_sqlite_triple_slash_relative_',
        );
        final Directory originalCwd = Directory.current;
        Directory.current = cwd;
        addTearDown(() async {
          Directory.current = originalCwd;
          if (await cwd.exists()) {
            await cwd.delete(recursive: true);
          }
        });

        final String absoluteLikeA = '${cwd.path}/absolute_like_a.db'
            .replaceAll('\\', '/');
        final String absoluteLikeB = '${cwd.path}/absolute_like_b.db'
            .replaceAll('\\', '/');

        final String urlA = absoluteLikeA.startsWith('/')
            ? 'sqlite:///${absoluteLikeA.substring(1)}'
            : 'sqlite:///$absoluteLikeA';
        final String urlB = absoluteLikeB.startsWith('/')
            ? 'sqlite+aiosqlite:///${absoluteLikeB.substring(1)}'
            : 'sqlite+aiosqlite:///$absoluteLikeB';

        await SqliteSessionService(
          urlA,
        ).createSession(appName: 'app', userId: 'u1');
        await SqliteSessionService(
          urlB,
        ).createSession(appName: 'app', userId: 'u1');

        expect(File(absoluteLikeA).existsSync(), isFalse);
        expect(File(absoluteLikeB).existsSync(), isFalse);

        expect(
          File('${cwd.path}/${absoluteLikeA.substring(1)}').existsSync(),
          isTrue,
        );
        expect(
          File('${cwd.path}/${absoluteLikeB.substring(1)}').existsSync(),
          isTrue,
        );
      },
    );

    test('supports mode=ro query and rejects writes in read-only mode', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_sqlite_readonly_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final String dbPath = '${dir.path}/readonly.db';
      await File(dbPath).create(recursive: true);
      final String normalized = dbPath.replaceAll('\\', '/');
      final String sqliteUrl = normalized.startsWith('/')
          ? 'sqlite+aiosqlite:////${normalized.substring(1)}?mode=ro&cache=shared'
          : 'sqlite+aiosqlite:///$normalized?mode=ro&cache=shared';

      final SqliteSessionService service = SqliteSessionService(sqliteUrl);
      expect(
        () => service.createSession(appName: 'app', userId: 'u1'),
        throwsA(isA<FileSystemException>()),
      );
    });

    test(
      'supports percent-encoded paths containing spaces and # with mode=ro',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_encoded_ro_',
        );
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final String dbPath = '${dir.path}/sessions #1.db';
        final SqliteSessionService writable = SqliteSessionService(dbPath);
        final Session created = await writable.createSession(
          appName: 'app',
          userId: 'u1',
          state: <String, Object?>{'count': 1},
        );
        await writable.close();

        final String encodedPosix = dbPath
            .replaceAll('\\', '/')
            .split('/')
            .map(Uri.encodeComponent)
            .join('/');
        final SqliteSessionService readOnly = SqliteSessionService(
          'sqlite:///$encodedPosix?mode=ro',
        );
        addTearDown(readOnly.close);

        final Session? fetched = await readOnly.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: created.id,
        );
        expect(fetched, isNotNull);
        expect(fetched!.state, <String, Object?>{'count': 1});

        await expectLater(
          () => readOnly.createSession(appName: 'app', userId: 'u1'),
          throwsA(
            isA<FileSystemException>().having(
              (FileSystemException e) => e.message.toLowerCase(),
              'message',
              contains('readonly'),
            ),
          ),
        );
      },
    );

    test(
      'preserves sqlite URLs with additional query parameters without sanitizing mode',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_query_options_',
        );
        final Directory originalCwd = Directory.current;
        Directory.current = dir;
        addTearDown(() async {
          Directory.current = originalCwd;
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final SqliteSessionService cacheShared = SqliteSessionService(
          'sqlite:///./sessions.db?cache=shared',
        );
        await cacheShared.createSession(appName: 'app', userId: 'u1');
        expect(File('${dir.path}/sessions.db').existsSync(), isTrue);

        final SqliteSessionService invalidMode = SqliteSessionService(
          'sqlite:///./sessions2.db?mode=invalid',
        );
        await expectLater(
          () => invalidMode.createSession(appName: 'app', userId: 'u1'),
          throwsA(isA<FileSystemException>()),
        );
      },
    );

    test(
      'supports sqlite memory URLs without creating placeholder files',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_memory_url_',
        );
        final Directory originalCwd = Directory.current;
        Directory.current = dir;
        addTearDown(() async {
          Directory.current = originalCwd;
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final SqliteSessionService service = SqliteSessionService(
          'sqlite+aiosqlite:///:memory:',
        );
        final Session created = await service.createSession(
          appName: 'app',
          userId: 'u1',
        );
        final Session? loaded = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: created.id,
        );
        expect(loaded, isNotNull);

        final SqliteSessionService reopened = SqliteSessionService(
          'sqlite+aiosqlite:///:memory:',
        );
        final Session? reopenedLoaded = await reopened.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: created.id,
        );
        expect(reopenedLoaded, isNull);

        final SqliteSessionService shorthandMemory = SqliteSessionService(
          'sqlite://:memory:',
        );
        final Session shorthandCreated = await shorthandMemory.createSession(
          appName: 'app',
          userId: 'u2',
        );
        final Session? shorthandLoaded = await shorthandMemory.getSession(
          appName: 'app',
          userId: 'u2',
          sessionId: shorthandCreated.id,
        );
        expect(shorthandLoaded, isNotNull);
        expect(File('${dir.path}/:memory:').existsSync(), isFalse);
      },
    );

    test(
      'accepts sqlite URL paths with placeholder-style percent text',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_placeholder_path_',
        );
        final Directory originalCwd = Directory.current;
        Directory.current = dir;
        addTearDown(() async {
          Directory.current = originalCwd;
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final SqliteSessionService service = SqliteSessionService(
          'sqlite:///%(here)s/sessions.db',
        );
        await service.createSession(appName: 'app', userId: 'u1');
        expect(File('${dir.path}/%(here)s/sessions.db').existsSync(), isTrue);
      },
    );

    test('rejects sqlite URLs without a file path', () {
      expect(() => SqliteSessionService('sqlite://'), throwsArgumentError);
      expect(() => SqliteSessionService('sqlite:///'), throwsArgumentError);
    });

    test(
      'fails fast when opening legacy schema without event_data column',
      () async {
        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_sqlite_legacy_schema_',
        );
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final String dbPath = '${dir.path}/legacy.db';
        final ProcessResult init = await Process.run('sqlite3', <String>[
          dbPath,
          '''
CREATE TABLE events (
  id TEXT NOT NULL,
  app_name TEXT NOT NULL,
  user_id TEXT NOT NULL,
  session_id TEXT NOT NULL,
  invocation_id TEXT NOT NULL,
  timestamp REAL NOT NULL,
  actions TEXT NOT NULL
);
''',
        ]);
        if (init.exitCode != 0) {
          final String stderr = '${init.stderr}'.toLowerCase();
          if (stderr.contains('not found')) {
            markTestSkipped(
              'sqlite3 CLI is not available in test environment.',
            );
            return;
          }
          fail('Failed to initialize legacy sqlite schema: ${init.stderr}');
        }

        expect(
          () => SqliteSessionService(dbPath),
          throwsA(
            isA<StateError>().having(
              (StateError error) => error.message.toString(),
              'message',
              contains('old schema'),
            ),
          ),
        );
      },
    );
  });

  group('DatabaseSessionService', () {
    tearDown(() {
      DatabaseSessionService.resetCustomResolversAndFactories();
    });

    test('uses sqlite backend for sqlite URLs', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_db_service_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      final String dbUrl = 'sqlite:///${dir.path}/db.json';
      final DatabaseSessionService service = DatabaseSessionService(dbUrl);
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Session? loaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
      );
      expect(loaded, isNotNull);
      expect(loaded!.id, session.id);
    });

    test('uses registered custom factory for non-sqlite schemes', () async {
      int factoryCalls = 0;
      String? capturedDbUrl;
      final InMemorySessionService delegate = InMemorySessionService();
      DatabaseSessionService.registerCustomFactory(
        scheme: 'postgresql',
        factory: (String dbUrl) {
          factoryCalls += 1;
          capturedDbUrl = dbUrl;
          return delegate;
        },
      );

      final DatabaseSessionService service = DatabaseSessionService(
        '  postgresql://localhost/mydb  ',
      );
      expect(factoryCalls, 1);
      expect(capturedDbUrl, 'postgresql://localhost/mydb');

      final Session created = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Session? loaded = await delegate.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: created.id,
      );
      expect(loaded, isNotNull);
      expect(loaded!.id, created.id);
    });

    test('uses registered custom resolver for unmatched urls', () async {
      int resolverCalls = 0;
      final InMemorySessionService delegate = InMemorySessionService();
      DatabaseSessionService.registerCustomResolver((String dbUrl) {
        resolverCalls += 1;
        if (dbUrl.startsWith('customdb://')) {
          return delegate;
        }
        return null;
      });

      final DatabaseSessionService service = DatabaseSessionService(
        ' customdb://region-a/tenant-1 ',
      );
      expect(resolverCalls, 1);

      final Session created = await service.createSession(
        appName: 'app',
        userId: 'u2',
      );
      final Session? loaded = await delegate.getSession(
        appName: 'app',
        userId: 'u2',
        sessionId: created.id,
      );
      expect(loaded, isNotNull);
      expect(loaded!.id, created.id);
    });

    test('supports built-in postgres and mysql URL schemes', () {
      expect(
        () => DatabaseSessionService('postgresql://localhost/mydb'),
        returnsNormally,
      );
      expect(
        () => DatabaseSessionService('postgresql+asyncpg://localhost/mydb'),
        returnsNormally,
      );
      expect(
        () => DatabaseSessionService('mysql://localhost/mydb'),
        returnsNormally,
      );
      expect(
        () => DatabaseSessionService('mysql+aiomysql://localhost/mydb'),
        returnsNormally,
      );
    });

    test(
      'performs live postgres roundtrip when ADK_TEST_POSTGRES_URL is set',
      () async {
        final String? rawUrl = Platform.environment['ADK_TEST_POSTGRES_URL'];
        if (rawUrl == null || rawUrl.trim().isEmpty) {
          markTestSkipped(
            'Set ADK_TEST_POSTGRES_URL to run live PostgreSQL integration test.',
          );
          return;
        }
        final String dbUrl = rawUrl.trim();
        await _ensureDatabasePortReachableOrSkip(
          dbUrl: dbUrl,
          defaultPort: 5432,
          label: 'PostgreSQL',
        );

        final String suffix = DateTime.now().microsecondsSinceEpoch.toString();
        final String appName = 'live_pg_app_$suffix';
        final String userId = 'live_pg_user_$suffix';
        final String sessionId = 'live_pg_session_$suffix';

        final DatabaseSessionService service = DatabaseSessionService(dbUrl);
        addTearDown(() async {
          try {
            await service.deleteSession(
              appName: appName,
              userId: userId,
              sessionId: sessionId,
            );
          } catch (_) {}
        });

        final Session session = await service.createSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
          state: <String, Object?>{
            '${State.appPrefix}locale': 'ko',
            '${State.userPrefix}plan': 'pro',
            'turn': 1,
          },
        );
        final Event event = Event(
          invocationId: 'live_pg_inv_$suffix',
          author: 'agent',
          timestamp: session.lastUpdateTime + 1,
          actions: EventActions(
            stateDelta: <String, Object?>{
              'score': 7,
              '${State.userPrefix}tier': 'gold',
            },
          ),
        );
        await service.appendEvent(session: session, event: event);

        final Session? loaded = await service.getSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
        );
        expect(loaded, isNotNull);
        expect(loaded!.events, hasLength(1));
        expect(loaded.events.first.id, event.id);
        expect(loaded.state['score'], 7);
        expect(loaded.state['${State.userPrefix}tier'], 'gold');

        await service.deleteSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
        );
        final Session? deleted = await service.getSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
        );
        expect(deleted, isNull);
      },
    );

    test(
      'performs live mysql roundtrip when ADK_TEST_MYSQL_URL is set',
      () async {
        final String? rawUrl = Platform.environment['ADK_TEST_MYSQL_URL'];
        if (rawUrl == null || rawUrl.trim().isEmpty) {
          markTestSkipped(
            'Set ADK_TEST_MYSQL_URL to run live MySQL integration test.',
          );
          return;
        }
        final String dbUrl = rawUrl.trim();
        await _ensureDatabasePortReachableOrSkip(
          dbUrl: dbUrl,
          defaultPort: 3306,
          label: 'MySQL',
        );

        final String suffix = DateTime.now().microsecondsSinceEpoch.toString();
        final String appName = 'live_mysql_app_$suffix';
        final String userId = 'live_mysql_user_$suffix';
        final String sessionId = 'live_mysql_session_$suffix';

        final DatabaseSessionService service = DatabaseSessionService(dbUrl);
        addTearDown(() async {
          try {
            await service.deleteSession(
              appName: appName,
              userId: userId,
              sessionId: sessionId,
            );
          } catch (_) {}
        });

        final Session session = await service.createSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
          state: <String, Object?>{
            '${State.appPrefix}locale': 'en',
            '${State.userPrefix}plan': 'starter',
            'turn': 1,
          },
        );
        final Event event = Event(
          invocationId: 'live_mysql_inv_$suffix',
          author: 'agent',
          timestamp: session.lastUpdateTime + 1,
          actions: EventActions(
            stateDelta: <String, Object?>{
              'score': 11,
              '${State.userPrefix}tier': 'silver',
            },
          ),
        );
        await service.appendEvent(session: session, event: event);

        final Session? loaded = await service.getSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
        );
        expect(loaded, isNotNull);
        expect(loaded!.events, hasLength(1));
        expect(loaded.events.first.id, event.id);
        expect(loaded.state['score'], 11);
        expect(loaded.state['${State.userPrefix}tier'], 'silver');

        await service.deleteSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
        );
        final Session? deleted = await service.getSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
        );
        expect(deleted, isNull);
      },
    );

    test('fails fast when mysql ssl_ca_file does not exist', () async {
      final String missingCaFile =
          '${Directory.systemTemp.path}/adk_missing_ca_${DateTime.now().microsecondsSinceEpoch}.pem';
      final DatabaseSessionService service = DatabaseSessionService(
        'mysql://localhost/mydb?ssl_ca_file=$missingCaFile',
      );

      await expectLater(
        service.createSession(appName: 'app', userId: 'u1'),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError error) => error.name,
            'name',
            'ssl_ca_file',
          ),
        ),
      );
    });

    test('fails fast when mysql client cert/key pair is incomplete', () async {
      final DatabaseSessionService service = DatabaseSessionService(
        'mysql://localhost/mydb?ssl_cert_file=/tmp/client-cert.pem',
      );

      await expectLater(
        service.createSession(appName: 'app', userId: 'u1'),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError error) => error.message,
            'message',
            contains('ssl_cert_file and ssl_key_file'),
          ),
        ),
      );
    });

    test('fails fast for unsupported database URLs', () {
      expect(
        () => DatabaseSessionService('unsupporteddb://localhost/mydb'),
        throwsA(isA<UnsupportedError>()),
      );
    });

    test('trims surrounding whitespace before url dispatch', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_db_service_trim_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final String dbUrl = '  sqlite:///${dir.path}/trimmed.json  ';
      final DatabaseSessionService service = DatabaseSessionService(dbUrl);
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Session? loaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
      );
      expect(loaded, isNotNull);
    });

    test('uses in-memory backing for sqlite memory URLs', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_db_service_memory_',
      );
      final Directory originalCwd = Directory.current;
      Directory.current = dir;
      addTearDown(() async {
        Directory.current = originalCwd;
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final DatabaseSessionService service = DatabaseSessionService(
        'sqlite+aiosqlite:///:memory:',
      );
      final Session created = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Session? loaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: created.id,
      );
      expect(loaded, isNotNull);

      final DatabaseSessionService reopened = DatabaseSessionService(
        'sqlite+aiosqlite:///:memory:',
      );
      final Session? reopenedLoaded = await reopened.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: created.id,
      );
      expect(reopenedLoaded, isNull);
      expect(File('${dir.path}/:memory:').existsSync(), isFalse);
    });

    test(
      'keeps sqlite dispatch precedence over custom registrations',
      () async {
        int customFactoryCalls = 0;
        int customResolverCalls = 0;
        DatabaseSessionService.registerCustomFactory(
          scheme: 'sqlite',
          factory: (String dbUrl) {
            customFactoryCalls += 1;
            return InMemorySessionService();
          },
        );
        DatabaseSessionService.registerCustomResolver((String dbUrl) {
          customResolverCalls += 1;
          return InMemorySessionService();
        });

        final Directory dir = await Directory.systemTemp.createTemp(
          'adk_db_service_sqlite_precedence_',
        );
        addTearDown(() async {
          if (await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });

        final String dbUrl = 'sqlite:///${dir.path}/sqlite_precedence.json';
        final DatabaseSessionService service = DatabaseSessionService(dbUrl);
        final Session created = await service.createSession(
          appName: 'app',
          userId: 'u1',
        );
        final Session? loaded = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: created.id,
        );
        expect(loaded, isNotNull);
        expect(File('${dir.path}/sqlite_precedence.json').existsSync(), isTrue);
        expect(customFactoryCalls, 0);
        expect(customResolverCalls, 0);
      },
    );

    test('rejects stale session append when storage has moved on', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_db_service_stale_reload_',
      );
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });

      final DatabaseSessionService service = DatabaseSessionService(
        'sqlite:///${dir.path}/stale_reload.db',
      );
      final Session original = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Session fresh = (await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: original.id,
      ))!;

      await service.appendEvent(
        session: fresh,
        event: Event(
          invocationId: 'inv_db_stale_1',
          author: 'agent',
          timestamp: original.lastUpdateTime + 10,
          actions: EventActions(stateDelta: <String, Object?>{'k1': 'v1'}),
        ),
      );

      await expectLater(
        () => service.appendEvent(
          session: original,
          event: Event(
            invocationId: 'inv_db_stale_2',
            author: 'agent',
            timestamp: original.lastUpdateTime + 20,
            actions: EventActions(stateDelta: <String, Object?>{'k2': 'v2'}),
          ),
        ),
        throwsA(
          isA<StateError>().having(
            (StateError error) => error.message,
            'message',
            contains('modified in storage'),
          ),
        ),
      );

      final Session? reloaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: original.id,
      );
      expect(reloaded, isNotNull);
      expect(reloaded!.events, hasLength(1));
      expect(reloaded.state['k1'], 'v1');
      expect(reloaded.state.containsKey('k2'), isFalse);
    });
  });

  group('VertexAiSessionService', () {
    test(
      'creates/gets/lists/updates/deletes sessions via injected api client',
      () async {
        final _FakeVertexAiSessionApiClient fakeClient =
            _FakeVertexAiSessionApiClient();
        final VertexAiSessionService service = VertexAiSessionService(
          clientFactory: ({String? project, String? location, String? apiKey}) {
            return fakeClient;
          },
        );
        final Session session = await service.createSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          state: <String, Object?>{
            'x': 1,
            '${State.userPrefix}plan': 'pro',
            '${State.tempPrefix}initial': 'tmp',
          },
        );
        expect(session.state['x'], 1);
        expect(session.state['${State.userPrefix}plan'], 'pro');
        expect(
          session.state.containsKey('${State.tempPrefix}initial'),
          isFalse,
        );
        final Session? loaded = await service.getSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(loaded, isNotNull);
        expect(loaded!.state['x'], 1);
        expect(loaded.state['${State.userPrefix}plan'], 'pro');
        expect(loaded.state.containsKey('${State.tempPrefix}initial'), isFalse);

        await service.appendEvent(
          session: loaded,
          event: Event(
            invocationId: 'inv_vertex_1',
            author: 'agent',
            isolationScope: 'vertex_scope_1',
            actions: EventActions(stateDelta: <String, Object?>{'k': 'v'}),
            content: Content.modelText('vertex reply'),
          ),
        );

        final Session? withEvent = await service.getSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(withEvent, isNotNull);
        expect(withEvent!.events, hasLength(1));
        expect(withEvent.events.single.isolationScope, 'vertex_scope_1');
        expect(withEvent.state['k'], 'v');

        final ListSessionsResponse listed = await service.listSessions(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
        );
        expect(
          listed.sessions.map((Session row) => row.id),
          contains(session.id),
        );

        await service.deleteSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          sessionId: session.id,
        );
        final Session? deleted = await service.getSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(deleted, isNull);
      },
    );

    test(
      'keeps temp state local while omitting it from remote persistence',
      () async {
        final _FakeVertexAiSessionApiClient fakeClient =
            _FakeVertexAiSessionApiClient();
        final VertexAiSessionService service = VertexAiSessionService(
          clientFactory: ({String? project, String? location, String? apiKey}) {
            return fakeClient;
          },
        );
        final Session session = await service.createSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
        );

        await service.appendEvent(
          session: session,
          event: Event(
            invocationId: 'inv_vertex_temp',
            author: 'agent',
            actions: EventActions(
              stateDelta: <String, Object?>{
                'k': 'v',
                '${State.tempPrefix}scratch': 'visible-now',
              },
            ),
          ),
        );

        expect(session.state['k'], 'v');
        expect(session.state['${State.tempPrefix}scratch'], 'visible-now');
        expect(
          session.events.single.actions.stateDelta.containsKey(
            '${State.tempPrefix}scratch',
          ),
          isFalse,
        );

        final Session? reloaded = await service.getSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(reloaded, isNotNull);
        expect(reloaded!.state['k'], 'v');
        expect(
          reloaded.state.containsKey('${State.tempPrefix}scratch'),
          isFalse,
        );
        expect(
          reloaded.events.single.actions.stateDelta.containsKey(
            '${State.tempPrefix}scratch',
          ),
          isFalse,
        );
      },
    );

    test('persists renderUiWidgets through vertex ai event payloads', () async {
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return fakeClient;
        },
      );
      final Session session = await service.createSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'u1',
      );

      await service.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv_vertex_widget',
          author: 'agent',
          nodeInfo: NodeInfo(
            path: 'workflow@1/widget@4',
            outputFor: <String>['workflow@1/widget@4', 'workflow@1'],
            messageAsOutput: true,
          ),
          actions: EventActions(
            renderUiWidgets: <UiWidget>[
              UiWidget(
                id: 'call_vertex_widget',
                provider: 'mcp',
                payload: <String, Object?>{
                  'resource_uri': 'ui://widget/vertex',
                },
              ),
            ],
          ),
        ),
      );

      final Session? reloaded = await service.getSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'u1',
        sessionId: session.id,
      );
      expect(reloaded, isNotNull);
      expect(reloaded!.events, hasLength(1));
      expect(reloaded.events.single.actions.renderUiWidgets, hasLength(1));
      expect(
        reloaded.events.single.actions.renderUiWidgets.single.provider,
        'mcp',
      );
      expect(
        reloaded
            .events
            .single
            .actions
            .renderUiWidgets
            .single
            .payload['resource_uri'],
        'ui://widget/vertex',
      );
      expect(reloaded.events.single.nodeInfo.path, 'workflow@1/widget@4');
      expect(reloaded.events.single.nodeInfo.outputFor, <String>[
        'workflow@1/widget@4',
        'workflow@1',
      ]);
      expect(reloaded.events.single.nodeInfo.messageAsOutput, isTrue);
    });

    test(
      'round-trips usage metadata through vertex custom metadata storage',
      () async {
        final _FakeVertexAiSessionApiClient fakeClient =
            _FakeVertexAiSessionApiClient();
        final VertexAiSessionService service = VertexAiSessionService(
          clientFactory: ({String? project, String? location, String? apiKey}) {
            return fakeClient;
          },
        );
        final Session session = await service.createSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
        );

        await service.appendEvent(
          session: session,
          event: Event(
            invocationId: 'inv_vertex_usage',
            author: 'model',
            usageMetadata: <String, Object?>{
              'prompt_token_count': 150,
              'candidates_token_count': 50,
              'total_token_count': 200,
            },
          ),
        );

        final Session? reloaded = await service.getSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(reloaded, isNotNull);
        expect(reloaded!.events.single.usageMetadata, <String, Object?>{
          'prompt_token_count': 150,
          'candidates_token_count': 50,
          'total_token_count': 200,
        });
        expect(reloaded.events.single.customMetadata, isNull);
      },
    );

    test(
      'preserves custom metadata while stripping internal usage metadata keys',
      () async {
        final _FakeVertexAiSessionApiClient fakeClient =
            _FakeVertexAiSessionApiClient();
        final VertexAiSessionService service = VertexAiSessionService(
          clientFactory: ({String? project, String? location, String? apiKey}) {
            return fakeClient;
          },
        );
        final Session session = await service.createSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
        );

        await service.appendEvent(
          session: session,
          event: Event(
            invocationId: 'inv_vertex_usage_meta',
            author: 'model',
            usageMetadata: <String, Object?>{
              'prompt_token_count': 300,
              'total_token_count': 400,
            },
            customMetadata: <String, dynamic>{'my_key': 'my_value'},
          ),
        );

        final Session? reloaded = await service.getSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
          sessionId: session.id,
        );
        expect(reloaded, isNotNull);
        expect(reloaded!.events.single.usageMetadata, <String, Object?>{
          'prompt_token_count': 300,
          'total_token_count': 400,
        });
        expect(reloaded.events.single.customMetadata, <String, dynamic>{
          'my_key': 'my_value',
        });
      },
    );

    test('returns null for missing session id', () async {
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return fakeClient;
        },
      );
      final Session? missing = await service.getSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'u1',
        sessionId: 'missing',
      );
      expect(missing, isNull);
    });

    test('returns no events when numRecentEvents is zero', () async {
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return fakeClient;
        },
      );
      final Session session = await service.createSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'u1',
      );
      await service.appendEvent(
        session: session,
        event: Event(invocationId: 'inv_vertex_zero', author: 'agent'),
      );

      final Session? loaded = await service.getSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'u1',
        sessionId: session.id,
        config: GetSessionConfig(numRecentEvents: 0),
      );
      expect(loaded, isNotNull);
      expect(loaded!.events, isEmpty);
    });

    test('does not support independent user state lookup', () async {
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return _FakeVertexAiSessionApiClient();
        },
      );

      await expectLater(
        service.getUserState(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'u1',
        ),
        throwsA(isA<UnimplementedError>()),
      );
    });

    test('accepts user-provided session id', () async {
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return fakeClient;
        },
      );
      final Session created = await service.createSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'u1',
        sessionId: 'manual',
      );
      expect(created.id, 'manual');
    });

    test('throws when session belongs to another user', () async {
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return fakeClient;
        },
      );
      final Session created = await service.createSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'owner',
      );

      await expectLater(
        service.getSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'other',
          sessionId: created.id,
        ),
        throwsArgumentError,
      );
    });

    test('deleteSession rejects sessions owned by another user', () async {
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return fakeClient;
        },
      );
      final Session created = await service.createSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'owner',
      );

      await expectLater(
        service.deleteSession(
          appName: 'projects/p/locations/us-central1/reasoningEngines/123',
          userId: 'other',
          sessionId: created.id,
        ),
        throwsArgumentError,
      );

      final Session? stillExists = await service.getSession(
        appName: 'projects/p/locations/us-central1/reasoningEngines/123',
        userId: 'owner',
        sessionId: created.id,
      );
      expect(stillExists, isNotNull);
    });

    test('rejects invalid Vertex AI session ids', () async {
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) {
          return fakeClient;
        },
      );
      const String appName =
          'projects/p/locations/us-central1/reasoningEngines/123';

      for (final String badId in <String>[
        '..',
        '../foo',
        '..?force=true',
        'a/b',
        '',
      ]) {
        await expectLater(
          service.getSession(appName: appName, userId: 'u1', sessionId: badId),
          throwsArgumentError,
        );
        await expectLater(
          service.deleteSession(
            appName: appName,
            userId: 'u1',
            sessionId: badId,
          ),
          throwsArgumentError,
        );
        await expectLater(
          service.appendEvent(
            session: Session(id: badId, appName: appName, userId: 'u1'),
            event: Event(invocationId: 'inv_bad_id', author: 'agent'),
          ),
          throwsArgumentError,
        );
      }
    });

    test('rejects unsupported app names', () {
      final VertexAiSessionService service = VertexAiSessionService();
      expect(
        () => service.listSessions(appName: 'invalid-name'),
        throwsArgumentError,
      );
    });

    test('appendEvent retries once on 429 and succeeds', () async {
      vertexAiAppendRetryDelayForTest = Duration.zero;
      addTearDown(() => vertexAiAppendRetryDelayForTest = null);

      int appendCalls = 0;
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      fakeClient.onAppendEvent = ({
        required String reasoningEngineId,
        required String sessionId,
        required String author,
        required String invocationId,
        required double timestamp,
        required Map<String, Object?> config,
      }) async {
        appendCalls += 1;
        if (appendCalls == 1) {
          throw const HttpException(
            'Vertex Session API call failed (429): Resource exhausted',
          );
        }
      };

      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) =>
            fakeClient,
      );
      final Session session = Session(
        id: 'sess_1',
        appName: 'projects/p/locations/l/reasoningEngines/123',
        userId: 'u1',
      );
      final Event event = Event(
        invocationId: 'inv_429',
        author: 'model',
        content: Content.modelText('retry test'),
      );

      final Event result = await service.appendEvent(
        session: session,
        event: event,
      );
      expect(result.invocationId, 'inv_429');
      expect(appendCalls, 2);
    });

    test('appendEvent raises after retry on persistent 429', () async {
      vertexAiAppendRetryDelayForTest = Duration.zero;
      addTearDown(() => vertexAiAppendRetryDelayForTest = null);

      int appendCalls = 0;
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      fakeClient.onAppendEvent = ({
        required String reasoningEngineId,
        required String sessionId,
        required String author,
        required String invocationId,
        required double timestamp,
        required Map<String, Object?> config,
      }) async {
        appendCalls += 1;
        throw const HttpException(
          'Vertex Session API call failed (429): Resource exhausted',
        );
      };

      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) =>
            fakeClient,
      );
      final Session session = Session(
        id: 'sess_1',
        appName: 'projects/p/locations/l/reasoningEngines/123',
        userId: 'u1',
      );

      await expectLater(
        service.appendEvent(
          session: session,
          event: Event(invocationId: 'inv_429_persistent', author: 'model'),
        ),
        throwsA(
          isA<HttpException>().having(
            (HttpException e) => e.message,
            'message',
            contains('429'),
          ),
        ),
      );
      expect(appendCalls, 2);
    });

    test('appendEvent does not retry on non-429 client error', () async {
      vertexAiAppendRetryDelayForTest = Duration.zero;
      addTearDown(() => vertexAiAppendRetryDelayForTest = null);

      int appendCalls = 0;
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      fakeClient.onAppendEvent = ({
        required String reasoningEngineId,
        required String sessionId,
        required String author,
        required String invocationId,
        required double timestamp,
        required Map<String, Object?> config,
      }) async {
        appendCalls += 1;
        throw const HttpException(
          'Vertex Session API call failed (400): Bad request',
        );
      };

      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) =>
            fakeClient,
      );
      final Session session = Session(
        id: 'sess_1',
        appName: 'projects/p/locations/l/reasoningEngines/123',
        userId: 'u1',
      );

      await expectLater(
        service.appendEvent(
          session: session,
          event: Event(invocationId: 'inv_400', author: 'model'),
        ),
        throwsA(
          isA<HttpException>().having(
            (HttpException e) => e.message,
            'message',
            contains('400'),
          ),
        ),
      );
      // One initial attempt + one fallback attempt without raw_event on 400;
      // no further 429-style retries.
      expect(appendCalls, 2);
    });

    test('appendEvent does not retry on network error or timeout', () async {
      vertexAiAppendRetryDelayForTest = Duration.zero;
      addTearDown(() => vertexAiAppendRetryDelayForTest = null);

      int appendCalls = 0;
      final _FakeVertexAiSessionApiClient fakeClient =
          _FakeVertexAiSessionApiClient();
      fakeClient.onAppendEvent = ({
        required String reasoningEngineId,
        required String sessionId,
        required String author,
        required String invocationId,
        required double timestamp,
        required Map<String, Object?> config,
      }) async {
        appendCalls += 1;
        throw const SocketException('Connection timed out');
      };

      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) =>
            fakeClient,
      );
      final Session session = Session(
        id: 'sess_1',
        appName: 'projects/p/locations/l/reasoningEngines/123',
        userId: 'u1',
      );

      await expectLater(
        service.appendEvent(
          session: session,
          event: Event(invocationId: 'inv_timeout', author: 'model'),
        ),
        throwsA(isA<SocketException>()),
      );
      expect(appendCalls, 1);
    });
  });
}
