import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('Wave C1 cloud REST wiring', () {
    test('ScenarioGenerator.generateScenariosAsync calls Vertex REST and throws on HTTP error', () async {
      final MockClient okClient = MockClient((http.Request req) async {
        expect(req.url.path, contains(':generateContent'));
        expect(req.headers['authorization'], 'Bearer sg-tok');
        return http.Response(
          jsonEncode(<String, Object?>{
            'candidates': <Object?>[
              <String, Object?>{
                'content': <String, Object?>{
                  'parts': <Object?>[
                    <String, Object?>{
                      'text': jsonEncode(<Object?>[
                        <String, Object?>{
                          'starting_prompt': 'Refund order #42',
                          'conversation_plan': 'Verify refund policy flow',
                        },
                      ]),
                    },
                  ],
                },
              },
            ],
          }),
          200,
        );
      });

      final ScenarioGenerator okGen = ScenarioGenerator(
        projectId: 'p1',
        location: 'us-central1',
        httpClient: okClient,
        accessTokenProvider: () async => 'sg-tok',
      );
      final List<ConversationScenario> scenarios = await okGen
          .generateScenariosAsync(
            LlmAgent(name: 'support_agent'),
            ConversationGenerationConfig(count: 1),
          );
      expect(scenarios, hasLength(1));
      expect(scenarios.single.startingPrompt, 'Refund order #42');

      final MockClient errClient = MockClient(
        (http.Request _) async => http.Response('err', 503),
      );
      final ScenarioGenerator errGen = ScenarioGenerator(
        projectId: 'p1',
        location: 'us-central1',
        httpClient: errClient,
      );
      await expectLater(
        () => errGen.generateScenariosAsync(
          LlmAgent(name: 'support_agent'),
          ConversationGenerationConfig(count: 1),
        ),
        throwsStateError,
      );
    });

    test('GcsEvalSetsManager and GcsEvalSetResultsManager wire HttpGcsStorageStore when httpClient is passed', () async {
      final Map<String, String> blobs = <String, String>{};
      final MockClient mock = MockClient((http.Request req) async {
        if (req.method == 'GET' && req.url.path == '/storage/v1/b/b1') {
          return http.Response('{}', 200);
        }
        if (req.method == 'POST' &&
            req.url.path == '/upload/storage/v1/b/b1/o') {
          blobs[req.url.queryParameters['name']!] = utf8.decode(req.bodyBytes);
          return http.Response('{}', 200);
        }
        if (req.method == 'GET' &&
            req.url.path.startsWith('/storage/v1/b/b1/o/') &&
            req.url.queryParameters['alt'] == null) {
          final String name = Uri.decodeComponent(
            req.url.path.split('/o/').last,
          );
          return blobs.containsKey(name)
              ? http.Response('{}', 200)
              : http.Response('', 404);
        }
        if (req.method == 'GET' &&
            req.url.queryParameters['alt'] == 'media') {
          final String name = Uri.decodeComponent(
            req.url.path.split('/o/').last,
          );
          return blobs.containsKey(name)
              ? http.Response(blobs[name]!, 200)
              : http.Response('', 404);
        }
        return http.Response('{"items":[]}', 200);
      });

      final GcsEvalSetsManager sets = GcsEvalSetsManager(
        bucketName: 'b1',
        httpClient: mock,
      );
      await sets.createEvalSet('app', 'es_1');
      final EvalSet? loaded = await sets.getEvalSet('app', 'es_1');
      expect(loaded?.evalSetId, 'es_1');

      final GcsEvalSetResultsManager results = GcsEvalSetResultsManager(
        bucketName: 'b1',
        httpClient: mock,
      );
      expect(await results.listEvalSetResults('app'), isEmpty);
    });

    test('CloudTtsLlm defaults to HttpCloudTtsClient when httpClient is provided', () async {
      final MockClient mock = MockClient(
        (http.Request _) async => http.Response(
          jsonEncode(<String, Object?>{
            'audioContent': base64Encode(<int>[9, 8, 7]),
          }),
          200,
        ),
      );
      final CloudTtsLlm tts = CloudTtsLlm(
        httpClient: mock,
        accessTokenProvider: () async => 'tts-tok',
      );
      expect(tts.ttsClient, isA<HttpCloudTtsClient>());
      final List<LlmResponse> out = await tts
          .generateContent(LlmRequest(contents: <Content>[Content.userText('hi')]))
          .toList();
      expect(out.single.content?.parts.single.inlineData?.data, <int>[9, 8, 7]);
    });

    test('VertexAiEvalFacade routes to performVertexAiEvalRest when httpClient is supplied', () async {
      final MockClient mock = MockClient(
        (http.Request req) async {
          expect(req.url.path, contains(':evaluateInstances'));
          return http.Response(
            jsonEncode(<String, Object?>{'score': 0.88}),
            200,
          );
        },
      );
      final VertexAiEvalFacade facade = VertexAiEvalFacade(
        threshold: 0.5,
        metricName: 'coherence',
        project: 'p1',
        location: 'us-central1',
        httpClient: mock,
      );
      final EvaluationResult result = await facade.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'q'},
              ],
            },
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': 'a'},
              ],
            },
          ),
        ],
      );
      expect(result.overallScore, closeTo(0.88, 1e-6));
    });

    test('VertexAiRagMemoryService uses global defaultClientFactory when project and location are resolved', () async {
      bool called = false;
      VertexAiRagMemoryService.defaultClientFactory =
          ({String? project, String? location, HttpOptions? httpOptions}) {
            called = true;
            expect(project, 'p1');
            expect(location, 'us-central1');
            return InMemoryVertexAiRagClient();
          };
      addTearDown(() => VertexAiRagMemoryService.defaultClientFactory = null);

      final VertexAiRagMemoryService svc = VertexAiRagMemoryService(
        ragCorpus: 'projects/p1/locations/us-central1/ragCorpora/c1',
        environment: const <String, String>{},
      );
      await svc.searchMemory(appName: 'app', userId: 'u1', query: 'hello');
      expect(called, isTrue);
    });
  });
}
