import 'dart:io';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

enum _TestColor { red, blue }

class _CustomModel {
  _CustomModel(this.label, this.tags);

  final String label;
  final List<List<int>> tags;

  Map<String, Object?> toJson() => <String, Object?>{
    'label': label,
    'tags': tags,
  };
}

class _SpyFirestoreClient extends InMemoryFirestoreDatabaseClient {
  final List<(String, List<FirestoreFieldFilter>)> recordedQueries =
      <(String, List<FirestoreFieldFilter>)>[];
  final List<(String, Map<String, Object?>)> recordedWrites =
      <(String, Map<String, Object?>)>[];
  Object? queryError;

  @override
  Future<void> setDocument(String path, Map<String, Object?> data) async {
    _assertStrictlyFirestoreNative(data);
    recordedWrites.add((path, data));
    await super.setDocument(path, data);
  }

  @override
  Future<List<FirestoreDocumentSnapshot>> queryCollection(
    String collectionPath, {
    List<FirestoreFieldFilter> filters = const <FirestoreFieldFilter>[],
    String? orderByField,
    bool descending = false,
    int? limitToLast,
  }) async {
    recordedQueries.add((collectionPath, filters));
    if (queryError != null) {
      throw queryError!;
    }
    return super.queryCollection(
      collectionPath,
      filters: filters,
      orderByField: orderByField,
      descending: descending,
      limitToLast: limitToLast,
    );
  }
}

void _assertStrictlyFirestoreNative(Object? value) {
  if (value == null ||
      value is bool ||
      value is int ||
      value is double ||
      value is String ||
      value is Uint8List ||
      value is DateTime) {
    return;
  }
  if (value is List) {
    for (final Object? item in value) {
      if (item is List && item is! Uint8List) {
        fail('Directly nested list passed to Firestore: $value');
      }
      _assertStrictlyFirestoreNative(item);
    }
    return;
  }
  if (value is Map) {
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      expect(entry.key, isA<String>());
      _assertStrictlyFirestoreNative(entry.value);
    }
    return;
  }
  fail('Non-native Firestore value: ${value.runtimeType} ($value)');
}

