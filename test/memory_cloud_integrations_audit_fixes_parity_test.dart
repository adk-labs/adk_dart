import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _IngestRecordingMemoryBankClient
    implements
        VertexAiMemoryBankApiClient,
        VertexAiMemoryBankIngestApiClient {
  int ingestCallCount = 0;
  int generateCallCount = 0;
  final List<VertexAiRetrievedMemory> retrieved = <VertexAiRetrievedMemory>[];

  @override
  Future<void> ingestEvents({
    required String agentEngineId,
    required String appName,
    required String userId,
    required List<Map<String, Object?>> events,
    required Map<String, Object?> config,
  }) async {
    ingestCallCount += 1;
  }

  @override
  Future<void> generateFromEvents({
    required String agentEngineId,
    required String appName,
    required String userId,
    required List<Map<String, Object?>> events,
    required Map<String, Object?> config,
  }) async {
    generateCallCount += 1;
  }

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
  Stream<VertexAiRetrievedMemory> retrieve({
    required String agentEngineId,
    required String appName,
    required String userId,
    required String query,
  }) async* {
    for (final VertexAiRetrievedMemory item in retrieved) {
      yield item;
    }
  }
}

class _SpyRagClient extends InMemoryVertexAiRagClient {
  List<VertexRagStoreRagResource>? lastQueryResources;

  @override
  Future<VertexAiRagRetrievalResponse> retrievalQuery({
    required String text,
    List<VertexRagStoreRagResource>? ragResources,
    List<String>? ragCorpora,
    int? similarityTopK,
    double? vectorDistanceThreshold,
  }) {
    lastQueryResources = ragResources;
    return super.retrievalQuery(
      text: text,
      ragResources: ragResources,
      ragCorpora: ragCorpora,
      similarityTopK: similarityTopK,
      vectorDistanceThreshold: vectorDistanceThreshold,
    );
  }
}

