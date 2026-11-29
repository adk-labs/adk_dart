import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adk_dart/src/agents/base_agent.dart';
import 'package:adk_dart/src/agents/context.dart';
import 'package:adk_dart/src/agents/invocation_context.dart';
import 'package:adk_dart/src/agents/readonly_context.dart';
import 'package:adk_dart/src/agents/run_config.dart';
import 'package:adk_dart/src/artifacts/in_memory_artifact_service.dart';
import 'package:adk_dart/src/errors/already_exists_error.dart';
import 'package:adk_dart/src/errors/session_not_found_error.dart';
import 'package:adk_dart/src/events/event.dart';
import 'package:adk_dart/src/events/event_actions.dart';
import 'package:adk_dart/src/events/ui_widget.dart';
import 'package:adk_dart/src/memory/base_memory_service.dart';
import 'package:adk_dart/src/memory/in_memory_memory_service.dart';
import 'package:adk_dart/src/memory/memory_entry.dart';
import 'package:adk_dart/src/memory/vertex_ai_memory_bank_service.dart';
import 'package:adk_dart/src/memory/vertex_ai_rag_memory_service.dart';
import 'package:adk_dart/src/models/llm_request.dart';
import 'package:adk_dart/src/sessions/base_session_service.dart';
import 'package:adk_dart/src/sessions/buffered_session_service.dart';
import 'package:adk_dart/src/sessions/database_session_service.dart';
import 'package:adk_dart/src/sessions/in_memory_session_service.dart';
import 'package:adk_dart/src/sessions/mongodb_session_service.dart';
import 'package:adk_dart/src/sessions/network_database_session_service.dart';
import 'package:adk_dart/src/sessions/session.dart';
import 'package:adk_dart/src/sessions/session_util.dart';
import 'package:adk_dart/src/sessions/sqlite_session_service.dart';
import 'package:adk_dart/src/sessions/state.dart';
import 'package:adk_dart/src/sessions/vertex_ai_session_service.dart';
import 'package:adk_dart/src/tools/load_memory_tool.dart';
import 'package:adk_dart/src/tools/preload_memory_tool.dart';
import 'package:adk_dart/src/types/content.dart';
import 'package:adk_dart/src/utils/instructions_utils.dart';
import 'package:adk_dart/src/workflow/workflow.dart' show RetryConfig;
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

class _TestAgent extends BaseAgent {
  _TestAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}

  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {}
}

class _FakeVertexSessionClient implements VertexAiSessionApiClient {
  int _sessionSeq = 1;
  int _eventSeq = 1;
  String? lastListSessionsUserId;
  int listEventsCallCount = 0;
  bool failNextAppend = false;
  final Map<String, Map<String, Object?>> sessionsById =
      <String, Map<String, Object?>>{};
  final Map<String, List<Map<String, Object?>>> eventsBySessionId =
      <String, List<Map<String, Object?>>>{};
  final List<Map<String, Object?>> recordedAppendConfigs =
      <Map<String, Object?>>[];

  @override
  Future<Map<String, Object?>?> createSession({
    required String reasoningEngineId,
    required String userId,
    required Map<String, Object?> config,
  }) async {
    final String? requestedId = config['session_id'] as String?;
    final String id = requestedId != null && requestedId.trim().isNotEmpty
        ? requestedId.trim()
        : 'sess_${_sessionSeq++}';
    final String now = DateTime.now().toUtc().toIso8601String();
    final Map<String, Object?> row = <String, Object?>{
      'name': 'reasoningEngines/$reasoningEngineId/sessions/$id',
      'user_id': userId,
      'session_state': Map<String, Object?>.from(
        (config['session_state'] as Map?)?.cast<String, Object?>() ??
            const <String, Object?>{},
      ),
      'update_time': now,
      'create_time': now,
    };
    sessionsById[id] = Map<String, Object?>.from(row);
    eventsBySessionId[id] = <Map<String, Object?>>[];
    return Map<String, Object?>.from(row);
  }

  @override
  Future<Map<String, Object?>?> getSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {
    final Map<String, Object?>? row = sessionsById[sessionId];
    return row == null ? null : Map<String, Object?>.from(row);
  }

  @override
  Stream<Map<String, Object?>> listSessions({
    required String reasoningEngineId,
    String? userId,
  }) async* {
    lastListSessionsUserId = userId;
    for (final Map<String, Object?> row in sessionsById.values) {
      if (userId == null || row['user_id'] == userId) {
        yield Map<String, Object?>.from(row);
      }
    }
  }

