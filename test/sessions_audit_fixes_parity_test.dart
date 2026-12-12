import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _Http400StatusError implements Exception {
  _Http400StatusError(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => 'HTTP $statusCode: $message';
}

class _RawEventFallbackVertexClient implements VertexAiSessionApiClient {
  int appendAttempts = 0;
  bool? lastConfigHadRawEvent;
  final Map<String, Map<String, Object?>> _sessions =
      <String, Map<String, Object?>>{};
  final Map<String, List<Map<String, Object?>>> _events =
      <String, List<Map<String, Object?>>>{};

  @override
  Future<Map<String, Object?>?> createSession({
    required String reasoningEngineId,
    required String userId,
    required Map<String, Object?> config,
  }) async {
    final String id = '${config['session_id'] ?? 's1'}';
    final Map<String, Object?> row = <String, Object?>{
      'name': 'projects/p1/locations/us-central1/reasoningEngines/$reasoningEngineId/sessions/$id',
      'user_id': userId,
      'sessionState': <String, Object?>{'seed': 1},
      'updateTime': '2026-12-13T00:00:00.123456Z',
    };
    _sessions[id] = row;
    _events[id] = <Map<String, Object?>>[];
    return row;
  }

  @override
  Future<Map<String, Object?>?> getSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async => _sessions[sessionId];

  @override
  Stream<Map<String, Object?>> listSessions({
    required String reasoningEngineId,
    String? userId,
  }) async* {
    for (final Map<String, Object?> row in _sessions.values) {
      yield row;
    }
  }

  @override
  Future<void> deleteSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {
    _sessions.remove(sessionId);
    _events.remove(sessionId);
  }

  @override
  Stream<Map<String, Object?>> listEvents({
    required String reasoningEngineId,
    required String sessionId,
    double? afterTimestamp,
  }) async* {
    for (final Map<String, Object?> row in _events[sessionId] ?? const <Map<String, Object?>>[]) {
      yield row;
    }
  }

  @override
  Future<void> appendEvent({
    required String reasoningEngineId,
    required String sessionId,
    required String author,
    required String invocationId,
    required double timestamp,
    Map<String, Object?>? config,
  }) async {
    appendAttempts += 1;
    lastConfigHadRawEvent = config?.containsKey('raw_event');
    if (appendAttempts == 1 && config != null && config.containsKey('raw_event')) {
      throw _Http400StatusError(400, 'raw_event is not supported');
    }
    _events.putIfAbsent(sessionId, () => <Map<String, Object?>>[]).add(<String, Object?>{
      'author': author,
      'invocation_id': invocationId,
      'timestamp': timestamp,
    });
  }
}

void main() {
  group('Sessions Audit Unit 1: session_util, DatabaseSessionService, SQLite, v0, InMemory, Vertex', () {
    test('makeJsonSafeState returns growable mutable lists', () {
      final Map<String, Object?> safe = makeJsonSafeState(<String, Object?>{
        'items': <Object?>['a', 'b'],
        'tags': <String>{'x'},
      });
      final List<Object?> items = safe['items']! as List<Object?>;
      items.add('c');
      expect(items, <Object?>['a', 'b', 'c']);

      final List<Object?> tags = safe['tags']! as List<Object?>;
      tags.add('y');
      expect(tags, <Object?>['x', 'y']);
    });

    test('extractJsonSafeStateDelta and eventFieldsNotStored work as expected', () {
      final DateTime dt = DateTime.utc(2026, 12, 13);
      final SessionStateDelta delta = extractJsonSafeStateDelta(<String, Object?>{
        'app:ts': dt,
        'user:list': <int>[1, 2],
        'temp:ephemeral': 'skip',
        'count': 3,
      });
      expect(delta.app['ts'], dt.toIso8601String());
      expect(delta.user['list'], <Object?>[1, 2]);
      expect(delta.session['count'], 3);

      final Event richEvent = Event(
        invocationId: 'inv1',
        author: 'model',
        turnCompleteReason: 'STOP',
        interactionStatus: 'COMPLETED',
        cacheCreationTokenCount: 12,
      )..customFields['extra'] = 1;
      final Set<String> notStored = eventFieldsNotStored(richEvent);
      expect(
        notStored,
        containsAll(<String>[
          'turnCompleteReason',
          'interactionStatus',
          'cacheCreationTokenCount',
          'customFields',
        ]),
      );
      expect(() => warnEventFieldsNotStored(richEvent, serviceName: 'test'), returnsNormally);
    });

    test('DatabaseSessionService.prepareTables and close work with SQLite', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'adk_db_session_prepare_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final String dbPath = '${tempDir.path}/sessions.db';

      final DatabaseSessionService db = DatabaseSessionService(
        'sqlite:///$dbPath',
      );
      await db.prepareTables();
      expect(File(dbPath).existsSync(), isTrue);

      final Session s = await db.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      expect(s.id, 's1');
      await db.close();
    });

    test('SqliteSessionService _appendEvents rollback leaves session untouched and persists extra fields', () async {
      final SqliteSessionService service = SqliteSessionService(':memory:');
      addTearDown(service.close);
      await service.prepareTables();

      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final double initialTime = session.lastUpdateTime;
      final String? initialMarker = session.storageUpdateMarker;

      await expectLater(
        () => service.appendEvents(
          session: session,
          events: <Event>[
            Event(
              id: 'dup',
              invocationId: 'inv1',
              author: 'user',
              timestamp: initialTime + 10,
            ),
            Event(
              id: 'dup',
              invocationId: 'inv1',
              author: 'model',
              timestamp: initialTime + 20,
            ),
          ],
        ),
        throwsA(anything),
      );
      // Session in-memory state must not be mutated on rollback.
      expect(session.lastUpdateTime, initialTime);
      expect(session.storageUpdateMarker, initialMarker);
      expect(session.events, isEmpty);

      final Event richEvent = Event(
        id: 'e_rich',
        invocationId: 'inv1',
        author: 'model',
        timestamp: initialTime + 30,
        cacheCreationTokenCount: 42,
        turnCompleteReason: 'STOP',
        interactionStatus: 'DONE',
        voiceActivity: VoiceActivity(audioOffset: '1.5s'),
      )..customFields['k'] = 'v';
      await service.appendEvent(session: session, event: richEvent);

      final Session? reloaded = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final Event stored = reloaded!.events.single;
      expect(stored.cacheCreationTokenCount, 42);
      expect(stored.turnCompleteReason, 'STOP');
      expect(stored.interactionStatus, 'DONE');
      expect(stored.voiceActivity?.audioOffset, '1.5s');
      expect(stored.customFields, <String, dynamic>{'k': 'v'});
    });

    test('StorageEventV0 preserves renderUiWidgets and extended event fields', () {
      final Session session = Session(id: 's1', appName: 'app', userId: 'u1');
      final Event original = Event(
        id: 'e1',
        invocationId: 'inv1',
        author: 'model',
        environmentId: 'env-1',
        turnCompleteReason: 'END_TURN',
        interactionStatus: 'ACTIVE',
        voiceActivity: VoiceActivity(audioOffset: '2.0s'),
        actions: EventActions(
          renderUiWidgets: <UiWidget>[
            UiWidget(
              id: 'w1',
              provider: 'adk',
              payload: <String, Object?>{'kind': 'card'},
            ),
          ],
        ),
      )..customFields['flag'] = true;
      final StorageEventV0 row = StorageEventV0.fromEvent(
        session: session,
        event: original,
      );
      final StorageEventV0 decodedRow = StorageEventV0.fromJson(row.toJson());
      final Event restored = decodedRow.toEvent();

      expect(restored.environmentId, 'env-1');
      expect(restored.turnCompleteReason, 'END_TURN');
      expect(restored.interactionStatus, 'ACTIVE');
      expect(restored.voiceActivity?.audioOffset, '2.0s');
      expect(restored.customFields, <String, dynamic>{'flag': true});
      expect(restored.actions.renderUiWidgets, hasLength(1));
      expect(restored.actions.renderUiWidgets.single.id, 'w1');
    });

    test('InMemorySessionService deduplicates re-delivered event with temp: state', () async {
      final InMemorySessionService service = InMemorySessionService();
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final Event ev = Event(
        id: 'e1',
        invocationId: 'inv1',
        author: 'agent',
        timestamp: 100.0,
        actions: EventActions(
          stateDelta: <String, Object?>{
            'persisted': 1,
            'temp:transient': 'x',
          },
        ),
      );
      await service.appendEvent(session: session, event: ev);
      // Re-delivering the exact same Event object with temp: keys must dedup.
      await service.appendEvent(session: session, event: ev);
      expect(session.events, hasLength(1));
    });

    test('redactDbUrl masks password and sensitive query parameters', () {
      final String redacted = redactDbUrl(
        'postgresql://alice:s3cr3t@db.example.com:5432/adk?sslmode=require&password=abc&token=xyz',
      );
      expect(redacted, isNot(contains('s3cr3t')));
      expect(redacted, isNot(contains('abc')));
      expect(redacted, isNot(contains('xyz')));
      expect(redacted, contains('alice:***'));
      expect(redacted, contains('sslmode=require'));
    });

    test('VertexAiSessionService handles camelCase sessionState, microsecond timestamps, and raw_event 400 fallback', () async {
      final _RawEventFallbackVertexClient client = _RawEventFallbackVertexClient();
      final VertexAiSessionService service = VertexAiSessionService(
        project: 'p1',
        location: 'us-central1',
        agentEngineId: '123',
        clientFactory: ({String? project, String? location, String? apiKey}) =>
            client,
      );
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      expect(session.state['seed'], 1);
      expect(session.lastUpdateTime, closeTo(1797120000.123456, 1e-6));
      await service.appendEvent(
        session: session,
        event: Event(
          id: 'e1',
          invocationId: 'inv1',
          author: 'user',
          timestamp: 1700000000.123456,
          content: Content.userText('hello'),
          customMetadata: <String, Object?>{'k': 'v'},
        ),
      );
      expect(client.appendAttempts, 2);
      expect(client.lastConfigHadRawEvent, isFalse);
    });
  });
}
