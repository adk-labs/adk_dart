import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adk_dart/adk_core.dart' as core;
import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('GeminiWebSocketLiveSession & Gemini.connect', () {
    test('buildEndpoint builds geminiApi and vertexAi WebSocket URIs', () {
      final Uri geminiDefault = GeminiWebSocketLiveSession.buildEndpoint(
        apiBackend: GoogleLLMVariant.geminiApi,
        apiKey: 'secret-key',
      );
      expect(geminiDefault.scheme, 'wss');
      expect(geminiDefault.host, 'generativelanguage.googleapis.com');
      expect(
        geminiDefault.path,
        '/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent',
      );
      expect(geminiDefault.queryParameters['key'], 'secret-key');

      final Uri geminiCustom = GeminiWebSocketLiveSession.buildEndpoint(
        apiBackend: GoogleLLMVariant.geminiApi,
        apiKey: 'secret-key',
        apiVersion: 'v1alpha',
        baseUrl: 'http://127.0.0.1:8080',
      );
      expect(geminiCustom.scheme, 'ws');
      expect(geminiCustom.host, '127.0.0.1');
      expect(geminiCustom.port, 8080);
      expect(
        geminiCustom.path,
        '/ws/google.ai.generativelanguage.v1alpha.GenerativeService.BidiGenerateContent',
      );

      final Uri vertexUri = GeminiWebSocketLiveSession.buildEndpoint(
        apiBackend: GoogleLLMVariant.vertexAi,
        location: 'europe-west4',
      );
      expect(vertexUri.scheme, 'wss');
      expect(vertexUri.host, 'europe-west4-aiplatform.googleapis.com');
      expect(
        vertexUri.path,
        '/ws/google.cloud.aiplatform.v1beta1.LlmBidiService/BidiGenerateContent',
      );
    });

    test('buildSetupPayload formats model, config, and tools', () {
      final LlmRequest req = LlmRequest(
        model: 'gemini-2.5-flash-native-audio-preview-09-2025',
        config: GenerateContentConfig(
          temperature: 0.4,
          maxOutputTokens: 256,
          systemInstruction: 'Stay concise.',
          tools: <ToolDeclaration>[
            ToolDeclaration(
              functionDeclarations: <FunctionDeclaration>[
                FunctionDeclaration(
                  name: 'get_time',
                  description: 'Get current time',
                  parameters: <String, Object?>{'type': 'object'},
                ),
              ],
            ),
          ],
        ),
        liveConnectConfig: LiveConnectConfig(
          responseModalities: const <String>['AUDIO'],
          systemInstruction: Content(
            role: 'system',
            parts: <Part>[Part.text('Stay concise.')],
          ),
          tools: <ToolDeclaration>[
            ToolDeclaration(
              functionDeclarations: <FunctionDeclaration>[
                FunctionDeclaration(
                  name: 'get_time',
                  description: 'Get current time',
                  parameters: <String, Object?>{'type': 'object'},
                ),
              ],
            ),
          ],
        ),
      );

      final Map<String, Object?> geminiSetup =
          GeminiWebSocketLiveSession.buildSetupPayload(
            req,
            apiBackend: GoogleLLMVariant.geminiApi,
          );
      final Map<String, Object?> setupMap =
          geminiSetup['setup'] as Map<String, Object?>;
      expect(
        setupMap['model'],
        'models/gemini-2.5-flash-native-audio-preview-09-2025',
      );
      expect(
        (setupMap['generationConfig'] as Map<String, Object?>)['temperature'],
        0.4,
      );
      expect(
        (setupMap['generationConfig']
            as Map<String, Object?>)['responseModalities'],
        const <String>['AUDIO'],
      );
      expect((setupMap['tools'] as List).length, 1);

      final Map<String, Object?> vertexSetup =
          GeminiWebSocketLiveSession.buildSetupPayload(
            req,
            apiBackend: GoogleLLMVariant.vertexAi,
            project: 'my-proj',
            location: 'us-central1',
          );
      expect(
        (vertexSetup['setup'] as Map<String, Object?>)['model'],
        'projects/my-proj/locations/us-central1/publishers/google/models/gemini-2.5-flash-native-audio-preview-09-2025',
      );
    });

    test('loopback WebSocket BidiGenerateContent end-to-end with Gemini.connect', () async {
      final List<Map<String, Object?>> serverReceivedFrames =
          <Map<String, Object?>>[];
      final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));

      server.listen((HttpRequest req) async {
        final WebSocket socket = await WebSocketTransformer.upgrade(req);
        socket.listen((Object? raw) {
          final Map<String, Object?> frame =
              (jsonDecode(raw as String) as Map).cast<String, Object?>();
          serverReceivedFrames.add(frame);

          if (frame.containsKey('setup')) {
            socket.add(
              jsonEncode(<String, Object?>{
                'setupComplete': <String, Object?>{'sessionId': 'ws-sess-42'},
              }),
            );
          } else if (frame.containsKey('clientContent')) {
            socket.add(
              jsonEncode(<String, Object?>{
                'usageMetadata': <String, Object?>{
                  'promptTokenCount': 5,
                  'candidatesTokenCount': 7,
                  'totalTokenCount': 12,
                },
                'toolCall': <String, Object?>{
                  'functionCalls': <Map<String, Object?>>[
                    <String, Object?>{
                      'id': 'call-1',
                      'name': 'ping',
                      'args': <String, Object?>{'target': 'loopback'},
                    },
                  ],
                },
              }),
            );
          } else if (frame.containsKey('toolResponse')) {
            socket.add(
              jsonEncode(<String, Object?>{
                'serverContent': <String, Object?>{
                  'modelTurn': <String, Object?>{
                    'role': 'model',
                    'parts': <Map<String, Object?>>[
                      <String, Object?>{'text': 'Pong from live server.'},
                    ],
                  },
                  'outputTranscription': <String, Object?>{
                    'text': 'Pong from live server.',
                    'finished': true,
                  },
                  'turnComplete': true,
                },
              }),
            );
          }
        });
      });

      final Gemini gemini = Gemini(
        model: 'gemini-3-flash-preview',
        baseUrl: 'http://127.0.0.1:${server.port}',
        apiBackendOverride: GoogleLLMVariant.geminiApi,
        environment: const <String, String>{'GEMINI_API_KEY': 'test-key'},
      );

      final BaseLlmConnection conn = gemini.connect(
        LlmRequest(
          model: 'gemini-3-flash-preview',
          liveConnectConfig: LiveConnectConfig(
            responseModalities: const <String>['TEXT'],
          ),
        ),
      );
      final List<LlmResponse> received = <LlmResponse>[];
      final StreamSubscription<LlmResponse> sub = conn.receive().listen(
        received.add,
      );

      await conn.sendContent(Content.userText('ping'));
      await conn.sendRealtime(
        RealtimeBlob(
          mimeType: 'audio/pcm',
          data: Uint8List.fromList(<int>[1, 2, 3, 4]),
        ),
      );
      await conn.sendContent(
        Content(
          role: 'user',
          parts: <Part>[
            Part.fromFunctionResponse(
              name: 'ping',
              id: 'call-1',
              response: <String, dynamic>{'ok': true},
            ),
          ],
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 250));
      await sub.cancel();
      await conn.close();

      expect(serverReceivedFrames.any((f) => f.containsKey('setup')), isTrue);
      expect(
        serverReceivedFrames.any((f) => f.containsKey('clientContent')),
        isTrue,
      );
      expect(
        serverReceivedFrames.any((f) => f.containsKey('realtimeInput')),
        isTrue,
      );
      expect(
        serverReceivedFrames.any((f) => f.containsKey('toolResponse')),
        isTrue,
      );

      expect(
        received.any((r) => r.liveSessionId == 'ws-sess-42'),
        isTrue,
      );
      expect(
        received.any(
          (r) =>
              r.content?.parts.any((p) => p.functionCall?.name == 'ping') ==
              true,
        ),
        isTrue,
      );
      expect(received.any((r) => r.turnComplete == true), isTrue);
      expect(
        received.any(
          (r) =>
              r.content?.parts.any(
                (p) => p.text == 'Pong from live server.',
              ) ??
              false,
        ),
        isTrue,
      );
    });
  });

  group('HttpAgentEngineSandboxClient & AgentEngineSandboxCodeExecutor', () {
    test('lifecycle LROs, 404 handling, and executeCode REST round-trip', () async {
      int enginePolls = 0;
      int sandboxPolls = 0;
      final MockClient mockHttp = MockClient((http.Request request) async {
        final String path = request.url.path;
        expect(request.headers['Authorization'], 'Bearer test-oauth-token');

        if (request.method == 'POST' &&
            path == '/v1beta1/projects/p1/locations/us-central1/reasoningEngines') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'name':
                  'projects/p1/locations/us-central1/operations/op-engine-1',
              'done': false,
            }),
            200,
          );
        }

        if (request.method == 'GET' &&
            path ==
                '/v1beta1/projects/p1/locations/us-central1/operations/op-engine-1') {
          enginePolls += 1;
          return http.Response(
            jsonEncode(<String, Object?>{
              'name': path.substring('/v1beta1/'.length),
              'done': true,
              'response': <String, Object?>{
                'name':
                    'projects/p1/locations/us-central1/reasoningEngines/9001',
              },
            }),
            200,
          );
        }

        if (request.method == 'POST' &&
            path ==
                '/v1beta1/projects/p1/locations/us-central1/reasoningEngines/9001/sandboxEnvironments') {
          return http.Response(
            jsonEncode(<String, Object?>{
              'name':
                  'projects/p1/locations/us-central1/operations/op-sandbox-1',
              'done': false,
            }),
            200,
          );
        }

        if (request.method == 'GET' &&
            path ==
                '/v1beta1/projects/p1/locations/us-central1/operations/op-sandbox-1') {
          sandboxPolls += 1;
          return http.Response(
            jsonEncode(<String, Object?>{
              'name': path.substring('/v1beta1/'.length),
              'done': true,
              'response': <String, Object?>{
                'name':
                    'projects/p1/locations/us-central1/reasoningEngines/9001/sandboxEnvironments/77',
              },
            }),
            200,
          );
        }

        if (request.method == 'GET' &&
            path ==
                '/v1beta1/projects/p1/locations/us-central1/reasoningEngines/9001/sandboxEnvironments/404') {
          return http.Response('not found', 404);
        }

        if (request.method == 'GET' &&
            path ==
                '/v1beta1/projects/p1/locations/us-central1/reasoningEngines/9001/sandboxEnvironments/77') {
          return http.Response(
            jsonEncode(<String, Object?>{'state': 'STATE_RUNNING'}),
            200,
          );
        }

        if (request.method == 'POST' &&
            path ==
                '/v1beta1/projects/p1/locations/us-central1/reasoningEngines/9001/sandboxEnvironments/77:executeCode') {
          final Map<String, Object?> reqBody =
              (jsonDecode(request.body) as Map).cast<String, Object?>();
          final List<Object?> inputs = reqBody['inputs'] as List<Object?>;
          final Map<String, Object?> firstInput =
              (inputs.first as Map).cast<String, Object?>();
          final Map<String, Object?> decodedInput =
              (jsonDecode(
                    utf8.decode(base64Decode(firstInput['data'] as String)),
                  )
                  as Map)
                  .cast<String, Object?>();
          expect(decodedInput['code'], 'print(42)');

          return http.Response(
            jsonEncode(<String, Object?>{
              'outputs': <Map<String, Object?>>[
                <String, Object?>{
                  'mimeType': 'application/json',
                  'data': base64Encode(
                    utf8.encode(
                      jsonEncode(<String, Object?>{
                        'msg_out': '42\n',
                        'msg_err': '',
                      }),
                    ),
                  ),
                },
                <String, Object?>{
                  'mimeType': 'text/plain',
                  'data': base64Encode(utf8.encode('artifact-body')),
                  'metadata': <String, Object?>{
                    'attributes': <String, Object?>{'file_name': 'out.txt'},
                  },
                },
              ],
            }),
            200,
          );
        }

        return http.Response('unexpected: ${request.method} $path', 500);
      });

      final HttpAgentEngineSandboxClient client = HttpAgentEngineSandboxClient(
        accessToken: 'test-oauth-token',
        httpClient: mockHttp,
        lroPollInterval: Duration.zero,
      );

      await expectLater(
        client.getSandboxState(
          sandboxResourceName:
              'projects/p1/locations/us-central1/reasoningEngines/9001/sandboxEnvironments/404',
        ),
        throwsA(isA<AgentEngineSandboxNotFoundException>()),
      );

      final AgentEngineSandboxCodeExecutor executor =
          AgentEngineSandboxCodeExecutor(
            httpClient: mockHttp,
            accessToken: 'test-oauth-token',
            environment: const <String, String>{
              'GOOGLE_CLOUD_PROJECT': 'p1',
              'GOOGLE_CLOUD_LOCATION': 'us-central1',
            },
          );

      final InvocationContext ctx = InvocationContext(
        sessionService: InMemorySessionService(),
        invocationId: 'inv-1',
        agent: Agent(name: 'coder'),
        session: Session(id: 's1', appName: 'app', userId: 'u1'),
      );

      final CodeExecutionResult result = await executor.executeCode(
        ctx,
        CodeExecutionInput(code: 'print(42)'),
      );

      expect(enginePolls, 1);
      expect(sandboxPolls, 1);
      expect(result.stdout, '42\n');
      expect(result.stderr, '');
      expect(result.outputFiles.length, 1);
      expect(result.outputFiles.single.name, 'out.txt');
      expect(
        utf8.decode(result.outputFiles.single.content as List<int>),
        'artifact-body',
      );
      expect(
        ctx.session.state['sandbox_name'],
        'projects/p1/locations/us-central1/reasoningEngines/9001/sandboxEnvironments/77',
      );
      client.close();
      final HttpAgentEngineSandboxClient ownedClient =
          HttpAgentEngineSandboxClient(accessToken: 't');
      ownedClient.close();
    });

    test('adk_core exports Live WebSocket types, toolCallCancellation, close-during-setup, and v1alpha selection', () async {
      // 1. adk_core export verification
      expect(core.GeminiWebSocketLiveSession, equals(GeminiWebSocketLiveSession));
      expect(core.GeminiWebSocketChannel, equals(GeminiWebSocketChannel));

      // 2. toolCallCancellation parsing and GeminiLlmConnection emission
      final GeminiLiveSessionMessage? cancelMsg =
          GeminiWebSocketLiveSession.parseServerMessage(<String, Object?>{
            'toolCallCancellation': <String, Object?>{
              'ids': <String>['call-1', 'call-2'],
            },
          });
      expect(cancelMsg, isNotNull);
      expect(cancelMsg!.toolCallCancellation?.ids, <String>['call-1', 'call-2']);

      // 3. close() while setupComplete is pending fails fast
      final StreamController<Object?> neverCompletesStream =
          StreamController<Object?>();
      final GeminiWebSocketLiveSession pendingSession =
          GeminiWebSocketLiveSession(
            endpoint: Uri.parse('ws://127.0.0.1:1/ws'),
            initialRequest: LlmRequest(model: 'gemini-3-flash-preview'),
            webSocketConnector: (Uri uri, {Map<String, String>? headers}) async {
              return _FakeWsChannel(neverCompletesStream.stream);
            },
          );
      final Future<void> sendExpectation = expectLater(
        pendingSession.sendContent(
          turns: <Content>[Content.userText('hi')],
          turnComplete: true,
        ),
        throwsStateError,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await pendingSession.close();
      await sendExpectation;
      await neverCompletesStream.close();

      // 4. v1alpha auto-selection for alpha Live features
      Uri? capturedUri;
      final Gemini alphaGemini = Gemini(
        model: 'gemini-3-flash-preview',
        apiBackendOverride: GoogleLLMVariant.geminiApi,
        environment: const <String, String>{'GEMINI_API_KEY': 'k'},
        liveWebSocketConnector: (Uri uri, {Map<String, String>? headers}) async {
          capturedUri = uri;
          throw StateError('stop after capture');
        },
      );
      final BaseLlmConnection alphaConn = alphaGemini.connect(
        LlmRequest(
          model: 'gemini-3-flash-preview',
          liveConnectConfig: LiveConnectConfig(enableAffectiveDialog: true),
        ),
      );
      await expectLater(
        alphaConn.sendContent(Content.userText('hi')),
        throwsStateError,
      );
      expect(capturedUri?.path, contains('v1alpha'));
      await alphaConn.close();
    });
  });
}

class _FakeWsChannel implements GeminiWebSocketChannel {
  _FakeWsChannel(this.stream);

  @override
  final Stream<Object?> stream;

  @override
  void sendText(String text) {}

  @override
  Future<void> close([int? code, String? reason]) async {}
}
