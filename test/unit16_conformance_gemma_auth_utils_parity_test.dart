import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/models/conformance_replay_llm.dart';
import 'package:adk_dart/src/plugins/conformance/conformance_recordings_plugin.dart';
import 'package:adk_dart/src/plugins/conformance/conformance_recordings_schema.dart';
import 'package:adk_dart/src/plugins/conformance/conformance_replay_plugin.dart';
import 'package:test/test.dart';

class _ErrorAgent extends BaseAgent {
  _ErrorAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    throw StateError('boom from subagent');
  }
}

void main() {
  group('Unit 16 ConformanceReplayLlm & Conformance plugins', () {
    test(
      'ConformanceReplayLlm normalizes schema, tool config, and fenced relayed content',
      () async {
        final LlmRequest recordedRequest = LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[
            Content(
              role: 'user',
              parts: <Part>[
                Part.text('For context:'),
                Part.text('[helper] said: hello world'),
              ],
            ),
          ],
          config: GenerateContentConfig(
            httpOptions: HttpOptions(
              headers: <String, String>{'authorization': 'Bearer secret'},
            ),
            labels: <String, String>{'env': 'prod'},
            tools: <ToolDeclaration>[
              ToolDeclaration(
                functionDeclarations: <FunctionDeclaration>[
                  FunctionDeclaration(
                    name: 'transfer_to_agent',
                    description: 'Old description',
                    parameters: <String, Object?>{
                      'type': 'Type.OBJECT',
                      'title': 'IgnoredTitle',
                      'properties': <String, Object?>{
                        'agent_name': <String, Object?>{
                          'anyOf': <Object?>[
                            <String, Object?>{'type': 'STRING'},
                            <String, Object?>{'type': 'NULL'},
                          ],
                          'description': 'Target agent',
                          'default': 'a',
                        },
                      },
                    },
                    response: <String, Object?>{'type': 'OBJECT'},
                  ),
                ],
              ),
            ],
          ),
        );

        final LlmRequest currentRequest = LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[
            Content(
              role: 'user',
              parts: <Part>[
                Part.text(otherAgentContextPreamble),
                Part.text(
                  '[helper] said:\n$quotedContentBegin\nhello world\n$quotedContentEnd',
                ),
              ],
            ),
          ],
          config: GenerateContentConfig(
            tools: <ToolDeclaration>[
              ToolDeclaration(
                functionDeclarations: <FunctionDeclaration>[
                  FunctionDeclaration(
                    name: 'transfer_to_agent',
                    description: 'Transfer the question to another agent.',
                    parameters: <String, Object?>{
                      'type': 'object',
                      'properties': <String, Object?>{
                        'agent_name': <String, Object?>{
                          'type': 'string',
                          'nullable': true,
                        },
                      },
                    },
                  ),
                ],
              ),
            ],
          ),
        );

        final ConformanceRecordings recordings = ConformanceRecordings(
          recordings: <ConformanceRecording>[
            ConformanceRecording(
              userMessageIndex: 0,
              agentName: 'root',
              llmRecording: ConformanceLlmRecording(
                llmRequest: serializeLlmRequest(recordedRequest),
                llmResponses: <ConformanceJson>[
                  serializeLlmResponse(
                    LlmResponse(content: Content.modelText('replayed!')),
                  ),
                ],
              ),
            ),
          ],
        );

        final ConformanceReplayLlm llm = ConformanceReplayLlm(
          agentName: 'root',
          config: <String, Object?>{
            '_adk_replay_recordings': recordings.toJson(),
            'user_message_index': 0,
            'current_replay_index': 0,
          },
        );

        final List<LlmResponse> responses = await llm
            .generateContent(currentRequest)
            .toList();
        expect(responses, hasLength(1));
        expect(responses.first.content?.parts.first.text, 'replayed!');
      },
    );

    test(
      'ConformanceRecordingsPlugin strips config.http_options and validates streaming_mode',
      () async {
        final Directory tempDir = Directory.systemTemp.createTempSync(
          'u16_rec_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final ConformanceRecordingsPlugin plugin =
            ConformanceRecordingsPlugin();
        final InvocationContext ctx = InvocationContext(
          invocationId: 'inv-1',
          agent: LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
          sessionService: InMemorySessionService(),
          session: Session(id: 's', appName: 'app', userId: 'u'),
        );
        final CallbackContext cbCtx = CallbackContext(ctx);
        cbCtx.state['_adk_recordings_config'] = <String, Object?>{
          'dir': tempDir.path,
          'user_message_index': 0,
          'streaming_mode': 'none',
        };

        await plugin.beforeRunCallback(invocationContext: ctx);
        await plugin.beforeModelCallback(
          callbackContext: cbCtx,
          llmRequest: LlmRequest(
            contents: <Content>[Content.userText('hi')],
            config: GenerateContentConfig(
              httpOptions: HttpOptions(
                headers: <String, String>{'authorization': 'Bearer secret-xyz'},
              ),
            ),
          ),
        );
        await plugin.afterModelCallback(
          callbackContext: cbCtx,
          llmResponse: LlmResponse(content: Content.modelText('ok')),
        );
        await plugin.afterRunCallback(invocationContext: ctx);

        final File recFile = File(
          '${tempDir.path}${Platform.pathSeparator}generated-recordings.yaml',
        );
        expect(recFile.existsSync(), isTrue);
        final String yamlText = recFile.readAsStringSync();
        expect(yamlText, isNot(contains('http_options')));
        expect(yamlText, isNot(contains('secret-xyz')));

        // Invalid streaming_mode throws
        cbCtx.state['_adk_recordings_config'] = <String, Object?>{
          'dir': tempDir.path,
          'user_message_index': 0,
          'streaming_mode': 'bidi',
        };
        expect(
          () => plugin.beforeRunCallback(invocationContext: ctx),
          throwsArgumentError,
        );

        // onToolErrorCallback throws if state not initialized
        final InvocationContext ctx2 = InvocationContext(
          invocationId: 'inv-2',
          agent: LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
          sessionService: InMemorySessionService(),
          session: Session(id: 's2', appName: 'app', userId: 'u'),
        );
        final ToolContext toolCtx2 = Context(ctx2, functionCallId: 'fc-1');
        toolCtx2.state['_adk_recordings_config'] = <String, Object?>{
          'dir': tempDir.path,
          'user_message_index': 0,
        };
        expect(
          () => plugin.onToolErrorCallback(
            tool: FunctionTool(name: 't', description: 'd', func: (_) => 1),
            toolArgs: <String, dynamic>{},
            toolContext: toolCtx2,
            error: const FormatException('fail'),
          ),
          throwsStateError,
        );
      },
    );

    test(
      'ConformanceReplayPlugin verifies first, runs non-AgentTool, and checks missing file',
      () async {
        final Directory tempDir = Directory.systemTemp.createTempSync(
          'u16_rep_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final ConformanceReplayPlugin plugin = ConformanceReplayPlugin();
        final InvocationContext ctx = InvocationContext(
          invocationId: 'inv-rep-missing',
          agent: LlmAgent(name: 'a', model: 'm'),
          sessionService: InMemorySessionService(),
          session: Session(id: 's', appName: 'app', userId: 'u'),
        );
        final CallbackContext cbCtx = CallbackContext(ctx);
        cbCtx.state['_adk_replay_config'] = <String, Object?>{
          'dir': tempDir.path,
          'user_message_index': 0,
          'streaming_mode': 'none',
        };
        expect(
          () => plugin.beforeRunCallback(invocationContext: ctx),
          throwsA(isA<ReplayConfigError>()),
        );

        final File recFile = File(
          '${tempDir.path}${Platform.pathSeparator}generated-recordings.yaml',
        );
        recFile.writeAsStringSync('''
recordings:
  - user_message_index: 0
    agent_name: a
    tool_recording:
      tool_call:
        name: my_tool
        args:
          x: 1
      tool_response:
        response:
          recorded: true
''');
        bool toolWasCalled = false;
        final FunctionTool tool = FunctionTool(
          name: 'my_tool',
          description: 'd',
          func: (Map<String, dynamic> args) {
            toolWasCalled = true;
            return <String, Object?>{'recorded': false};
          },
        );
        await plugin.beforeRunCallback(invocationContext: ctx);
        final Map<String, dynamic>? result = await plugin.beforeToolCallback(
          tool: tool,
          toolArgs: <String, dynamic>{'x': 1},
          toolContext: Context(ctx, functionCallId: 'fc-1'),
        );
        expect(toolWasCalled, isTrue);
        expect(result?['recorded'], isTrue);
      },
    );
  });

  group('Unit 16 Gemma parity', () {
    test('Gemma extends Gemini, uses geminiApi, and typedef GemmaLlm', () {
      final Gemma gemma = Gemma(model: 'gemma-3-27b-it');
      expect(gemma, isA<Gemini>());
      expect(gemma, isA<GemmaFunctionCallingMixin>());
      expect(gemma, isA<GemmaLlm>());
      expect(gemma.apiBackend, GoogleLLMVariant.geminiApi);
      expect(Gemma.supportedModels().map((RegExp r) => r.pattern), <String>[
        r'gemma-.*',
      ]);
    });

    test('Gemma serializes response & behavior and parses GemmaFunctionCallModel', () async {
      LlmRequest? captured;
      final Gemma gemma = Gemma(
        generateHook: (LlmRequest request, bool stream) async* {
          captured = request;
          yield LlmResponse(
            content: Content.modelText(
              '{"function":"my_fn","args":{"k":"v"}}',
            ),
          );
        },
      );

      final LlmRequest req = LlmRequest(
        contents: <Content>[
          Content.userText('hi'),
          Content(
            role: 'user',
            parts: <Part>[
              Part(
                functionResponse: FunctionResponse(name: 'prev_fn', response: null),
              ),
            ],
          ),
        ],
        config: GenerateContentConfig(
          tools: <ToolDeclaration>[
            ToolDeclaration(
              functionDeclarations: <FunctionDeclaration>[
                FunctionDeclaration(
                  name: 'my_fn',
                  description: 'desc',
                  parameters: <String, Object?>{'type': 'object'},
                  response: <String, Object?>{'type': 'string'},
                  behavior: ToolBehavior.blocking,
                ),
              ],
            ),
          ],
        ),
      );

      final LlmResponse res = await gemma.generateContent(req).first;
      expect(res.content?.parts.first.functionCall?.name, 'my_fn');
      expect(res.content?.parts.first.functionCall?.args['k'], 'v');

      final String promptText = captured!.contents.first.parts.first.text!;
      expect(promptText, contains('"response":{"type":"string"}'));
      expect(promptText, contains('"behavior":"blocking"'));
      expect(
        captured!.contents[2].parts.first.text,
        contains(
          'produced:\n'
          '<<<BEGIN_QUOTED_AGENT_CONTENT>>>\n'
          '{}\n'
          '<<<END_QUOTED_AGENT_CONTENT>>>',
        ),
      );
    });
  });

  group('Unit 16 AgentTool parity', () {
    test('AgentToolConfig and AgentTool.fromConfig resolve sub-agent', () {
      final LlmAgent sub = LlmAgent(
        name: 'helper',
        model: 'gemini-2.5-flash',
        description: 'Helps',
      );
      final AgentToolConfig cfg = AgentToolConfig.fromJson(<String, Object?>{
        'agent': <String, Object?>{'code': 'my.helper'},
        'skip_summarization': true,
        'include_plugins': false,
        'propagate_grounding_metadata': true,
      });
      expect(cfg.skipSummarization, isTrue);
      expect(cfg.includePlugins, isFalse);
      expect(cfg.propagateGroundingMetadata, isTrue);

      final AgentTool tool = AgentTool.fromConfig(
        cfg,
        resolvers: AgentConfigResolvers(
          symbolResolver: (String name) => name == 'my.helper' ? sub : null,
        ),
      );
      expect(tool.agent, same(sub));
      expect(tool.skipSummarization, isTrue);
      expect(tool.includePlugins, isFalse);
      expect(tool.propagateGroundingMetadata, isTrue);
    });

    test('SingleTurnAgentTool catches sub-agent errors', () async {
      final _ErrorAgent errAgent = _ErrorAgent(name: 'err_agent');
      final SingleTurnAgentTool tool = SingleTurnAgentTool(agent: errAgent);
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-err',
        agent: LlmAgent(name: 'parent', model: 'gemini-2.5-flash'),
        sessionService: InMemorySessionService(),
        session: Session(id: 's', appName: 'app', userId: 'u'),
      );
      final Object? res = await tool.run(
        args: <String, dynamic>{'request': 'go'},
        toolContext: Context(ctx, functionCallId: 'fc-1'),
      );
      expect(res, isA<Map<String, dynamic>>());
      expect((res! as Map<String, dynamic>)['error'], contains('err_agent'));
    });

    test('AgentTool validates outputSchema and sorts args without request key', () async {
      final LlmAgent sub = LlmAgent(
        name: 'json_agent',
        model: Gemini(
          generateHook: (LlmRequest req, bool stream) async* {
            final String userText = req.contents.last.parts.first.text!;
            expect(userText, '{"a":1,"b":2}');
            yield LlmResponse(
              content: Content.modelText('{"answer": 42}'),
              groundingMetadata: <String, Object?>{'source': 'g'},
            );
            yield LlmResponse(
              content: Content.modelText('{"answer": 99}'),
              groundingMetadata: null,
            );
          },
        ),
        outputSchema: <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'answer': <String, Object?>{'type': 'integer'},
          },
          'required': <String>['answer'],
        },
      );
      final AgentTool tool = AgentTool(
        agent: sub,
        propagateGroundingMetadata: true,
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-out',
        agent: LlmAgent(name: 'parent', model: 'gemini-2.5-flash'),
        sessionService: InMemorySessionService(),
        session: Session(id: 's', appName: 'app', userId: 'u'),
        runConfig: RunConfig(
          supportCfc: true,
          streamingMode: StreamingMode.sse,
        ),
      );
      final ToolContext toolCtx = Context(ctx, functionCallId: 'fc-1');
      final Object? result = await tool.run(
        args: <String, dynamic>{'b': 2, 'a': 1},
        toolContext: toolCtx,
      );
      expect(result, <String, Object?>{'answer': 99});
      // Last content event had groundingMetadata: null, so temp:_adk_grounding_metadata was not set.
      expect(toolCtx.state['temp:_adk_grounding_metadata'], isNull);
    });
  });

  group('Unit 16 AuthCredential, mTLS, and GCP metadata utils', () {
    test('AuthCredential redacts secrets in toString and redactCredentialSecrets', () {
      expect(credentialSecretKeys, contains('apiKey'));
      expect(credentialSecretKeys, contains('private_key'));

      final OAuth2Auth oauth = OAuth2Auth.fromJson(<String, Object?>{
        'client_id': 'cid',
        'client_secret': 'super-secret',
        'access_token': 'tok-123',
        'token_endpoint_auth_method': 'client_secret_post',
      });
      expect(oauth.toString(), isNot(contains('super-secret')));
      expect(oauth.toString(), isNot(contains('tok-123')));
      expect(
        () => OAuth2Auth(tokenEndpointAuthMethod: 'invalid_method'),
        throwsArgumentError,
      );

      final ServiceAccount sa = ServiceAccount.fromJson(<String, Object?>{
        'use_default_credential': true,
      });
      expect(sa.scopes, isNull);
      final ServiceAccount sa2 = sa.copyWith(scopes: <String>['s1']);
      expect(sa2.scopes, <String>['s1']);

      final Object? redacted = redactCredentialSecrets(<String, Object?>{
        'authConfig': <String, Object?>{
          'rawAuthCredential': <String, Object?>{
            'authType': 'apiKey',
            'apiKey': 'secret-key',
          },
        },
      });
      final Map<String, Object?> authCfg =
          (redacted! as Map<String, Object?>)['authConfig']!
              as Map<String, Object?>;
      final Map<String, Object?> rawCred =
          authCfg['rawAuthCredential']! as Map<String, Object?>;
      expect(rawCred.containsKey('apiKey'), isFalse);
    });

    test('mtls_utils resolves endpoints, exclusions, and host guard', () {
      expect(MtlsEndpoint.parse('always'), MtlsEndpoint.always);
      expect(
        getApiEndpoint(
          'us',
          'secretmanager.{location}.rep.googleapis.com',
          'secretmanager.{location}.rep.mtls.googleapis.com',
          environment: <String, String>{
            'GOOGLE_API_USE_MTLS_ENDPOINT': 'always',
          },
        ),
        'secretmanager.us.rep.googleapis.com',
      );
      expect(
        getApiEndpoint(
          'us-central1',
          'secretmanager.{location}.rep.googleapis.com',
          'secretmanager.{location}.rep.mtls.googleapis.com',
          environment: <String, String>{
            'GOOGLE_API_USE_MTLS_ENDPOINT': 'always',
          },
        ),
        'secretmanager.us-central1.rep.mtls.googleapis.com',
      );
      expect(
        effectiveGoogleApisEndpoint('https://aiplatform.googleapis.com/v1'),
        'https://aiplatform.mtls.googleapis.com/v1',
      );
      expect(
        plainGoogleApisUrl('https://aiplatform.mtls.googleapis.com/v1'),
        'https://aiplatform.googleapis.com/v1',
      );
      expect(
        getClientCertSecurityContext(
          url: 'https://example.com/api',
          certPath: 'cert.pem',
          keyPath: 'key.pem',
          environment: <String, String>{
            'GOOGLE_API_USE_CLIENT_CERTIFICATE': 'true',
          },
        ),
        isNull,
      );
    });

    test('gcp_metadata resolves enterprise setting and defaults', () async {
      resetGcpMetadataCacheForTesting();
      expect(
        getEnterpriseSetting(
          environment: <String, String>{'GOOGLE_GENAI_USE_ENTERPRISE': 'true'},
        ),
        isTrue,
      );
      expect(
        await getGcpClientDefaults(
          environment: <String, String>{
            'GOOGLE_GENAI_USE_ENTERPRISE': 'true',
            'GOOGLE_API_KEY': 'key',
          },
        ),
        isEmpty,
      );

      final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest req) async {
        req.response.statusCode = 200;
        req.response.headers.set('Metadata-Flavor', 'Google');
        req.response.write('test-proj');
        await req.response.close();
      });
      // Sanity check that Gemini.resolveGcpClientDefaults skips when apiKey/project is set
      final Gemini gemini = Gemini(
        environment: <String, String>{
          'GOOGLE_GENAI_USE_ENTERPRISE': 'true',
          'GOOGLE_CLOUD_PROJECT': 'explicit-proj',
        },
      );
      expect(await gemini.resolveGcpClientDefaults(), isEmpty);
      expect(utf8.decode(utf8.encode('test-proj')), 'test-proj');
    });
  });
}
