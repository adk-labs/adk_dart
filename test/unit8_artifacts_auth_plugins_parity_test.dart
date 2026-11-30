import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _StubModel extends BaseLlm {
  _StubModel() : super(model: 'gemini-2.5-flash');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {}
}

class _ThrowingPlugin extends BasePlugin {
  _ThrowingPlugin() : super(name: 'throwing_plugin');

  @override
  Future<Content?> beforeRunCallback({
    required InvocationContext invocationContext,
  }) async {
    throw StateError('boom');
  }
}

class _ErrorHandlingToolPlugin extends BasePlugin {
  _ErrorHandlingToolPlugin() : super(name: 'error_handling_tool_plugin');
}

class _DummyTool extends BaseTool {
  _DummyTool({required super.name}) : super(description: 'dummy');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async => const <String, Object?>{};
}

class _CustomScopeReflectPlugin extends ReflectAndRetryToolPlugin {
  _CustomScopeReflectPlugin();

  @override
  String getScopeKey(ToolContext toolContext) => 'custom:${toolContext.userId}';
}

InvocationContext _newInvocationContext({
  String appName = 'app',
  String userId = 'user',
  String sessionId = 'sess',
  String invocationId = 'inv_1',
  BaseAgent? agent,
  BaseCredentialService? credentialService,
  BaseArtifactService? artifactService,
  List<Event>? events,
}) {
  final BaseAgent resolvedAgent =
      agent ?? LlmAgent(name: 'root_agent', model: _StubModel());
  final Session session = Session(
    id: sessionId,
    appName: appName,
    userId: userId,
    events: events,
  );
  return InvocationContext(
    sessionService: InMemorySessionService(),
    credentialService: credentialService,
    artifactService: artifactService,
    invocationId: invocationId,
    agent: resolvedAgent,
    session: session,
  );
}

