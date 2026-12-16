import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _SequenceLlm extends BaseLlm {
  _SequenceLlm(this.responses) : super(model: 'seq-model');

  final List<LlmResponse> responses;
  int _index = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final LlmResponse next = _index < responses.length
        ? responses[_index++]
        : LlmResponse(content: Content.modelText('fallback'));
    yield next;
  }
}

void main() {
  group('Dec 16 Workflow auth resume skipIfExchangeable parity', () {
    test(
      'hasExchangeableCredential and storeAuthResponse(skipIfExchangeable: true)',
      () async {
        final State state = State(
          value: <String, Object?>{},
          delta: <String, Object?>{},
        );
        const String interruptId = 'auth-1';

        final AuthConfig oauthCodeConfig = AuthConfig(
          authScheme: 'oauth2_authorization_code',
          credentialKey: 'cred_oauth',
          rawAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(
              clientId: 'client-1',
              authUri: 'https://auth.example.com',
            ),
          ),
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(clientId: 'client-1', state: 'st-1'),
          ),
        );
        state[oauthStateKey(interruptId)] = 'st-1';

        final AuthConfig responsePayload = AuthConfig(
          authScheme: 'oauth2_authorization_code',
          credentialKey: 'cred_oauth',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.oauth2,
            oauth2: OAuth2Auth(
              authResponseUri: 'https://cb.example.com/?code=abc&state=st-1',
            ),
          ),
        );

        final AuthConfig? skipped = await storeAuthResponse(
          requested: oauthCodeConfig,
          response: responsePayload.toJson(),
          state: state,
          interruptId: interruptId,
          expectedOauthState: 'st-1',
          skipIfExchangeable: true,
        );
        expect(skipped, isNotNull);
        expect(
          AuthHandler(
            authConfig: skipped!,
          ).hasExchangeableCredential(allowPublic: true),
          isTrue,
        );
        // State key was not cleared when skipped.
        expect(state[oauthStateKey(interruptId)], equals('st-1'));

        // Non-exchangeable API key credential is still repopulated.
        final AuthConfig apiKeyConfig = AuthConfig(
          authScheme: 'apiKey',
          credentialKey: 'cred_api',
          rawAuthCredential: AuthCredential(
            authType: AuthCredentialType.apiKey,
          ),
        );
        final AuthConfig apiKeyResponse = AuthConfig(
          authScheme: 'apiKey',
          credentialKey: 'cred_api',
          exchangedAuthCredential: AuthCredential(
            authType: AuthCredentialType.apiKey,
            apiKey: 'secret-api-key',
          ),
        );
        final AuthConfig? storedApi = await storeAuthResponse(
          requested: apiKeyConfig,
          response: apiKeyResponse.toJson(),
          state: state,
          interruptId: 'auth-api',
          skipIfExchangeable: true,
        );
        expect(storedApi, isNotNull);
        expect(state[authTemporaryStateKey('cred_api')], isNotNull);
      },
    );
  });

  group(
    'Dec 16 AgentNode non-answer single_turn model event filtering parity',
    () {
      test(
        'skips thought-only, empty, and code-execution-only events for singleTurn outputKey',
        () async {
          final LlmAgent agent = LlmAgent(
            name: 'single_turn_worker',
            instruction: 'answer',
            outputKey: 'final_answer',
            model: _SequenceLlm(<LlmResponse>[
              LlmResponse(
                content: Content(
                  role: 'model',
                  parts: <Part>[
                    Part.text('internal thought', thought: true),
                    Part(executableCode: <String, Object?>{'code': '1+1'}),
                  ],
                ),
                turnComplete: true,
              ),
            ]),
          );

          final AgentNode node = AgentNode(name: 'worker', agent: agent);
          final Workflow workflow = Workflow(
            name: 'wf',
            nodes: <BaseNode>[node],
            edges: <Edge>[Edge(fromNode: START, toNode: 'worker')],
          );

          final BaseSessionService sessionService = InMemorySessionService();
          final Session session = await sessionService.createSession(
            appName: 'app',
            userId: 'u1',
          );
          final Runner runner = Runner(
            agent: workflow,
            appName: 'app',
            sessionService: sessionService,
          );
          await runner
              .runAsync(
                userId: 'u1',
                sessionId: session.id,
                newMessage: Content.userText('go'),
              )
              .toList();

          final Session? updated = await sessionService.getSession(
            appName: 'app',
            userId: 'u1',
            sessionId: session.id,
          );
          expect(updated?.state.containsKey('final_answer'), isFalse);
        },
      );
    },
  );

  group('Dec 16 Workflow RetryConfig TypedData guard parity', () {
    test('rejects TypedData in RetryConfig.exceptions', () async {
      final Workflow workflow = Workflow(
        name: 'wf_bad_retry',
        nodes: <BaseNode>[
          FunctionNode(
            name: 'fn',
            function: (WorkflowContext ctx, Object? input) async => 'ok',
            retryConfig: WorkflowRetryConfig(
              exceptions: Uint8List.fromList(<int>[1, 2, 3]),
            ),
          ),
        ],
        edges: <Edge>[Edge(fromNode: START, toNode: 'fn')],
      );
      final BaseSessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Runner runner = Runner(
        agent: workflow,
        appName: 'app',
        sessionService: sessionService,
      );
      await expectLater(
        runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('go'),
            )
            .toList(),
        throwsArgumentError,
      );
    });
  });
}
