import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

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

void main() {
  group('Dec 18 Unit 4 parity (Tools, MCP, Auth, Plugins)', () {
    test('LangchainTool.resolveToolRunner selects func/coroutine for plain tools and rejects missing', () {
      int fn(String x) => x.length;
      int co(String x) => x.length + 1;
      int runImpl(String x, {Object? config}) => 0;

      expect(
        LangchainTool.resolveToolRunner(func: fn, run: runImpl),
        same(fn),
      );
      expect(
        LangchainTool.resolveToolRunner(coroutine: co, run: runImpl),
        same(co),
      );
      expect(
        LangchainTool.resolveToolRunner(
          func: fn,
          run: runImpl,
          overridesRun: true,
        ),
        same(runImpl),
      );
      expect(
        () => LangchainTool.resolveToolRunner(run: runImpl),
        throwsArgumentError,
      );
    });

    test('askDataInsights enforces settings.computeProjectId before API calls', () async {
      final Map<String, Object?> res = await askDataInsights(
        projectId: 'proj-a',
        userQueryWithContext: 'select 1',
        settings: BigQueryToolConfig(computeProjectId: 'proj-b'),
      );
      expect(res['status'], 'ERROR');
      expect(
        res['error_details'],
        'Cannot execute ask_data_insights in the project proj-a, '
        'as the tool is restricted to execute queries only in the project proj-b.',
      );
    });

    test('SessionContext.runGuarded aborts immediately on transport failure', () async {
      final SessionContext<String> ctx = SessionContext<String>(
        startSession: () async => 'session-ok',
      );
      await ctx.start();

      final Completer<String> neverCompletes = Completer<String>();
      final Future<String> guarded = ctx.runGuarded(() => neverCompletes.future);
      ctx.failTransport(StateError('EOF'));

      await expectLater(guarded, throwsA(isA<McpSessionConnectionException>()));
    });

    test('LoadMcpResourceTool delegates checkRequireConfirmation to McpToolset.requireConfirmation', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final LlmAgent agent = LlmAgent(name: 'root', model: 'gemini-2.5-flash');
      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-1',
        agent: agent,
        session: session,
      );
      final ToolContext toolCtx = ToolContext(invCtx);

      final McpToolset alwaysConfirm = McpToolset(
        connectionParams: StreamableHTTPConnectionParams(
          url: 'https://example.com/mcp',
        ),
        requireConfirmation: true,
      );
      final LoadMcpResourceTool toolAlways = LoadMcpResourceTool(alwaysConfirm);
      expect(
        await toolAlways.checkRequireConfirmation(
          <String, dynamic>{'resource_names': <String>['doc.txt']},
          toolCtx,
        ),
        isTrue,
      );

      final McpToolset predicateConfirm = McpToolset(
        connectionParams: StreamableHTTPConnectionParams(
          url: 'https://example.com/mcp',
        ),
        // ignore: non_constant_identifier_names
        requireConfirmation: ({required List<dynamic> resource_names}) =>
            resource_names.contains('secret.txt'),
      );
      final LoadMcpResourceTool toolPred = LoadMcpResourceTool(
        predicateConfirm,
      );
      expect(
        await toolPred.checkRequireConfirmation(
          <String, dynamic>{'resource_names': <String>['public.txt']},
          toolCtx,
        ),
        isFalse,
      );
      expect(
        await toolPred.checkRequireConfirmation(
          <String, dynamic>{'resource_names': <String>['secret.txt']},
          toolCtx,
        ),
        isTrue,
      );
    });

    test('callback_helpers redacts camelCase keys, PEM keys, and HITL credential responses', () {
      expect(isSensitiveKey('apiKey', identifierOnly: true), isTrue);
      expect(isSensitiveKey('setCookie', identifierOnly: true), isTrue);
      expect(isSensitiveKey('adk_oauth_credential:abc'), isTrue);
      expect(isSensitiveKey('normalField', identifierOnly: true), isFalse);

      final Object sanitized = sanitizeCredentialResponse(<String, Object?>{
        'auth_scheme': 'oauth2',
        'credential_key': 'cred-1',
        'auth_config': <String, Object?>{
          'auth_type': 'oauth2',
          'exchanged_auth_credential': <String, Object?>{'token': 'secret'},
        },
        'access_token': 'tok-123',
      });
      expect(sanitized, <String, Object?>{
        'auth_scheme': 'oauth2',
        'credential_key': 'cred-1',
        'auth_config': <String, Object?>{
          'auth_type': 'oauth2',
          'exchanged_auth_credential': redactedSentinel,
        },
        'access_token': redactedSentinel,
      });

      expect(
        isCredentialHitlPart(name: 'adk_request_credential', callId: 'c1'),
        isTrue,
      );
      expect(
        isCredentialHitlPart(name: 'wf_node', callId: 'wf_auth:root/n1'),
        isTrue,
      );
    });

    test('ToolAuthHandler exchanges OAuth2 client_credentials non-interactively and strips clientSecret', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final LlmAgent agent = LlmAgent(name: 'root', model: 'gemini-2.5-flash');
      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-1',
        agent: agent,
        session: session,
      );
      final ToolContext toolCtx = ToolContext(invCtx);

      int callNum = 0;
      final _FakeOAuth2Exchanger fakeExchanger = _FakeOAuth2Exchanger((
        AuthCredential cred,
        String? scheme,
      ) async {
        callNum += 1;
        final AuthCredential exchanged = cred.copyWith();
        exchanged.oauth2!.accessToken = 'minted-token-$callNum';
        return ExchangeResult(credential: exchanged, wasExchanged: true);
      });

      final Map<String, Object?> clientCredScheme = <String, Object?>{
        'type': 'oauth2',
        'flows': <String, Object?>{
          'clientCredentials': <String, Object?>{
            'tokenUrl': 'https://auth.example.com/token',
            'scopes': <String, Object?>{},
          },
        },
      };
      final AuthCredential rawCred = AuthCredential(
        authType: AuthCredentialType.oauth2,
        oauth2: OAuth2Auth(
          clientId: 'cid',
          clientSecret: 'csecret',
        ),
      );

      final ToolAuthHandler handler = ToolAuthHandler.fromToolContext(
        toolCtx,
        clientCredScheme,
        rawCred,
        oauth2CredentialExchanger: fakeExchanger,
      );

      final AuthPreparationResult prep = await handler.prepareAuthCredentials();
      expect(prep.state, 'done');
      expect(prep.authCredential?.http?.credentials.token, 'minted-token-1');
      final AuthCredential? stored = handler.credentialStore?.getCredential(
        clientCredScheme,
        rawCred,
      );
      expect(stored?.oauth2?.accessToken, 'minted-token-1');
      expect(stored?.oauth2?.clientSecret, isNull);

      final String recovery = await handler.handleUnauthorizedError();
      expect(recovery, 'refreshed');
      expect(callNum, 2);
    });
  });
}
