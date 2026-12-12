import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _EmptyTool extends BaseTool {
  _EmptyTool() : super(name: 'ping', description: 'Ping');

  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(name: name, description: description);
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    return 'pong';
  }
}

class _ToolsetAuthFake extends BaseToolset {
  _ToolsetAuthFake(this._authConfig);

  final AuthConfig _authConfig;
  bool? hadCredentialOnGetTools;

  @override
  AuthConfig? getAuthConfig() => _authConfig;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    hadCredentialOnGetTools =
        readonlyContext?.getCredential(_authConfig.credentialKey) != null;
    if (hadCredentialOnGetTools != true) {
      return const <BaseTool>[];
    }
    return <BaseTool>[
      FunctionTool(
        name: 'secret_tool',
        description: 'Requires toolset auth',
        func: ({String value = 'ok'}) => <String, Object?>{'value': value},
        requireConfirmation: true,
      ),
    ];
  }
}

class _EchoModel extends BaseLlm {
  _EchoModel(this.replyText) : super(model: 'echo');

  final List<LlmRequest> requests = <LlmRequest>[];
  final String replyText;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    requests.add(request);
    yield LlmResponse(content: Content.modelText(replyText));
  }
}

void main() {
  group('Dec 12 Unit 2: Flows includeContents=none peer event skipping', () {
    test(
      'skips non-relayable peer events and anchors at earlier relayable turn',
      () {
        final List<Event> events = <Event>[
          Event(
            invocationId: 'inv1',
            author: 'user',
            content: Content.userText('original question'),
          ),
          Event(
            invocationId: 'inv1',
            author: 'peer_agent',
            // Thought-only event is non-relayable when includeThoughts=false.
            content: Content(
              role: 'model',
              parts: <Part>[Part.text('internal thinking', thought: true)],
            ),
          ),
          Event(
            invocationId: 'inv1',
            author: 'peer_agent',
            // Whitespace-only event is also non-relayable.
            content: Content.modelText('   '),
          ),
        ];

        final List<Content> result = getCurrentTurnContents(
          currentBranch: null,
          events: events,
          agentName: 'target_agent',
          includeThoughtsFromOtherAgents: false,
        );
        expect(result, isNotEmpty);
        expect(
          result.first.parts.map((Part p) => p.text ?? '').join(),
          contains('original question'),
        );
      },
    );
  });

  group('Dec 12 Unit 2: Toolset credentials resolved before resume', () {
    test(
      'AuthLlmRequestProcessor populates credentialByKey before canonicalTools on resume',
      () async {
        final AuthConfig authConfig = AuthConfig(
          authScheme: 'apiKey',
          credentialKey: 'my_toolset_cred',
        );
        final _ToolsetAuthFake toolset = _ToolsetAuthFake(authConfig);
        final LlmAgent agent = LlmAgent(
          name: 'agent',
          model: _EchoModel('resumed'),
          tools: <Object>[toolset],
        );
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          state: <String, Object?>{
            'temp:my_toolset_cred': <String, Object?>{
              'authType': 'apiKey',
              'apiKey': 'secret-123',
            },
          },
        );
        session.events.addAll(<Event>[
          Event(
            invocationId: 'inv1',
            author: 'agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  id: 'fc_1',
                  name: 'secret_tool',
                  args: <String, Object?>{'value': 'hi'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv1',
            author: 'agent',
            longRunningToolIds: <String>{'auth_fc_1'},
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  id: 'auth_fc_1',
                  name: requestEucFunctionCallName,
                  args: AuthToolArguments(
                    functionCallId: 'fc_1',
                    authConfig: authConfig,
                  ).toJson(),
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv1',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  id: 'auth_fc_1',
                  name: requestEucFunctionCallName,
                  response: <String, Object?>{
                    'authScheme': 'apiKey',
                    'exchangedAuthCredential': <String, Object?>{
                      'authType': 'apiKey',
                      'apiKey': 'secret-123',
                    },
                    'credentialKey': 'my_toolset_cred',
                  },
                ),
              ],
            ),
          ),
        ]);

        final InvocationContext context = InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv1',
          agent: agent,
          session: session,
        );
        final AuthLlmRequestProcessor processor = AuthLlmRequestProcessor();
        final List<Event> out = await processor
            .runAsync(context, LlmRequest())
            .toList();

        expect(toolset.hadCredentialOnGetTools, isTrue);
        expect(context.credentialByKey['my_toolset_cred'], isNotNull);
        expect(out, isNotEmpty);
      },
    );

    test(
      'RequestConfirmationLlmRequestProcessor includes missing toolset hint on unregistered tool error',
      () async {
        final AuthConfig authConfig = AuthConfig(
          authScheme: 'apiKey',
          credentialKey: 'missing_key',
        );
        final _ToolsetAuthFake toolset = _ToolsetAuthFake(authConfig);
        final LlmAgent agent = LlmAgent(
          name: 'agent',
          model: _EchoModel('ok'),
          tools: <Object>[toolset],
        );
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's_conf',
        );
        session.events.addAll(<Event>[
          Event(
            invocationId: 'inv1',
            author: 'agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  id: 'fc_orig',
                  name: 'secret_tool',
                  args: <String, Object?>{'value': 'x'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv1',
            author: 'agent',
            longRunningToolIds: <String>{'conf_1'},
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  id: 'conf_1',
                  name: requestConfirmationFunctionCallName,
                  args: <String, Object?>{
                    'originalFunctionCall': <String, Object?>{
                      'id': 'fc_orig',
                      'name': 'secret_tool',
                      'args': <String, Object?>{'value': 'x'},
                    },
                    'toolConfirmation': <String, Object?>{
                      'hint': 'confirm',
                    },
                  },
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv1',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  id: 'conf_1',
                  name: requestConfirmationFunctionCallName,
                  response: <String, Object?>{'confirmed': true},
                ),
              ],
            ),
          ),
        ]);

        final InvocationContext context = InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv1',
          agent: agent,
          session: session,
        );
        final RequestConfirmationLlmRequestProcessor processor =
            RequestConfirmationLlmRequestProcessor();

        await expectLater(
          () => processor.runAsync(context, LlmRequest()).drain(),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '${e.message}',
              'message',
              allOf(
                contains("Tool 'secret_tool' is not registered."),
                contains('Toolsets with no credential'),
                contains('_ToolsetAuthFake'),
              ),
            ),
          ),
        );
      },
    );
  });

  group('Dec 12 Unit 2: MCP credentialKey, outputSchema cap, adkToMcpToolType', () {
    test('adkToMcpToolType emits object inputSchema for parameterless tools', () {
      final Map<String, Object?> mcpTool = adkToMcpToolType(_EmptyTool());
      expect(mcpTool['name'], 'ping');
      expect(
        mcpTool['inputSchema'],
        <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{},
        },
      );
    });

    test(
      'McpTool drops oversized outputSchema by default and honors includeOutputSchema overrides',
      () {
        resetWarnedOutputSchemaDropsForTesting();
        final String largeDesc = 'x' * (17 * 1024);
        final McpBaseTool rawTool = McpBaseTool(
          name: 'big_out',
          description: 'Big output tool',
          inputSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{},
          },
          outputSchema: <String, Object?>{
            'type': 'object',
            'description': largeDesc,
            'properties': <String, Object?>{},
          },
        );
        final SseServerParams conn = SseServerParams(url: 'http://localhost:8080');

        final McpTool defaultTool = McpTool(
          mcpTool: rawTool,
          connectionParams: conn,
          sessionManager: McpSessionManager.instance,
          credentialKey: 'custom_cred_key',
          authConfig: AuthConfig(authScheme: 'apiKey'),
        );
        expect(defaultTool.authConfig?.credentialKey, 'custom_cred_key');
        final FunctionDeclaration defaultDecl = defaultTool.getDeclaration()!;
        expect(defaultDecl.parameters.containsKey('x-response-json-schema'), isFalse);

        final McpTool forcedInclude = McpTool(
          mcpTool: rawTool,
          connectionParams: conn,
          sessionManager: McpSessionManager.instance,
          includeOutputSchema: true,
        );
        expect(
          forcedInclude.getDeclaration()!.parameters['x-response-json-schema'],
          isNotNull,
        );

        final McpTool forcedExclude = McpTool(
          mcpTool: McpBaseTool(
            name: 'small_out',
            description: 'Small output tool',
            inputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{},
            },
            outputSchema: <String, Object?>{
              'type': 'object',
              'properties': <String, Object?>{'ok': <String, Object?>{'type': 'boolean'}},
            },
          ),
          connectionParams: conn,
          sessionManager: McpSessionManager.instance,
          includeOutputSchema: false,
        );
        expect(
          forcedExclude.getDeclaration()!.parameters.containsKey('x-response-json-schema'),
          isFalse,
        );
      },
    );
  });

  group('Dec 12 Unit 2: RestApiTool media type normalization and charset', () {
    test(
      'normalizes parameterized json and text/plain charset media types',
      () async {
        Map<String, Object?>? capturedJsonParams;
        final RestApiTool jsonTool = RestApiTool(
          name: 'post_json',
          description: 'post json',
          endpoint: OperationEndpoint(
            baseUrl: 'https://example.com',
            path: '/items',
            method: 'POST',
          ),
          operation: <String, Object?>{
            'requestBody': <String, Object?>{
              'content': <String, Object?>{
                'APPLICATION/JSON; charset=utf-8': <String, Object?>{
                  'schema': <String, Object?>{
                    'type': 'object',
                    'properties': <String, Object?>{
                      'name': <String, Object?>{'type': 'string'},
                    },
                  },
                },
              },
            },
          },
          requestExecutor: ({required Map<String, Object?> requestParams}) async {
            capturedJsonParams = requestParams;
            return RestApiResponse(
              statusCode: 200,
              jsonData: <String, Object?>{'ok': true},
            );
          },
        );

        await jsonTool.run(
          args: <String, dynamic>{'name': 'adk'},
          toolContext: Context(
            InvocationContext(
              sessionService: InMemorySessionService(),
              invocationId: 'inv',
              agent: LlmAgent(name: 'a'),
              session: Session(id: 's', appName: 'app', userId: 'u'),
            ),
          ),
        );
        expect(capturedJsonParams!['json'], <String, Object?>{'name': 'adk'});
        expect(
          (capturedJsonParams!['headers'] as Map<String, Object?>)['Content-Type'],
          'APPLICATION/JSON; charset=utf-8',
        );

        Map<String, Object?>? capturedTextParams;
        final RestApiTool textTool = RestApiTool(
          name: 'post_text',
          description: 'post text',
          endpoint: OperationEndpoint(
            baseUrl: 'https://example.com',
            path: '/text',
            method: 'POST',
          ),
          operation: <String, Object?>{
            'requestBody': <String, Object?>{
              'content': <String, Object?>{
                'text/plain; charset=utf-8': <String, Object?>{
                  'schema': <String, Object?>{},
                },
              },
            },
          },
          requestExecutor: ({required Map<String, Object?> requestParams}) async {
            capturedTextParams = requestParams;
            return RestApiResponse(statusCode: 200, text: 'ok');
          },
        );

        await textTool.run(
          args: <String, dynamic>{'body': 'hello 안녕'},
          toolContext: Context(
            InvocationContext(
              sessionService: InMemorySessionService(),
              invocationId: 'inv',
              agent: LlmAgent(name: 'a'),
              session: Session(id: 's', appName: 'app', userId: 'u'),
            ),
          ),
        );
        expect(capturedTextParams!['content'], utf8.encode('hello 안녕'));
      },
    );
  });
}
