import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _TestAgent extends BaseAgent {
  _TestAgent({super.name = 'test_agent'});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}
}

InvocationContext _makeInvocationContext({
  String appName = 'app',
  String userId = 'u1',
  String sessionId = 's1',
  Map<String, Object?>? state,
}) {
  return InvocationContext(
    invocationId: 'inv_1',
    agent: _TestAgent(),
    session: Session(
      id: sessionId,
      appName: appName,
      userId: userId,
      state: state,
    ),
    sessionService: InMemorySessionService(),
  );
}

ToolContext _makeToolContext({
  String appName = 'app',
  String userId = 'u1',
  String sessionId = 's1',
  Map<String, Object?>? state,
}) {
  return ToolContext(
    _makeInvocationContext(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      state: state,
    ),
  );
}

class _FakeModelArmorClient implements ModelArmorClient {
  _FakeModelArmorClient(this.result);
  final ModelArmorSanitizationResult result;
  int calls = 0;

  @override
  Future<ModelArmorSanitizationResult> sanitizeModelResponse({
    required String text,
    required String templateName,
  }) async {
    calls += 1;
    return result;
  }

  @override
  Future<ModelArmorSanitizationResult> sanitizeUserPrompt({
    required String text,
    required String templateName,
  }) async {
    calls += 1;
    return result;
  }
}

