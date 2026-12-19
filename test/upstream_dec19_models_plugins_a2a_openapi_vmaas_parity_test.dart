import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _FakeModelForReflect extends BaseLlm {
  _FakeModelForReflect({required this.responses}) : super(model: 'fake-model');

  final List<LlmResponse> responses;
  int callIndex = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {
    if (callIndex < responses.length) {
      yield responses[callIndex++];
    }
  }
}

class _CountingPauseClient implements AgentEngineEnvironmentClient {
  String state = AgentEngineEnvironment.sandboxStateRunning;
  int pauseCalls = 0;
  int resumeCalls = 0;
  int executeCalls = 0;
  Completer<void>? executeGate;
  Completer<void>? executeStarted;

  @override
  Future<String> createSandbox({
    required String agentEngineResourceName,
    String? sandboxConfig,
    Duration? ttl,
  }) async => '$agentEngineResourceName/sandboxEnvironments/sb-1';

  @override
  Future<void> deleteSandbox(String sandboxResourceName) async {}

  @override
  Future<EnvironmentExecutionResult> execute({
    required String sandboxResourceName,
    required String command,
    String? workingDir,
    Duration? timeout,
    Map<String, String>? envVars,
  }) async {
    executeCalls += 1;
    executeStarted?.complete();
    if (state == 'STATE_PAUSED') {
      throw const AgentEngineSandboxApiException(
        code: 400,
        status: 'FAILED_PRECONDITION',
        message: 'Sandbox is paused',
      );
    }
    if (executeGate != null) {
      await executeGate!.future;
    }
    return const EnvironmentExecutionResult(exitCode: 0, stdout: 'ok');
  }

  @override
  Future<String> getSandboxState(String sandboxResourceName) async => state;

  @override
  Future<void> pauseSandbox(String sandboxResourceName) async {
    pauseCalls += 1;
    state = 'STATE_PAUSED';
  }

  @override
  Future<Uint8List> readFile({
    required String sandboxResourceName,
    required String path,
  }) async => Uint8List(0);

  @override
  Future<void> resumeSandbox(String sandboxResourceName) async {
    resumeCalls += 1;
    state = AgentEngineEnvironment.sandboxStateRunning;
  }

  @override
  Future<void> waitUntilRunning(String sandboxResourceName) async {
    state = AgentEngineEnvironment.sandboxStateRunning;
  }

  @override
  Future<void> writeFile({
    required String sandboxResourceName,
    required String path,
    required List<int> bytes,
  }) async {}
}

