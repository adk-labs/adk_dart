import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _Flaky400Then429SessionClient implements VertexAiSessionApiClient {
  int appendCalls = 0;

  @override
  Future<void> appendEvent({
    required String reasoningEngineId,
    required String sessionId,
    required String author,
    required String invocationId,
    required double timestamp,
    required Map<String, Object?> config,
  }) async {
    appendCalls += 1;
    if (appendCalls == 1) {
      throw const HttpException('Vertex Session API call failed (400): bad');
    }
    if (appendCalls == 2) {
      throw const HttpException('Vertex Session API call failed (429): slow');
    }
  }

  @override
  Future<Map<String, Object?>?> createSession({
    required String reasoningEngineId,
    required String userId,
    required Map<String, Object?> config,
  }) async => <String, Object?>{'name': 'sessions/s1', 'user_id': userId};

  @override
  Future<void> deleteSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {}

  @override
  Future<Map<String, Object?>?> getSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async => <String, Object?>{'name': 'sessions/$sessionId', 'user_id': 'u1'};

  @override
  Stream<Map<String, Object?>> listEvents({
    required String reasoningEngineId,
    required String sessionId,
    double? afterTimestamp,
  }) async* {}

  @override
  Stream<Map<String, Object?>> listSessions({
    required String reasoningEngineId,
    String? userId,
  }) async* {}
}

class _FailingListRagClient extends InMemoryVertexAiRagClient {
  @override
  Future<VertexAiRagListFilesResponse> listFiles({
    required String corpusName,
    int pageSize = 100,
    String? pageToken,
  }) async {
    throw StateError('listFiles unavailable');
  }
}

