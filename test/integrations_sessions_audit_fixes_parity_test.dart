import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _FailingCreateIndexMongoCollection
    extends InMemoryMongoDbSessionCollection {
  _FailingCreateIndexMongoCollection(super.name);

  @override
  Future<String> createIndex(
    List<(String, int)> keys, {
    String? name,
  }) async {
    throw StateError(
      'not authorized on admin to execute command { createIndexes }',
    );
  }
}

class _FailingCreateIndexMongoDatabase implements MongoDbSessionDatabase {
  _FailingCreateIndexMongoDatabase(this.name);

  @override
  final String name;

  final Map<String, MongoDbSessionCollection> _collections =
      <String, MongoDbSessionCollection>{};

  @override
  MongoDbSessionCollection collection(String collectionName) {
    return _collections.putIfAbsent(
      collectionName,
      () => _FailingCreateIndexMongoCollection(collectionName),
    );
  }
}

class _FailingCreateIndexMongoClient implements MongoDbSessionClient {
  final Map<String, MongoDbSessionDatabase> _databases =
      <String, MongoDbSessionDatabase>{};

  @override
  MongoDbSessionDatabase database(String name) {
    return _databases.putIfAbsent(
      name,
      () => _FailingCreateIndexMongoDatabase(name),
    );
  }

  @override
  Future<void> close() async {}
}

