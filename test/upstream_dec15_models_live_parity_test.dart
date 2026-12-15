import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _RecordingCacheClient implements GeminiCacheClient {
  int createCalls = 0;

  @override
  Future<GeminiCreatedCache> createCache({
    required String model,
    required List<Content> contents,
    required String ttl,
    required String displayName,
    String? systemInstruction,
    List<ToolDeclaration>? tools,
    LlmToolConfig? toolConfig,
  }) async {
    createCalls += 1;
    return GeminiCreatedCache(
      name: 'projects/p/locations/l/cachedContents/c1',
    );
  }

  @override
  Future<void> deleteCache({required String cacheName}) async {}
}

class _FakeFallbackSubModel extends BaseLlm {
  _FakeFallbackSubModel({
    required super.model,
    this.errorToThrow,
    this.replyText = 'ok',
  });

  final Object? errorToThrow;
  final String replyText;
  int calls = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    calls += 1;
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    yield LlmResponse(content: Content.modelText(replyText));
  }
}

class _CapturingLiveConn extends BaseLlmConnection {
  final StreamController<LlmResponse> _controller =
      StreamController<LlmResponse>.broadcast();

  @override
  Future<void> close() async {
    await _controller.close();
  }

  @override
  Stream<LlmResponse> receive() => _controller.stream;

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {}

  @override
  Future<void> sendHistory(List<Content> history) async {}

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {}

  void emitClose() {
    _controller.add(LlmResponse(turnComplete: true));
    _controller.close();
  }
}

class _CapturingLiveModel extends BaseLlm {
  _CapturingLiveModel() : super(model: 'gemini-live-2.5-flash');
  LlmRequest? lastConnectRequest;

  @override
  BaseLlmConnection connect(LlmRequest request) {
    lastConnectRequest = request;
    final _CapturingLiveConn conn = _CapturingLiveConn();
    scheduleMicrotask(conn.emitClose);
    return conn;
  }

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) => const Stream<LlmResponse>.empty();
}

