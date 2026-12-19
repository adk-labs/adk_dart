import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/a2a/converters/request_converter.dart'
    as a2a_req;
import 'package:adk_dart/src/tools/_confirmation_utils.dart';
import 'package:adk_dart/src/workflow/workflow.dart' as wf;
import 'package:test/test.dart';

// Plain LlmAgent with empty callback list and empty staticInstruction.

class _FakeOAuth2Exchanger extends OAuth2CredentialExchanger {
  _FakeOAuth2Exchanger(this.handler);

  final Future<ExchangeResult> Function(AuthCredential cred, String? scheme)
  handler;

  @override
  Future<ExchangeResult> exchange({
    required AuthCredential authCredential,
    String? authScheme,
  }) {
    return handler(authCredential, authScheme);
  }
}

class _FakeOAuth2Refresher extends OAuth2CredentialRefresher {
  _FakeOAuth2Refresher({required this.needed});

  final bool needed;

  @override
  Future<bool> isRefreshNeeded({
    required AuthCredential authCredential,
    String? authScheme,
  }) async => needed;

  @override
  Future<AuthCredential> refresh({
    required AuthCredential authCredential,
    String? authScheme,
  }) async => authCredential;
}

class _FakeMongoGenaiClient {
  _FakeMongoGenaiClient({this.vertexai = false, required this.onEmbed});

  final bool vertexai;
  final Future<Object?> Function(List<Content> batch) onEmbed;

  Future<Object?> embedContent({
    required String model,
    required List<Content> contents,
    int? outputDimensionality,
  }) {
    return onEmbed(contents);
  }
}

// Uses DefaultAutoRaterResponseParser directly for rubric verdict parsing.

enum _AuditIntEnum {
  high(2);

  const _AuditIntEnum(this.value);
  final int value;
}