void main() {
  group('Wave B1 Vertex AI & persistence parity', () {
    test(
      'VertexAiSessionHttpApiClient flattens createSession/appendEvent payloads, uses :appendEvent, and polls LROs',
      () async {
        final List<(String, String, Map<String, Object?>?)> calls =
            <(String, String, Map<String, Object?>?)>[];
        int pollCount = 0;
        final MockClient mock = MockClient((http.Request req) async {
          final Map<String, Object?>? body = req.body.isEmpty
              ? null
              : (jsonDecode(req.body) as Map).cast<String, Object?>();
          calls.add((req.method, req.url.path, body));
          if (req.method == 'POST' && req.url.path.endsWith('/sessions')) {
            return http.Response(
              jsonEncode(<String, Object?>{
                'name': 'projects/p1/locations/us-central1/operations/op-1',
                'done': false,
              }),
              200,
            );
          }
          if (req.method == 'GET' && req.url.path.endsWith('/operations/op-1')) {
            pollCount += 1;
            return http.Response(
              jsonEncode(<String, Object?>{
                'name': 'projects/p1/locations/us-central1/operations/op-1',
                'done': true,
                'response': <String, Object?>{
                  'name':
                      'projects/p1/locations/us-central1/reasoningEngines/123/sessions/s1',
                  'user_id': 'u1',
                },
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        });

        final VertexAiSessionHttpApiClient client =
            VertexAiSessionHttpApiClient(
              project: 'p1',
              location: 'us-central1',
              httpClient: mock,
              accessTokenProvider: () async => 'tok',
            );
        final Map<String, Object?>? created = await client.createSession(
          reasoningEngineId: '123',
          userId: 'u1',
          config: <String, Object?>{
            'session_state': <String, Object?>{'k': 'v'},
          },
        );
        expect(pollCount, 1);
        expect(created?['name'], endsWith('/sessions/s1'));
        expect(calls.first.$3?['session_state'], <String, Object?>{'k': 'v'});
        expect(calls.first.$3?.containsKey('config'), isFalse);

        await client.appendEvent(
          reasoningEngineId: '123',
          sessionId: 's1',
          author: 'user',
          invocationId: 'inv-1',
          timestamp: 100.0,
          config: <String, Object?>{
            'content': <String, Object?>{'role': 'user', 'parts': <Object>[]},
          },
        );
        expect(
          calls.last.$2,
          '/v1beta1/projects/p1/locations/us-central1/reasoningEngines/123/sessions/s1:appendEvent',
        );
        expect(calls.last.$3?.containsKey('content'), isTrue);
        expect(calls.last.$3?.containsKey('config'), isFalse);
      },
    );

    test(
      'VertexAiSessionService retries 429 independently after 400 raw_event fallback',
      () async {
        vertexAiAppendRetryDelayForTest = Duration.zero;
        addTearDown(() => vertexAiAppendRetryDelayForTest = null);
        final _Flaky400Then429SessionClient api =
            _Flaky400Then429SessionClient();
        final VertexAiSessionService service = VertexAiSessionService(
          agentEngineId: '123',
          clientFactory: ({String? project, String? location, String? apiKey}) =>
              api,
        );
        final Session s = Session(
          id: 's1',
          appName: '123',
          userId: 'u1',
          lastUpdateTime: 1,
        );
        await service.appendEvent(
          session: s,
          event: Event(
            invocationId: 'inv-1',
            author: 'user',
            content: Content.userText('hi'),
          ),
        );
        expect(api.appendCalls, 3);
      },
    );

    test(
      'VertexAiMemoryBankHttpApiClient.ingestEvents hits memories:ingestEvents and preserves event_id/event_time',
      () async {
        String? capturedPath;
        Map<String, Object?>? capturedBody;
        final MockClient mock = MockClient((http.Request req) async {
          capturedPath = req.url.path;
          capturedBody = (jsonDecode(req.body) as Map).cast<String, Object?>();
          return http.Response('{}', 200);
        });

        final VertexAiMemoryBankHttpApiClient client =
            VertexAiMemoryBankHttpApiClient(
              project: 'p1',
              location: 'us-central1',
              httpClient: mock,
              accessTokenProvider: () async => 'tok',
            );
        await client.ingestEvents(
          agentEngineId: '456',
          appName: 'app',
          userId: 'u1',
          events: <Map<String, Object?>>[
            <String, Object?>{
              'event_id': 'e1',
              'event_time': '2026-01-01T00:00:00.000Z',
              'content': <String, Object?>{
                'role': 'user',
                'parts': <Map<String, Object?>>[
                  <String, Object?>{'text': 'hello'},
                ],
              },
            },
          ],
          config: <String, Object?>{
            'stream_id': 'st-1',
            'force_flush': true,
          },
        );
        expect(
          capturedPath,
          '/v1beta1/projects/p1/locations/us-central1/reasoningEngines/456/memories:ingestEvents',
        );
        expect(capturedBody?['stream_id'], 'st-1');
        expect(capturedBody?['config'], <String, Object?>{'force_flush': true});
        final List<Object?> sentEvents =
            (capturedBody?['direct_contents_source'] as Map)['events']
                as List<Object?>;
        final Map<String, Object?> first =
            (sentEvents.first! as Map).cast<String, Object?>();
        expect(first['event_id'], 'e1');
        expect(first['event_time'], '2026-01-01T00:00:00.000Z');
      },
    );

    test(
      'VertexAiRagMemoryService falls back to unscoped retrieval when listFiles fails',
      () async {
        final _FailingListRagClient rag = _FailingListRagClient();
        final VertexAiRagMemoryService service = VertexAiRagMemoryService(
          ragCorpus: 'projects/p1/locations/us-central1/ragCorpora/c1',
          ragClient: rag,
        );
        final Session s = Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            Event(
              invocationId: 'inv-1',
              author: 'user',
              timestamp: 10,
              content: Content.userText('alpha beta'),
            ),
          ],
        );
        await service.addSessionToMemory(s);
        final SearchMemoryResponse res = await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'alpha',
        );
        expect(res.memories, hasLength(1));
      },
    );

    test(
      'parseVertexAiExampleSearchResponse handles canonical storedContentsExample schema',
      () {
        final List<VertexAiExampleSearchResult> parsed =
            parseVertexAiExampleSearchResponse(<String, Object?>{
              'results': <Object?>[
                <String, Object?>{
                  'similarityScore': 0.91,
                  'example': <String, Object?>{
                    'storedContentsExample': <String, Object?>{
                      'searchKey': 'check weather',
                      'contentsExample': <String, Object?>{
                        'expectedContents': <Object?>[
                          <String, Object?>{
                            'content': <String, Object?>{
                              'role': 'model',
                              'parts': <Object?>[
                                <String, Object?>{
                                  'functionCall': <String, Object?>{
                                    'name': 'get_weather',
                                    'args': <String, Object?>{'city': 'Seoul'},
                                  },
                                },
                              ],
                            },
                          },
                        ],
                      },
                    },
                  },
                },
              ],
            });
        expect(parsed, hasLength(1));
        expect(parsed.single.searchKey, 'check weather');
        expect(
          parsed.single.expectedOutput.single.parts.single.functionCall?.name,
          'get_weather',
        );
      },
    );

    test(
      'isRewindTombstone requires displayName == null and migrateFromSqlalchemyPickle requires opt-in',
      () async {
        expect(
          isRewindTombstone(
            Part.fromInlineData(
              mimeType: 'application/octet-stream',
              data: const <int>[],
            ),
          ),
          isTrue,
        );
        expect(
          isRewindTombstone(
            Part(
              inlineData: InlineData(
                mimeType: 'application/octet-stream',
                data: const <int>[],
                displayName: 'real_empty_file.bin',
              ),
            ),
          ),
          isFalse,
        );
        await expectLater(
          () => migrateFromSqlalchemyPickle(
            'sqlite:///:memory:',
            'sqlite:///:memory:',
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'GcsArtifactService uploads atomically via multipart and skips N+1 GETs when list includes metadata',
      () async {
        final List<GcsArtifactHttpRequest> requests = <GcsArtifactHttpRequest>[];
        bool saved = false;
        final GcsArtifactService service = GcsArtifactService(
          'bucket-b1',
          mode: GcsArtifactMode.live,
          authHeadersProvider: () async => <String, String>{
            'authorization': 'Bearer tok',
          },
          httpRequestProvider: (GcsArtifactHttpRequest req) async {
            requests.add(req);
            if (req.method == 'POST' &&
                req.uri.queryParameters['uploadType'] == 'multipart') {
              saved = true;
              return GcsArtifactHttpResponse(
                statusCode: 200,
                bodyBytes: utf8.encode('{}'),
              );
            }
            if (req.method == 'GET' &&
                req.uri.path == '/storage/v1/b/bucket-b1/o') {
              if (req.uri.queryParameters['prefix'] == 'app/u1/s1/note.txt/') {
                return GcsArtifactHttpResponse(
                  statusCode: 200,
                  bodyBytes: utf8.encode(
                    saved
                        ? jsonEncode(<String, Object?>{
                            'items': <Object?>[
                              <String, Object?>{
                                'name': 'app/u1/s1/note.txt/0',
                                'contentType': 'text/plain',
                                'timeCreated': '2026-01-01T00:00:00Z',
                                'metadata': <String, Object?>{
                                  'adkIsText': 'true',
                                },
                              },
                            ],
                          })
                        : '{}',
                  ),
                );
              }
            }
            throw StateError('Unexpected request: ${req.method} ${req.uri}');
          },
        );
        final int version = await service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'note.txt',
          artifact: Part.text('hello'),
        );
        expect(version, 0);
        expect(
          requests.where((GcsArtifactHttpRequest r) => r.method == 'POST').single.uri.queryParameters['uploadType'],
          'multipart',
        );
        expect(
          requests.where((GcsArtifactHttpRequest r) => r.method == 'PATCH'),
          isEmpty,
        );

        requests.clear();
        final List<ArtifactVersion> versions = await service.listArtifactVersions(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'note.txt',
        );
        expect(versions, hasLength(1));
        expect(versions.single.mimeType, 'text/plain');
        expect(requests, hasLength(1)); // Single LIST call, zero N+1 GETs!
      },
    );
  });
}