void main() {
  group('MongoDbSessionService audit fixes', () {
    test(
      'supports ensureIndexes=false, non-fatal index errors, empty sessionId, dotted/\$ keys, temp state, duplicate event IDs, revision tie-breaker, and updateTime',
      () async {
        // 1. ensureIndexes: false works cleanly
        final MongoDbSessionService noIndexService = MongoDbSessionService(
          client: _FailingCreateIndexMongoClient(),
          databaseName: 'adk_test',
          ensureIndexes: false,
        );
        final Session autoIdSession = await noIndexService.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: '',
        );
        expect(autoIdSession.id, isNotEmpty);

        // 2. Non-fatal index creation failure when ensureIndexes: true
        final MongoDbSessionService service = MongoDbSessionService(
          client: _FailingCreateIndexMongoClient(),
          databaseName: 'adk_test',
        );
        final Session created = await service.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 'sess_1',
          state: <String, Object?>{
            'a.b': 'dotted_session',
            r'$dollar': 'dollar_session',
            'app:x.y': 'dotted_app',
            r'user:$z': 'dollar_user',
          },
        );
        expect(created.state['a.b'], 'dotted_session');
        expect(created.state[r'$dollar'], 'dollar_session');
        expect(created.state['app:x.y'], 'dotted_app');
        expect(created.state[r'user:$z'], 'dollar_user');

        // 3. temp: state applied in-memory but not persisted; revision tie-breaker & updateTime
        final Event e1 = Event(
          id: 'evt_1',
          invocationId: 'inv_1',
          author: 'user',
          timestamp: 100.0,
          content: Content.userText('first'),
          actions: EventActions(
            stateDelta: <String, Object?>{
              'temp:ephemeral': 'in_memory_only',
              'nested.key': 42,
              'app:a.b': 'updated_app',
              'user:u.v': 'updated_user',
            },
          ),
        );
        await service.appendEvent(session: created, event: e1);
        expect(created.state['temp:ephemeral'], 'in_memory_only');
        expect(created.state['nested.key'], 42);
        expect(created.lastUpdateTime, 100.0);

        // Duplicate event ID throws AlreadyExistsError BEFORE mutating state
        final Event dup = Event(
          id: 'evt_1',
          invocationId: 'inv_dup',
          author: 'user',
          timestamp: 200.0,
          actions: EventActions(
            stateDelta: <String, Object?>{'should_not_exist': true},
          ),
        );
        await expectLater(
          service.appendEvent(session: created, event: dup),
          throwsA(isA<AlreadyExistsError>()),
        );

        // Equal timestamp event preserves append order via revision tie-breaker
        final Event e2 = Event(
          id: 'evt_2',
          invocationId: 'inv_2',
          author: 'assistant',
          timestamp: 100.0,
          content: Content.modelText('second'),
        );
        await service.appendEvent(session: created, event: e2);

        final Session? fetched = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 'sess_1',
        );
        expect(fetched, isNotNull);
        expect(fetched!.state.containsKey('temp:ephemeral'), isFalse);
        expect(fetched.state.containsKey('should_not_exist'), isFalse);
        expect(fetched.state['nested.key'], 42);
        expect(fetched.state['app:a.b'], 'updated_app');
        expect(fetched.state['user:u.v'], 'updated_user');
        expect(
          fetched.events.map((Event e) => e.id).toList(),
          <String>['evt_1', 'evt_2'],
        );

        // Matching revisionId tolerates minor lastUpdateTime drift
        fetched.lastUpdateTime = fetched.lastUpdateTime - 5.0;
        final Event e3 = Event(
          id: 'evt_3',
          invocationId: 'inv_3',
          author: 'user',
          timestamp: 90.0,
          content: Content.userText('earlier_ts'),
        );
        await service.appendEvent(session: fetched, event: e3);
        expect(fetched.lastUpdateTime, 90.0);
      },
    );
  });

  group('FirestoreSessionService audit fixes', () {
    test(
      'handles empty sessionId, Uint8List in state/event, missing Event/FunctionCall fields, and ISO/numeric timestamps',
      () async {
        final InMemoryFirestoreDatabaseClient client =
            InMemoryFirestoreDatabaseClient();
        final FirestoreSessionService service = FirestoreSessionService(
          client: client,
        );

        await expectLater(
          () => service.createSession(
            appName: 'app',
            userId: 'u1',
            sessionId: '',
          ),
          throwsArgumentError,
        );

        final Session created = await service.createSession(
          appName: 'app',
          userId: 'u1',
          state: <String, Object?>{
            'bytes': Uint8List.fromList(<int>[1, 2, 3]),
          },
        );
        expect(created.id, isNotEmpty);
        expect(created.state['bytes'], '\x01\x02\x03');

        final Event richEvent = Event(
          id: 'evt_rich',
          invocationId: 'inv_1',
          author: 'assistant',
          timestamp: 1234.567891,
          cacheCreationTokenCount: 17,
          turnCompleteReason: 'STOP',
          interactionStatus: 'COMPLETED',
          voiceActivity: VoiceActivity(
            voiceActivityType: VoiceActivityType.activityStart,
          ),
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                name: 'stream_tool',
                args: <String, dynamic>{'q': 'hi'},
                id: 'fc_1',
                partialArgs: <Map<String, Object?>>[
                  <String, Object?>{'jsonPath': r'$.q', 'stringValue': 'hi'},
                ],
                willContinue: true,
              ),
            ],
          ),
          actions: EventActions(
            stateDelta: <String, Object?>{
              'rawBytes': Uint8List.fromList(<int>[4, 5]),
            },
          ),
        )..customFields['x_extra'] = 'kept';

        await service.appendEvent(session: created, event: richEvent);

        final Session? fetched = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: created.id,
          config: GetSessionConfig(afterTimestamp: 1234.5),
        );
        expect(fetched, isNotNull);
        expect(fetched!.events, hasLength(1));
        final Event restored = fetched.events.single;
        expect(restored.cacheCreationTokenCount, 17);
        expect(restored.turnCompleteReason, 'STOP');
        expect(restored.interactionStatus, 'COMPLETED');
        expect(
          restored.voiceActivity?.voiceActivityType,
          VoiceActivityType.activityStart,
        );
        expect(restored.customFields['x_extra'], 'kept');
        expect(restored.content?.parts.single.functionCall?.willContinue, isTrue);
        expect(
          restored.content?.parts.single.functionCall?.partialArgs,
          hasLength(1),
        );
      },
    );
  });

  group('RedisSessionService audit fixes', () {
    test(
      'preserves untrimmed sessionId and round-trips all Event, EventActions, and Part fields',
      () async {
        final RedisSessionService service = RedisSessionService();

        final Session created = await service.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: ' spaced_id ',
        );
        expect(created.id, ' spaced_id ');

        final Event richEvent = Event(
          id: 'evt_redis',
          invocationId: 'inv_r',
          author: 'assistant',
          timestamp: 500.25,
          usageMetadata: <String, Object?>{'totalTokenCount': 10},
          inputTranscription: <String, Object?>{'text': 'in'},
          outputTranscription: <String, Object?>{'text': 'out'},
          avgLogprobs: -0.25,
          logprobsResult: <String, Object?>{'top': 1},
          cacheMetadata: <String, Object?>{'hits': 2},
          citationMetadata: <String, Object?>{'citations': <Object?>[]},
          groundingMetadata: <String, Object?>{'webSearchQueries': <String>['q']},
          interactionId: 'inter_1',
          environmentId: 'env_1',
          liveSessionId: 'live_1',
          liveSessionResumptionUpdate: <String, Object?>{'handle': 'h1'},
          goAway: <String, Object?>{'timeLeft': '5s'},
          cacheCreationTokenCount: 9,
          turnCompleteReason: 'END_OF_TURN',
          interactionStatus: 'DONE',
          voiceActivity: VoiceActivity(
            voiceActivityType: VoiceActivityType.activityEnd,
          ),
          actions: EventActions(
            requestedAuthConfigs: <String, Object>{'oauth': <String, Object>{'k': 1}},
            requestedToolConfirmations: <String, Object>{'t1': <String, Object>{'ok': true}},
            renderUiWidgets: <UiWidget>[
              UiWidget(id: 'w1', provider: 'test', payload: <String, Object?>{'a': 1}),
            ],
          ),
          content: Content(
            role: 'model',
            parts: <Part>[
              Part(
                thoughtSignature: <int>[7, 8, 9],
                inlineData: InlineData(
                  mimeType: 'text/plain',
                  data: <int>[65, 66],
                  displayName: 'note.txt',
                ),
                fileData: FileData(
                  fileUri: 'gs://bucket/file.txt',
                  mimeType: 'text/plain',
                  displayName: 'file.txt',
                ),
                executableCode: <String, Object?>{'code': 'print(1)'},
                codeExecutionResult: <String, Object?>{'output': '1'},
                functionCall: FunctionCall(
                  name: 'fn',
                  args: <String, dynamic>{'x': 1},
                  id: 'fc_1',
                  partialArgs: <Map<String, Object?>>[
                    <String, Object?>{'k': 'v'},
                  ],
                  willContinue: false,
                ),
              ),
            ],
          ),
        )..customFields['custom_k'] = 'custom_v';

        await service.appendEvent(session: created, event: richEvent);

        final Session? fetched = await service.getSession(
          appName: 'app',
          userId: 'u1',
          sessionId: ' spaced_id ',
        );
        expect(fetched, isNotNull);
        expect(fetched!.events, hasLength(1));
        final Event restored = fetched.events.single;
        expect(restored.usageMetadata, <String, Object?>{'totalTokenCount': 10});
        expect(restored.inputTranscription, <String, Object?>{'text': 'in'});
        expect(restored.outputTranscription, <String, Object?>{'text': 'out'});
        expect(restored.avgLogprobs, -0.25);
        expect(restored.interactionId, 'inter_1');
        expect(restored.environmentId, 'env_1');
        expect(restored.liveSessionId, 'live_1');
        expect(restored.cacheCreationTokenCount, 9);
        expect(restored.turnCompleteReason, 'END_OF_TURN');
        expect(restored.interactionStatus, 'DONE');
        expect(
          restored.voiceActivity?.voiceActivityType,
          VoiceActivityType.activityEnd,
        );
        expect(restored.customFields['custom_k'], 'custom_v');
        expect(restored.actions.requestedAuthConfigs.containsKey('oauth'), isTrue);
        expect(
          restored.actions.requestedToolConfirmations.containsKey('t1'),
          isTrue,
        );
        expect(restored.actions.renderUiWidgets, hasLength(1));
        expect(restored.actions.renderUiWidgets.single.id, 'w1');
        final Part part = restored.content!.parts.single;
        expect(part.thoughtSignature, <int>[7, 8, 9]);
        expect(part.inlineData?.data, <int>[65, 66]);
        expect(part.fileData?.fileUri, 'gs://bucket/file.txt');
        expect(part.executableCode, <String, Object?>{'code': 'print(1)'});
        expect(part.codeExecutionResult, <String, Object?>{'output': '1'});
        expect(part.functionCall?.partialArgs, hasLength(1));
        expect(part.functionCall?.willContinue, isFalse);
      },
    );
  });
}