void main() {
  group('Unit 2 upstream parity (2026.12.15)', () {
    test(
      'LiteLlm enables outputSchemaAndTools for unmapped Vertex Gemini models',
      () {
        expect(
          LiteLlm(
            model: 'vertex_ai/gemini-4.0-flash',
          ).capabilities.outputSchemaAndTools,
          isTrue,
        );
        expect(
          LiteLlm(
            model: 'litellm_proxy/vertex_ai/gemini-4.0-flash',
          ).capabilities.outputSchemaAndTools,
          isTrue,
        );
        expect(
          LiteLlm(
            model: 'gemini-4.0-flash',
            customProvider: 'vertex_ai',
          ).capabilities.outputSchemaAndTools,
          isTrue,
        );
        expect(
          LiteLlm(
            model: 'gemini/gemini-4.0-flash',
          ).capabilities.outputSchemaAndTools,
          isFalse,
        );
        expect(
          LiteLlm(
            model: 'vertex_ai/claude-3-5-sonnet',
          ).capabilities.outputSchemaAndTools,
          isFalse,
        );
      },
    );

    test(
      'GeminiContextCacheManager counts tool calls, responses, media, and code execution when sizing cache',
      () async {
        final _RecordingCacheClient client = _RecordingCacheClient();
        final GeminiContextCacheManager manager = GeminiContextCacheManager(
          cacheClient: client,
        );

        final String bigPayload = 'a' * 9000; // > 2048 tokens at 4 chars/token
        final LlmRequest toolPrefixRequest = LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[
            Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'fetch_data',
                  args: <String, dynamic>{'query': bigPayload},
                ),
              ],
            ),
            Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'fetch_data',
                  response: <String, dynamic>{'result': bigPayload},
                ),
              ],
            ),
            Content.userText('summarize'),
          ],
          cacheConfig: ContextCacheConfig(
            minTokens: 2048,
            cacheIntervals: 1,
            ttlSeconds: 3600,
          ),
          cacheableContentsTokenCount: 5000,
        );

        final CacheMetadata? first = await manager.handleContextCaching(
          toolPrefixRequest,
        );
        expect(first, isNotNull);
        expect(client.createCalls, 0);

        toolPrefixRequest.cacheMetadata = first;
        final CacheMetadata? created = await manager.handleContextCaching(
          toolPrefixRequest,
        );
        expect(created, isNotNull);
        expect(client.createCalls, 1);

        // Small prefix + huge trailing tool response must NOT reach minTokens.
        final _RecordingCacheClient client2 = _RecordingCacheClient();
        final GeminiContextCacheManager manager2 = GeminiContextCacheManager(
          cacheClient: client2,
        );
        final LlmRequest trailingLargeTool = LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[
            Content.userText('hi'),
            Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'big_tool',
                  response: <String, dynamic>{'blob': 'z' * 40000},
                ),
              ],
            ),
          ],
          cacheConfig: ContextCacheConfig(
            minTokens: 2048,
            cacheIntervals: 1,
            ttlSeconds: 3600,
          ),
          cacheableContentsTokenCount: 10000,
        );
        final CacheMetadata? first2 = await manager2.handleContextCaching(
          trailingLargeTool,
        );
        trailingLargeTool.cacheMetadata = first2;
        final CacheMetadata? skipped = await manager2.handleContextCaching(
          trailingLargeTool,
        );
        expect(skipped, isNotNull);
        expect(client2.createCalls, 0);

        // Media, executableCode, and codeExecutionResult parts also contribute
        // to cache prefix sizing.
        final _RecordingCacheClient client3 = _RecordingCacheClient();
        final GeminiContextCacheManager manager3 = GeminiContextCacheManager(
          cacheClient: client3,
        );
        final LlmRequest mediaAndCodeReq = LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[
            Content(
              role: 'model',
              parts: <Part>[
                Part(
                  executableCode: <String, Object?>{'code': 'x' * 6000},
                  codeExecutionResult: <String, Object?>{'output': 'y' * 6000},
                  inlineData: InlineData(
                    mimeType: 'image/png',
                    data: <int>[1, 2, 3],
                  ),
                ),
              ],
            ),
            Content.userText('next'),
          ],
          cacheConfig: ContextCacheConfig(
            minTokens: 2048,
            cacheIntervals: 1,
            ttlSeconds: 3600,
          ),
          cacheableContentsTokenCount: 5000,
        );
        mediaAndCodeReq.cacheMetadata = await manager3.handleContextCaching(
          mediaAndCodeReq,
        );
        final CacheMetadata? created3 = await manager3.handleContextCaching(
          mediaAndCodeReq,
        );
        expect(created3, isNotNull);
        expect(client3.createCalls, 1);
      },
    );

    test(
      'StreamingResponseAggregator preserves empty [] and {} containers in partialArgs',
      () async {
        final StreamingResponseAggregator aggregator =
            StreamingResponseAggregator();
        await aggregator.processResponse(
          LlmResponse(
            partial: true,
            content: Content(
              role: 'model',
              parts: <Part>[
                Part(
                  functionCall: FunctionCall(
                    name: 'test_fn',
                    args: <String, dynamic>{},
                    partialArgs: <Map<String, Object?>>[
                      <String, Object?>{'json_path': r'$.items[]'},
                      <String, Object?>{'json_path': r'$.meta{}'},
                      <String, Object?>{'json_path': r'$.nested.items[]'},
                      <String, Object?>{'json_path': r'$.nested.meta{}'},
                      <String, Object?>{
                        'json_path': r'$.nonEmpty[0]',
                        'string_value': 'a',
                      },
                      <String, Object?>{'json_path': r'$.nonEmpty[]'},
                      <String, Object?>{
                        'json_path': r'$.explicitNull',
                        'null_value': 'NULL_VALUE',
                      },
                      <String, Object?>{'json_path': r'$.explicitNull{}'},
                      <String, Object?>{
                        'json_path': r'$.matrix[1][0]',
                        'string_value': 'x',
                      },
                      <String, Object?>{'json_path': r'$.matrix[0][]'},
                      <String, Object?>{'json_path': r'$[]'},
                      <String, Object?>{'json_path': r'${}'},
                      <String, Object?>{'json_path': r'$.bare'},
                    ],
                    willContinue: false,
                  ),
                ),
              ],
            ),
          ),
        ).drain<void>();

        final LlmResponse? finalized = aggregator.close();
        expect(finalized, isNotNull);
        final FunctionCall? fc = finalized!.content?.parts
            .where((Part p) => p.functionCall != null)
            .first
            .functionCall;
        expect(fc, isNotNull);
        expect(fc!.args['items'], <Object?>[]);
        expect(fc.args['meta'], <String, Object?>{});
        expect(fc.args['nested'], <String, Object?>{
          'items': <Object?>[],
          'meta': <String, Object?>{},
        });
        expect(fc.args['nonEmpty'], <Object?>['a']);
        expect(fc.args.containsKey('explicitNull'), isTrue);
        expect(fc.args['explicitNull'], isNull);
        expect(fc.args['matrix'], <Object?>[
          <Object?>[],
          <Object?>['x'],
        ]);
        expect(fc.args.containsKey('bare'), isFalse);
      },
    );

    test(
      'HTTP 529 is treated as transient across retry options, FallbackModel, and Apigee/ChatCompletions',
      () async {
        expect(retryHttpStatusCodes, contains(529));
        expect(defaultHttpRetryOptions.httpStatusCodes, contains(529));
        expect(FallbackModel.defaultStatusCodes, contains(529));

        final _FakeFallbackSubModel primary = _FakeFallbackSubModel(
          model: 'primary',
          errorToThrow: ChatCompletionsHttpException(529, 'busy'),
        );
        final _FakeFallbackSubModel secondary = _FakeFallbackSubModel(
          model: 'secondary',
          replyText: 'recovered',
        );
        final FallbackModel fallback = FallbackModel(
          models: <Object>[primary, secondary],
        );
        final List<LlmResponse> fallbackReplies = await fallback
            .generateContent(LlmRequest(contents: <Content>[]))
            .toList();
        expect(primary.calls, 1);
        expect(secondary.calls, 1);
        expect(fallbackReplies.single.content?.parts.first.text, 'recovered');

        // ChatCompletionsHttpClient retries 529 even when HttpRetryOptions omits httpStatusCodes.
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(() => server.close(force: true));
        int attempts = 0;
        server.listen((HttpRequest req) async {
          attempts += 1;
          if (attempts == 1) {
            req.response.statusCode = 529;
            req.response.write('overloaded');
            await req.response.close();
            return;
          }
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<String, Object?>{
              'choices': <Map<String, Object?>>[
                <String, Object?>{
                  'message': <String, Object?>{
                    'role': 'assistant',
                    'content': 'after-529',
                  },
                },
              ],
            }),
          );
          await req.response.close();
        });

        final ChatCompletionsHttpClient httpClient = ChatCompletionsHttpClient(
          retryOptions: HttpRetryOptions(attempts: 2, initialDelay: 0.0),
        );
        final List<LlmResponse> responses = await httpClient
            .generateContent(
              request: LlmRequest(
                model: 'm',
                contents: <Content>[Content.userText('hi')],
              ),
              baseUrl: 'http://127.0.0.1:${server.port}',
              headers: const <String, String>{},
              stream: false,
            )
            .toList();
        expect(attempts, 2);
        expect(responses.single.content?.parts.first.text, 'after-529');
      },
    );

    test(
      'BaseLlmFlow preserves caller session_resumption.transparent on reconnect',
      () async {
        Future<Object?> runWithSessionResumption(
          Map<String, Object?>? configured,
        ) async {
          final _CapturingLiveModel model = _CapturingLiveModel();
          final LlmAgent agent = LlmAgent(name: 'agent', model: model);
          final Session session = Session(
            id: 's1',
            appName: 'app',
            userId: 'user',
          );
          final LiveRequestQueue queue = LiveRequestQueue();
          final InvocationContext ctx = InvocationContext(
            sessionService: InMemorySessionService(),
            invocationId: 'inv1',
            agent: agent,
            session: session,
            liveRequestQueue: queue,
            liveSessionResumptionHandle: 'h-123',
            runConfig: RunConfig(sessionResumption: configured),
          );
          final SingleFlow flow = SingleFlow();
          scheduleMicrotask(queue.close);
          await flow.runLive(ctx).drain<void>();
          return model.lastConnectRequest?.liveConnectConfig.sessionResumption;
        }

        final Map<String, Object?> unsetMap =
            (await runWithSessionResumption(null))! as Map<String, Object?>;
        expect(unsetMap['handle'], 'h-123');
        expect(unsetMap.containsKey('transparent'), isFalse);

        final Map<String, Object?> trueMap =
            (await runWithSessionResumption(<String, Object?>{
              'transparent': true,
            }))!
                as Map<String, Object?>;
        expect(trueMap['handle'], 'h-123');
        expect(trueMap['transparent'], isTrue);

        final Map<String, Object?> falseMap =
            (await runWithSessionResumption(<String, Object?>{
              'transparent': false,
            }))!
                as Map<String, Object?>;
        expect(falseMap['handle'], 'h-123');
        expect(falseMap['transparent'], isFalse);
      },
    );
  });
}