void main() {
  group('VertexAiMemoryBankService audit fixes', () {
    test('uses ingestEvents by default, switches to generateFromEvents for generate-only metadata, filters blank facts, and clears in-memory store', () async {
      final _IngestRecordingMemoryBankClient client =
          _IngestRecordingMemoryBankClient();
      final VertexAiMemoryBankService service = VertexAiMemoryBankService(
        agentEngineId: '456',
        project: 'p',
        location: 'us-central1',
        clientFactory: ({
          String? project,
          String? location,
          String? apiKey,
          Object? httpOptions,
        }) => client,
      );

      final Event evt = Event(
        id: 'e1',
        invocationId: 'inv1',
        author: 'user',
        content: Content.userText('I love espresso'),
      );

      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        events: <Event>[evt],
      );
      expect(client.ingestCallCount, 1);
      expect(client.generateCallCount, 0);

      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        events: <Event>[evt],
        customMetadata: <String, Object?>{
          'allowed_topics': <String>['PREFERENCES'],
        },
      );
      expect(client.ingestCallCount, 1);
      expect(client.generateCallCount, 1);

      client.retrieved.addAll(<VertexAiRetrievedMemory>[
        VertexAiRetrievedMemory(fact: '   '),
        VertexAiRetrievedMemory(fact: 'Prefers espresso'),
      ]);
      final SearchMemoryResponse res = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'espresso',
      );
      expect(res.memories, hasLength(1));
      expect(res.memories.single.content.parts.single.text, 'Prefers espresso');

      final InMemoryVertexAiMemoryBankApiClient memClient =
          InMemoryVertexAiMemoryBankApiClient();
      memClient.clear();
      await memClient.createMemory(
        agentEngineId: '456',
        appName: 'app',
        userId: 'u1',
        fact: 'fact with camelCase metadata',
        config: <String, Object?>{
          'metadata': <String, Object?>{
            'str': <String, Object?>{'stringValue': 'ok'},
            'num': <String, Object?>{'doubleValue': 3.5},
            'flag': <String, Object?>{'boolValue': true},
            'nullable': null,
          },
        },
      );
      final List<VertexAiRetrievedMemory> items = await memClient
          .retrieve(
            agentEngineId: '456',
            appName: 'app',
            userId: 'u1',
            query: 'camelCase',
          )
          .toList();
      expect(items, hasLength(1));
      expect(items.single.customMetadata['str'], 'ok');
      expect(items.single.customMetadata['num'], 3.5);
      expect(items.single.customMetadata['flag'], true);
      expect(items.single.customMetadata.containsKey('nullable'), isTrue);
      expect(items.single.customMetadata['nullable'], isNull);

      memClient.clear();
      final List<VertexAiRetrievedMemory> afterClear = await memClient
          .retrieve(
            agentEngineId: '456',
            appName: 'app',
            userId: 'u1',
            query: 'camelCase',
          )
          .toList();
      expect(afterClear, isEmpty);
    });
  });

  group('VertexAiRagMemoryService audit fixes', () {
    test('rejects empty ragCorpus and scopes retrieval via listFiles/ragFileIds', () async {
      final VertexAiRagMemoryService emptyCorpusService =
          VertexAiRagMemoryService(
            ragCorpus: '',
            ragClient: InMemoryVertexAiRagClient(),
          );
      await expectLater(
        emptyCorpusService.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'hello',
        ),
        throwsArgumentError,
      );

      final _SpyRagClient ragClient = _SpyRagClient();
      final VertexAiRagMemoryService service = VertexAiRagMemoryService(
        ragCorpus: 'projects/p/locations/us-central1/ragCorpora/c1',
        ragClient: ragClient,
      );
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
              timestamp: 10.0,
              content: Content.userText('user one secret coffee'),
            ),
          ],
        ),
      );
      await service.addSessionToMemory(
        Session(
          id: 's2',
          appName: 'app',
          userId: 'u2',
          events: <Event>[
            Event(
              id: 'e2',
              invocationId: 'inv2',
              author: 'user',
              timestamp: 20.0,
              content: Content.userText('user two secret coffee'),
            ),
          ],
        ),
      );

      final SearchMemoryResponse res = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'coffee',
      );
      expect(res.memories, hasLength(1));
      expect(
        res.memories.single.content.parts.single.text,
        'user one secret coffee',
      );
      expect(ragClient.lastQueryResources, isNotNull);
      expect(ragClient.lastQueryResources!.single.ragFileIds, hasLength(1));
    });
  });

  group('MongoDbMemoryService audit fixes', () {
    test('populates id, applies NFC, normalizes sessionId, defaults timestamp, unsets expire_at, and preserves Part fields', () async {
      final InMemoryMongoDbSessionClient client = InMemoryMongoDbSessionClient();
      final MongoDbMemoryService ttlService = MongoDbMemoryService(
        databaseName: 'db',
        mongoClient: client,
        memoryTtlDays: 7,
      );

      const String nfdHangul = '\u1112\u1161\u11AB\u1100\u1173\u11AF';
      await ttlService.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: '',
        events: <Event>[
          Event(
            id: 'evt_rich',
            invocationId: 'inv1',
            author: 'model',
            timestamp: 0.0,
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.text(nfdHangul),
                Part.fromFunctionCall(
                  name: 'lookup',
                  args: <String, dynamic>{'q': 'x'},
                  id: 'fc_1',
                  partialArgs: <Map<String, Object?>>[
                    <String, Object?>{'k': 'v'},
                  ],
                  willContinue: true,
                ),
                Part(
                  thoughtSignature: <int>[1, 2],
                  inlineData: InlineData(mimeType: 'text/plain', data: <int>[65]),
                  fileData: FileData(fileUri: 'gs://b/o'),
                ),
              ],
            ),
          ),
        ],
      );

      // Re-upsert same event without TTL -> should $unset expire_at
      final MongoDbMemoryService noTtlService = MongoDbMemoryService(
        databaseName: 'db',
        mongoClient: client,
        memoryTtlDays: null,
      );
      await noTtlService.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: '',
        events: <Event>[
          Event(
            id: 'evt_rich',
            invocationId: 'inv1',
            author: 'model',
            timestamp: 0.0,
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.text(nfdHangul),
                Part.fromFunctionCall(
                  name: 'lookup',
                  args: <String, dynamic>{'q': 'x'},
                  id: 'fc_1',
                  partialArgs: <Map<String, Object?>>[
                    <String, Object?>{'k': 'v'},
                  ],
                  willContinue: true,
                ),
                Part(
                  thoughtSignature: <int>[1, 2],
                  inlineData: InlineData(mimeType: 'text/plain', data: <int>[65]),
                  fileData: FileData(fileUri: 'gs://b/o'),
                ),
              ],
            ),
          ),
        ],
      );

      final Map<String, Object?>? rawDoc = await client
          .database('db')
          .collection(defaultMemoriesCollection)
          .findOne(<String, Object?>{
            'app_name': 'app',
            'user_id': 'u1',
          });
      expect(rawDoc, isNotNull);
      expect(rawDoc!['session_id'], '__unknown_session_id__');
      expect(rawDoc.containsKey('expire_at'), isFalse);

      final SearchMemoryResponse res = await noTtlService.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: '한글',
      );
      expect(res.memories, hasLength(1));
      final MemoryEntry entry = res.memories.single;
      expect(entry.id, 'evt_rich');
      expect(entry.timestamp, formatTimestamp(0.0));
      expect(entry.content.parts, hasLength(3));
      expect(entry.content.parts[1].functionCall?.willContinue, isTrue);
      expect(entry.content.parts[2].thoughtSignature, <int>[1, 2]);
      expect(entry.content.parts[2].fileData?.fileUri, 'gs://b/o');
    });
  });

  group('FirestoreMemoryService audit fixes', () {
    test('defaults empty collection names and generates deterministic fallback IDs', () async {
      final InMemoryFirestoreDatabaseClient client =
          InMemoryFirestoreDatabaseClient();
      final FirestoreMemoryService service = FirestoreMemoryService(
        client: client,
        eventsCollection: '',
        memoriesCollection: '   ',
      );
      expect(service.eventsCollection, defaultFirestoreEventsCollection);
      expect(service.memoriesCollection, defaultFirestoreMemoriesCollection);

      final MemoryEntry entry = MemoryEntry(
        author: 'user',
        timestamp: '2026-01-01T00:00:00Z',
        content: Content.userText('deterministic memory fact'),
      );
      await service.addMemory(
        appName: 'app',
        userId: 'u1',
        memories: <MemoryEntry>[entry],
      );
      await service.addMemory(
        appName: 'app',
        userId: 'u1',
        memories: <MemoryEntry>[entry],
      );

      final List<FirestoreDocumentSnapshot> docs = await client.queryCollection(
        defaultFirestoreMemoriesCollection,
      );
      expect(docs, hasLength(1));
    });
  });
}