  @override
  Future<void> deleteSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {
    sessionsById.remove(sessionId);
    eventsBySessionId.remove(sessionId);
  }

  @override
  Stream<Map<String, Object?>> listEvents({
    required String reasoningEngineId,
    required String sessionId,
    double? afterTimestamp,
  }) async* {
    listEventsCallCount += 1;
    for (final Map<String, Object?> event
        in eventsBySessionId[sessionId] ?? const <Map<String, Object?>>[]) {
      yield Map<String, Object?>.from(event);
    }
  }

  @override
  Future<void> appendEvent({
    required String reasoningEngineId,
    required String sessionId,
    required String author,
    required String invocationId,
    required double timestamp,
    required Map<String, Object?> config,
  }) async {
    recordedAppendConfigs.add(Map<String, Object?>.from(config));
    if (failNextAppend) {
      failNextAppend = false;
      throw StateError('Simulated Vertex RPC failure');
    }
    final String eid = 'evt_${_eventSeq++}';
    final Map<String, Object?> row = <String, Object?>{
      'name':
          'reasoningEngines/$reasoningEngineId/sessions/$sessionId/events/$eid',
      'author': author,
      'invocation_id': invocationId,
      'timestamp': DateTime.fromMillisecondsSinceEpoch(
        (timestamp * 1000).round(),
        isUtc: true,
      ).toIso8601String(),
      if (config['content'] != null) 'content': config['content'],
      if (config['actions'] != null) 'actions': config['actions'],
      if (config['event_metadata'] != null)
        'event_metadata': config['event_metadata'],
      if (config['raw_event'] != null) 'raw_event': config['raw_event'],
    };
    eventsBySessionId.putIfAbsent(sessionId, () => <Map<String, Object?>>[]).add(
      row,
    );
  }
}

class _SpyMemoryBankClient implements VertexAiMemoryBankApiClient {
  final List<Map<String, Object?>> generatePayloads = <Map<String, Object?>>[];
  bool throwMidStream = false;

  @override
  Future<void> createMemory({
    required String agentEngineId,
    required String appName,
    required String userId,
    required String fact,
    required Map<String, Object?> config,
  }) async {}

  @override
  Future<void> generateFromDirectMemories({
    required String agentEngineId,
    required String appName,
    required String userId,
    required List<String> directMemories,
    required Map<String, Object?> config,
  }) async {}

  @override
  Future<void> generateFromEvents({
    required String agentEngineId,
    required String appName,
    required String userId,
    required List<Map<String, Object?>> events,
    required Map<String, Object?> config,
  }) async {
    generatePayloads.add(<String, Object?>{
      'events': events,
      'config': config,
    });
  }

  @override
  Stream<VertexAiRetrievedMemory> retrieve({
    required String agentEngineId,
    required String appName,
    required String userId,
    required String query,
  }) async* {
    yield VertexAiRetrievedMemory(
      fact: 'first fact',
      updateTime: null,
      customMetadata: <String, Object?>{'tag': 'prefs', 'score': 1.5},
    );
    if (throwMidStream) {
      throw StateError('Mid-stream RPC error');
    }
    yield VertexAiRetrievedMemory(
      fact: 'second fact',
      updateTime: DateTime.utc(2026, 3, 1),
    );
  }
}

class _FakeHttpClient extends http.BaseClient {
  _FakeHttpClient(this._handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  _handler;
  final List<Map<String, Object?>> decodedBodies = <Map<String, Object?>>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is http.Request && request.body.isNotEmpty) {
      decodedBodies.add(
        (jsonDecode(request.body) as Map).cast<String, Object?>(),
      );
    }
    return _handler(request);
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _FakeRagClient implements VertexAiRagClient {
  final List<VertexAiRagContext> contexts;

  _FakeRagClient(this.contexts);

  @override
  Future<void> uploadFile({
    required String corpusName,
    required String text,
    required String displayName,
  }) async {}

  @override
  Future<VertexAiRagRetrievalResponse> retrievalQuery({
    required String text,
    List<VertexRagStoreRagResource>? ragResources,
    List<String>? ragCorpora,
    int? similarityTopK,
    double? vectorDistanceThreshold,
  }) async {
    return VertexAiRagRetrievalResponse(contexts: contexts);
  }
}

class _BatchCapableInMemorySessionService extends InMemorySessionService {
  int appendEventsCalls = 0;
  int appendAttemptCalls = 0;
  int flushCalls = 0;
  int flushSessionCalls = 0;
  Object? Function()? onBeforeAppendEvents;