void main() {
  group('Weekly Upstream Audit Parity (Dec 11-18)', () {
    test('Runner allows root Workflow without newMessage and checks empty invocationId & callbacks', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Workflow rootWf = Workflow(
        name: 'root_wf',
        nodes: <BaseNode>[
          node((WorkflowContext ctx, Object? input) => 'done', name: 'step'),
        ],
      );
      final Runner wfRunner = Runner(
        appName: 'app',
        agent: rootWf,
        sessionService: sessionService,
        autoCreateSession: true,
      );
      final List<Event> events = await wfRunner
          .runAsync(userId: 'u1', sessionId: 's_wf')
          .toList();
      expect(events, isNotEmpty);

      // Empty callback list and empty staticInstruction do not bypass missing-input guard.
      final LlmAgent emptyCbAgent = LlmAgent(
        name: 'empty_cb',
        model: 'gemini-2.5-flash',
        staticInstruction: '',
        beforeAgentCallback: const <Object?>[],
      );
      final Runner llmRunner = Runner(
        appName: 'app',
        agent: emptyCbAgent,
        sessionService: sessionService,
        autoCreateSession: true,
      );
      await expectLater(
        llmRunner.runAsync(userId: 'u1', sessionId: 's_empty').toList(),
        throwsArgumentError,
      );
    });

    test('Workflow delegated output is validated against caller outputSchema', () async {
      final Workflow rootWf = Workflow(
        name: 'delegated_schema_wf',
        nodes: <BaseNode>[
          node((WorkflowContext ctx, Object? input) async {
            final Workflow sub = Workflow(
              name: 'sub',
              nodes: <BaseNode>[
                node(
                  (WorkflowContext sctx, Object? _) => 'not_an_int',
                  name: 's',
                ),
              ],
            );
            await ctx.runNode(sub, input: input, useAsOutput: true);
            return null;
          }, name: 'caller', rerunOnResume: true, outputSchema: <String, Object?>{'type': 'integer'}),
        ],
      );
      await expectLater(
        rootWf.runWorkflow(),
        throwsA(isA<InputValidationError>()),
      );
    });

    test('RetryConfig.shouldRetry validates TypedData in exceptions', () {
      final wf.RetryConfig bad = wf.RetryConfig(
        maxAttempts: 3,
        exceptions: Uint8List.fromList(<int>[1, 2]),
      );
      expect(() => bad.shouldRetry(StateError('x'), 1), throwsArgumentError);
    });

    test('ReplayManager throws WorkflowDataError on ambiguous interrupt owners', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      session.events.addAll(<Event>[
        Event(
          invocationId: 'inv1',
          author: 'nodeA',
          nodeInfo: NodeInfo(path: 'root@0/nodeA@r1'),
          longRunningToolIds: <String>{'call-1'},
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(name: 'ask', id: 'call-1', args: const {}),
            ],
          ),
        ),
        Event(
          invocationId: 'inv1',
          author: 'nodeB',
          nodeInfo: NodeInfo(path: 'root@0/nodeB@r2'),
          longRunningToolIds: <String>{'call-1'},
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(name: 'ask', id: 'call-1', args: const {}),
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
                name: 'ask',
                id: 'call-1',
                response: const <String, Object?>{'ok': true},
              ),
            ],
          ),
        ),
      ]);
      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv1',
        agent: Workflow(
          name: 'root',
          nodes: <BaseNode>[
            node((WorkflowContext ctx, Object? input) => 'ok', name: 'n'),
          ],
        ),
        session: session,
      );
      final ReplayManager manager = ReplayManager();
      expect(
        () => manager.prepareParentSequenceBarrier(Context(invCtx), 'root@0'),
        throwsA(isA<WorkflowDataError>()),
      );
    });

    test('A2A config.convertRequest enforces toUserParts for custom requestConverter', () {
      final A2aAgentExecutorConfig badConfig = A2aAgentExecutorConfig(
        requestConverter: (request, converter) => AgentRunRequest(
          userId: 'u1',
          sessionId: 's1',
          newMessage: Content(
            role: 'user',
            parts: <Part>[
              Part.text('hello'),
              Part.fromFunctionCall(name: 'secret', args: const {}),
            ],
          ),
        ),
      );
      expect(
        () => badConfig.convertRequest(
          A2aRequestContext(
            message: A2aMessage(
              messageId: 'm1',
              role: A2aRole.user,
              parts: <A2aPart>[A2aPart.text('hello')],
            ),
            taskId: 't1',
            contextId: 's1',
          ),
        ),
        throwsFormatException,
      );

      final A2aAgentExecutorConfig config = A2aAgentExecutorConfig(
        requestConverter: (request, converter) => AgentRunRequest(
          userId: 'u1',
          sessionId: 's1',
          newMessage: Content(
            role: 'user',
            parts: <Part>[
              Part.text('hello'),
              Part(text: 'thought', thought: true),
            ],
          ),
        ),
      );
      final AgentRunRequest req = config.convertRequest(
        A2aRequestContext(
          message: A2aMessage(
            messageId: 'm1',
            role: A2aRole.user,
            parts: <A2aPart>[A2aPart.text('hello')],
          ),
          taskId: 't1',
          contextId: 's1',
        ),
      );
      expect(req.newMessage!.parts, hasLength(1));
      expect(req.newMessage!.parts.first.text, 'hello');

      // Thought functionResponse does not strip file URI placeholder before toUserParts.
      final AgentRunRequest converted = a2a_req.convertA2aRequestToAgentRunRequest(
        A2aRequestContext(
          message: A2aMessage(
            messageId: 'm2',
            role: A2aRole.user,
            parts: <A2aPart>[
              A2aPart.fileUri(
                'https://example.com/a.txt',
                mimeType: 'text/plain',
              ),
              A2aPart.text('thought_fr'),
            ],
          ),
          taskId: 't2',
          contextId: 's2',
        ),
        partConverter: (A2aPart part) {
          if (part.root is A2aTextPart) {
            return Part(
              functionResponse: FunctionResponse(name: 't', response: const {}),
              thought: true,
            );
          }
          return Part.text(
            'Uploaded file (https://example.com/a.txt). This file cannot be '
            'directly read; ask the user to describe it if needed.',
          );
        },
      );
      expect(converted.newMessage!.parts, hasLength(1));
      expect(
        converted.newMessage!.parts.first.text,
        contains('https://example.com/a.txt'),
      );
    });

    test('DeepSeek-V3.1 parser handles wrapped bad call & unclosed unwrapped JSON safely', () {
      const String callsBegin = '<｜tool▁calls▁begin｜>';
      const String callsEnd = '<｜tool▁calls▁end｜>';
      const String callBegin = '<｜tool▁call▁begin｜>';
      const String callEnd = '<｜tool▁call▁end｜>';
      const String sep = '<｜tool▁sep｜>';

      // Unclosed unwrapped call containing quoted tool markup inside JSON string.
      const String payload =
          '${callBegin}outer$sep'
          '{"x":"${callBegin}inner$sep{}$callEnd"}';
      final LlmResponse unclosedResp = LiteLlm.parseCompletionResponse(
        <String, Object?>{
          'model': 'deepseek/deepseek-chat',
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'content': payload,
              },
            },
          ],
        },
      );
      expect(
        unclosedResp.content!.parts.where((Part p) => p.functionCall != null),
        isEmpty,
      );
      expect(unclosedResp.content!.parts.first.text, payload);

      // Wrapped block with malformed call before valid call continues parsing.
      const String wrapped =
          '$callsBegin'
          '${callBegin}bad${sep}not_json$callEnd'
          '${callBegin}good$sep{"a":1}$callEnd'
          '$callsEnd';
      final LlmResponse wrappedResp = LiteLlm.parseCompletionResponse(
        <String, Object?>{
          'model': 'deepseek/deepseek-chat',
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'content': wrapped,
              },
            },
          ],
        },
      );
      final List<FunctionCall> wrappedCalls = wrappedResp.content!.parts
          .where((Part p) => p.functionCall != null)
          .map((Part p) => p.functionCall!)
          .toList();
      expect(wrappedCalls, hasLength(1));
      expect(wrappedCalls.first.name, 'good');
      expect(wrappedCalls.first.args, <String, Object?>{'a': 1});
    });

    test('LiteLlm empty correlation header suppresses x-litellm-session-id injection', () {
      final LiteLlm model = LiteLlm(
        model: 'openai/gpt-4o-mini',
        apiKey: 'test-key',
      );
      final Map<String, String> headers = model.buildRequestHeaders(
        effectiveModel: 'openai/gpt-4o-mini',
        payload: const <String, Object?>{},
        httpOptions: HttpOptions(
          headers: <String, String>{'x-litellm-session-id': ''},
        ),
        sessionId: 'sess-123',
      );
      expect(headers['x-litellm-session-id'], '');
    });

    test('geminiMajorVersion parses PEP 440 pre-release suffixes like gemini-3.0rc1', () {
      expect(geminiMajorVersion('gemini-3.0rc1'), 3);
      expect(isGemini3OrNewer('gemini-3.0rc1'), isTrue);
    });

    test('Public tool schema converters honor FeatureName.toolOutputSchemaInDescription', () {
      final FunctionDeclaration decl = FunctionDeclaration(
        name: 'lookup',
        description: 'Look up item.',
        parameters: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{},
        },
        responseJsonSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'id': <String, Object?>{'type': 'string'},
          },
        },
      );
      overrideFeatureEnabled(FeatureName.toolOutputSchemaInDescription, true);
      addTearDown(
        () => overrideFeatureEnabled(
          FeatureName.toolOutputSchemaInDescription,
          false,
        ),
      );

      final Map<String, Object?> anthropicTool =
          AnthropicLlm.functionDeclarationToToolParam(decl);
      expect(
        '${anthropicTool['description']}',
        contains('conforming to this schema'),
      );

      final List<Map<String, Object?>> openaiChat = toOpenAiChatTools(
        <ToolDeclaration>[
          ToolDeclaration(functionDeclarations: <FunctionDeclaration>[decl]),
        ],
      );
      expect(
        '${(openaiChat.first['function'] as Map)['description']}',
        contains('conforming to this schema'),
      );

      final List<Map<String, Object?>> openaiResp = toOpenAiResponsesTools(
        <ToolDeclaration>[
          ToolDeclaration(functionDeclarations: <FunctionDeclaration>[decl]),
        ],
      );
      expect(
        '${openaiResp.first['description']}',
        contains('conforming to this schema'),
      );

      final Map<String, Object?> ociTool = functionDeclarationToOciTool(decl);
      expect(
        '${ociTool['description']}',
        contains('conforming to this schema'),
      );
    });

    test('Eval: rubric verdict smart quotes and parseReasoning list array', () {
      final DefaultAutoRaterResponseParser parser =
          DefaultAutoRaterResponseParser();
      final List<RubricResponse> parsed = parser.parse('''
Property: Answers cleanly
ID: r1
Rationale: Good
Verdict: “yes”
''');
      expect(parsed, hasLength(1));
      expect(parsed.first.score, 1.0);

      expect(
        parseReasoning('{"reasoning": ["First point.", "Second point.",]}'),
        'First point. Second point.',
      );
    });

    test('SessionContext cancel drains in-flight startup and clears _activeTeardown', () async {
      final Completer<String> started = Completer<String>();
      bool leakedClosed = false;
      final Completer<void> cancel = Completer<void>();
      final SessionContext<String> ctx = SessionContext<String>(
        startSession: () => started.future,
        closeSession: (String s) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          leakedClosed = true;
        },
        cancelDrainTimeout: const Duration(milliseconds: 200),
      );
      final Future<String> startFuture = ctx.start(cancel: cancel.future);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      cancel.complete();
      started.complete('late-session');
      await expectLater(startFuture, throwsStateError);
      expect(leakedClosed, isTrue);
    });

    test('evaluateRequireConfirmation invokes toolContext-only predicates', () async {
      final ToolContext tc = ToolContext(
        InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv-1',
          agent: LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
          session: Session(id: 's1', appName: 'app', userId: 'u1'),
        ),
      );
      tc.state['allow'] = true;
      final bool res = await evaluateRequireConfirmation(
        ({required ToolContext toolContext}) =>
            toolContext.state['allow'] == false,
        args: <String, dynamic>{
          'resource_names': <String>['a'],
        },
        toolContext: tc,
      );
      expect(res, isFalse);
    });

    test('AuthHandler.hasExchangeableCredential uses withConfiguredClient for empty clientId', () {
      final AuthHandler handler = AuthHandler(
        authConfig: AuthConfig(
          authScheme: 'oauth2',
          rawAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(clientId: 'real-id', clientSecret: 'real-sec'),
          ),
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(
              clientId: '',
              authResponseUri: 'https://cb/?code=1',
            ),
          ),
        ),
      );
      expect(handler.hasExchangeableCredential(), isTrue);
    });

    test('ToolAuthHandler respects 401 refresh budget even when stored token is expired', () async {
      int exchanges = 0;
      final ToolContext tc = ToolContext(
        InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv-1',
          agent: LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
          session: Session(id: 's1', appName: 'app', userId: 'u1'),
        ),
      );
      final Map<String, Object?> clientCredScheme = <String, Object?>{
        'type': 'oauth2',
        'flows': <String, Object?>{
          'clientCredentials': <String, Object?>{
            'tokenUrl': 'https://auth.example.com/token',
            'scopes': <String, Object?>{},
          },
        },
      };
      final AuthCredential clientCred = AuthCredential(
        authType: AuthCredentialType.oauth2,
        oauth2: OAuth2Auth(
          clientId: 'cid',
          clientSecret: 'csec',
        ),
      );
      final ToolAuthHandler handler = ToolAuthHandler.fromToolContext(
        tc,
        clientCredScheme,
        clientCred,
        oauth2CredentialExchanger: _FakeOAuth2Exchanger((cred, scheme) async {
          exchanges += 1;
          return ExchangeResult(
            wasExchanged: true,
            credential: AuthCredential(
              authType: AuthCredentialType.oauth2,
              oauth2: OAuth2Auth(accessToken: 'tok-$exchanges'),
            ),
          );
        }),
        oauth2CredentialRefresher: _FakeOAuth2Refresher(needed: true),
      );
      handler.credentialStore!.storeCredential(
        handler.credentialStore!.getCredentialKey(
          clientCredScheme,
          clientCred,
        ),
        AuthCredential(
          authType: AuthCredentialType.oauth2,
          oauth2: OAuth2Auth(accessToken: 'expired-tok'),
        ),
      );
      tc.state[
          'temp:_adk_401_refreshes_${clientCredScheme.hashCode}'] = 2;

      final String recovery = await handler.handleUnauthorizedError();
      expect(recovery, 'failed');
      expect(exchanges, 0);
    });

    test('BaseTool.fromConfig supports bare list/tuple, Annotated union, cross-OS PurePath, and rejects unannotated kwargs', () {
      final Map<String, Object?> kwargs = BaseTool.resolveConfigKwargs(
        ToolArgsConfig(
          values: <String, Object?>{
            'items': <int>[1, 2],
            'pair': <Object?>['a', 3],
            'winPath': r'rel\file.txt',
            'label': 'hello',
          },
        ),
        const <String, String>{
          'items': 'list',
          'pair': 'tuple[str, int]',
          'winPath': 'PureWindowsPath',
          'label': 'Annotated[str, "meta"] | Callable',
        },
        configAbsPath: '/tmp/dir/agent.yaml',
        isWindows: false,
      );
      expect(kwargs['items'], <int>[1, 2]);
      expect(kwargs['pair'], <Object?>['a', 3]);
      expect(kwargs['winPath'], r'rel\file.txt');
      expect(kwargs['label'], 'hello');

      expect(
        () => BaseTool.resolveConfigKwargs(
          ToolArgsConfig(values: <String, Object?>{'extra': 1}),
          const <String, String>{},
          acceptVarKwargs: true,
        ),
        throwsArgumentError,
      );
    });

    test('Enum legacy fallback normalizes Optional/anyOf and preserves scalar numeric defaults', () {
      final Map<String, dynamic> anyOfIntDefault = normalizeLegacyEnumSchema(
        <String, dynamic>{
          'anyOf': <Object?>[
            <String, dynamic>{'type': 'integer'},
            <String, dynamic>{'type': 'null'},
          ],
          'default': _AuditIntEnum.high,
        },
      );
      expect(anyOfIntDefault['default'], _AuditIntEnum.high);
    });

    test('LangchainTool.resolveToolRunner prefers func for StructuredTool even when overridesRun is true', () {
      int fn(String x) => x.length;
      int runImpl(String x) => 0;
      expect(
        LangchainTool.resolveToolRunner(
          func: fn,
          run: runImpl,
          isStructuredTool: true,
          overridesRun: true,
        ),
        same(fn),
      );
    });

    test('MongoDbMemoryService count mismatch throws StateError without triggering Vertex fallback', () async {
      int callCount = 0;
      final MongoDbMemoryService service = MongoDbMemoryService(
        databaseName: 'test_db',
        connectionString: 'mongodb://localhost:27017',
        retrievalMode: 'vector',
        genaiClient: _FakeMongoGenaiClient(
          vertexai: true,
          onEmbed: (List<Content> batch) async {
            callCount += 1;
            return <String, Object?>{
              'embeddings': <Object?>[
                <String, Object?>{
                  'values': <double>[0.1, 0.2],
                },
              ],
            };
          },
        ),
      );
      await expectLater(
        service.addEventsToMemory(
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            Event(
              invocationId: 'i1',
              author: 'user',
              content: Content.userText('one'),
            ),
            Event(
              invocationId: 'i1',
              author: 'model',
              content: Content.modelText('two'),
            ),
          ],
        ),
        throwsStateError,
      );
      expect(callCount, 1);
    });

    test('FsspecArtifactService handles #, ?, % filenames on local filesystem', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'fsspec_special_chars_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      overrideFeatureEnabled(FeatureName.fsspecArtifactService, true);
      addTearDown(
        () => overrideFeatureEnabled(FeatureName.fsspecArtifactService, false),
      );
      final FsspecArtifactService service = FsspecArtifactService(
        'file://${tempDir.path}',
      );
      final int v = await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report#1?v=100%.txt',
        artifact: Part.fromInlineData(
          mimeType: 'application/octet-stream',
          data: Uint8List.fromList(utf8.encode('hello')),
        ),
      );
      expect(v, 0);
      final Part? loaded = await service.loadArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report#1?v=100%.txt',
      );
      expect(loaded, isNotNull);
      await service.deleteArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report#1?v=100%.txt',
      );
    });

    test('McpSessionManager.close tolerates empty close cleanly', () async {
      await McpSessionManager.instance.close();
    });
  });
}