void main() {
  group('Artifacts parity', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('adk_unit8_artifacts_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('FileArtifactService isolates by appName, deletes only versions, '
        'rejects reserved names, and persists camelCase metadata + displayName',
        () async {
      final FileArtifactService service = FileArtifactService(tempDir.path);
      await service.saveArtifact(
        appName: 'app_a',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc',
        artifact: Part.fromInlineData(
          mimeType: 'text/plain',
          data: utf8.encode('parent'),
          displayName: 'doc.txt',
        ),
      );
      await service.saveArtifact(
        appName: 'app_a',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc/nested',
        artifact: Part.text('child'),
      );
      await service.saveArtifact(
        appName: 'app_b',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc',
        artifact: Part.text('other app'),
      );

      final Part? loadedA = await service.loadArtifact(
        appName: 'app_a',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc',
      );
      expect(loadedA?.inlineData?.displayName, 'doc.txt');

      final File metaFile = File(
        '${tempDir.path}/apps/app_a/users/u1/sessions/s1/artifacts/doc/versions/0/metadata.json',
      );
      final Map<String, Object?> metaJson =
          jsonDecode(metaFile.readAsStringSync()) as Map<String, Object?>;
      expect(metaJson['fileName'], 'doc');
      expect(metaJson['displayName'], 'doc.txt');
      expect(metaJson.containsKey('canonicalUri'), isTrue);
      expect(metaJson.containsKey('customMetadata'), isTrue);
      expect(metaJson.containsKey('createTime'), isTrue);

      await service.deleteArtifact(
        appName: 'app_a',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc',
      );
      expect(
        await service.loadArtifact(
          appName: 'app_a',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc',
        ),
        isNull,
      );
      expect(
        (await service.loadArtifact(
          appName: 'app_a',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc/nested',
        ))
            ?.text,
        'child',
      );
      expect(
        (await service.loadArtifact(
          appName: 'app_b',
          userId: 'u1',
          sessionId: 's1',
          filename: 'doc',
        ))
            ?.text,
        'other app',
      );

      for (final String reserved in <String>[
        'metadata.json',
        'Metadata.JSON .',
        'a/versions/b',
        'a/VERSIONS/b',
      ]) {
        await expectLater(
          service.saveArtifact(
            appName: 'app_a',
            userId: 'u1',
            sessionId: 's1',
            filename: reserved,
            artifact: Part.text('x'),
          ),
          throwsA(isA<InputValidationError>()),
        );
      }

      await service.saveArtifact(
        appName: 'app_a',
        userId: 'u1',
        sessionId: 's1',
        filename: 'tomb.bin',
        artifact: Part.fromInlineData(
          mimeType: 'application/octet-stream',
          data: const <int>[],
        ),
      );
      expect(
        await service.loadArtifact(
          appName: 'app_a',
          userId: 'u1',
          sessionId: 's1',
          filename: 'tomb.bin',
        ),
        isNull,
      );
    });

    test('artifact_util parses slash filenames and rejects drive/reserved segments', () {
      final ParsedArtifactUri? parsed = parseArtifactUri(
        'artifact://apps/app1/users/u1/sessions/s1/artifacts/dir/sub/file.txt/versions/2',
      );
      expect(parsed, isNotNull);
      expect(parsed!.filename, 'dir/sub/file.txt');
      expect(parsed.version, 2);

      expect(
        () => validatePathSegment(r'C:\foo', 'sessionId'),
        throwsA(isA<InputValidationError>()),
      );
      expect(
        () => validatePathSegment(r'a\versions\b', 'sessionId'),
        throwsA(isA<InputValidationError>()),
      );
      expect(
        () => validateSessionIdForFlatStorage('user/abc'),
        throwsA(isA<InputValidationError>()),
      );
    });

    test('InMemoryArtifactService validates flat storage, unsupported parts, and deep-copies metadata', () async {
      final InMemoryArtifactService service = InMemoryArtifactService();
      await expectLater(
        service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 'user/s1',
          filename: 'note.txt',
          artifact: Part.text('hi'),
        ),
        throwsA(isA<InputValidationError>()),
      );
      await expectLater(
        service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'bad.txt',
          artifact: Part(),
        ),
        throwsA(isA<InputValidationError>()),
      );

      final Map<String, Object?> meta = <String, Object?>{
        'nested': <String, Object?>{'k': 'v'},
      };
      await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'target.txt',
        artifact: Part.text('hello'),
        customMetadata: meta,
      );
      (meta['nested'] as Map<String, Object?>)['k'] = 'mutated';
      final ArtifactVersion? v0 = await service.getArtifactVersion(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'target.txt',
      );
      expect((v0!.customMetadata['nested'] as Map)['k'], 'v');

      await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'ref.txt',
        artifact: Part.fromFileData(
          fileUri: 'artifact://apps/app/users/u1/sessions/s1/artifacts/target.txt/versions/0',
          mimeType: 'text/plain',
        ),
      );
      final ArtifactVersion? refVer = await service.getArtifactVersion(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'ref.txt',
      );
      expect(refVer!.mimeType, isNull);
    });

    test('GcsArtifactService handles nested versions, pagination, 412 retry, urls, and metadata hygiene', () async {
      int uploadAttempts = 0;
      final GcsArtifactService live = GcsArtifactService(
        'my-bucket',
        authHeadersProvider: () async => const <String, String>{
          'authorization': 'Bearer tok',
        },
        httpRequestProvider: (GcsArtifactHttpRequest req) async {
          if (req.method == 'GET' &&
              req.uri.path == '/storage/v1/b/my-bucket/o') {
            final String? token = req.uri.queryParameters['pageToken'];
            if (token == null) {
              return GcsArtifactHttpResponse(
                statusCode: 200,
                bodyBytes: utf8.encode(
                  jsonEncode(<String, Object?>{
                    'items': <Object?>[
                      <String, Object?>{'name': 'app/u1/s1/doc/0'},
                      <String, Object?>{'name': 'app/u1/s1/doc/nested/5'},
                      <String, Object?>{'name': 'app/u1/s1/doc/notdigits'},
                    ],
                    'nextPageToken': 'p2',
                  }),
                ),
              );
            }
            return GcsArtifactHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode(
                jsonEncode(<String, Object?>{
                  'items': <Object?>[
                    <String, Object?>{'name': 'app/u1/s1/doc/1'},
                  ],
                }),
              ),
            );
          }
          if (req.method == 'POST' &&
              req.uri.path == '/upload/storage/v1/b/my-bucket/o') {
            expect(req.uri.queryParameters['ifGenerationMatch'], '0');
            uploadAttempts += 1;
            if (uploadAttempts == 1) {
              return GcsArtifactHttpResponse(statusCode: 412);
            }
            return GcsArtifactHttpResponse(statusCode: 200);
          }
          if (req.method == 'PATCH') {
            return GcsArtifactHttpResponse(statusCode: 200);
          }
          if (req.method == 'GET' &&
              req.uri.path.contains('/storage/v1/b/my-bucket/o/')) {
            return GcsArtifactHttpResponse(
              statusCode: 200,
              bodyBytes: utf8.encode(
                jsonEncode(<String, Object?>{
                  'name': 'app/u1/s1/doc/2',
                  'metadata': <String, Object?>{
                    'adkDisplayName': 'shown.png',
                    'owner': 'alice',
                  },
                }),
              ),
            );
          }
          throw StateError('Unexpected ${req.method} ${req.uri}');
        },
      );

      final List<int> versions = await live.listVersions(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc',
      );
      expect(versions, <int>[0, 1]);

      final int saved = await live.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc',
        artifact: Part.fromInlineData(
          mimeType: 'image/png',
          data: <int>[1, 2, 3],
          displayName: 'shown.png',
        ),
        customMetadata: <String, Object?>{
          'owner': 'alice',
          'adkIsText': 'forged',
        },
      );
      expect(saved, 3);
      expect(uploadAttempts, 2);

      final String? authUrl = await live.getAuthenticatedUrl(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'doc',
        version: 2,
      );
      expect(
        authUrl,
        'https://storage.cloud.google.com/my-bucket/app/u1/s1/doc/2',
      );

      final GcsArtifactService inMem = GcsArtifactService.inMemory(
        'mem-bucket',
        signedUrlGenerator: ({
          required String bucketName,
          required String blobName,
          required Duration expiration,
          required String method,
          String? signingVersion,
          Map<String, Object?>? extraOptions,
        }) async => 'https://signed.example.com/$bucketName/$blobName',
      );
      await inMem.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'empty.bin',
        artifact: Part.fromInlineData(mimeType: 'image/png', data: const <int>[]),
      );
      expect(
        (await inMem.loadArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'empty.bin',
        ))
            ?.inlineData
            ?.mimeType,
        'image/png',
      );
      expect(
        await inMem.getSignedUrl(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'empty.bin',
        ),
        'https://signed.example.com/mem-bucket/app/u1/s1/empty.bin/0',
      );
    });
  });

  group('Auth parity', () {
    test('AuthHandler enables PKCE S256 for public client, includes access_type=offline and prompt, and writes only temp key', () async {
      final String scheme = jsonEncode(
        ExtendedOAuth2(
          flows: OAuthFlows(
            authorizationCode: OAuthFlow(
              authorizationUrl: 'https://auth.example.com/authorize',
              tokenUrl: 'https://auth.example.com/token',
              scopes: <String, String>{'read': 'Read'},
            ),
          ),
        ).toJson(),
      );
      final AuthConfig config = AuthConfig(
        authScheme: scheme,
        rawAuthCredential: AuthCredential(
          authType: AuthCredentialType.oauth2,
          oauth2: OAuth2Auth(
            clientId: 'pub-client',
            redirectUri: 'https://app.example.com/cb',
          ),
        ),
      );
      final AuthHandler handler = AuthHandler(authConfig: config);
      final AuthConfig req = handler.generateAuthRequest();
      final Uri uri = Uri.parse(req.exchangedAuthCredential!.oauth2!.authUri!);
      expect(uri.queryParameters['access_type'], 'offline');
      expect(uri.queryParameters['prompt'], 'consent');
      expect(uri.queryParameters['code_challenge_method'], 'S256');
      expect(uri.queryParameters['code_challenge'], isNotEmpty);
      expect(req.exchangedAuthCredential!.oauth2!.codeVerifier, isNotEmpty);

      final State state = State(
        value: <String, Object?>{},
        delta: <String, Object?>{},
      );
      expect(handler.hasAuthResponse(state), isFalse);
      await handler.parseAndStoreAuthResponse(state);
      expect(handler.hasAuthResponse(state), isTrue);
      expect(state[authResponseStateKey(config.credentialKey)], isNull);
    });

    test('SessionStateCredentialService strips/restores clientSecret and deserializes JSON', () async {
      final SessionStateCredentialService service =
          SessionStateCredentialService();
      final AuthConfig config = AuthConfig(
        authScheme: 'oauth2',
        rawAuthCredential: AuthCredential(
          authType: AuthCredentialType.oauth2,
          oauth2: OAuth2Auth(clientId: 'cid', clientSecret: 'top-secret'),
        ),
        exchangedAuthCredential: AuthCredential(
          authType: AuthCredentialType.oauth2,
          oauth2: OAuth2Auth(
            clientId: 'cid',
            clientSecret: 'top-secret',
            accessToken: 'tok',
          ),
        ),
      );
      final CallbackContext ctx = CallbackContext(_newInvocationContext());
      await service.saveCredential(config, ctx);
      final AuthCredential? storedInState =
          ctx.state[config.credentialKey] as AuthCredential?;
      expect(storedInState?.oauth2?.clientSecret, isNull);

      ctx.state[config.credentialKey] = storedInState!.toJson();
      final AuthCredential? loaded = await service.loadCredential(config, ctx);
      expect(loaded?.oauth2?.accessToken, 'tok');
      expect(loaded?.oauth2?.clientSecret, 'top-secret');

      config.exchangedAuthCredential = null;
      await service.saveCredential(config, ctx);
      expect(ctx.state[config.credentialKey], isNull);
    });

    test('OAuth2CredentialExchanger requires authScheme and OAuth2CredentialRefresher returns stale on transient error', () async {
      final OAuth2CredentialExchanger exchanger = OAuth2CredentialExchanger();
      await expectLater(
        exchanger.exchange(
          authCredential: AuthCredential(authType: AuthCredentialType.oauth2),
          authScheme: '',
        ),
        throwsA(isA<CredentialExchangeError>()),
      );

      final OAuth2CredentialRefresher refresher = OAuth2CredentialRefresher(
        refreshHandler: (_, _) async => throw StateError('network timeout'),
      );
      final AuthCredential expired = AuthCredential(
        authType: AuthCredentialType.oauth2,
        oauth2: OAuth2Auth(
          accessToken: 'stale-tok',
          refreshToken: 'ref-tok',
          expiresAt: 1,
          prompt: 'select_account',
        ),
      );
      final AuthCredential out = await refresher.refresh(
        authCredential: expired,
      );
      expect(out.oauth2?.accessToken, 'stale-tok');
      expect(out.oauth2?.prompt, 'select_account');
    });

    test('ServiceAccountAuth validation, CustomAuthScheme customType, and KmsEncryptedCredentials trustBoundary', () {
      expect(
        () => ServiceAccountAuth(useDefaultCredential: false),
        throwsArgumentError,
      );
      final CustomAuthScheme custom = CustomAuthScheme(customType: 'myScheme');
      expect(custom.toJson()['type'], 'myScheme');

      final KmsEncryptedCredentials kms =
          KmsEncryptedCredentials.fromAuthorizedUserInfo(<String, Object?>{
            'client_id': 'cid',
            'trust_boundary': <String, Object?>{'encodedLocations': 'us'},
          });
      expect(kms.trustBoundary, <String, Object?>{'encodedLocations': 'us'});
    });

    test('OAuth2DiscoveryManager rejects missing required fields', () async {
      final OAuth2DiscoveryManager discovery = OAuth2DiscoveryManager(
        httpGet: (Uri uri) async => (
          statusCode: 200,
          body: jsonEncode(<String, Object?>{
            'issuer': 'https://issuer.example.com',
          }),
        ),
      );
      expect(
        await discovery.discoverAuthServerMetadata(
          'https://issuer.example.com',
        ),
        isNull,
      );
    });
  });

  group('Plugins & Model Armor parity', () {
    test('ToolCallIntegrityPlugin binds 9 fields, normalizes double->int, and returns null from onEventCallback', () async {
      final ToolCallIntegrityPlugin plugin = ToolCallIntegrityPlugin(
        'test-secret-key-32-bytes-long!!!',
      );
      final InvocationContext invCtx = _newInvocationContext();
      final Event event = Event(
        invocationId: invCtx.invocationId,
        author: 'root_agent',
        branch: 'main',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              id: 'fc_1',
              name: 'my_tool',
              args: <String, dynamic>{'count': 3.0},
            ),
          ],
        ),
      );
      final Event? returned = await plugin.onEventCallback(
        invocationContext: invCtx,
        event: event,
      );
      expect(returned, isNull);
      expect(event.customMetadata?[hmacMetaKey], isA<Map<String, String>>());

      invCtx.session.events.add(event);
      await plugin.beforeRunCallback(invocationContext: invCtx);

      final Event tampered = event.copyWith(author: 'other_agent');
      invCtx.session.events
        ..clear()
        ..add(tampered);
      await expectLater(
        plugin.beforeRunCallback(invocationContext: invCtx),
        throwsA(isA<ToolCallIntegrityError>()),
      );
    });

    test('DebugLoggingPlugin redacts sensitive keys, temp:, PEM, and models', () async {
      final Directory dir = Directory.systemTemp.createTempSync('adk_dbg_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File outFile = File('${dir.path}/trace.json');
      final DebugLoggingPlugin plugin = DebugLoggingPlugin(
        outputPath: outFile.path,
      );
      final InvocationContext invCtx = _newInvocationContext();
      invCtx.session.state['apiKey'] = 'secret-1';
      invCtx.session.state['temp:oauth'] = 'secret-2';
      invCtx.session.state['pem'] =
          '-----BEGIN PRIVATE KEY-----\nABC\n-----END PRIVATE KEY-----';
      invCtx.session.state['cred'] = AuthCredential(
        authType: AuthCredentialType.apiKey,
        apiKey: 'secret-3',
      );

      await plugin.beforeRunCallback(invocationContext: invCtx);
      await plugin.afterRunCallback(invocationContext: invCtx);

      final String content = outFile.readAsStringSync();
      expect(content, isNot(contains('secret-1')));
      expect(content, isNot(contains('secret-2')));
      expect(content, isNot(contains('secret-3')));
      expect(content, isNot(contains('ABC')));
      expect(content, contains('[REDACTED]'));
    });

    test('SaveFilesAsArtifactsPlugin emits placeholder on >20MB instead of throwing', () async {
      final SaveFilesAsArtifactsPlugin plugin = SaveFilesAsArtifactsPlugin();
      final InvocationContext invCtx = _newInvocationContext(
        artifactService: InMemoryArtifactService(),
      );
      final Content userMsg = Content(
        role: 'user',
        parts: <Part>[
          Part.fromInlineData(
            mimeType: 'application/octet-stream',
            data: List<int>.filled(maxArtifactSizeBytes + 1, 0),
            displayName: 'huge.bin',
          ),
        ],
      );
      final Content? updated = await plugin.onUserMessageCallback(
        invocationContext: invCtx,
        userMessage: userMsg,
      );
      expect(updated, isNotNull);
      expect(updated!.parts.single.text, startsWith('[Upload Error:'));
    });

    test('ReflectAndRetryModelPlugin enforces throwExceptionIfRetryExceeded and thoughtSignature', () async {
      expect(
        () => ReflectAndRetryModelPlugin(maxRetries: -1),
        throwsArgumentError,
      );
      final ReflectAndRetryModelPlugin plugin = ReflectAndRetryModelPlugin(
        maxRetries: 1,
        throwExceptionIfRetryExceeded: true,
      );
      final CallbackContext ctx = CallbackContext(_newInvocationContext());
      final LlmResponse errResp = LlmResponse(
        errorCode: 'MALFORMED_FUNCTION_CALL',
        finishReason: 'MALFORMED_FUNCTION_CALL',
      );
      final LlmResponse? retry = await plugin.afterModelCallback(
        callbackContext: ctx,
        llmResponse: errResp,
      );
      final Part part = retry!.content!.parts.single;
      expect(part.functionCall!.name, 'adk_handle_model_error');
      expect(part.functionCall!.id, startsWith('adk_handle_model_error_'));
      expect(part.thoughtSignature, isNotEmpty);

      await expectLater(
        plugin.afterModelCallback(callbackContext: ctx, llmResponse: errResp),
        throwsStateError,
      );
    });

    test('ModelArmorPlugin fails closed on partial SDP and replaces transcription exclusively', () async {
      final ModelArmorPlugin plugin = ModelArmorPlugin(
        config: ModelArmorConfig(
          promptTemplateName: 'projects/p/locations/us-central1/templates/p',
          responseTemplateName: 'projects/p/locations/us-central1/templates/r',
          deidentifySensitiveData: true,
        ),
        client: InMemoryModelArmorClient(
          handler: ({
            required String text,
            required String templateName,
            required bool isModelResponse,
          }) async {
            if (!isModelResponse) {
              return const ModelArmorSanitizationResult(
                filterMatchState: ModelArmorFilterMatchState.matchFound,
                invocationResult: ModelArmorInvocationResult.partial,
                sdpDeidentifyResult: ModelArmorSdpDeidentifyResult(
                  executionState: ModelArmorInvocationResult.success,
                  matchState: ModelArmorFilterMatchState.matchFound,
                  deidentifiedText: '[REDACTED]',
                ),
              );
            }
            return const ModelArmorSanitizationResult(
              filterMatchState: ModelArmorFilterMatchState.matchFound,
              invocationResult: ModelArmorInvocationResult.success,
              sdpDeidentifyResult: ModelArmorSdpDeidentifyResult(
                executionState: ModelArmorInvocationResult.success,
                matchState: ModelArmorFilterMatchState.matchFound,
                deidentifiedText: 'clean text',
              ),
            );
          },
        ),
      );
      final CallbackContext ctx = CallbackContext(_newInvocationContext());
      final LlmRequest req = LlmRequest(
        contents: <Content>[
          Content(role: 'user', parts: <Part>[Part.text('my ssn 123')]),
        ],
      );
      final LlmResponse? blocked = await plugin.beforeModelCallback(
        callbackContext: ctx,
        llmRequest: req,
      );
      expect(blocked?.customMetadata?['model_armor_blocked'], isTrue);

      final LlmResponse resp = LlmResponse(
        content: Content(role: 'model', parts: <Part>[Part.text('orig')]),
        outputTranscription: <String, dynamic>{'text': 'raw transcript'},
      );
      final LlmResponse? deid = await plugin.afterModelCallback(
        callbackContext: ctx,
        llmResponse: resp,
      );
      expect((deid!.outputTranscription as Map)['text'], 'clean text');
      expect(deid.content!.parts.single.text, 'orig');
    });

    test('ContextFilterPlugin removeAmount, callback_helpers concurrency, PluginManager cause, ReflectAndRetryToolPlugin scope, MultimodalToolResultsPlugin thoughtSignature', () async {
      expect(
        () => ContextFilterPlugin(removeAmount: 0),
        throwsArgumentError,
      );
      final ContextFilterPlugin filterPlugin = ContextFilterPlugin(
        numInvocationsToKeep: 1,
        removeAmount: 2,
      );
      final CallbackContext cbCtx = CallbackContext(_newInvocationContext());
      final LlmRequest req = LlmRequest(
        contents: <Content>[
          Content(role: 'user', parts: <Part>[Part.text('u1')]),
          Content(role: 'user', parts: <Part>[Part.text('u2')]),
        ],
      );
      await filterPlugin.beforeModelCallback(
        callbackContext: cbCtx,
        llmRequest: req,
      );
      expect(req.contents, hasLength(2));

      final _ErrorHandlingToolPlugin errPlugin = _ErrorHandlingToolPlugin();
      final ToolContext tc1 = ToolContext(_newInvocationContext(invocationId: 'i1'));
      final ToolContext tc2 = ToolContext(_newInvocationContext(invocationId: 'i2'));
      markToolErrorRecorded(errPlugin, tc1);
      markToolErrorRecorded(errPlugin, tc2);
      expect(popToolErrorRecorded(errPlugin, tc1), isTrue);
      expect(popToolErrorRecorded(errPlugin, tc2), isTrue);

      final PluginManager pm = PluginManager(plugins: <BasePlugin>[_ThrowingPlugin()]);
      await expectLater(
        pm.runBeforeRunCallback(invocationContext: _newInvocationContext()),
        throwsA(
          isA<PluginManagerException>()
              .having((PluginManagerException e) => e.cause, 'cause', isA<StateError>())
              .having((PluginManagerException e) => e.stackTrace, 'stackTrace', isNotNull),
        ),
      );

      final _CustomScopeReflectPlugin customScope = _CustomScopeReflectPlugin();
      expect(customScope.getScopeKey(tc1), 'custom:user');

      final MultimodalToolResultsPlugin mm = MultimodalToolResultsPlugin(
        retention: 'session',
      );
      final _DummyTool dummyTool = _DummyTool(name: 'mm_tool');
      await mm.afterToolCallback(
        tool: dummyTool,
        toolArgs: const <String, dynamic>{},
        toolContext: tc1,
        result: <String, dynamic>{
          'result': Part(
            fileData: FileData(fileUri: 'gs://b/o', mimeType: 'image/png'),
            thoughtSignature: <int>[1, 2, 3],
          ),
        },
      );
      final LlmRequest mmReq = LlmRequest(
        contents: <Content>[
          Content(role: 'user', parts: <Part>[Part.text('hi')]),
        ],
      );
      await mm.beforeModelCallback(
        callbackContext: CallbackContext(tc1.invocationContext),
        llmRequest: mmReq,
      );
      expect(mmReq.contents.last.parts.last.thoughtSignature, <int>[1, 2, 3]);
    });

    test('BigQueryAgentAnalyticsPlugin emits AGENT_TRANSFER, TOOL_PAUSED, schema v2, custom viewPrefix, and envelope fields', () async {
      final InMemoryBigQueryEventSink sink = InMemoryBigQueryEventSink();
      final List<List<String>> capturedViews = <List<String>>[];
      final BigQueryAgentAnalyticsPlugin bq = BigQueryAgentAnalyticsPlugin(
        projectId: 'p1',
        datasetId: 'd1',
        sink: sink,
        analyticsViewExecutor: (List<String> stmts) async {
          capturedViews.add(stmts);
        },
        config: BigQueryLoggerConfig(
          viewPrefix: 'custom_v',
          customMetadataAllowlist: <String>['env'],
          exactlyOnceDelivery: true,
        ),
      );
      expect(bq.schemaVersion, '2');

      final InvocationContext invCtx = _newInvocationContext();
      await bq.beforeRunCallback(invocationContext: invCtx);
      final Event ev = Event(
        invocationId: invCtx.invocationId,
        author: 'root_agent',
        isolationScope: 'node_scope',
        actions: EventActions(
          transferToAgent: 'sub_agent',
          route: 'edge_1',
          rewindBeforeInvocationId: 'inv_0',
        ),
        longRunningToolIds: <String>{'lr_1'},
        customMetadata: <String, dynamic>{'env': 'prod', 'secret': 'hidden'},
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              id: 'lr_1',
              name: 'long_tool',
              args: <String, dynamic>{'x': 1},
            ),
          ],
        ),
      );
      await bq.onEventCallback(invocationContext: invCtx, event: ev);
      await bq.afterRunCallback(invocationContext: invCtx);

      final List<String> eventTypes = sink.rows
          .map((Map<String, Object?> r) => r['event_type'] as String)
          .toList();
      expect(eventTypes, contains('AGENT_TRANSFER'));
      expect(eventTypes, contains('TOOL_PAUSED'));
      expect(
        sink.rows.every(
          (Map<String, Object?> r) =>
              r['event_id'] != null && !r.containsKey('insert_id'),
        ),
        isTrue,
      );

      final Map<String, Object?> transferRow = sink.rows.firstWhere(
        (Map<String, Object?> r) => r['event_type'] == 'AGENT_TRANSFER',
      );
      final Map<String, Object?> attrs =
          jsonDecode(transferRow['attributes'] as String)
              as Map<String, Object?>;
      final Map<String, Object?> adk = attrs['adk'] as Map<String, Object?>;
      expect(adk['schema_version'], '2');
      expect(adk['scope'], 'node_scope');
      expect(adk['route'], 'edge_1');
      expect(adk['rewind_before_invocation_id'], 'inv_0');
      expect(adk['custom_metadata'], <String, Object?>{'env': 'prod'});

      expect(capturedViews, isNotEmpty);
      expect(
        capturedViews.first.any((String s) => s.contains('custom_v_tool_paused')),
        isTrue,
      );
      expect(
        capturedViews.first.any(
          (String s) => s.contains('custom_v_agent_transfer'),
        ),
        isTrue,
      );
      expect(
        capturedViews.first.any((String s) => s.contains('custom_v_agent_error')),
        isTrue,
      );
    });
  });
}