void main() {
  group('Unit 1 upstream parity (2026.12.15)', () {
    test(
      'InMemoryArtifactService encodes sessionless appName and userId without cross-tenant collision',
      () async {
        final InMemoryArtifactService service = InMemoryArtifactService();
        await service.saveArtifact(
          appName: 'org/a',
          userId: 'u%2F1',
          filename: 'note.txt',
          artifact: Part.text('secret-a'),
        );
        await service.saveArtifact(
          appName: 'org',
          userId: 'a/u%2F1',
          filename: 'note.txt',
          artifact: Part.text('secret-b'),
        );

        final Part? loadedA = await service.loadArtifact(
          appName: 'org/a',
          userId: 'u%2F1',
          sessionId: 's1',
          filename: 'user:note.txt',
        );
        final Part? loadedB = await service.loadArtifact(
          appName: 'org',
          userId: 'a/u%2F1',
          filename: 'note.txt',
        );
        expect(loadedA?.text, 'secret-a');
        expect(loadedB?.text, 'secret-b');

        final List<String> keysA = await service.listArtifactKeys(
          appName: 'org/a',
          userId: 'u%2F1',
          sessionId: 's1',
        );
        expect(keysA, <String>['user:note.txt']);

        await service.deleteArtifact(
          appName: 'org/a',
          userId: 'u%2F1',
          filename: 'note.txt',
        );
        expect(
          await service.loadArtifact(
            appName: 'org/a',
            userId: 'u%2F1',
            filename: 'note.txt',
          ),
          isNull,
        );
        expect(
          (await service.loadArtifact(
            appName: 'org',
            userId: 'a/u%2F1',
            filename: 'note.txt',
          ))?.text,
          'secret-b',
        );
      },
    );

    test(
      'FileArtifactService.deleteArtifact tolerates concurrent deletion and preserves nested sibling artifacts',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_file_art_concurrent_',
        );
        addTearDown(() async {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        final FileArtifactService service = FileArtifactService(
          tempDir.path,
        );
        for (int i = 0; i < 3; i += 1) {
          await service.saveArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'doc',
            artifact: Part.text('v$i'),
          );
        }
        await service.saveArtifact(
          appName: 'app',
          userId: 'user',
          sessionId: 'sess',
          filename: 'doc/nested',
          artifact: Part.text('keep-me'),
        );

        await Future.wait(<Future<void>>[
          for (int i = 0; i < 6; i += 1)
            service.deleteArtifact(
              appName: 'app',
              userId: 'user',
              sessionId: 'sess',
              filename: 'doc',
            ),
        ]);

        expect(
          await service.listVersions(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'doc',
          ),
          isEmpty,
        );
        final Part? nested = await service.loadArtifact(
          appName: 'app',
          userId: 'user',
          sessionId: 'sess',
          filename: 'doc/nested',
        );
        expect(nested?.text, 'keep-me');
      },
    );

    test(
      'FileArtifactService.deleteArtifact propagates permission errors',
      () async {
        if (Platform.isWindows || Platform.environment['USER'] == 'root') {
          return;
        }
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_file_art_perm_',
        );
        final Directory? targetSubdir = () {
          return null;
        }();
        expect(targetSubdir, isNull);
        addTearDown(() async {
          await Process.run('chmod', <String>['-R', '755', tempDir.path]);
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        });

        final FileArtifactService service = FileArtifactService(
          tempDir.path,
        );
        await service.saveArtifact(
          appName: 'app',
          userId: 'user',
          sessionId: 'sess',
          filename: 'locked.txt',
          artifact: Part.text('locked'),
        );

        final Directory versionsDir = tempDir
            .listSync(recursive: true)
            .whereType<Directory>()
            .firstWhere((Directory d) => d.path.endsWith('/versions'));
        await Process.run('chmod', <String>['555', '${versionsDir.path}/0']);
        await Process.run('chmod', <String>['555', versionsDir.path]);

        await expectLater(
          service.deleteArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'locked.txt',
          ),
          throwsA(isA<FileSystemException>()),
        );
      },
    );

    test(
      'FirestoreSessionService coerces non-native app: and user: state while preserving native DateTime and Uint8List',
      () async {
        final _SpyFirestoreClient client = _SpyFirestoreClient();
        final FirestoreSessionService service = FirestoreSessionService(
          client: client,
        );
        final DateTime now = DateTime.utc(2026, 12, 15, 10, 0, 0);
        final Uint8List rawBytes = Uint8List.fromList(<int>[1, 2, 3, 4]);

        final Session created = await service.createSession(
          appName: 'app',
          userId: 'user',
          sessionId: 's1',
          state: <String, Object?>{
            'app:enum': _TestColor.red,
            'app:uri': Uri.parse('https://example.com/a'),
            'app:model': _CustomModel('alpha', <List<int>>[
              <int>[1, 2],
            ]),
            'app:num_map': <Object?, Object?>{1: 'one', _TestColor.blue: 'two'},
            'app:native_dt': now,
            'app:native_bytes': rawBytes,
            'user:bytes_list': <Uint8List>[rawBytes],
            'user:set': <String>{'x'},
          },
        );

        expect(created.state['app:enum'], 'red');
        expect(created.state['app:uri'], 'https://example.com/a');
        expect(created.state['app:model'], <String, Object?>{
          'label': 'alpha',
          'tags': <List<int>>[
            <int>[1, 2],
          ],
        });
        expect(created.state['app:num_map'], <String, Object?>{
          '1': 'one',
          'blue': 'two',
        });
        expect(created.state['app:native_dt'], now);
        expect(created.state['app:native_bytes'], rawBytes);
        expect(created.state['user:bytes_list'], <Uint8List>[rawBytes]);
        expect(created.state['user:set'], <String>['x']);

        final Session? fetched = await service.getSession(
          appName: 'app',
          userId: 'user',
          sessionId: 's1',
        );
        expect(fetched, isNotNull);
        expect(fetched!.state['app:enum'], 'red');
        expect(fetched.state['app:num_map'], <String, Object?>{
          '1': 'one',
          'blue': 'two',
        });
        expect(fetched.state['app:native_dt'], now);
        expect(fetched.state['app:native_bytes'], rawBytes);

        await service.appendEvent(
          session: fetched,
          event: Event(
            invocationId: 'inv1',
            author: 'agent',
            actions: EventActions(
              stateDelta: <String, Object?>{
                'user:enum': _TestColor.blue,
                'app:nested_map': <Object?, Object?>{42: 'answer'},
              },
            ),
          ),
        );
        final Session? updated = await service.getSession(
          appName: 'app',
          userId: 'user',
          sessionId: 's1',
        );
        expect(updated!.state['user:enum'], 'blue');
        expect(updated.state['app:nested_map'], <String, Object?>{
          '42': 'answer',
        });
      },
    );

    test(
      'MySQL/MariaDB exact collation resolution and DDL generation',
      () {
        expect(
          mysqlExactCollationForVersion(serverVersion: '10.11.6-MariaDB'),
          'utf8mb4_nopad_bin',
        );
        expect(
          mysqlExactCollationForVersion(
            serverVersion: '5.5.5-10.6.12-MariaDB',
          ),
          'utf8mb4_nopad_bin',
        );
        expect(
          mysqlExactCollationForVersion(isMariaDb: true, serverVersion: '8.0.36'),
          'utf8mb4_nopad_bin',
        );
        expect(
          mysqlExactCollationForVersion(serverVersion: '8.0.17'),
          'utf8mb4_0900_bin',
        );
        expect(
          mysqlExactCollationForVersion(serverVersion: '8.4.0'),
          'utf8mb4_0900_bin',
        );
        expect(
          mysqlExactCollationForVersion(serverVersion: '8.0.16'),
          'utf8mb4_bin',
        );
        expect(
          mysqlExactCollationForVersion(serverVersion: '5.7.44'),
          'utf8mb4_bin',
        );
        expect(mysqlExactCollationForVersion(), 'utf8mb4_bin');

        final List<String> statements = buildMysqlCreateTableStatements(
          'utf8mb4_0900_bin',
        );
        expect(statements, hasLength(4));
        for (final String ddl in statements) {
          expect(
            ddl,
            contains('VARCHAR(191) CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_bin'),
          );
        }
        expect(statements[3], contains('invocation_id VARCHAR(191) NOT NULL'));
        expect(
          () => buildMysqlCreateTableStatements('utf8mb4_general_ci'),
          throwsArgumentError,
        );
      },
    );

    test(
      'VertexAiRagMemoryService preserves distinct events sharing a timestamp across overlapping chunks',
      () async {
        final VertexAiRagMemoryService service = VertexAiRagMemoryService(
          ragCorpus: 'projects/p/locations/l/ragCorpora/c',
          ragClient: _FakeRagClient(),
        );

        final SearchMemoryResponse response = await service.searchMemory(
          appName: 'app',
          userId: 'user',
          query: 'capital Paris concise',
        );
        final List<String?> texts = response.memories
            .map((MemoryEntry e) => e.content.parts.first.text)
            .toList();
        expect(texts, <String?>[
          'What is the capital?',
          'Paris',
          'Be concise.',
        ]);
      },
    );

    test(
      'InMemoryMemoryService applies rewind deltas in addEventsToMemory and preserves invocation anchors',
      () async {
        final InMemoryMemoryService service = InMemoryMemoryService();
        final Session session = Session(
          id: 's1',
          appName: 'app',
          userId: 'user',
          events: <Event>[
            Event(
              id: 'e1',
              invocationId: 'inv1',
              author: 'user',
              content: Content.userText('alpha fact'),
            ),
            Event(
              id: 'e2_empty',
              invocationId: 'inv2',
              author: 'model',
            ),
            Event(
              id: 'e2_payload',
              invocationId: 'inv2',
              author: 'model',
              content: Content.modelText('beta secret'),
            ),
            Event(
              id: 'e3',
              invocationId: 'inv3',
              author: 'model',
              content: Content.modelText('gamma secret'),
            ),
          ],
        );

        await service.addSessionToMemory(session);
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'beta',
          )).memories,
          hasLength(1),
        );

        await service.addEventsToMemory(
          appName: 'app',
          userId: 'user',
          sessionId: 's1',
          events: <Event>[
            Event(
              id: 'rewind1',
              invocationId: 'inv4',
              author: 'user',
              actions: EventActions(rewindBeforeInvocationId: 'inv2'),
            ),
          ],
        );

        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'alpha',
          )).memories,
          hasLength(1),
        );
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'beta',
          )).memories,
          isEmpty,
        );
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'gamma',
          )).memories,
          isEmpty,
        );
      },
    );

    test(
      'InMemoryMemoryService.deleteMemory retains invocation anchor for subsequent rewind deltas',
      () async {
        final InMemoryMemoryService service = InMemoryMemoryService();
        await service.addEventsToMemory(
          appName: 'app',
          userId: 'user',
          sessionId: 's1',
          events: <Event>[
            Event(
              id: 'e1',
              invocationId: 'inv1',
              author: 'user',
              content: Content.userText('keepone'),
            ),
            Event(
              id: 'e2_first',
              invocationId: 'inv2',
              author: 'user',
              content: Content.userText('firstword'),
            ),
            Event(
              id: 'e2_second',
              invocationId: 'inv2',
              author: 'model',
              content: Content.modelText('secondword'),
            ),
          ],
        );

        await service.deleteMemory(
          appName: 'app',
          userId: 'user',
          memoryId: 'e2_first',
        );
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'firstword',
          )).memories,
          isEmpty,
        );
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'secondword',
          )).memories,
          hasLength(1),
        );

        // Re-adding deleted event stays suppressed.
        await service.addEventsToMemory(
          appName: 'app',
          userId: 'user',
          sessionId: 's1',
          events: <Event>[
            Event(
              id: 'e2_first',
              invocationId: 'inv2',
              author: 'user',
              content: Content.userText('firstword'),
            ),
          ],
        );
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'firstword',
          )).memories,
          isEmpty,
        );

        // Rewind to inv2 still removes e2_second because anchor remained.
        await service.addEventsToMemory(
          appName: 'app',
          userId: 'user',
          sessionId: 's1',
          events: <Event>[
            Event(
              id: 'rewind',
              invocationId: 'inv3',
              author: 'user',
              actions: EventActions(rewindBeforeInvocationId: 'inv2'),
            ),
          ],
        );
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'secondword',
          )).memories,
          isEmpty,
        );
        expect(
          (await service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'keepone',
          )).memories,
          hasLength(1),
        );
      },
    );

    test(
      'FirestoreMemoryService.searchMemory issues one array_contains_any query bounded to 30 keywords and 1499 chars, and propagates query errors',
      () async {
        final _SpyFirestoreClient client = _SpyFirestoreClient();
        final FirestoreMemoryService service = FirestoreMemoryService(
          client: client,
        );

        final List<String> manyWords = List<String>.generate(
          40,
          (int i) => 'kw${String.fromCharCode(97 + (i ~/ 26))}${String.fromCharCode(97 + (i % 26))}',
        );
        await service.addEventsToMemory(
          appName: 'app',
          userId: 'user',
          events: <Event>[
            Event(
              id: 'm1',
              invocationId: 'inv1',
              author: 'user',
              content: Content.userText(manyWords.join(' ')),
            ),
          ],
        );

        final String overLimitToken = 'x' * 1500;
        final String maxToken = 'y' * 1499;
        final String query =
            'the $overLimitToken $maxToken ${manyWords.join(' ')} ${manyWords.first}';

        final SearchMemoryResponse res = await service.searchMemory(
          appName: 'app',
          userId: 'user',
          query: query,
        );
        expect(res.memories, hasLength(1));
        expect(client.recordedQueries, hasLength(1));
        final List<FirestoreFieldFilter> filters = client.recordedQueries.single.$2;
        final FirestoreFieldFilter kwFilter = filters.firstWhere(
          (FirestoreFieldFilter f) => f.field == 'keywords',
        );
        expect(kwFilter.operator, FirestoreFilterOperator.arrayContainsAny);
        final List<String> sentKeywords = (kwFilter.value as List).cast<String>();
        expect(sentKeywords, hasLength(30));
        expect(sentKeywords.first, maxToken);
        expect(sentKeywords, isNot(contains(overLimitToken)));
        expect(sentKeywords, contains(manyWords[28]));
        expect(sentKeywords, isNot(contains(manyWords[29])));

        // Query containing only >1499 char token issues zero queries.
        client.recordedQueries.clear();
        final SearchMemoryResponse emptyRes = await service.searchMemory(
          appName: 'app',
          userId: 'user',
          query: overLimitToken,
        );
        expect(emptyRes.memories, isEmpty);
        expect(client.recordedQueries, isEmpty);

        // Query error propagates instead of being swallowed.
        client.queryError = StateError('firestore unavailable');
        await expectLater(
          service.searchMemory(
            appName: 'app',
            userId: 'user',
            query: 'hello',
          ),
          throwsStateError,
        );
      },
    );
  });
}

class _FakeRagClient implements VertexAiRagClient {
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
    return VertexAiRagRetrievalResponse(
      contexts: <VertexAiRagContext>[
        VertexAiRagContext(
          sourceDisplayName: 'app.user.s1',
          text:
              '{"author": "user", "timestamp": 100.0, "text": "What is the capital?"}\n'
              '{"author": "model", "timestamp": 100.0, "text": "Paris"}',
        ),
        VertexAiRagContext(
          sourceDisplayName: 'app.user.s1',
          text:
              '{"author": "user", "timestamp": 100.0, "text": "What is the capital?"}\n'
              '{"author": "user", "timestamp": 100.0, "text": "Be concise."}',
        ),
      ],
    );
  }
}
