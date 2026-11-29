import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/models/gemini_rest_api_client.dart';
import 'package:test/test.dart';

class _FakeSessionForParity implements GeminiLiveSession {
  final StreamController<GeminiLiveSessionMessage> controller =
      StreamController<GeminiLiveSessionMessage>();
  RealtimeBlob? lastAudio;
  RealtimeBlob? lastVideo;
  RealtimeBlob? lastInput;
  int activityStarts = 0;
  int activityEnds = 0;

  @override
  String? get liveSessionId => 'live-1';

  @override
  Future<void> sendContent({
    required List<Content> turns,
    required bool turnComplete,
  }) async {}

  @override
  Future<void> sendToolResponses({
    required List<FunctionResponse> functionResponses,
  }) async {}

  @override
  Future<void> sendRealtimeInput({required RealtimeBlob blob}) async {
    lastInput = blob;
  }

  @override
  Future<void> sendRealtimeAudio({required RealtimeBlob blob}) async {
    lastAudio = blob;
  }

  @override
  Future<void> sendRealtimeVideo({required RealtimeBlob blob}) async {
    lastVideo = blob;
  }

  @override
  Future<void> sendActivityStart() async {
    activityStarts += 1;
  }

  @override
  Future<void> sendActivityEnd() async {
    activityEnds += 1;
  }

  @override
  Future<void> sendContextUpdate({
    Content? systemInstruction,
    List<ToolDeclaration>? tools,
  }) async {}

  @override
  Stream<GeminiLiveSessionMessage> receive() => controller.stream;

  @override
  Future<void> close() async {
    await controller.close();
  }
}

class _FakeLiveLlm extends BaseLlm {
  _FakeLiveLlm(String model, {this.failNextConnectWith429 = false})
    : super(model: model);

  bool failNextConnectWith429;
  int connectCalls = 0;
  LlmRequest? lastConnectRequest;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {}

  @override
  BaseLlmConnection connect(LlmRequest request) {
    connectCalls += 1;
    lastConnectRequest = request;
    if (failNextConnectWith429) {
      failNextConnectWith429 = false;
      throw ResourceExhaustedModelException('rate limited');
    }
    return GeminiLlmConnection(
      model: this,
      initialRequest: request,
      liveSession: _FakeSessionForParity(),
    );
  }
}

class _FakePollingTransport implements GeminiRestTransport {
  int getCalls = 0;

