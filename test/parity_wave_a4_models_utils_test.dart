import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _AsyncLiveConnection extends BaseLlmConnection {
  @override
  Future<void> close() async {}

  @override
  Stream<LlmResponse> receive() async* {}

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {}

  @override
  Future<void> sendHistory(List<Content> history) async {}

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {}
}

class _AsyncConnectLlm extends BaseLlm {
  _AsyncConnectLlm() : super(model: 'async-model');

  @override
  Future<BaseLlmConnection> connect(LlmRequest request) async {
    await Future<void>.delayed(Duration.zero);
    return _AsyncLiveConnection();
  }

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {}
}

void main() {
  group('Wave A4 utils and models parity', () {
    test('getExpressModeApiKey honors GOOGLE_GENAI_USE_ENTERPRISE', () {
      expect(
        getExpressModeApiKey(
          environment: const <String, String>{
            'GOOGLE_GENAI_USE_ENTERPRISE': 'true',
            'GOOGLE_API_KEY': 'express-key',
          },
        ),
        'express-key',
      );
      expect(
        getExpressModeApiKey(
          environment: const <String, String>{
            'GOOGLE_GENAI_USE_ENTERPRISE': 'false',
            'GOOGLE_API_KEY': 'express-key',
          },
        ),
        isNull,
      );
    });

    test('loadYamlFile parses flow lists, inline comments, and bare null keys via package:yaml', () {
      final Directory dir = Directory.systemTemp.createTempSync('adk_yaml_a4_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final File f = File('${dir.path}${Platform.pathSeparator}cfg.yaml')
        ..writeAsStringSync('''
name: demo # inline comment
tags: [a, b, c]
empty_key:
nested:
  drop_me: null
  keep_me: 42
''');
      final Map<String, Object?> loaded =
          (loadYamlFile(f.path)! as Map).cast<String, Object?>();
      expect(loaded['name'], 'demo');
      expect(loaded['tags'], <String>['a', 'b', 'c']);
      expect(loaded['empty_key'], isNull);

      final File out = File('${dir.path}${Platform.pathSeparator}out.yaml');
      dumpPydanticToYaml(loaded, out.path, excludeNone: true);
      final Map<String, Object?> reloaded =
          (loadYamlFile(out.path)! as Map).cast<String, Object?>();
      expect(reloaded.containsKey('empty_key'), isFalse);
      final Map<String, Object?> nested =
          (reloaded['nested']! as Map).cast<String, Object?>();
      expect(nested.containsKey('drop_me'), isFalse);
      expect(nested['keep_me'], 42);
    });

    test('canUseOutputSchemaWithTools allows unnumbered Gemini models on Vertex AI', () {
      expect(
        canUseOutputSchemaWithTools(
          'gemini-flash-latest',
          environment: const <String, String>{
            'GOOGLE_GENAI_USE_VERTEXAI': 'true',
          },
        ),
        isTrue,
      );
    });

    test('content_utils exports skipThoughtSignatureValidator and toUserContent', () {
      expect(skipThoughtSignatureValidator, 'skip_thought_signature_validator');
      expect(toUserContent(null), isNull);
      final Content? c = toUserContent('hi');
      expect(c?.role, 'user');
      expect(c?.parts.single.text, 'hi');
    });

    test('CachePerformanceAnalyzer aggregates unique cache names without double-counting interleaved runs', () async {
      final InMemorySessionService sessions = InMemorySessionService();
      final Session s = await sessions.createSession(
        appName: 'app',
        userId: 'u1',
      );
      for (final (String name, int inv) in <(String, int)>[
        ('cache-a', 1),
        ('cache-b', 1),
        ('cache-a', 3),
        ('cache-c', 0),
      ]) {
        await sessions.appendEvent(
          session: s,
          event: Event(
            invocationId: 'inv_${name}_$inv',
            author: 'agent',
            cacheMetadata: CacheMetadata(
              cacheName: name,
              expireTime:
                  DateTime.now().toUtc().millisecondsSinceEpoch / 1000.0 +
                  300.0,
              invocationsUsed: inv,
              contentsCount: 1,
              fingerprint: 'fp_$name',
            ),
          ),
        );
      }
      final Map<String, Object?> result = await CachePerformanceAnalyzer(
        sessions,
      ).analyzeAgentCachePerformance(
        sessionId: s.id,
        userId: 'u1',
        appName: 'app',
        agentName: 'agent',
      );
      expect(result['cache_refreshes'], 3);
      expect(result['avg_invocations_used'], closeTo((3 + 1 + 0) / 3, 1e-6));
    });

    test('RestGeminiCacheClient creates and deletes caches over HTTP', () async {
      final List<String> seen = <String>[];
      final MockClient mock = MockClient((http.Request req) async {
        seen.add('${req.method} ${req.url.path}');
        if (req.method == 'POST') {
          return http.Response(
            jsonEncode(<String, Object?>{'name': 'cachedContents/abc123'}),
            200,
          );
        }
        return http.Response('', 200);
      });
      final RestGeminiCacheClient client = RestGeminiCacheClient(
        apiKey: 'k',
        httpClient: mock,
      );
      final GeminiCreatedCache created = await client.createCache(
        model: 'gemini-2.5-flash',
        contents: <Content>[Content.userText('long prefix')],
        ttl: '300s',
        displayName: 'test-cache',
      );
      expect(created.name, 'cachedContents/abc123');
      await client.deleteCache(cacheName: created.name);
      expect(seen, <String>[
        'POST /v1beta/cachedContents',
        'DELETE /v1beta/cachedContents/abc123',
      ]);
    });

    test('Claude resolves Vertex AI project/location and baseUrl, and LLMRegistry resolves OpenAI/LiteLLM prefixes', () {
      final Claude claude = Claude(
        model: 'claude-sonnet-4@20250514',
        environment: const <String, String>{
          'GOOGLE_CLOUD_PROJECT': 'p1',
          'GOOGLE_CLOUD_LOCATION': 'us-east5',
        },
      );
      expect(claude.isVertex, isTrue);
      expect(claude.project, 'p1');
      expect(claude.location, 'us-east5');
      expect(
        claude.baseUrl,
        'https://us-east5-aiplatform.googleapis.com/v1/projects/p1/locations/us-east5/publishers/anthropic/models',
      );

      LLMRegistry.clear();
      addTearDown(LLMRegistry.clear);
      expect(LLMRegistry.newLlm('gpt-4o'), isA<OpenAILlm>());
      expect(LLMRegistry.newLlm('groq/llama-3.3-70b'), isA<LiteLlm>());
      expect(LLMRegistry.newLlm('claude:claude-sonnet-4-20250514'), isA<Claude>());
    });

    test('LiteLlm sends cache_control_injection_points gated by minTokens', () {
      final LlmRequest below = LlmRequest(
        model: 'openai/gpt-4o',
        contents: <Content>[Content.userText('short')],
        cacheConfig: ContextCacheConfig(minTokens: 1000, ttlSeconds: 600),
        cacheableContentsTokenCount: 100,
      );
      final Map<String, Object?> payloadBelow = LiteLlm.buildPayload(
        below,
        stream: false,
      );
      expect(payloadBelow.containsKey('cache_config'), isFalse);
      expect(
        payloadBelow.containsKey('cache_control_injection_points'),
        isFalse,
      );

      final LlmRequest above = LlmRequest(
        model: 'openai/gpt-4o',
        contents: <Content>[Content.userText('long')],
        cacheConfig: ContextCacheConfig(minTokens: 100, ttlSeconds: 600),
        cacheableContentsTokenCount: 500,
      );
      final Map<String, Object?> payloadAbove = LiteLlm.buildPayload(
        above,
        stream: false,
      );
      expect(payloadAbove.containsKey('cache_config'), isFalse);
      expect(payloadAbove['cache_control_injection_points'], isA<List>());
    });

    test('FallbackModel.connect supports async delegate connections', () async {
      final FallbackModel fb = FallbackModel(
        models: <Object>[_AsyncConnectLlm()],
      );
      final BaseLlmConnection conn = await fb.connect(LlmRequest());
      expect(conn, isA<_AsyncLiveConnection>());
    });

    test('isInternalGroundingOnlyTools includes fileSearch and convertContentsToSteps emits StepParam', () {
      expect(
        isInternalGroundingOnlyTools(<ToolDeclaration>[
          ToolDeclaration(fileSearch: <String, Object?>{'store': 's1'}),
        ]),
        isTrue,
      );
      final List<Map<String, Object?>> steps = convertContentsToSteps(<Content>[
        Content.userText('hello'),
        Content(role: 'model', parts: <Part>[Part.text('world')]),
      ]);
      expect(steps[0]['type'], 'user_input');
      expect(steps[1]['type'], 'model_output');
    });
  });
}