void main() {
  group('Dec 19 Unit 1 parity (Models, Plugins, A2A, OpenAPI, VMaaS)', () {
    test('ApigeeLlm maps reasoning and cached tokens preserving 0', () {
      final LlmResponse response = ApigeeLlm.parseChatCompletionsResponse(
        <String, Object?>{
          'model': 'gpt-4o',
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'content': 'hello',
              },
            },
          ],
          'usage': <String, Object?>{
            'prompt_tokens': 10,
            'completion_tokens': 5,
            'total_tokens': 15,
            'completion_tokens_details': <String, Object?>{
              'reasoning_tokens': 0,
            },
            'prompt_tokens_details': <String, Object?>{
              'cached_tokens': 4,
            },
          },
        },
      );
      final Map<String, Object?> usage =
          response.usageMetadata! as Map<String, Object?>;
      expect(usage['thoughts_token_count'], 0);
      expect(usage['cached_content_token_count'], 4);
    });

    test('LiteLlm allows http PDF file_uri for openai and rejects azure PDF / openai docx', () {
      final Map<String, Object?> explicitPdf = LiteLlm.buildPayload(
        LlmRequest(
          model: 'openai/gpt-4o',
          contents: <Content>[
            Content(
              role: 'user',
              parts: <Part>[
                Part.fromFileData(
                  fileUri: 'https://example.com/doc.pdf',
                  mimeType: 'application/pdf',
                ),
              ],
            ),
          ],
        ),
        stream: false,
      );
      final List<Object?> msgs1 = explicitPdf['messages'] as List<Object?>;
      final List<Object?> parts1 =
          (msgs1.first as Map)['content'] as List<Object?>;
      expect(parts1.single, <String, Object?>{
        'type': 'file',
        'file': <String, Object?>{
          'file_id': 'https://example.com/doc.pdf',
          'format': 'application/pdf',
        },
      });

      final Map<String, Object?> inferredPdf = LiteLlm.buildPayload(
        LlmRequest(
          model: 'openai/gpt-4o',
          contents: <Content>[
            Content(
              role: 'user',
              parts: <Part>[
                Part.fromFileData(fileUri: 'https://example.com/report.pdf'),
              ],
            ),
          ],
        ),
        stream: false,
      );
      final List<Object?> parts2 =
          ((inferredPdf['messages'] as List).first as Map)['content']
              as List<Object?>;
      expect((parts2.single as Map)['type'], 'file');

      expect(
        () => LiteLlm.buildPayload(
          LlmRequest(
            model: 'azure/gpt-4o',
            contents: <Content>[
              Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFileData(
                    fileUri: 'https://example.com/doc.pdf',
                    mimeType: 'application/pdf',
                  ),
                ],
              ),
            ],
          ),
          stream: false,
        ),
        throwsArgumentError,
      );

      expect(
        () => LiteLlm.buildPayload(
          LlmRequest(
            model: 'openai/gpt-4o',
            contents: <Content>[
              Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFileData(
                    fileUri: 'https://example.com/doc.docx',
                  ),
                ],
              ),
            ],
          ),
          stream: false,
        ),
        throwsArgumentError,
      );
    });

    test('ReflectAndRetryModelPlugin ignores partial streamed responses', () async {
      final ReflectAndRetryModelPlugin plugin = ReflectAndRetryModelPlugin(
        maxRetries: 2,
      );
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final CallbackContext cbCtx = CallbackContext(
        InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv-1',
          agent: LlmAgent(
            name: 'root',
            model: _FakeModelForReflect(responses: const <LlmResponse>[]),
          ),
          session: session,
        ),
      );

      final LlmResponse? partialRes = await plugin.afterModelCallback(
        callbackContext: cbCtx,
        llmResponse: LlmResponse(
          partial: true,
          errorCode: 'MALFORMED_FUNCTION_CALL',
          finishReason: 'MALFORMED_FUNCTION_CALL',
        ),
      );
      expect(partialRes, isNull);

      final LlmResponse? finalRes = await plugin.afterModelCallback(
        callbackContext: cbCtx,
        llmResponse: LlmResponse(
          partial: false,
          errorCode: 'MALFORMED_FUNCTION_CALL',
          finishReason: 'MALFORMED_FUNCTION_CALL',
        ),
      );
      expect(finalRes, isNotNull);
      final FunctionCall fc = finalRes!.content!.parts.first.functionCall!;
      expect(fc.name, handleModelErrorToolName);
      expect(fc.args['retry_count'], 1);
    });

    test('RemoteA2aAgent shares resolution across clones and resets on cleanup', () async {
      int cardFetches = 0;
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        if (req.uri.path == '/.well-known/agent-card.json') {
          cardFetches += 1;
          req.response
            ..headers.contentType = ContentType.json
            ..write(
              jsonEncode(<String, Object?>{
                'name': 'remote',
                'description': 'Remote test agent',
                'url': 'http://127.0.0.1:${server.port}',
                'version': '1.0.0',
                'capabilities': <String, Object?>{'streaming': false},
                'defaultInputModes': <String>['text'],
                'defaultOutputModes': <String>['text'],
                'skills': <Object?>[],
              }),
            );
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final RemoteA2aAgent base = RemoteA2aAgent(
        name: 'remote_a2a',
        agentCard: 'http://127.0.0.1:${server.port}/.well-known/agent-card.json',
      );
      final RemoteA2aAgent clone1 = base.clone();
      final RemoteA2aAgent clone2 = base.clone();
      expect(clone1.isResolved, isFalse);
      expect(clone2.isResolved, isFalse);

      // Verify cleanup on base resets shared resolution without throwing.
      await base.cleanup();
      expect(base.isResolved, isFalse);
      expect(clone1.isResolved, isFalse);
      expect(cardFetches, 0);
    });

    test('OpenAPI server URL substitutes variable defaults and warns cleanly on unfilled', () {
      final List<String> warnings = <String>[];
      openapiServerWarningSinkForTesting = warnings.add;
      addTearDown(() => openapiServerWarningSinkForTesting = null);

      final OpenApiSpecParser parser = OpenApiSpecParser();
      final List<ParsedOperation> ops = parser.parse(<String, Object?>{
        'openapi': '3.0.3',
        'info': <String, Object?>{'title': 'Demo', 'version': '1.0.0'},
        'servers': <Object?>[
          <String, Object?>{
            'url': 'https://{region}.example.com/{stage}',
            'variables': <String, Object?>{
              'region': <String, Object?>{'default': 'us'},
              'stage': <String, Object?>{'default': ''},
            },
          },
        ],
        'paths': <String, Object?>{
          '/items': <String, Object?>{
            'get': <String, Object?>{
              'operationId': 'listItems',
              'responses': <String, Object?>{
                '200': <String, Object?>{'description': 'ok'},
              },
            },
          },
        },
      });
      expect(ops.single.endpoint.baseUrl, 'https://us.example.com/');
      expect(warnings, isEmpty);

      final List<ParsedOperation> unfilled = parser.parse(<String, Object?>{
        'openapi': '3.0.3',
        'info': <String, Object?>{'title': 'Demo', 'version': '1.0.0'},
        'servers': <Object?>[
          <String, Object?>{
            'url': 'https://{re\ngion}.example.com',
            'variables': <String, Object?>{},
          },
        ],
        'paths': <String, Object?>{
          '/items': <String, Object?>{
            'get': <String, Object?>{
              'operationId': 'listItems',
              'responses': <String, Object?>{
                '200': <String, Object?>{'description': 'ok'},
              },
            },
          },
        },
      });
      expect(unfilled.single.endpoint.baseUrl, 'https://{re\ngion}.example.com');
      expect(warnings, hasLength(1));
      expect(warnings.single, isNot(contains('\n')));
      expect(warnings.single, contains('no server variable defines it'));
    });

    test('AgentEngineEnvironment supports pause(), resume on execute(), and idlePauseSeconds', () async {
      expect(
        () => AgentEngineEnvironment(
          projectId: 'p1',
          idlePauseSeconds: -1,
        ),
        throwsArgumentError,
      );
      expect(
        () => AgentEngineEnvironment(
          projectId: 'p1',
          idlePauseSeconds: double.nan,
        ),
        throwsArgumentError,
      );

      final _CountingPauseClient client = _CountingPauseClient();
      final AgentEngineEnvironment env = AgentEngineEnvironment(
        agentEngineResourceName: 'projects/p/locations/l/reasoningEngines/e1',
        client: client,
        idlePauseSeconds: 0.05,
      );
      await expectLater(env.pause(), throwsStateError);

      await env.initialize();
      expect(await env.pause(), isTrue);
      expect(env.isInitialized, isTrue);
      expect(client.pauseCalls, 1);
      expect(await env.pause(), isFalse);
      expect(client.pauseCalls, 1);

      // Next execute resumes paused sandbox.
      final EnvironmentExecutionResult res = await env.execute('echo hi');
      expect(res.exitCode, 0);
      expect(client.resumeCalls, 1);

      // Wait for opt-in idle pause to fire.
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(client.pauseCalls, 2);
      expect(env.isInitialized, isTrue);

      await env.close();
    });
  });
}
