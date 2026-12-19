import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _FixedModel extends BaseLlm {
  _FixedModel(this._text) : super(model: 'fixed-model');

  final String _text;
  int callCount = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    yield LlmResponse(
      content: Content.modelText(_text),
    );
  }
}

class _StreamingPartialModel extends BaseLlm {
  _StreamingPartialModel() : super(model: 'streaming-model');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(
      partial: true,
      content: Content.modelText('chunk-1'),
    );
    yield LlmResponse(
      partial: false,
      content: Content.modelText('chunk-1 final'),
    );
  }
}

class _KeepNullPartialPlugin extends BasePlugin {
  _KeepNullPartialPlugin() : super(name: 'keep_null_partial');

  @override
  Future<Event?> onEventCallback({
    required InvocationContext invocationContext,
    required Event event,
  }) async {
    return Event(
      invocationId: event.invocationId,
      author: event.author,
      content: event.content,
      partial: null,
    );
  }
}

class _CustomLlmAgent extends LlmAgent {
  _CustomLlmAgent({
    required super.name,
  });

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText('from custom subclass'),
    );
  }
}

class _CustomBaseAgent extends BaseAgent {
  _CustomBaseAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText('ok'),
    );
  }
}

enum _SampleKind { alpha, beta }

class _CustomJsonable {
  _CustomJsonable(this.createdAt);

  final DateTime createdAt;

  Map<String, Object?> toJson() => <String, Object?>{'created_at': createdAt};
}