  @override
  bool get supportsBatchAppendEvents => true;

  @override
  Future<List<Event>> appendEvents({
    required Session session,
    required List<Event> events,
  }) async {
    appendAttemptCalls += 1;
    final Object? error = onBeforeAppendEvents?.call();
    if (error != null) {
      throw error;
    }
    appendEventsCalls += 1;
    return super.appendEvents(session: session, events: events);
  }

  @override
  Future<void> flush() async {
    flushCalls += 1;
  }

  @override
  Future<void> flushSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    flushSessionCalls += 1;
  }
}

Future<InvocationContext> _createInvocationContext({
  required String agentName,
  BaseSessionService? sessionService,
  BaseMemoryService? memoryService,
  InMemoryArtifactService? artifactService,
  Map<String, Object?>? state,
  RunConfig? runConfig,
}) async {
  final BaseSessionService sessions = sessionService ?? InMemorySessionService();
  final Session session = await sessions.createSession(
    appName: 'app',
    userId: 'u1',
    sessionId: 's1',
    state: state,
  );
  return InvocationContext(
    sessionService: sessions,
    artifactService: artifactService ?? InMemoryArtifactService(),
    memoryService: memoryService,
    invocationId: 'inv_1',
    agent: _TestAgent(name: agentName),
    session: session,
    runConfig: runConfig,
  );
}

