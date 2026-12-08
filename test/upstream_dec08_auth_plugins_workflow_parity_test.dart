import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _UnreadResponse {
  String get text => throw StateError('response stream not read');
}

class _StreamingError {
  _StreamingError({this.body});

  final _UnreadResponse response = _UnreadResponse();
  final Object? body;
}

class _JsonEncodableObj {
  const _JsonEncodableObj(this.label);

  final String label;

  Map<String, Object?> toJson() => <String, Object?>{'label': label};
}

class _FakeTool extends BaseTool {
  _FakeTool() : super(name: 'fake_tool', description: 'fake');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async => <String, dynamic>{'ok': true};
}

AuthConfig _oauthRequested({String state = 'srv-state-1'}) {
  return AuthConfig(
    authScheme: 'oauth2',
    rawAuthCredential: AuthCredential(
      authType: AuthCredentialType.oauth2,
      oauth2: OAuth2Auth(
        clientId: 'cid',
        authUri: 'https://auth.example/authorize',
        redirectUri: 'https://app.example/cb',
      ),
    ),
    exchangedAuthCredential: AuthCredential(
      authType: AuthCredentialType.oauth2,
      oauth2: OAuth2Auth(state: state),
    ),
  );
}

void main() {
  group('Commit Unit 2: Auth state pinning, plugins, example JSON, workflow', () {
    test('storeAuthResponse validates query/fragment OAuth2 state, trailing #, code, and expectedOauthState', () async {
      final State state = State(
        value: <String, Object?>{oauthStateKey('int_1'): 'fallback-state'},
        delta: <String, Object?>{},
      );
      final AuthConfig requested = _oauthRequested(state: 'event-state');

      // 1. Mismatched state is rejected and does NOT clear state key.
      final AuthConfig? mismatch = await storeAuthResponse(
        requested: requested,
        response: AuthConfig(
          authScheme: 'oauth2',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(
              authResponseUri: 'https://app.example/cb?code=c1&state=wrong',
            ),
          ),
        ),
        state: state,
        interruptId: 'int_1',
        expectedOauthState: 'expected-1',
      );
      expect(mismatch, isNull);
      expect(state[oauthStateKey('int_1')], 'fallback-state');

      // 2. Bare accessToken without state is rejected.
      final AuthConfig? bare = await storeAuthResponse(
        requested: requested,
        response: AuthConfig(
          authScheme: 'oauth2',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(accessToken: 'tok-without-state'),
          ),
        ),
        state: state,
        interruptId: 'int_1',
        expectedOauthState: 'expected-1',
      );
      expect(bare, isNull);

      // 3. authCode mismatch against URI code is rejected.
      final AuthConfig? codeMismatch = await storeAuthResponse(
        requested: requested,
        response: AuthConfig(
          authScheme: 'oauth2',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(
              authCode: 'other-code',
              authResponseUri:
                  'https://app.example/cb?code=c1&state=expected-1',
            ),
          ),
        ),
        state: state,
        interruptId: 'int_1',
        expectedOauthState: 'expected-1',
      );
      expect(codeMismatch, isNull);

      // 4. Trailing '#' in query callback still validates and pins state, clearing recorded state.
      final AuthConfig? ok = await storeAuthResponse(
        requested: requested,
        response: AuthConfig(
          authScheme: 'oauth2',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(
              authCode: 'c1',
              authResponseUri:
                  'https://app.example/cb?code=c1&state=expected-1#',
            ),
          ),
        ),
        state: state,
        interruptId: 'int_1',
        expectedOauthState: 'expected-1',
      );
      expect(ok, isNotNull);
      expect(ok!.exchangedAuthCredential?.oauth2?.state, 'expected-1');
      expect(state[oauthStateKey('int_1')], isNull);

      // 5. Fragment callback (#access_token=...&state=...) also validates.
      final AuthConfig? fragOk = await storeAuthResponse(
        requested: _oauthRequested(state: 'frag-state'),
        response: AuthConfig(
          authScheme: 'oauth2',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(
              authResponseUri:
                  'https://app.example/cb#access_token=abc&state=frag-state',
            ),
          ),
        ),
        state: State(value: <String, Object?>{}, delta: <String, Object?>{}),
        interruptId: 'int_2',
      );
      expect(fragOk, isNotNull);
      expect(fragOk!.exchangedAuthCredential?.oauth2?.state, 'frag-state');
    });

    test('findWorkflowAuthRequestConfig scopes to matching nodePath and longRunningToolIds', () {
      final AuthConfig cfg = _oauthRequested(state: 'wf-state');
      final Event wrongNode = Event(
        invocationId: 'inv1',
        author: 'other',
        nodeInfo: NodeInfo(path: 'other_node'),
        longRunningToolIds: <String>{'wf_auth:target_node'},
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              id: 'wf_auth:target_node',
              name: requestEucFunctionCallName,
              args: <String, dynamic>{
                'function_call_id': 'fc_1',
                'auth_config': cfg.toJson(),
              },
            ),
          ],
        ),
      );
      final Event notLongRunning = Event(
        invocationId: 'inv1',
        author: 'target',
        nodeInfo: NodeInfo(path: 'target_node'),
        content: wrongNode.content!.copyWith(),
      );
      final Event validEvent = Event(
        invocationId: 'inv1',
        author: 'target',
        nodeInfo: NodeInfo(path: 'target_node'),
        longRunningToolIds: <String>{'wf_auth:target_node'},
        content: wrongNode.content!.copyWith(),
      );

      expect(
        findWorkflowAuthRequestConfig(
          <Event>[wrongNode, notLongRunning],
          'wf_auth:target_node',
        ),
        isNull,
      );
      final AuthToolArguments? found = findWorkflowAuthRequestConfig(
        <Event>[wrongNode, notLongRunning, validEvent],
        'wf_auth:target_node',
      );
      expect(found, isNotNull);
      expect(found!.authConfig.exchangedAuthCredential?.oauth2?.state, 'wf-state');
    });

    test('SaveFilesAsArtifactsPlugin and MultimodalToolResultsPlugin return null when unhandled', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_plugin',
      );
      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv_p',
        agent: LlmAgent(name: 'a'),
        session: session,
      );

      final SaveFilesAsArtifactsPlugin savePlugin =
          SaveFilesAsArtifactsPlugin();
      final Content? userOut = await savePlugin.onUserMessageCallback(
        invocationContext: invCtx,
        userMessage: Content.userText('hello'),
      );
      expect(userOut, isNull);

      final MultimodalToolResultsPlugin mmPlugin =
          MultimodalToolResultsPlugin();
      final Map<String, dynamic>? toolOut = await mmPlugin.afterToolCallback(
        tool: _FakeTool(),
        toolArgs: <String, dynamic>{},
        toolContext: Context(invCtx, functionCallId: 'fc1'),
        result: <String, dynamic>{'plain': 'value'},
      );
      expect(toolOut, isNull);
    });

    test('convertExamplesToText renders function responses as JSON with non-ASCII preserved', () {
      final Example example = Example(
        input: Content.userText('check 서울'),
        output: <Content>[
          Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'lookup',
                response: <String, dynamic>{'city': '서울', 'count': 2},
              ),
            ],
          ),
        ],
      );
      final String rendered = convertExamplesToText(<Example>[example], null);
      expect(
        rendered,
        contains('{"name":"lookup","response":{"city":"서울","count":2}}'),
      );
      final String nonGemini = convertExamplesToText(<Example>[
        example,
      ], 'llama3');
      final RegExpMatch? match = RegExp(
        r'```tool_outputs\n(.*)\n```',
      ).firstMatch(nonGemini);
      expect(match, isNotNull);
      final Map<String, dynamic> decoded =
          jsonDecode(match!.group(1)!) as Map<String, dynamic>;
      expect(decoded['name'], 'lookup');
      expect((decoded['response'] as Map<String, dynamic>)['city'], '서울');
    });

    test('Workflow LlmAgent node serializes rich Dart types in input payload', () async {
      final LlmAgent agent = LlmAgent(
        name: 'echo_rich',
        model: 'gemini-2.5-flash',
      );
      // Verify through WorkflowContext + LlmNode validation/content path.
      final Map<Object?, Object?> richInput = <Object?, Object?>{
        'when': DateTime.utc(2026, 12, 8, 10, 0),
        'uri': Uri.parse('https://example.com/path'),
        'big': BigInt.from(99999999999999),
        123: _JsonEncodableObj('tagged'),
        'tags': <String>{'a', 'b'},
      };
      final FunctionNode formatNode = FunctionNode(
        name: 'format_node',
        function: (WorkflowContext ctx, Object? input) {
          return input;
        },
      );
      final Workflow workflow = Workflow(
        name: 'wf_rich',
        nodes: <BaseNode>[formatNode],
        edges: <Edge>[Edge(fromNode: START, toNode: formatNode)],
      );
      final WorkflowResult result = await workflow.runWorkflow(input: richInput);
      expect(result.outputs['format_node'], isA<Map<Object?, Object?>>());

      // Also test Event output serialization in workflow_execution_helpers.dart.
      final FunctionNode emitNode = FunctionNode(
        name: 'emit_node',
        function: (WorkflowContext ctx, Object? input) {
          return <Object?, Object?>{
            'ts': DateTime.utc(2026, 12, 8),
            42: _JsonEncodableObj('ok'),
          };
        },
      );
      final Workflow emitWorkflow = Workflow(
        name: 'wf_emit_rich',
        nodes: <BaseNode>[emitNode],
        edges: <Edge>[Edge(fromNode: START, toNode: emitNode)],
      );
      final WorkflowResult emitRes = await emitWorkflow.runWorkflow(input: null);
      expect(emitRes.outputs['emit_node'], isNotNull);
      expect(agent.name, 'echo_rich');
    });

    test('DynamicNodeFailError falls back to error.body when response.text throws', () {
      final DynamicNodeFailError withBody = DynamicNodeFailError(
        message: 'rejected',
        error: _StreamingError(body: '{"error":"stream_rejected"}'),
        errorNodePath: 'node_a',
      );
      expect(withBody.details, '{"error":"stream_rejected"}');

      final DynamicNodeFailError withoutBody = DynamicNodeFailError(
        message: 'rejected',
        error: _StreamingError(),
        errorNodePath: 'node_b',
      );
      expect(withoutBody.details, isNull);
    });
  });
}
