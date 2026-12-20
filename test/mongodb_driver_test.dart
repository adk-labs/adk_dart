import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/sessions/_mongodb_driver_io.dart'
    show MongoDartSessionClient;
import 'package:test/test.dart';

void main() {
  final String? liveUri = Platform.environment['ADK_TEST_MONGODB_URI']?.trim();
  final bool hasLiveUri = liveUri != null && liveUri.isNotEmpty;

  group('resolveMongoDbUriForDatabase', () {
    test('appends database path and default appname for bare localhost URI', () {
      expect(
        resolveMongoDbUriForDatabase('mongodb://localhost:27017', 'adk_sessions'),
        'mongodb://localhost:27017/adk_sessions?appname=adk-dart',
      );
    });

    test('injects authSource=admin when credentials exist without db path', () {
      expect(
        resolveMongoDbUriForDatabase(
          'mongodb://user:pass@localhost:27017',
          'adk_sessions',
        ),
        'mongodb://user:pass@localhost:27017/adk_sessions'
        '?authSource=admin&appname=adk-dart',
      );
    });

    test('switches database while preserving existing authSource query param', () {
      expect(
        resolveMongoDbUriForDatabase(
          'mongodb://user:pass@localhost:27017/existing_db?authSource=custom',
          'adk_memories',
        ),
        'mongodb://user:pass@localhost:27017/adk_memories'
        '?authSource=custom&appname=adk-dart',
      );
    });

    test('handles mongodb+srv URIs preserving query params and adding authSource', () {
      expect(
        resolveMongoDbUriForDatabase(
          'mongodb+srv://user:pass@cluster0.example.mongodb.net/?retryWrites=true&w=majority',
          'my_app',
        ),
        'mongodb+srv://user:pass@cluster0.example.mongodb.net/my_app'
        '?retryWrites=true&w=majority&authSource=admin&appname=adk-dart',
      );
    });

    test('preserves comma-separated replica set hosts intact', () {
      expect(
        resolveMongoDbUriForDatabase(
          'mongodb://h1:27017,h2:27017/?replicaSet=rs0',
          'adk_sessions',
        ),
        'mongodb://h1:27017,h2:27017/adk_sessions'
        '?replicaSet=rs0&appname=adk-dart',
      );
    });

    test('forwards mongoClientKwargs without clobbering URI params', () {
      expect(
        resolveMongoDbUriForDatabase(
          'mongodb://localhost:27017/db?timeoutMS=5000&appName=custom-app',
          'adk_sessions',
          mongoClientKwargs: <String, Object?>{
            'timeoutMS': 9999,
            'tls': true,
            'appName': 'ignored',
            'connectTimeoutMS': 3000,
          },
        ),
        'mongodb://localhost:27017/adk_sessions'
        '?timeoutMS=5000&appname=custom-app&tls=true&connectTimeoutMS=3000',
      );
    });

    test('encodes database names with special characters', () {
      expect(
        resolveMongoDbUriForDatabase(
          'mongodb://localhost:27017',
          'my db/test',
        ),
        'mongodb://localhost:27017/my%20db%2Ftest?appname=adk-dart',
      );
    });
  });

  group('default MongoDB client factories (IO)', () {
    test('createMongoDbClientFromUrl returns lazy MongoDartSessionClient', () async {
      final MongoDbSessionClient client = createMongoDbClientFromUrl(
        'mongodb://127.0.0.1:27017',
      );
      expect(client, isA<MongoDartSessionClient>());
      expect(client, isNot(isA<InMemoryMongoDbSessionClient>()));
      // Closing without ever connecting performs no network I/O and succeeds.
      await client.close();
      expect((client as MongoDartSessionClient).isClosed, isTrue);
    });

    test('getMongoClient returns lazy MongoDartClient', () async {
      final MongoDbClient client = getMongoClient(
        'mongodb://127.0.0.1:27017',
        timeoutMs: 1500,
      );
      expect(client, isA<MongoDartClient>());
      expect(client, isNot(isA<InMemoryMongoDbClient>()));
      await client.close();
      expect((client as MongoDartClient).isClosed, isTrue);
    });

    test('MongoDbSessionService uses real driver lazily by default', () async {
      final MongoDbSessionService service = MongoDbSessionService(
        dbUrl: 'mongodb://127.0.0.1:27017/my_sessions',
      );
      expect(service.client, isA<MongoDartSessionClient>());
      expect(service.databaseName, 'my_sessions');
      await service.close();
      expect(service.isClosed, isTrue);
    });

    test('MongoDbMemoryService uses real driver lazily by default', () async {
      final MongoDbMemoryService service = MongoDbMemoryService(
        databaseName: 'my_memories',
        connectionString: 'mongodb://127.0.0.1:27017',
      );
      expect(service.client, isA<MongoDartSessionClient>());
      expect(service.ownsClient, isTrue);
      await service.close();
    });

    test('MongoDbToolset uses real MongoDartClient lazily by default', () async {
      final MongoDbToolset toolset = MongoDbToolset(
        databaseName: 'my_docs',
        connectionString: 'mongodb://127.0.0.1:27017',
      );
      expect(toolset.client, isA<MongoDartClient>());
      expect(toolset.ownsClient, isTrue);
      await toolset.close();
    });
  });

  group(
    'live MongoDB integration',
    () {
      final String testDb =
          'adk_dart_test_${DateTime.now().millisecondsSinceEpoch}';

      test('MongoDbSessionService CRUD, state prefixes, concurrency, filters', () async {
        final MongoDbSessionService service = MongoDbSessionService(
          dbUrl: liveUri!,
          databaseName: testDb,
        );
        addTearDown(service.close);

        final Session created = await service.createSession(
          appName: 'live_app',
          userId: 'live_user',
          sessionId: 's1',
          state: <String, Object?>{
            'app:shared': 'v1',
            'user:theme': 'dark',
            'temp:ephemeral': 'ignore',
            'count': 1,
          },
        );
        expect(created.state['app:shared'], 'v1');
        expect(created.state['user:theme'], 'dark');
        expect(created.state.containsKey('temp:ephemeral'), isFalse);
        expect(created.state['count'], 1);

        await expectLater(
          service.createSession(
            appName: 'live_app',
            userId: 'live_user',
            sessionId: 's1',
          ),
          throwsA(isA<AlreadyExistsError>()),
        );

        await service.appendEvent(
          session: created,
          event: Event(
            id: 'e1',
            invocationId: 'inv1',
            author: 'model',
            timestamp: 100.0,
            content: Content.modelText('first reply'),
            actions: EventActions(
              stateDelta: <String, Object?>{'count': 2, 'app:shared': 'v2'},
            ),
          ),
        );
        await service.appendEvent(
          session: created,
          event: Event(
            id: 'e2',
            invocationId: 'inv2',
            author: 'model',
            timestamp: 200.0,
            content: Content.modelText('second reply'),
          ),
        );

        final Session? fetched = await service.getSession(
          appName: 'live_app',
          userId: 'live_user',
          sessionId: 's1',
          config: GetSessionConfig(numRecentEvents: 1),
        );
        expect(fetched, isNotNull);
        expect(fetched!.events, hasLength(1));
        expect(fetched.events.first.id, 'e2');
        expect(fetched.state['count'], 2);
        expect(fetched.state['app:shared'], 'v2');

        final Session? afterFiltered = await service.getSession(
          appName: 'live_app',
          userId: 'live_user',
          sessionId: 's1',
          config: GetSessionConfig(afterTimestamp: 150.0),
        );
        expect(afterFiltered!.events.map((Event e) => e.id), <String>['e2']);

        final Session staleCopy = Session(
          id: fetched.id,
          appName: fetched.appName,
          userId: fetched.userId,
          lastUpdateTime: 10.0,
        );
        await expectLater(
          service.appendEvent(
            session: staleCopy,
            event: Event(
              id: 'e_stale',
              invocationId: 'inv_stale',
              author: 'user',
              content: Content.userText('stale'),
            ),
          ),
          throwsA(isA<StaleSessionError>()),
        );

        final ListSessionsResponse listed = await service.listSessions(
          appName: 'live_app',
          userId: 'live_user',
        );
        expect(listed.sessions.map((Session s) => s.id), contains('s1'));

        await service.deleteSession(
          appName: 'live_app',
          userId: 'live_user',
          sessionId: 's1',
        );
        expect(
          await service.getSession(
            appName: 'live_app',
            userId: 'live_user',
            sessionId: 's1',
          ),
          isNull,
        );
      });

      test('MongoDbMemoryService keyword ingest, search, and TTL index', () async {
        final MongoDbMemoryService memory = MongoDbMemoryService(
          databaseName: testDb,
          connectionString: liveUri,
          retrievalMode: 'keyword',
          memoryTtlDays: 7,
        );
        addTearDown(memory.close);

        await memory.addSessionToMemory(
          Session(
            id: 'mem_s1',
            appName: 'live_app',
            userId: 'live_user',
            events: <Event>[
              Event(
                id: 'me1',
                invocationId: 'minv1',
                author: 'user',
                timestamp: 1000.0,
                content: Content.userText('Mongodb real driver integration works'),
              ),
            ],
          ),
        );

        final SearchMemoryResponse res = await memory.searchMemory(
          appName: 'live_app',
          userId: 'live_user',
          query: 'mongodb driver',
        );
        expect(res.memories, hasLength(1));
        expect(
          res.memories.first.content.parts.first.text,
          contains('Mongodb real driver'),
        );
      });

      test('getMongoClient find and aggregate execute on live server', () async {
        final MongoDbSessionClient sessionClient = createMongoDbClientFromUrl(
          liveUri!,
        );
        final MongoDbClient client = getMongoClient(liveUri);
        addTearDown(() async {
          await client.close();
          await sessionClient.close();
        });

        final MongoDbSessionCollection coll = sessionClient
            .database(testDb)
            .collection('docs');
        await coll.insertOne(<String, Object?>{
          '_id': 'd1',
          'kind': 'fruit',
          'name': 'mango',
          'qty': 5,
        });
        await coll.insertOne(<String, Object?>{
          '_id': 'd2',
          'kind': 'veg',
          'name': 'carrot',
          'qty': 2,
        });

        final List<Map<String, Object?>> found = await client.find(
          databaseName: testDb,
          collectionName: 'docs',
          filter: <String, Object?>{'kind': 'fruit'},
          outputFields: <String>['name'],
        );
        expect(found, hasLength(1));
        expect(found.first['name'], 'mango');

        final List<Map<String, Object?>> agg = await client.aggregate(
          databaseName: testDb,
          collectionName: 'docs',
          pipeline: <Map<String, Object?>>[
            <String, Object?>{
              r'$match': <String, Object?>{'qty': <String, Object?>{r'$gte': 2}},
            },
            <String, Object?>{
              r'$project': <String, Object?>{'_id': 0, 'name': 1},
            },
            <String, Object?>{r'$limit': 2},
          ],
        );
        expect(agg, hasLength(2));
      });
    },
    skip: hasLiveUri
        ? false
        : 'Set ADK_TEST_MONGODB_URI to run live MongoDB integration tests.',
  );
}