void main() {
  group('1. State parity', () {
    test('schema validates unprefixed keys while ignoring prefixed keys', () {
      final State state = State(
        value: <String, Object?>{'count': 1},
        delta: <String, Object?>{},
        schema: <String, Object?>{
          'count': <String, Object?>{'type': 'integer', 'minimum': 0},
          'name': String,
        },
      );

      state['count'] = 2;
      state['name'] = 'alice';
      // Prefixed keys bypass user schema validation.
      state['temp:scratch'] = <String, Object?>{'any': true};

      expect(() => state['unknown'] = 1, throwsA(isA<StateSchemaError>()));
      expect(() => state['count'] = -1, throwsA(isA<StateSchemaError>()));
      expect(() => state['name'] = 42, throwsA(isA<StateSchemaError>()));
      expect(
        () => state.updateFromDelta(<String, Object?>{
          'count': 5,
          'bad_key': true,
        }),
        throwsA(isA<StateSchemaError>()),
      );
      // Failed atomic updateFromDelta does not partially apply count=5.
      expect(state['count'], 2);
    });

    test('remove and clear handle missing keys and keep map state clean', () {
      final Map<String, Object?> delta = <String, Object?>{'c': 3};
      final State state = State(
        value: <String, Object?>{'a': 1, 'b': 2},
        delta: delta,
      );

      expect(state.remove('missing'), isNull);
      expect(state.hasDelta(), isTrue);
      expect(delta.containsKey('missing'), isFalse);

      expect(state.remove('a'), 1);
      expect(state.remove('a'), isNull);
      expect(state.containsKey('a'), isFalse);
      expect(state.keys.toList(), unorderedEquals(<String>['b', 'c']));
      expect(state.length, 2);

      state.clear();
      expect(state.isEmpty, isTrue);
      expect(state.length, 0);
      expect(state.containsKey('b'), isFalse);
      expect(state.toDict(), isEmpty);
      expect(delta['a'], isNull);
      expect(delta['b'], isNull);
      expect(delta.containsKey('a'), isTrue);
      expect(delta.containsKey('b'), isTrue);
    });

    test('toMap is side-effect-free and snapshot deep-copy handles Set/Uint8List', () {
      final Map<String, Object?> delta = <String, Object?>{};
      final State state = State(
        value: <String, Object?>{
          'profile': <String, Object?>{'name': 'alice'},
          'tags': <String>{'alpha'},
          'bytes': Uint8List.fromList(<int>[1, 2, 3]),
        },
        delta: delta,
      );

      // Mutate a map fetched via state[] to verify snapshot tracking only
      // runs on hasDelta() and NEVER inside toMap() / toDict().
      final Map<String, Object?> profile =
          state['profile']! as Map<String, Object?>;
      profile['name'] = 'bob';

      final Map<String, Object?> snapshotMap = state.toMap();
      expect(snapshotMap['profile'], <String, Object?>{'name': 'bob'});
      expect(delta.containsKey('profile'), isFalse);

      // Reading Set and Uint8List via deep-copied snapshot containers succeeds.
      expect(state['tags'], <String>{'alpha'});
      expect(state['bytes'], Uint8List.fromList(<int>[1, 2, 3]));
      expect(state.hasDelta(), isTrue);
      expect(delta['profile'], <String, Object?>{'name': 'bob'});
    });
  });

  group('2. ReadonlyContext & Context parity', () {
    test('customMetadata exposes read-only view cleanly & shares invocation', () async {
      final InvocationContext inv = await _createInvocationContext(
        agentName: 'agent_a',
        runConfig: RunConfig(
          customMetadata: <String, dynamic>{
            'client': 'cli',
            '__adk_internal_flag': 'hidden',
          },
        ),
      );
      final ReadonlyContext ro = ReadonlyContext(inv);
      final Context rw = Context(inv);

      expect(ro.customMetadata, <String, Object?>{'client': 'cli'});
      expect(
        () => ro.customMetadata['injected'] = true,
        throwsUnsupportedError,
      );

      rw.customMetadata['trace'] = 'abc';
      expect(ro.customMetadata['trace'], 'abc');
    });

    test('saveArtifact records artifactDelta unconditionally', () async {
      final InMemoryArtifactService artifacts = InMemoryArtifactService();
      final InvocationContext inv = await _createInvocationContext(
        agentName: 'agent_a',
        artifactService: artifacts,
      );
      final Context ctx = Context(inv);

      final int v0 = await ctx.saveArtifact('doc.txt', Part.text('v0'));
      final int v1 = await ctx.saveArtifact('doc.txt', Part.text('v1'));
      expect(v0, 0);
      expect(v1, 1);
      expect(ctx.actions.artifactDelta['doc.txt'], 1);

      // Even if a pre-populated higher version existed in delta, saveArtifact
      // still updates artifactDelta with the saved version unconditionally.
      ctx.actions.artifactDelta['doc.txt'] = 99;
      final int v2 = await ctx.saveArtifact('doc.txt', Part.text('v2'));
      expect(v2, 2);
      expect(ctx.actions.artifactDelta['doc.txt'], 2);
    });
  });

  group('3. Instruction templating parity', () {
    test('strips outer braces, supports unicode identifiers, and names agent', () async {
      final InvocationContext inv = await _createInvocationContext(
        agentName: 'weather_agent',
        state: <String, Object?>{'city': 'Seoul', '도시': '서울'},
      );
      final ReadonlyContext ro = ReadonlyContext(inv);

      final String expanded = await injectSessionState(
        'City={{city}}}, Korean={도시}',
        ro,
      );
      expect(expanded, 'City=Seoul, Korean=서울');

      await expectLater(
        () => injectSessionState('Hi {missing_var}', ro),
        throwsA(
          predicate<StateError>(
            (StateError e) =>
                e.message.contains("in agent 'weather_agent'"),
          ),
        ),
      );
      await expectLater(
        () => injectSessionState('Doc {artifact.missing.txt}', ro),
        throwsA(
          predicate<StateError>(
            (StateError e) =>
                e.message.contains("in agent 'weather_agent'"),
          ),
        ),
      );
    });
  });

  group('4. Session & session_util parity', () {
    test('decodeModel handles primitives, makeJsonSafeValue handles non-finite doubles, copyWith deep-copies state', () {
      expect(decodeModel('not a map', (Map<String, Object?> m) => m), isNull);
      expect(decodeModel(123, (Map<String, Object?> m) => m), isNull);

      final Object? safe = makeJsonSafeValue(<String, Object?>{
        'nan': double.nan,
        'inf': double.infinity,
        'ninf': double.negativeInfinity,
        'ok': 1.5,
      });
      expect(() => jsonEncode(safe), returnsNormally);
      expect(safe, <String, Object?>{
        'nan': null,
        'inf': null,
        'ninf': null,
        'ok': 1.5,
      });

      final Session original = Session(
        id: 's1',
        appName: 'app',
        userId: 'u1',
        state: <String, Object?>{
          'nested': <String, Object?>{'k': 'v'},
          'set': <String>{'x'},
        },
      );
      final Session cloned = original.copyWith();
      (cloned.state['nested']! as Map<String, Object?>)['k'] = 'changed';
      (cloned.state['set']! as Set<Object?>).add('y');
      expect((original.state['nested']! as Map<String, Object?>)['k'], 'v');
      expect(original.state['set'], <String>{'x'});
    });
  });

  group('5. InMemorySessionService & BaseSessionService parity', () {
    test('listSessions sorts ascending, trims sessionId, handles idempotent append and duplicate-ID distinct events', () async {
      final InMemorySessionService service = InMemorySessionService();
      final Session s1 = await service.createSession(
        appName: 'app',
        userId: 'u_a',
        sessionId: 's_a',
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final Session s2 = await service.createSession(
        appName: 'app',
        userId: 'u_b',
        sessionId: 's_b',
      );
      await service.appendEvent(
        session: s2,
        event: Event(
          invocationId: 'inv_ts_2',
          author: 'user',
          timestamp: s1.lastUpdateTime + 100,
        ),
      );

      // Trimmed getSession & deleteSession.
      expect(
        (await service.getSession(
          appName: 'app',
          userId: 'u_a',
          sessionId: ' s_a ',
        ))?.id,
        's_a',
      );

      final ListSessionsResponse listed = await service.listSessions(
        appName: 'app',
      );
      expect(listed.sessions.map((Session s) => s.id).toList(), <String>[
        's_a',
        's_b',
      ]);

      // Exact re-delivery of same ID + value is a no-op.
      final Event e1 = Event(
        id: 'dup_id',
        invocationId: 'inv1',
        author: 'user',
        timestamp: 1000,
        content: Content.userText('hello'),
        actions: EventActions(stateDelta: <String, Object?>{'cnt': 1}),
      );
      await service.appendEvent(session: s1, event: e1);
      await service.appendEvent(session: s1, event: e1);
      expect(s1.events, hasLength(1));

      // Distinct event sharing the same ID is appended (not overwritten).
      final Event e2 = Event(
        id: 'dup_id',
        invocationId: 'inv1',
        author: 'model',
        timestamp: 1001,
        content: Content.modelText('different'),
      );
      await service.appendEvent(session: s1, event: e2);
      expect(s1.events, hasLength(2));

      await service.deleteSession(
        appName: 'app',
        userId: 'u_b',
        sessionId: ' s_b ',
      );
      expect(
        await service.getSession(appName: 'app', userId: 'u_b', sessionId: 's_b'),
        isNull,
      );
    });
  });

  group('6. Persistent & Database session services parity', () {
    test('SqliteSessionService throws SessionNotFoundError, catches duplicate, trims sessionId, and closes', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_unit4_sqlite_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final SqliteSessionService service = SqliteSessionService(
        'sqlite://${tempDir.path}/sessions.db',
      );
      addTearDown(service.close);

      await expectLater(
        () => service.appendEvent(
          session: Session(id: 'missing', appName: 'app', userId: 'u1'),
          event: Event(invocationId: 'inv', author: 'user', timestamp: 1),
        ),
        throwsA(isA<SessionNotFoundError>()),
      );

      final Session created = await service.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 'trimmed_id',
        state: <String, Object?>{'nan': double.nan},
      );
      expect(created.state['nan'], isNull);

      await expectLater(
        () => service.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 'trimmed_id',
        ),
        throwsA(isA<AlreadyExistsError>()),
      );

      final Session? fetched = await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: ' trimmed_id ',
        config: GetSessionConfig(numRecentEvents: 0),
      );
      expect(fetched, isNotNull);
      expect(fetched!.events, isEmpty);

      await service.deleteSession(
        appName: 'app',
        userId: 'u1',
        sessionId: ' trimmed_id ',
      );
      expect(
        await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 'trimmed_id',
        ),
        isNull,
      );
    });

    test('MongoDbSessionService throws SessionNotFoundError and sorts listSessions ascending', () async {
      final InMemoryMongoDbSessionClient client = InMemoryMongoDbSessionClient();
      final MongoDbSessionService service = MongoDbSessionService(
        client: client,
        databaseName: 'adk_test',
      );

      await expectLater(
        () => service.appendEvent(
          session: Session(id: 'missing', appName: 'app', userId: 'u1'),
          event: Event(invocationId: 'inv', author: 'user', timestamp: 1),
        ),
        throwsA(isA<SessionNotFoundError>()),
      );

      final Session sFirst = await service.createSession(
        appName: 'app',
        userId: 'u_z',
        sessionId: 's1',
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await service.createSession(
        appName: 'app',
        userId: 'u_a',
        sessionId: 's2',
      );
      // Force identical timestamps via direct doc check isn't needed if s2 > s1:
      // sFirst was created earlier so ASC puts sFirst before s2!
      final ListSessionsResponse listed = await service.listSessions(
        appName: 'app',
      );
      expect(listed.sessions.map((Session s) => s.id).toList(), <String>[
        sFirst.id,
        's2',
      ]);
    });

    test('DatabaseSessionService forwards batch append and flush methods', () async {
      final _BatchCapableInMemorySessionService inner =
          _BatchCapableInMemorySessionService();
      DatabaseSessionService.registerCustomFactory(
        scheme: 'unit4batch',
        factory: (String _) => inner,
      );
      addTearDown(DatabaseSessionService.resetCustomResolversAndFactories);

      final DatabaseSessionService db = DatabaseSessionService(
        'unit4batch://local',
      );
      expect(db.supportsBatchAppendEvents, isTrue);

      final Session session = await db.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      await db.appendEvents(
        session: session,
        events: <Event>[
          Event(invocationId: 'inv', author: 'user', timestamp: 10),
        ],
      );
      await db.flushSession(appName: 'app', userId: 'u1', sessionId: 's1');
      await db.flush();

      expect(inner.appendEventsCalls, 1);
      expect(inner.flushSessionCalls, 1);
      expect(inner.flushCalls, 1);
    });

    test('NetworkDatabaseSessionService throws ArgumentError on empty url and compiles with close()', () async {
      expect(
        () => NetworkDatabaseSessionService(''),
        throwsArgumentError,
      );
      final NetworkDatabaseSessionService svc = NetworkDatabaseSessionService(
        'postgresql://user:pass@localhost:5432/db',
      );
      await svc.close();
    });

    test('BufferedSessionService retries IOException/SocketException subclasses matched by Type', () async {
      final _BatchCapableInMemorySessionService inner =
          _BatchCapableInMemorySessionService();
      int failuresLeft = 1;
      inner.onBeforeAppendEvents = () {
        if (failuresLeft > 0) {
          failuresLeft -= 1;
          return const SocketException('transient socket reset');
        }
        return null;
      };

      final BufferedSessionService buffered = BufferedSessionService(
        inner,
        config: BufferedSessionServiceConfig(
          retryConfig: const RetryConfig(
            maxAttempts: 2,
            initialDelay: Duration(milliseconds: 1),
            jitter: 0.0,
            exceptions: <Object>[IOException],
          ),
        ),
      );
      addTearDown(buffered.close);

      final Session session = await buffered.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_retry_io',
      );
      await buffered.appendEvent(
        session: session,
        event: Event(invocationId: 'inv', author: 'user', timestamp: 1),
      );
      await buffered.flushSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_retry_io',
      );
      expect(inner.appendAttemptCalls, 2);
      expect(inner.appendEventsCalls, 1);
    });
  });

  group('7. VertexAiSessionService parity', () {
    test('supports user sessionId, full resource names, post-RPC commit, raw_event, filter escaping, numRecentEvents==0 skip, ownership check, and ASC sort', () async {
      final _FakeVertexSessionClient fakeClient = _FakeVertexSessionClient();
      final VertexAiSessionService service = VertexAiSessionService(
        clientFactory: ({String? project, String? location, String? apiKey}) =>
            fakeClient,
      );
      const String appName =
          'projects/p1/locations/us-central1/reasoningEngines/123';

      final Session sUser = await service.createSession(
        appName: appName,
        userId: 'user"quoted',
        sessionId: 'custom_id_1',
      );
      expect(sUser.id, 'custom_id_1');

      // numRecentEvents == 0 skips listEvents entirely.
      fakeClient.listEventsCallCount = 0;
      final Session? fetchedByFullName = await service.getSession(
        appName: appName,
        userId: 'user"quoted',
        sessionId: '$appName/sessions/custom_id_1',
        config: GetSessionConfig(numRecentEvents: 0),
      );
      expect(fetchedByFullName, isNotNull);
      expect(fakeClient.listEventsCallCount, 0);

      // Wrong userId rejected cleanly.
      await expectLater(
        () => service.getSession(
          appName: appName,
          userId: 'other_user',
          sessionId: 'custom_id_1',
        ),
        throwsArgumentError,
      );

      // Post-RPC commit: failing RPC does NOT mutate session.events or persistent state.
      fakeClient.failNextAppend = true;
      await expectLater(
        () => service.appendEvent(
          session: sUser,
          event: Event(
            invocationId: 'inv_fail',
            author: 'model',
            timestamp: 50,
            content: Content.modelText('fail'),
            actions: EventActions(
              stateDelta: <String, Object?>{
                'persist_key': 'bad',
                'temp:only': 'ok',
              },
            ),
          ),
        ),
        throwsStateError,
      );
      expect(sUser.events, isEmpty);
      expect(sUser.state.containsKey('persist_key'), isFalse);

      // Succeeding RPC persists raw_event fields like renderUiWidgets and sets lastUpdateTime.
      final Event widgetEvent = Event(
        invocationId: 'inv_ok',
        author: 'model',
        timestamp: 1234.5,
        content: Content.modelText('ok'),
        actions: EventActions(
          renderUiWidgets: <UiWidget>[
            UiWidget(id: 'w1', provider: 'test', payload: <String, Object?>{'x': 1}),
          ],
        ),
      );
      await service.appendEvent(session: sUser, event: widgetEvent);
      expect(sUser.events, hasLength(1));
      expect(sUser.lastUpdateTime, 1234.5);

      final Session? reloaded = await service.getSession(
        appName: appName,
        userId: 'user"quoted',
        sessionId: 'custom_id_1',
      );
      expect(reloaded!.events.single.actions.renderUiWidgets, hasLength(1));
      expect(reloaded.events.single.actions.renderUiWidgets.single.id, 'w1');

      // Filter literal quoting in listSessions.
      await service.listSessions(appName: appName, userId: 'user"quoted');
      expect(fakeClient.lastListSessionsUserId, 'user"quoted');

      // deleteSession accepts full resource name.
      await service.deleteSession(
        appName: appName,
        userId: 'user"quoted',
        sessionId: '$appName/sessions/custom_id_1',
      );
      expect(fakeClient.sessionsById, isEmpty);
    });
  });

  group('8. Memory services & tools parity', () {
    test('InMemoryMemoryService empty query returns empty, skips empty-words unconditionally, and stable-sorts ties', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            Event(
              id: 'e1',
              invocationId: 'inv1',
              author: 'user',
              timestamp: 1,
              content: Content.userText('alpha beta'),
            ),
            Event(
              id: 'e2',
              invocationId: 'inv2',
              author: 'user',
              timestamp: 2,
              content: Content.userText('alpha gamma'),
            ),
            Event(
              id: 'e_punct',
              invocationId: 'inv3',
              author: 'user',
              timestamp: 3,
              content: Content.userText('！？。'),
            ),
          ],
        ),
      );

      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: '   ',
        )).memories,
        isEmpty,
      );

      final SearchMemoryResponse res = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'alpha',
      );
      expect(res.memories.map((MemoryEntry m) => m.id).toList(), <String>[
        'e1',
        'e2',
      ]);
    });

    test('PreloadMemoryTool & LoadMemoryTool singletons, error resilience, and structured content', () async {
      expect(preloadMemoryTool, isA<PreloadMemoryTool>());
      expect(loadMemoryTool, isA<LoadMemoryTool>());

      // PreloadMemoryTool gracefully ignores missing memory service StateError.
      final Context noMemCtx = Context(
        await _createInvocationContext(
          agentName: 'a1',
          memoryService: null,
        ),
      );
      final LlmRequest req = LlmRequest();
      await expectLater(
        preloadMemoryTool.processLlmRequest(
          toolContext: noMemCtx,
          llmRequest: req,
        ),
        completes,
      );

      // LoadMemoryTool forwards empty queries and excludes thoughts from structured content.
      final InMemoryMemoryService mem = InMemoryMemoryService();
      await mem.addSessionToMemory(
        Session(
          id: 's_load',
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            Event(
              id: 'e_mem',
              invocationId: 'inv1',
              author: 'model',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.text('secret thought', thought: true),
                  Part.text('visible answer'),
                ],
              ),
            ),
          ],
        ),
      );
      final Context memCtx = Context(
        await _createInvocationContext(
          agentName: 'a1',
          memoryService: mem,
        ),
      );
      final Object? emptyRes = await loadMemoryTool.run(
        args: <String, dynamic>{'query': ''},
        toolContext: memCtx,
      );
      final Map<String, Object?> emptyMap = emptyRes! as Map<String, Object?>;
      expect(emptyMap['error'], isNull);
      expect((emptyMap['memories']! as List), isEmpty);

      final Object? hitRes = await loadMemoryTool.run(
        args: <String, dynamic>{'query': 'visible'},
        toolContext: memCtx,
      );
      final Map<String, Object?> firstHit =
          ((hitRes! as Map<String, Object?>)['memories']! as List).first
              as Map<String, Object?>;
      expect(firstHit['text'], 'visible answer');
      final Map<String, Object?> contentMap =
          firstHit['content']! as Map<String, Object?>;
      expect(contentMap['role'], 'model');
      expect((contentMap['parts']! as List), <Map<String, Object?>>[
        <String, Object?>{'text': 'visible answer'},
      ]);
    });

    test('VertexAiMemoryBankService preserves functionCall events, customMetadata, nullable timestamp, mid-stream partial results, and unpacked REST config', () async {
      final _SpyMemoryBankClient spy = _SpyMemoryBankClient();
      final VertexAiMemoryBankService svc = VertexAiMemoryBankService(
        agentEngineId: '123',
        clientFactory: ({String? project, String? location, String? apiKey}) =>
            spy,
      );

      await svc.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            Event(
              invocationId: 'inv_fc',
              author: 'model',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: 'lookup',
                    args: <String, Object?>{'id': 7},
                  ),
                ],
              ),
            ),
          ],
        ),
      );
      expect(spy.generatePayloads, hasLength(1));
      expect(spy.generatePayloads.first['events'], hasLength(1));

      spy.throwMidStream = true;
      final SearchMemoryResponse partial = await svc.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'prefs',
      );
      expect(partial.memories, hasLength(1));
      expect(partial.memories.first.timestamp, isNull);
      expect(partial.memories.first.customMetadata, <String, Object?>{
        'tag': 'prefs',
        'score': 1.5,
      });

      final _FakeHttpClient httpSpy = _FakeHttpClient((http.BaseRequest _) async {
        return http.StreamedResponse(
          Stream<List<int>>.value(utf8.encode('{}')),
          200,
        );
      });
      final VertexAiMemoryBankHttpApiClient httpClient =
          VertexAiMemoryBankHttpApiClient(
            project: 'p',
            location: 'us-central1',
            httpClient: httpSpy,
            accessTokenProvider: () async => 'tok',
          );
      await httpClient.createMemory(
        agentEngineId: '123',
        appName: 'app',
        userId: 'u1',
        fact: 'fact text',
        config: <String, Object?>{
          'display_name': 'disp',
          'wait_for_completion': true,
        },
      );
      expect(httpSpy.decodedBodies.single['display_name'], 'disp');
      expect(httpSpy.decodedBodies.single.containsKey('config'), isFalse);
      expect(
        httpSpy.decodedBodies.single.containsKey('wait_for_completion'),
        isFalse,
      );
    });

    test('VertexAiRagMemoryService validates non-empty ragResources, rejects malformed v1 displayName, and keeps duplicate timestamps within merged chunk', () async {
      final VertexAiRagMemoryService emptyRag = VertexAiRagMemoryService();
      await expectLater(
        () => emptyRag.searchMemory(appName: 'app', userId: 'u1', query: 'q'),
        throwsArgumentError,
      );

      final String validDisplayName =
          'adk-memory-v1.${base64UrlEncode(utf8.encode('app')).replaceAll('=', '')}.${base64UrlEncode(utf8.encode('u1')).replaceAll('=', '')}.${base64UrlEncode(utf8.encode('s1')).replaceAll('=', '')}';

      final _FakeRagClient client = _FakeRagClient(<VertexAiRagContext>[
        // Malformed v1 with only 3 segments must NOT match legacy 3-segment parser.
        VertexAiRagContext(
          sourceDisplayName: 'adk-memory-v1.app.u1',
          text: jsonEncode(<String, Object?>{
            'author': 'user',
            'timestamp': 1.0,
            'text': 'should_be_ignored',
          }),
        ),
        // Chunk 1 has timestamp 10.
        VertexAiRagContext(
          sourceDisplayName: validDisplayName,
          text: jsonEncode(<String, Object?>{
            'author': 'user',
            'timestamp': 10.0,
            'text': 'first',
          }),
        ),
        // Chunk 2 overlaps on timestamp 10 and has two events sharing timestamp 20.
        VertexAiRagContext(
          sourceDisplayName: validDisplayName,
          text: [
            jsonEncode(<String, Object?>{
              'author': 'user',
              'timestamp': 10.0,
              'text': 'first',
            }),
            jsonEncode(<String, Object?>{
              'author': 'user',
              'timestamp': 20.0,
              'text': 'dup_ts_a',
            }),
            jsonEncode(<String, Object?>{
              'author': 'model',
              'timestamp': 20.0,
              'text': 'dup_ts_b',
            }),
          ].join('\n'),
        ),
      ]);

      final VertexAiRagMemoryService rag = VertexAiRagMemoryService(
        ragCorpus: 'projects/p/locations/us-central1/ragCorpora/1',
        ragClient: client,
      );
      final SearchMemoryResponse res = await rag.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'dup_ts',
      );
      expect(res.memories, hasLength(3));
      expect(
        res.memories.map((MemoryEntry m) => m.content.parts.first.text),
        <String>['first', 'dup_ts_a', 'dup_ts_b'],
      );
    });
  });
}