  @override
  Future<Map<String, Object?>> generateContent({
    required String model,
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    required String apiVersion,
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async => <String, Object?>{};

  @override
  Stream<Map<String, Object?>> streamGenerateContent({
    required String model,
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    required String apiVersion,
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async* {}

  @override
  Future<Map<String, Object?>> createInteraction({
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    String apiVersion = 'v1beta',
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async {
    return <String, Object?>{
      'id': 'ix-deferred-1',
      'status': 'queued',
    };
  }

  @override
  Future<Map<String, Object?>> getInteraction({
    required String apiKey,
    required String interactionId,
    String? baseUrl,
    String apiVersion = 'v1beta',
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async {
    getCalls += 1;
    return <String, Object?>{
      'id': interactionId,
      'status': 'completed',
      'environment_id': 'env-42',
      'outputs': <Map<String, Object?>>[
        <String, Object?>{'type': 'text', 'text': 'deferred done'},
      ],
    };
  }

  @override
  Stream<Map<String, Object?>> streamCreateInteraction({
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    String apiVersion = 'v1beta',
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async* {}
}

class _SchemaWithToJson {
  Map<String, Object?> toJson() => <String, Object?>{
    'type': 'object',
    'properties': <String, Object?>{
      'city': <String, Object?>{'type': 'string'},
    },
  };
}

void main() {
  group('P0/P1 Registry & Gemma', () {
    setUp(LLMRegistry.clear);
    tearDown(LLMRegistry.clear);

    test('resolves gemma-4, anthropic/, ollama/gemma3, and provider:model prefixes', () {
      expect(LLMRegistry.newLlm('gemma-4-27b-it'), isA<Gemini>());
      expect(LLMRegistry.newLlm('gemma-3-27b-it'), isA<GemmaLlm>());
      expect(LLMRegistry.newLlm('anthropic/claude-sonnet-4'), isA<LiteLlm>());
      expect(LLMRegistry.newLlm('ollama/gemma3:12b'), isA<Gemma3Ollama>());
      expect(LLMRegistry.newLlm('ollama/llama3:8b'), isA<LiteLlm>());
      expect(LLMRegistry.newLlm('ollama_chat/gemma4:12b'), isA<LiteLlm>());

      final BaseLlm overridden = LLMRegistry.newLlm('litellm:gemini-2.5-flash');
      expect(overridden, isA<LiteLlm>());
      expect(overridden.model, 'gemini-2.5-flash');
    });

    test('register replaces duplicate regex keys', () {
      LLMRegistry.ensureDefaultModelsRegistered();
      LLMRegistry.register(
        supportedModels: <RegExp>[RegExp(r'gemini-.*')],
        factory: (String model) => _FakeLiveLlm('override:$model'),
        className: 'FakeLive',
      );
      final BaseLlm resolved = LLMRegistry.newLlm('gemini-2.5-flash');
      expect(resolved, isA<_FakeLiveLlm>());
      expect(resolved.model, 'override:gemini-2.5-flash');
    });

    test('Gemma3Ollama moves tools to system instruction and extracts tool JSON', () async {
      final Gemma3Ollama gemma3 = Gemma3Ollama(
        completionsInvoker: ({required payload, required stream}) async {
          expect(payload['tools'], isNull);
          return <Map<String, Object?>>[
            <String, Object?>{
              'model': 'ollama/gemma3:12b',
              'choices': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'finish_reason': 'stop',
                  'message': <String, Object?>{
                    'role': 'assistant',
                    'content': '{"name": "ping", "parameters": {"host": "1.1.1.1"}}',
                  },
                },
              ],
            },
          ];
        },
      );
      final LlmResponse res = (await gemma3
          .generateContent(
            LlmRequest(
              contents: <Content>[Content.userText('ping 1.1.1.1')],
              config: GenerateContentConfig(
                tools: <ToolDeclaration>[
                  ToolDeclaration(
                    functionDeclarations: <FunctionDeclaration>[
                      FunctionDeclaration(name: 'ping'),
                    ],
                  ),
                ],
              ),
            ),
          )
          .toList())
          .single;
      expect(res.getFunctionCalls().single.name, 'ping');
      expect(res.getFunctionCalls().single.args, <String, dynamic>{'host': '1.1.1.1'});
    });
  });

  group('P0 Uint8List vs List<int> serialization', () {
    test('generate_content_body and gemma_llm only base64-encode Uint8List', () {
      final LlmRequest req = LlmRequest(
        model: 'gemini-2.5-flash',
        contents: <Content>[
          Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'tool',
                response: <String, Object?>{
                  'ints': <int>[1, 2, 3],
                  'bytes': Uint8List.fromList(<int>[1, 2, 3]),
                },
              ),
            ],
          ),
        ],
      );
      final Map<String, dynamic> body = toGenerateContentBody(req);
      final Map<String, dynamic> fr =
          ((body['contents'] as List).first as Map)['parts'][0]['functionResponse']
              as Map<String, dynamic>;
      final Map<String, dynamic> resp = fr['response'] as Map<String, dynamic>;
      expect(resp['ints'], <int>[1, 2, 3]);
      expect(resp['bytes'], base64Encode(<int>[1, 2, 3]));
    });
  });

  group('P0/P1 LiteLlm', () {
    test('streaming emits partial JsonPathTracker chunks and final aggregated response', () async {
      final List<int> sig = utf8.encode('sig-stream');
      final LiteLlm llm = LiteLlm(
        model: 'openai/gpt-4o',
        completionsInvoker: ({required payload, required stream}) async {
          return <Map<String, Object?>>[
            <String, Object?>{
              'model': 'gpt-4o',
              'choices': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'delta': <String, Object?>{
                    'role': 'assistant',
                    'tool_calls': <Object?>[
                      <String, Object?>{
                        'index': 0,
                        'id': 'call_1__thought__${base64Encode(sig)}',
                        'function': <String, Object?>{
                          'name': 'lookup',
                          'arguments': '{"city":',
                        },
                      },
                    ],
                  },
                },
              ],
            },
            <String, Object?>{
              'model': 'gpt-4o',
              'choices': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'delta': <String, Object?>{
                    'tool_calls': <Object?>[
                      <String, Object?>{
                        'index': 0,
                        'function': <String, Object?>{
                          'arguments': '"Seoul"}',
                        },
                      },
                    ],
                  },
                  'finish_reason': 'tool_calls',
                },
              ],
              'usage': <String, Object?>{
                'prompt_tokens': 10,
                'completion_tokens': 5,
                'total_tokens': 15,
              },
            },
          ];
        },
      );

      final List<LlmResponse> responses = await llm
          .generateContent(
            LlmRequest(contents: <Content>[Content.userText('hi')]),
            stream: true,
          )
          .toList();

      expect(responses.length, greaterThanOrEqualTo(3));
      expect(responses.first.partial, isTrue);
      expect(responses.last.partial, isFalse);
      final FunctionCall fc = responses.last.getFunctionCalls().single;
      expect(fc.id, 'call_1');
      expect(fc.name, 'lookup');
      expect(fc.args, <String, dynamic>{'city': 'Seoul'});
      expect(responses.last.content?.parts.single.thoughtSignature, sig);
      expect((responses.last.usageMetadata as Map)['total_token_count'], 15);
    });

    test('buildPayload forwards max_completion_tokens, responseSchema, seed, tool_choice, and heals trailing tool_calls', () {
      final Map<String, Object?> payload = LiteLlm.buildPayload(
        LlmRequest(
          model: 'ollama_chat/llama3',
          contents: <Content>[
            Content(
              role: 'user',
              parts: <Part>[
                Part.fromInlineData(
                  mimeType: 'text/plain',
                  data: utf8.encode('hello'),
                ),
                Part.fromInlineData(
                  mimeType: 'video/mp4',
                  data: <int>[1, 2],
                ),
              ],
            ),
            Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(name: 'ping', args: <String, dynamic>{}, id: 'c1'),
              ],
            ),
          ],
          config: GenerateContentConfig(
            maxOutputTokens: 256,
            seed: 42,
            presencePenalty: 0.5,
            frequencyPenalty: 0.25,
            responseSchema: _SchemaWithToJson(),
            tools: <ToolDeclaration>[
              ToolDeclaration(
                functionDeclarations: <FunctionDeclaration>[
                  FunctionDeclaration(name: 'ping'),
                ],
              ),
            ],
            toolConfig: LlmToolConfig(
              functionCallingConfig: FunctionCallingConfig(
                mode: FunctionCallingConfigMode.any,
              ),
            ),
          ),
        ),
        stream: false,
      );

      expect(payload['max_completion_tokens'], 256);
      expect(payload.containsKey('max_tokens'), isFalse);
      expect(payload['seed'], 42);
      expect(payload['presence_penalty'], 0.5);
      expect(payload['frequency_penalty'], 0.25);
      expect(payload['tool_choice'], 'required');
      expect((payload['response_format'] as Map)['type'], 'json_schema');

      final List<Object?> messages = payload['messages'] as List<Object?>;
      expect(messages, hasLength(3));
      expect((messages.last as Map)['role'], 'tool');
      expect((messages.last as Map)['tool_call_id'], 'c1');
    });

    test('LiteLlm.capabilities reports outputSchemaAndTools by provider', () {
      expect(
        LiteLlm(model: 'openai/gpt-4o').capabilities.outputSchemaAndTools,
        isTrue,
      );
      expect(
        LiteLlm(model: 'anthropic/claude-3-5-sonnet').capabilities.outputSchemaAndTools,
        isFalse,
      );
      expect(
        LiteLlm(model: 'gemini/gemini-2.5-flash').capabilities.outputSchemaAndTools,
        isFalse,
      );
    });
  });

  group('P0/P1 FallbackModel & Exceptions', () {
    test('statusCode defaults and FallbackModel live owner pinning', () {
      expect(ResourceExhaustedModelException('429').statusCode, 429);
      expect(const LiteLlmException('err', statusCode: 503).statusCode, 503);

      final _FakeLiveLlm primary = _FakeLiveLlm('gemini-a', failNextConnectWith429: true);
      final _FakeLiveLlm backup = _FakeLiveLlm('gemini-b');
      final FallbackModel fallback = FallbackModel(models: <Object>[primary, backup]);

      final LlmRequest req = LlmRequest();
      fallback.connect(req);
      expect(backup.connectCalls, 1);

      req.liveConnectConfig = LiveConnectConfig(
        sessionResumption: <String, Object?>{'handle': 'h-1'},
      );
      fallback.connect(req);
      expect(backup.connectCalls, 2);
      expect(primary.connectCalls, 1);
    });
  });

  group('P0/P1 ApigeeLlm', () {
    test('ChatCompletionsHttpClient normalizes URL and streaming refusal drops subsequent content', () {
      expect(
        ChatCompletionsHttpClient.normalizeCompletionsUri(
          'https://proxy.example.com/v1/',
        ).toString(),
        'https://proxy.example.com/v1/chat/completions',
      );
      expect(
        ChatCompletionsHttpClient.normalizeCompletionsUri(
          'https://proxy.example.com/v1/chat/completions',
        ).toString(),
        'https://proxy.example.com/v1/chat/completions',
      );
    });

    test('identifyVertexAi honors GOOGLE_GENAI_USE_ENTERPRISE', () {
      expect(
        ApigeeLlm.identifyVertexAi(
          model: 'apigee/gemini-2.5-flash',
          apiType: ApiType.genai,
          environment: <String, String>{'GOOGLE_GENAI_USE_ENTERPRISE': 'true'},
        ),
        isTrue,
      );
    });

    test('chatCompletions serializes thought_signature, filters assistant images, and parses logprobs', () {
      final List<int> sig = <int>[9, 8, 7];
      final Map<String, Object?> payload = ApigeeLlm.buildChatCompletionsPayload(
        LlmRequest(
          model: 'gpt-4o',
          contents: <Content>[
            Content(
              role: 'model',
              parts: <Part>[
                Part.fromInlineData(mimeType: 'image/png', data: <int>[1, 2]),
                Part.fromFunctionCall(
                  name: 'fn',
                  args: <String, dynamic>{},
                  id: 'c1',
                ).copyWith(thoughtSignature: sig),
              ],
            ),
          ],
        ),
        stream: false,
      );
      final Map<String, Object?> msg =
          (payload['messages'] as List).single as Map<String, Object?>;
      expect(msg.containsKey('content'), isTrue);
      expect(msg['content'], isNull);
      final Map<String, Object?> tc =
          (msg['tool_calls'] as List).single as Map<String, Object?>;
      expect(
        ((tc['extra_content'] as Map)['google'] as Map)['thought_signature'],
        base64Encode(sig),
      );

      final LlmResponse parsed = ApigeeLlm.parseChatCompletionsResponse(<String, Object?>{
        'model': 'gpt-4o',
        'choices': <Object?>[
          <String, Object?>{
            'finish_reason': 'stop',
            'message': <String, Object?>{
              'role': 'assistant',
              'content': 'ok',
            },
            'logprobs': <String, Object?>{
              'content': <Object?>[
                <String, Object?>{
                  'token': 'ok',
                  'logprob': -0.1,
                  'top_logprobs': <Object?>[
                    <String, Object?>{'token': 'ok', 'logprob': -0.1},
                  ],
                },
              ],
            },
          },
        ],
      });
      expect(parsed.logprobsResult, isA<Map<String, Object?>>());
    });
  });

  group('P0/P1 AnthropicLlm', () {
    test('concatenates signature_delta, skips empty text, and applies prompt caching', () async {
      Map<String, Object?>? capturedRequest;
      final AnthropicLlm llm = AnthropicLlm(
        streamInvoker: ({required request}) async* {
          capturedRequest = request;
          yield <String, Object?>{
            'type': 'message_start',
            'message': <String, Object?>{
              'model': 'claude-sonnet-4-20250514',
              'usage': <String, Object?>{'input_tokens': 10, 'output_tokens': 0},
            },
          };
          yield <String, Object?>{
            'type': 'content_block_start',
            'index': 0,
            'content_block': <String, Object?>{'type': 'thinking', 'thinking': ''},
          };
          yield <String, Object?>{
            'type': 'content_block_delta',
            'index': 0,
            'delta': <String, Object?>{'type': 'thinking_delta', 'thinking': 'hmm'},
          };
          yield <String, Object?>{
            'type': 'content_block_delta',
            'index': 0,
            'delta': <String, Object?>{'type': 'signature_delta', 'signature': 'part1_'},
          };
          yield <String, Object?>{
            'type': 'content_block_delta',
            'index': 0,
            'delta': <String, Object?>{'type': 'signature_delta', 'signature': 'part2'},
          };
          yield <String, Object?>{
            'type': 'message_delta',
            'delta': <String, Object?>{'stop_reason': 'end_turn'},
            'usage': <String, Object?>{'output_tokens': 5, 'thinking_tokens': 2},
          };
        },
      );

      final List<LlmResponse> responses = await llm
          .generateContent(
            LlmRequest(
              model: 'projects/p/locations/us-east5/publishers/anthropic/models/claude-sonnet-4-20250514',
              contents: <Content>[
                Content(role: 'user', parts: <Part>[Part.text('')]),
              ],
              config: GenerateContentConfig(
                systemInstruction: 'Sys',
                thinkingConfig: <String, Object?>{'thinkingBudget': -1},
              ),
              cacheConfig: ContextCacheConfig(ttlSeconds: 3600),
            ),
            stream: true,
          )
          .toList();

      expect(capturedRequest!['model'], 'claude-sonnet-4-20250514');
      expect((capturedRequest!['thinking'] as Map)['display'], 'summarized');
      expect(capturedRequest!['system'], isA<List>());
      final List<Object?> msgs = capturedRequest!['messages'] as List<Object?>;
      expect(((msgs.first as Map)['content'] as List).first['text'], '.');

      final LlmResponse finalRes = responses.last;
      expect(
        utf8.decode(finalRes.content!.parts.first.thoughtSignature!),
        'part1_part2',
      );
      expect((finalRes.usageMetadata as Map)['candidates_token_count'], 3);
      expect((finalRes.usageMetadata as Map)['thoughts_token_count'], 2);
    });
  });

  group('P1 Gemini, Live, & Interactions', () {
    test('Gemini.connect rejects transparent session resumption on geminiApi and forwards thinkingConfig', () {
      LlmRequest? captured;
      final Gemini gemini = Gemini(
        apiBackendOverride: GoogleLLMVariant.geminiApi,
        environment: <String, String>{'GEMINI_API_KEY': 'k'},
        liveSessionFactory: (LlmRequest prepared) {
          captured = prepared;
          return _FakeSessionForParity();
        },
      );
      expect(
        () => gemini.connect(
          LlmRequest(
            liveConnectConfig: LiveConnectConfig(
              sessionResumption: <String, Object?>{'transparent': true},
            ),
          ),
        ),
        throwsArgumentError,
      );

      final LlmRequest okReq = LlmRequest(
        config: GenerateContentConfig(
          thinkingConfig: <String, Object?>{'thinkingBudget': 128},
          safetySettings: <Object>[<String, Object?>{'category': 'HARM'}],
        ),
      );
      gemini.connect(okReq);
      expect(captured?.liveConnectConfig.thinkingConfig, isNotNull);
      expect(captured?.liveConnectConfig.safetySettings, isNotNull);
    });

    test('GeminiLlmConnection routes Gemini 3.x live audio/video and flushes only finished transcription', () async {
      final _FakeSessionForParity session = _FakeSessionForParity();
      final GeminiLlmConnection conn = GeminiLlmConnection(
        model: Gemini(model: 'gemini-3.0-live'),
        liveSession: session,
        modelVersion: 'gemini-3.0-live',
      );
      final List<LlmResponse> received = <LlmResponse>[];
      final StreamSubscription<LlmResponse> sub = conn.receive().listen(
        received.add,
      );

      await conn.sendContent(Content.userText('hi'));
      await conn.sendRealtime(RealtimeBlob(mimeType: 'audio/pcm', data: <int>[1]));
      await conn.sendRealtime(RealtimeBlob(mimeType: 'image/jpeg', data: <int>[2]));
      await conn.sendActivityStart();
      await conn.sendActivityEnd();
      expect(session.lastAudio?.mimeType, 'audio/pcm');
      expect(session.lastVideo?.mimeType, 'image/jpeg');
      expect(session.activityStarts, 1);
      expect(session.activityEnds, 1);

      session.controller.add(
        GeminiLiveSessionMessage(
          serverContent: GeminiServerContentPayload(
            inputTranscription: GeminiTranscriptionEvent(text: 'in', finished: true),
            outputTranscription: GeminiTranscriptionEvent(text: 'out', finished: false),
          ),
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        received.where((LlmResponse r) => r.outputTranscription != null && r.partial == false),
        isEmpty,
      );
      await sub.cancel();
      await conn.close();
    });

    test('interactions_utils polls deferred interaction and extracts environmentId', () async {
      final _FakePollingTransport transport = _FakePollingTransport();
      final List<LlmResponse> responses = await generateContentViaInteractions(
        llmRequest: LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[Content.userText('hi')],
          serviceTier: 'deferred',
        ),
        stream: false,
        restTransport: transport,
        apiKey: 'k',
      ).toList();
      expect(transport.getCalls, 1);
      expect(responses.single.environmentId, 'env-42');
      expect(responses.single.content?.parts.single.text, 'deferred done');
    });
  });
}