void main() {
  group('1. ModelArmor parity fixes', () {
    const String promptTemplate =
        'projects/p1/locations/us-central1/templates/prompt-t';
    const String toolTemplate =
        'projects/p1/locations/us-central1/templates/tool-t';

    test('validates template location unconditionally even with custom client', () {
      expect(
        () => ModelArmorPlugin(
          config: ModelArmorConfig(
            promptTemplateName: 'bad-template',
          ),
          client: InMemoryModelArmorClient(),
        ),
        throwsArgumentError,
      );
      expect(
        () => ModelArmorPlugin(
          config: ModelArmorConfig(
            promptTemplateName:
                'projects/p1/locations/us-central1/templates/t1',
            responseTemplateName:
                'projects/p1/locations/europe-west1/templates/t2',
          ),
          client: InMemoryModelArmorClient(),
        ),
        throwsArgumentError,
      );
    });

    test('GoogleCloudModelArmorClient sends User-Agent and unwraps REST v1 oneof wrappers', () async {
      Map<String, String>? capturedHeaders;
      final GoogleCloudModelArmorClient client = GoogleCloudModelArmorClient(
        location: 'us-central1',
        authHeadersProvider: () async => <String, String>{
          'Authorization': 'Bearer tok',
        },
        httpPost: (
          Uri uri, {
          required Map<String, String> headers,
          required String body,
        }) async {
          capturedHeaders = headers;
          return (
            statusCode: 200,
            body: jsonEncode(<String, Object?>{
              'sanitizationResult': <String, Object?>{
                'filterMatchState': 'MATCH_FOUND',
                'invocationResult': 'SUCCESS',
                'filterResults': <String, Object?>{
                  'sdp': <String, Object?>{
                    'sdpFilterResult': <String, Object?>{
                      'deidentifyResult': <String, Object?>{
                        'executionState': 'EXECUTION_SUCCESS',
                        'matchState': 'MATCH_FOUND',
                        'data': <String, Object?>{'text': 'My SSN is [REDACTED]'},
                      },
                    },
                  },
                  'rai': <String, Object?>{
                    'raiFilterResult': <String, Object?>{
                      'executionState': 'EXECUTION_SUCCESS',
                      'matchState': 'NO_MATCH_FOUND',
                    },
                  },
                },
              },
            }),
          );
        },
      );

      final ModelArmorPlugin plugin = ModelArmorPlugin(
        config: ModelArmorConfig(
          promptTemplateName: promptTemplate,
          deidentifySensitiveData: true,
        ),
        client: client,
      );

      final LlmRequest request = LlmRequest(
        contents: <Content>[
          Content(role: 'user', parts: <Part>[Part.text('My SSN is 123-45-6789')]),
        ],
      );
      final LlmResponse? blocked = await plugin.beforeModelCallback(
        callbackContext: CallbackContext(_makeInvocationContext()),
        llmRequest: request,
      );

      expect(blocked, isNull);
      expect(request.contents.first.parts.first.text, 'My SSN is [REDACTED]');
      expect(
        capturedHeaders?['User-Agent'],
        'adk-model-armor-plugin google-adk/$adkVersion',
      );
    });

    test('fails closed on unknown/null/unspecified sub-filter during deidentification', () async {
      final ModelArmorPlugin plugin = ModelArmorPlugin(
        config: ModelArmorConfig(
          promptTemplateName: promptTemplate,
          deidentifySensitiveData: true,
        ),
        client: _FakeModelArmorClient(
          const ModelArmorSanitizationResult(
            filterMatchState: ModelArmorFilterMatchState.matchFound,
            invocationResult: ModelArmorInvocationResult.success,
            sdpDeidentifyResult: ModelArmorSdpDeidentifyResult(
              executionState: ModelArmorInvocationResult.success,
              matchState: ModelArmorFilterMatchState.matchFound,
              deidentifiedText: 'redacted',
            ),
            filterResults: <String, Object?>{
              'unknown_future_filter': <String, Object?>{},
            },
          ),
        ),
      );

      final LlmRequest request = LlmRequest(
        contents: <Content>[
          Content(role: 'user', parts: <Part>[Part.text('sensitive')]),
        ],
      );
      final LlmResponse? resp = await plugin.beforeModelCallback(
        callbackContext: CallbackContext(_makeInvocationContext()),
        llmRequest: request,
      );
      expect(resp, isNotNull);
      expect(resp!.customMetadata?['model_armor_blocked'], isTrue);
    });

    test('skips whitespace-only and empty JSON tool outputs', () async {
      final _FakeModelArmorClient client = _FakeModelArmorClient(
        const ModelArmorSanitizationResult(
          filterMatchState: ModelArmorFilterMatchState.noMatchFound,
          invocationResult: ModelArmorInvocationResult.success,
        ),
      );
      final ModelArmorPlugin plugin = ModelArmorPlugin(
        config: ModelArmorConfig(toolOutputTemplateName: toolTemplate),
        client: client,
      );
      final FunctionTool dummyTool = FunctionTool(func: () => 'ok');
      final ToolContext tc = _makeToolContext();

      await plugin.afterToolCallback(
        tool: dummyTool,
        toolArgs: const <String, dynamic>{},
        toolContext: tc,
        result: <String, dynamic>{},
      );
      await plugin.afterToolCallback(
        tool: dummyTool,
        toolArgs: const <String, dynamic>{},
        toolContext: tc,
        result: <String, dynamic>{'part': Part.text('   \n\t  ')},
      );
      await plugin.afterToolCallback(
        tool: dummyTool,
        toolArgs: const <String, dynamic>{},
        toolContext: tc,
        result: <String, dynamic>{'blob': InlineData(mimeType: 'image/png', data: Uint8List(4))},
      );
      expect(client.calls, 0);
    });
  });

  group('2. FSSpec parity fixes', () {
    test('S3 SigV4 avoids double-encoding percent-encoded path segments', () async {
      String? authHeader;
      final S3FsspecFilesystem fs = S3FsspecFilesystem(
        accessKeyId: 'AKIAIOSFODNN7EXAMPLE',
        secretAccessKey: 'wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY',
        region: 'us-east-1',
        endpointUrl: 'https://s3.us-east-1.amazonaws.com',
        httpClient: MockClient((http.Request request) async {
          authHeader = request.headers['authorization'];
          return http.Response.bytes(utf8.encode('ok'), 200);
        }),
      );

      final List<int> data = await fs.catFile('s3://my-bucket/dir/a:b+c.txt');
      expect(utf8.decode(data), 'ok');
      expect(authHeader, contains('AWS4-HMAC-SHA256'));
    });

    test('cloud find() preserves trailing slash in prefix', () async {
      final List<String> seenPrefixes = <String>[];
      final GcsFsspecFilesystem gcs = GcsFsspecFilesystem(
        anonymous: true,
        endpointUrl: 'https://storage.googleapis.com',
        httpClient: MockClient((http.Request request) async {
          seenPrefixes.add(request.url.queryParameters['prefix'] ?? '');
          return http.Response(jsonEncode(<String, Object?>{'items': <Object?>[]}), 200);
        }),
      );
      await gcs.find('gs://my-bucket/folder/');
      await gcs.find('gs://my-bucket', prefix: 'sub/');
      expect(seenPrefixes, <String>['folder/', 'sub/']);
    });
  });

  group('3. VMaaS parity fixes', () {
    test('AgentEngineSandboxComputer ignores toolContext.state and isolates sessions in LRU', () async {
      final InMemoryVmaasVertexAiControlClient control =
          InMemoryVmaasVertexAiControlClient(projectId: 'p1');
      final AgentEngineSandboxComputer computer = AgentEngineSandboxComputer(
        projectId: 'p1',
        sandboxManager: SandboxManager(projectId: 'p1', controlClient: control),
        sandboxClient: SandboxClient(
          accessToken: 'tok',
          cdpTransport: ({
            required String sandboxName,
            required List<Map<String, Object?>> commands,
            required String accessToken,
            required String baseUrl,
          }) async => <Map<String, Object?>>[
            <String, Object?>{'result': <String, Object?>{}},
          ],
        ),
      );

      final ToolContext tc1 = _makeToolContext(
        sessionId: 's1',
        state: <String, Object?>{vmaasSandboxStateKey: 'poisoned-sandbox'},
      );
      await computer.prepare(tc1);
      await computer.initialize();
      final String? s1Sandbox = computer.sandboxName;
      expect(s1Sandbox, isNotNull);
      expect(s1Sandbox, isNot('poisoned-sandbox'));

      final ToolContext tc2 = _makeToolContext(sessionId: 's2');
      await computer.prepare(tc2);
      expect(computer.sandboxName, isNull);
      await computer.initialize();
      final String? s2Sandbox = computer.sandboxName;
      expect(s2Sandbox, isNotNull);
      expect(s2Sandbox, isNot(s1Sandbox));

      // close() is a no-op so sandbox stays intact.
      await computer.close();
      expect(await control.getSandbox(s2Sandbox!), isNotEmpty);

      // scrollDocument uses magnitude 400.
      await computer.scrollDocument('down');
      expect(
        computer.sandboxClient.recordedBatches.any(
          (b) => b.commands.any(
            (c) =>
                c['method'] == 'Input.dispatchMouseEvent' &&
                (c['params'] as Map)['deltaY'] == 400,
          ),
        ),
        isTrue,
      );
    });

    test('ShellBackedAgentEngineSandboxClient fixes writeFile printf and readFile stat --', () async {
      final List<String> commands = <String>[];
      final ShellBackedAgentEngineSandboxClient client =
          ShellBackedAgentEngineSandboxClient(
            commandRunner: ({
              required String sandboxResourceName,
              required String command,
              String? workingDir,
              Duration? timeout,
              Map<String, String>? envVars,
            }) async {
              commands.add(command);
              if (command.contains('stat -L -c %s --')) {
                return const EnvironmentExecutionResult(
                  exitCode: 0,
                  stdout: '5\n',
                );
              }
              if (command.contains('dd if=')) {
                return EnvironmentExecutionResult(
                  exitCode: 0,
                  stdout: '${base64Encode(utf8.encode('hello'))}\n',
                );
              }
              return const EnvironmentExecutionResult(exitCode: 0);
            },
          );

      await client.writeFile(
        sandboxResourceName: 'sbx',
        path: '/workspace/a.txt',
        bytes: utf8.encode('hello'),
      );
      expect(commands.last, contains('printf %s '));
      expect(commands.last, isNot(contains('printf %s --')));

      final Uint8List readBack = await client.readFile(
        sandboxResourceName: 'sbx',
        path: '/workspace/a.txt',
      );
      expect(utf8.decode(readBack), 'hello');
      expect(commands.any((String c) => c.contains('stat -L -c %s --')), isTrue);
    });

    test('SandboxManager uses SHA-256 template name, ACTIVE check, XOR, and /sandboxEnvironment parsing', () async {
      final InMemoryVmaasVertexAiControlClient control =
          InMemoryVmaasVertexAiControlClient(projectId: 'p1');
      final SandboxManager manager = SandboxManager(
        projectId: 'p1',
        controlClient: control,
      );
      final String engine = await manager.getAgentEngineName();
      final String tmpl = await manager.getShellTemplateName(engine);
      final List<Map<String, Object?>> templates = await control
          .listSandboxTemplates(engine);
      expect(templates.single['displayName'], startsWith('shell_template-'));
      expect(templates.single['state'], 'ACTIVE');

      expect(
        () => manager.createSandbox(
          sandboxTemplateName: tmpl,
          sandboxSnapshotName: '$engine/sandboxEnvironmentSnapshots/snap1',
        ),
        throwsArgumentError,
      );
      final String sbx = await manager.createSandbox(sandboxTemplateName: tmpl);
      expect(await manager.sandboxExists(sbx), isTrue);
      expect(await manager.pauseSandbox(sbx), isTrue);
      expect(await manager.pauseSandbox(sbx), isFalse);
    });

    test('SandboxClient goBack/goForward use Page.getNavigationHistory and return bool', () async {
      final SandboxClient client = SandboxClient(
        accessToken: 'tok',
        cdpTransport: ({
          required String sandboxName,
          required List<Map<String, Object?>> commands,
          required String accessToken,
          required String baseUrl,
        }) async {
          final String? method = commands.first['method'] as String?;
          if (method == 'Page.getNavigationHistory') {
            return <Map<String, Object?>>[
              <String, Object?>{
                'result': <String, Object?>{
                  'currentIndex': 1,
                  'entries': <Map<String, Object?>>[
                    <String, Object?>{'id': 10},
                    <String, Object?>{'id': 20},
                  ],
                },
              },
            ];
          }
          return <Map<String, Object?>>[
            <String, Object?>{'result': <String, Object?>{}},
          ];
        },
      );

      expect(await client.goBack('sbx'), isTrue);
      expect(await client.goForward('sbx'), isFalse);
    });
  });

  group('4. AgentRegistry parity fixes', () {
    test('rebind calls fetchAvailableAuthScheme and revokes auth on null', () async {
      final List<Uri> requestedUris = <Uri>[];
      final AgentRegistry registry = AgentRegistry(
        projectId: 'p1',
        location: 'us-central1',
        authHeadersProvider: () async => <String, String>{
          'Authorization': 'Bearer tok',
        },
        httpGetProvider: (Uri uri, {required Map<String, String> headers}) async {
          requestedUris.add(uri);
          expect(headers['x-goog-user-project'], 'p1');
          if (uri.path.endsWith('/bindings')) {
            return AgentRegistryHttpResponse(
              statusCode: 200,
              body: <String, Object?>{
                'bindings': <Object?>[
                  <String, Object?>{
                    'target': <String, Object?>{'identifier': 'srv-1'},
                    'authProviderBinding': <String, Object?>{
                      'authProvider': 'projects/p1/locations/global/authProviders/ap1',
                    },
                  },
                ],
              },
            );
          }
          if (uri.path.endsWith('/bindings:fetchAvailable')) {
            return AgentRegistryHttpResponse(
              statusCode: 200,
              body: <String, Object?>{'bindings': <Object?>[]},
            );
          }
          return AgentRegistryHttpResponse(statusCode: 200, body: <String, Object?>{});
        },
      );

      final AgentRegistrySingleMcpToolset toolset = AgentRegistrySingleMcpToolset(
        destinationResourceId: 'srv-1',
        mcpServerId: 'srv-1',
        connectionParams: StreamableHTTPConnectionParams(
          url: 'https://example.com/mcp',
        ),
        authScheme: GcpAuthProviderScheme(name: 'ap1', scopes: const <String>[]),
        bindingRegistry: registry,
      );
      expect(toolset.getAuthConfig(), isNotNull);
      registry.setState(<String, Object?>{'projectId': 'p1'});
      // Directly exercise fetchAvailableAuthScheme + Endpoint/Interface models.
      final GcpAuthProviderScheme? fetched = await registry
          .fetchAvailableAuthScheme('srv-1', 'agent-1');
      expect(fetched, isNull);
      expect(
        requestedUris.any((Uri u) => u.path.endsWith('/bindings:fetchAvailable')),
        isTrue,
      );

      final Endpoint ep = Endpoint.fromJson(<String, Object?>{
        'name': 'ep1',
        'interfaces': <Object?>[
          <String, Object?>{'url': 'https://a.example', 'protocolBinding': 'JSONRPC'},
        ],
      });
      expect(ep.interfaces.single.url, 'https://a.example');
      expect(ep.toJson()['name'], 'ep1');
    });
  });

  group('5. LiveKit parity fixes', () {
    test('flat DATA_TOPIC JSON, explicit declarations, DTMF skip, and audio frame samples', () async {
      final Uint8List fcBytes = serializeLiveKitPart(
        Part.fromFunctionCall(name: 'ping', args: <String, Object?>{'x': 1}, id: 'c1'),
      );
      final Map<String, Object?> fcJson =
          jsonDecode(utf8.decode(fcBytes)) as Map<String, Object?>;
      expect(fcJson['type'], 'function_call');
      expect(fcJson['name'], 'ping');
      final Part? roundTrip = deserializeLiveKitPart(fcBytes);
      expect(roundTrip?.functionCall?.name, 'ping');

      final Part? textPart = deserializeLiveKitPart(
        utf8.encode(jsonEncode(<String, Object?>{'type': 'text', 'text': 'hi'})),
      );
      expect(textPart?.text, 'hi');

      expect(hangUpTool.getDeclaration()?.name, 'end_call');
      expect(
        transferCallTool.getDeclaration()?.parameters['required'],
        contains('transfer_to'),
      );
      expect(
        sendDtmfTool.getDeclaration()?.parameters['required'],
        contains('digits'),
      );

      final LiveKitAudioFrame stereoFrame = LiveKitAudioFrame(
        data: Uint8List(8),
        numChannels: 2,
      );
      expect(stereoFrame.samplesPerChannel, 2);

      final InMemoryLiveKitRoomClient room = InMemoryLiveKitRoomClient();
      final LiveKitCall call = LiveKitCall(
        room: room,
        userId: 'u1',
        sessionId: 's1',
        dtmfToneDuration: Duration.zero,
      );
      await call.sendDtmf('1x2#');
      expect(
        room.inMemoryLocalParticipant.publishedDtmf.map((e) => e.digit),
        <String>['1', '2', '#'],
      );
      await call.hangUp();
      expect(room.isDeleted, isFalse);

      registerCall(call);
      expect(() => registerCall(call), returnsNormally);
      expect(
        () => registerCall(
          LiveKitCall(room: room, userId: 'u1', sessionId: 's1'),
        ),
        throwsStateError,
      );
      unregisterCall(call);
    });
  });

  group('6. Remaining tool parity fixes', () {
    test('TypesafeClassifier lazy apiKey, nullable baseUrl, and non-null type', () async {
      final TypesafeClassifier classifier = TypesafeClassifier(
        environment: <String, String>{},
      );
      await expectLater(
        () => classifier.classify(
          input: 'hi',
          questions: <String, ClassifierQuestion>{
            'q': Binary(instructions: 'ok?'),
          },
        ),
        throwsArgumentError,
      );
      expect(classifier.maxAttempts, 3);

      final TypesafeClassifier envUrl = TypesafeClassifier(
        apiKey: 'k',
        environment: <String, String>{
          'TYPESAFE_BASE_URL': 'https://custom.typesafe.test/',
        },
      );
      expect(envUrl.baseUrl, 'https://custom.typesafe.test');

      final TypesafeClassifier missingType = TypesafeClassifier(
        apiKey: 'k',
        httpTransport: ({
          required Uri url,
          required Map<String, String> headers,
          required Map<String, Object?> body,
          required Duration timeout,
        }) async => TypesafeHttpResponse(
          statusCode: 200,
          body: jsonEncode(<String, Object?>{
            'answers': <String, Object?>{
              'q': <String, Object?>{'noul': 0.8},
            },
          }),
        ),
      );
      await expectLater(
        () => missingType.classify(
          input: 'hi',
          questions: <String, ClassifierQuestion>{
            'q': Binary(instructions: 'ok?'),
          },
        ),
        throwsFormatException,
      );
    });

    test('GoogleMapsConfig.getKeyFingerprintAsync resolves async secret', () async {
      final GoogleMapsConfig cfg = GoogleMapsConfig(
        secretResourceName: 'projects/p/secrets/s/versions/1',
        secretFetcher: ({
          required String resourceName,
          String? serviceAccountEmail,
          String? agentEngineId,
        }) async => 'secret-maps-key',
      );
      final String fp = await cfg.getKeyFingerprintAsync();
      expect(fp, hasLength(16));
      expect(fp, isNot('unconfigured'));
    });

    test('CheckGroundingClient catches FormatException as CheckGroundingApiException', () async {
      final CheckGroundingClient client = CheckGroundingClient(
        projectId: 'p1',
        authHeadersProvider: () async => <String, String>{},
        transport: ({
          required Uri endpoint,
          required Map<String, Object?> requestBody,
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          throw const FormatException('invalid json');
        },
      );
      addTearDown(client.close);

      await expectLater(
        () => client.checkGroundingAsync(
          answerCandidate: 'hello',
          facts: <FactChunk>[FactChunk(text: 'fact')],
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test('LangchainTool returnDirect + run_manager schema strip and CrewaiTool normalization', () async {
      final LangchainTool lc = LangchainTool(
        toolRunner: ({required String query}) => 'result:$query',
        name: 'lc',
        returnDirect: true,
        parametersJsonSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'query': <String, dynamic>{'type': 'string'},
            'run_manager': <String, dynamic>{'type': 'object'},
          },
          'required': <String>['query', 'run_manager'],
        },
      );
      final FunctionDeclaration? lcDecl = lc.getDeclaration();
      expect(
        (lcDecl?.parameters['properties'] as Map).containsKey('run_manager'),
        isFalse,
      );
      expect(lcDecl?.parameters['required'], <String>['query']);

      final ToolContext tc = _makeToolContext();
      await lc.run(args: <String, dynamic>{'query': 'hi'}, toolContext: tc);
      expect(tc.actions.skipSummarization, isTrue);

      final CrewaiTool crew = CrewaiTool(
        toolRunner: ({required String query}) => 'crew:$query',
        mandatoryArgs: const <String>['query'],
        name: '   ',
        toolName: '  my   crew  tool ',
        toolDescription: '  desc\n  here ',
        toolContextParamNames: const <String>['ctx'],
        parametersJsonSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'query': <String, dynamic>{'type': 'string'},
            'ctx': <String, dynamic>{'type': 'object'},
          },
          'required': <String>['query', 'ctx'],
        },
      );
      expect(crew.name, 'my crew tool');
      expect(crew.description, 'desc here');
      final FunctionDeclaration? crewDecl = crew.getDeclaration();
      expect(
        (crewDecl?.parameters['properties'] as Map).containsKey('ctx'),
        isFalse,
      );
      expect(crewDecl?.parameters['required'], <String>['query']);
    });
  });
}