void main() {
  group('Dec 12 Unit 1: Runner input validation and partial callback', () {
    test(
      'rejects empty LlmAgent session without input and does not auto-create session',
      () async {
        final InMemorySessionService sessionService = InMemorySessionService();
        final _FixedModel model = _FixedModel('ok');
        final Runner runner = Runner(
          appName: 'app',
          agent: LlmAgent(name: 'root', model: model),
          sessionService: sessionService,
          autoCreateSession: true,
        );

        await expectLater(
          () => runner.runAsync(userId: 'u1', sessionId: 's_missing').drain(),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '${e.message}',
              'message',
              contains('Running an agent requires either a new_message'),
            ),
          ),
        );
        expect(
          await sessionService.getSession(
            appName: 'app',
            userId: 'u1',
            sessionId: 's_missing',
          ),
          isNull,
        );
        expect(model.callCount, 0);

        // Pre-created empty session also rejects.
        await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's_empty',
        );
        await expectLater(
          () => runner.runAsync(userId: 'u1', sessionId: 's_empty').drain(),
          throwsA(isA<ArgumentError>()),
        );
      },
    );

    test(
      'allows LlmAgent without newMessage when alternate input source or state exists',
      () async {
        final InMemorySessionService sessionService = InMemorySessionService();
        final _FixedModel model = _FixedModel('hello from state');

        final Runner stateRunner = Runner(
          appName: 'app',
          agent: LlmAgent(name: 'root', model: model, instruction: 'hi'),
          sessionService: sessionService,
          autoCreateSession: true,
        );
        final List<Event> eventsFromDelta = await stateRunner
            .runAsync(
              userId: 'u1',
              sessionId: 's_delta',
              stateDelta: <String, Object?>{'seed': 'yes'},
            )
            .toList();
        expect(eventsFromDelta.single.content?.parts.first.text, 'hello from state');

        final Runner includeNoneRunner = Runner(
          appName: 'app',
          agent: LlmAgent(
            name: 'root',
            model: _FixedModel('include none'),
            includeContents: 'none',
            instruction: 'hi',
          ),
          sessionService: sessionService,
          autoCreateSession: true,
        );
        final List<Event> eventsNone = await includeNoneRunner
            .runAsync(userId: 'u1', sessionId: 's_none')
            .toList();
        expect(eventsNone.single.content?.parts.first.text, 'include none');

        final Runner customRunner = Runner(
          appName: 'app',
          agent: _CustomLlmAgent(name: 'custom'),
          sessionService: sessionService,
          autoCreateSession: true,
        );
        final List<Event> eventsCustom = await customRunner
            .runAsync(userId: 'u1', sessionId: 's_custom')
            .toList();
        expect(eventsCustom.single.content?.parts.first.text, 'from custom subclass');
      },
    );

    test(
      'non-LlmAgent root with autoCreateSession throws before creating session',
      () async {
        final InMemorySessionService sessionService = InMemorySessionService();
        final Runner runner = Runner(
          appName: 'app',
          agent: _CustomBaseAgent(name: 'node'),
          sessionService: sessionService,
          autoCreateSession: true,
        );

        await expectLater(
          () => runner.runAsync(userId: 'u1', sessionId: 's_node').drain(),
          throwsA(isA<ArgumentError>()),
        );
        expect(
          await sessionService.getSession(
            appName: 'app',
            userId: 'u1',
            sessionId: 's_node',
          ),
          isNull,
        );
      },
    );

    test(
      'onEventCallback returning partial: null keeps source event partial: true',
      () async {
        final InMemorySessionService sessionService = InMemorySessionService();
        final Runner runner = Runner(
          appName: 'app',
          agent: LlmAgent(
            name: 'root',
            model: _StreamingPartialModel(),
          ),
          plugins: <BasePlugin>[_KeepNullPartialPlugin()],
          sessionService: sessionService,
          autoCreateSession: true,
        );

        final List<Event> events = await runner
            .runAsync(
              userId: 'u1',
              sessionId: 's_stream',
              newMessage: Content.userText('go'),
            )
            .toList();
        expect(events, hasLength(2));
        expect(events[0].partial, isTrue);
        expect(events[1].partial, isFalse);

        final Session? stored = await sessionService.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's_stream',
        );
        // Only the user message and the non-partial final response are persisted.
        expect(stored!.events.where((Event e) => e.author == 'root'), hasLength(1));
        expect(stored.events.last.partial, isFalse);
      },
    );
  });

  group('Dec 12 Unit 1: Artifact services sessionId=null user namespace', () {
    Future<void> verifyUserNamespace(BaseArtifactService service) async {
      final int v0 = await service.saveArtifact(
        appName: 'app0',
        userId: 'user0',
        sessionId: null,
        filename: 'profile.txt',
        artifact: Part.fromInlineData(
          mimeType: 'text/plain',
          data: utf8.encode('v0'),
        ),
      );
      expect(v0, 0);

      final Part? loadedViaPrefix = await service.loadArtifact(
        appName: 'app0',
        userId: 'user0',
        sessionId: '123',
        filename: 'user:profile.txt',
      );
      expect(utf8.decode(loadedViaPrefix!.inlineData!.data), 'v0');

      final int v1 = await service.saveArtifact(
        appName: 'app0',
        userId: 'user0',
        sessionId: '123',
        filename: 'user:profile.txt',
        artifact: Part.fromInlineData(
          mimeType: 'text/plain',
          data: utf8.encode('v1'),
        ),
      );
      expect(v1, 1);

      expect(
        await service.listVersions(
          appName: 'app0',
          userId: 'user0',
          sessionId: null,
          filename: 'profile.txt',
        ),
        <int>[0, 1],
      );

      final List<ArtifactVersion> versions = await service
          .listArtifactVersions(
            appName: 'app0',
            userId: 'user0',
            sessionId: null,
            filename: 'profile.txt',
          );
      expect(versions, hasLength(2));
      expect(
        versions[1].canonicalUri,
        versions[0].canonicalUri.replaceAll('/0', '/1'),
      );

      final Part? loadedLatest = await service.loadArtifact(
        appName: 'app0',
        userId: 'user0',
        sessionId: null,
        filename: 'profile.txt',
      );
      expect(utf8.decode(loadedLatest!.inlineData!.data), 'v1');

      await service.deleteArtifact(
        appName: 'app0',
        userId: 'user0',
        sessionId: null,
        filename: 'profile.txt',
      );
      expect(
        await service.loadArtifact(
          appName: 'app0',
          userId: 'user0',
          sessionId: '123',
          filename: 'user:profile.txt',
        ),
        isNull,
      );
    }

    test('InMemoryArtifactService treats sessionId=null as user namespace', () async {
      await verifyUserNamespace(InMemoryArtifactService());
    });

    test('GcsArtifactService treats sessionId=null as user namespace', () async {
      await verifyUserNamespace(GcsArtifactService.inMemory('bucket-a'));
    });

    test('FileArtifactService treats sessionId=null as user namespace', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'adk_file_artifact_null_session_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      await verifyUserNamespace(FileArtifactService(tempDir.path));
    });
  });

  group('Dec 12 Unit 1: SqliteSessionService batch appendEvents', () {
    test(
      'supportsBatchAppendEvents stores multiple events in one transaction and trims temp state',
      () async {
        final SqliteSessionService service = SqliteSessionService(':memory:');
        addTearDown(service.close);
        expect(service.supportsBatchAppendEvents, isTrue);

        final Session session = await service.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        );
        final double base = session.lastUpdateTime;
        final List<Event> batch = <Event>[
          Event(
            id: 'e1',
            invocationId: 'inv1',
            author: 'user',
            timestamp: base + 10.0,
            content: Content.userText('hi'),
            actions: EventActions(
              stateDelta: <String, Object?>{
                'app:mode': 'fast',
                'user:lang': 'ko',
                'step': 1,
                'temp:secret': 'ephemeral',
              },
            ),
          ),
          Event(
            id: 'e_partial',
            invocationId: 'inv1',
            author: 'agent',
            timestamp: base + 11.0,
            partial: true,
            content: Content.modelText('partial'),
          ),
          Event(
            id: 'e2',
            invocationId: 'inv1',
            author: 'agent',
            timestamp: base + 12.0,
            content: Content.modelText('done'),
            actions: EventActions(
              stateDelta: <String, Object?>{'step': 2},
            ),
          ),
        ];

        final List<Event> result = await service.appendEvents(
          session: session,
          events: batch,
        );
        expect(result, hasLength(3));
        expect(session.lastUpdateTime, base + 12.0);
        expect(session.state['temp:secret'], 'ephemeral');
        expect(session.state['step'], 2);
        expect(session.events.map((Event e) => e.id), <String>['e1', 'e2']);
        expect(session.events.first.actions.stateDelta.containsKey('temp:secret'), isFalse);

        final Session? reloaded = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        );
        expect(reloaded, isNotNull);
        expect(reloaded!.events.map((Event e) => e.id), <String>['e1', 'e2']);
        expect(reloaded.state['app:mode'], 'fast');
        expect(reloaded.state['user:lang'], 'ko');
        expect(reloaded.state['step'], 2);
        expect(reloaded.state.containsKey('temp:secret'), isFalse);
      },
    );

    test(
      'rolls back entire batch when stale or duplicate event fails mid-batch',
      () async {
        final SqliteSessionService service = SqliteSessionService(':memory:');
        addTearDown(service.close);

        final Session session = await service.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's_dup',
        );
        await expectLater(
          () => service.appendEvents(
            session: session,
            events: <Event>[
              Event(
                id: 'dup_id',
                invocationId: 'inv1',
                author: 'user',
                timestamp: 10.0,
                actions: EventActions(stateDelta: <String, Object?>{'k': 'v1'}),
              ),
              Event(
                id: 'dup_id',
                invocationId: 'inv1',
                author: 'agent',
                timestamp: 11.0,
                actions: EventActions(stateDelta: <String, Object?>{'k': 'v2'}),
              ),
            ],
          ),
          throwsA(anything),
        );

        // Neither event nor state mutation should be committed.
        expect(session.events, isEmpty);
        expect(session.state, isEmpty);
        final Session? reloaded = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's_dup',
        );
        expect(reloaded!.events, isEmpty);
        expect(reloaded.state, isEmpty);
      },
    );
  });

  group('Dec 12 Unit 1: A2A metadata JSON-mode serialization', () {
    test(
      'serializes DateTime, Uint8List, Set, Enum, and custom objects cleanly',
      () async {
        final DateTime now = DateTime.utc(2026, 12, 12, 5, 30, 0);
        final Event event = Event(
          invocationId: 'inv1',
          author: 'agent',
          content: Content.modelText('hello'),
          customMetadata: <String, Object?>{
            'timestamp': now,
            'tags': <String>{'a', 'b'},
            'kind': _SampleKind.beta,
            'bytes': Uint8List.fromList(<int>[0xff, 0x00]),
            'nested': _CustomJsonable(now),
          },
          actions: EventActions(
            stateDelta: <String, Object?>{
              'when': now,
              'enumVal': _SampleKind.alpha,
              'setVal': <int>{1, 2},
            },
          ),
        );

        final InvocationContext context = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv1',
          agent: LlmAgent(name: 'agent'),
          session: Session(
            id: 's1',
            appName: 'app',
            userId: 'u1',
          ),
        );

        final List<A2aEvent> converted = convertEventToA2aEvents(
          event,
          context,
          taskId: 'task-1',
          contextId: 'ctx-1',
        );
        expect(converted, isNotEmpty);

        final A2aEvent first = converted.first;
        final Map<String, Object?> metadata =
            first is A2aTaskStatusUpdateEvent
            ? first.metadata
            : (first as A2aTaskArtifactUpdateEvent).metadata;
        // Must be strictly JSON-encodable without throwing.
        final String encoded = jsonEncode(metadata);
        final Map<String, Object?> decoded =
            jsonDecode(encoded) as Map<String, Object?>;

        final Map<String, Object?> custom =
            decoded['adk_custom_metadata'] as Map<String, Object?>;
        expect(custom['timestamp'], now.toIso8601String());
        expect(custom['tags'], <Object?>['a', 'b']);
        expect(custom['kind'], 'beta');
        expect(custom['bytes'], base64.encode(<int>[0xff, 0x00]));
        expect(
          (custom['nested'] as Map<String, Object?>)['created_at'],
          now.toIso8601String(),
        );

        final Map<String, Object?> actions =
            decoded['adk_actions'] as Map<String, Object?>;
        final Map<String, Object?> stateDelta =
            actions['stateDelta'] as Map<String, Object?>;
        expect(stateDelta['when'], now.toIso8601String());
        expect(stateDelta['enumVal'], 'alpha');
        expect(stateDelta['setVal'], <Object?>[1, 2]);
      },
    );
  });
}
