import 'dart:async';
import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

class _CapturingAnthropicTransport implements AnthropicRestTransport {
  Map<String, Object?>? lastRequest;
  Map<String, String>? lastHeaders;
  Duration? lastTimeout;

  @override
  Future<Map<String, Object?>> createMessage({
    required Map<String, Object?> request,
    required String apiKey,
    required String baseUrl,
    required String apiVersion,
    required Map<String, String> headers,
    Duration? timeout,
  }) async {
    lastRequest = Map<String, Object?>.from(request);
    lastHeaders = Map<String, String>.from(headers);
    lastTimeout = timeout;
    return <String, Object?>{
      'content': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'ok'},
      ],
      'usage': <String, Object?>{'input_tokens': 1, 'output_tokens': 1},
      'stop_reason': 'end_turn',
    };
  }

  @override
  Stream<Map<String, Object?>> streamMessage({
    required Map<String, Object?> request,
    required String apiKey,
    required String baseUrl,
    required String apiVersion,
    required Map<String, String> headers,
    Duration? timeout,
  }) async* {
    lastRequest = Map<String, Object?>.from(request);
    lastHeaders = Map<String, String>.from(headers);
    lastTimeout = timeout;
    yield <String, Object?>{
      'type': 'message_start',
      'message': <String, Object?>{'model': request['model'], 'usage': <String, Object?>{}},
    };
    yield <String, Object?>{'type': 'message_stop'};
  }
}

class _HangingHttpClient extends http.BaseClient {
  Map<String, String>? lastHeaders;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    lastHeaders = Map<String, String>.from(request.headers);
    return Completer<http.StreamedResponse>().future;
  }
}

class _OkHttpClient extends http.BaseClient {
  Map<String, String>? lastHeaders;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    lastHeaders = Map<String, String>.from(request.headers);
    return http.StreamedResponse(
      Stream<List<int>>.value(
        utf8.encode('{"content":[{"type":"text","text":"ok"}],"usage":{}}'),
      ),
      200,
    );
  }
}

void main() {
  group('1f5b37060: AnthropicLlm httpOptions forwarding', () {
    test('HttpOptions.copyWith preserves, overrides, and clears timeout', () {
      final HttpOptions base = HttpOptions(timeout: 5000);
      expect(base.copyWith().timeout, 5000);
      expect(base.copyWith(timeout: 1200).timeout, 1200);
      expect(base.copyWith(timeout: null).timeout, isNull);
    });

    test('forwards headers, timeout, and extraBody on non-streaming and streaming calls', () async {
      final _CapturingAnthropicTransport transport =
          _CapturingAnthropicTransport();
      final AnthropicLlm llm = AnthropicLlm(
        model: 'claude-sonnet-4-20250514',
        environment: <String, String>{'ANTHROPIC_API_KEY': 'test-key'},
        restTransport: transport,
      );
      final Map<String, Object?> extra = <String, Object?>{
        'temperature': 0.9,
        'service_tier': 'auto',
      };
      final LlmRequest request = LlmRequest(
        contents: <Content>[Content.userText('hi')],
        config: GenerateContentConfig(
          temperature: 0.2,
          httpOptions: HttpOptions(
            headers: <String, String>{'x-custom': 'val'},
            timeout: 2500,
            extraBody: extra,
          ),
        ),
      );

      await llm.generateContent(request, stream: false).toList();
      expect(transport.lastHeaders?['x-custom'], 'val');
      expect(transport.lastTimeout, const Duration(milliseconds: 2500));
      expect(transport.lastRequest?['temperature'], 0.9);
      expect(transport.lastRequest?['service_tier'], 'auto');
      expect(transport.lastHeaders?.containsKey('x-goog-api-client'), isFalse);

      await llm.generateContent(request, stream: true).toList();
      expect(transport.lastHeaders?['x-custom'], 'val');
      expect(transport.lastTimeout, const Duration(milliseconds: 2500));
      expect(transport.lastRequest?['temperature'], 0.9);
      expect(transport.lastRequest?['service_tier'], 'auto');
    });

    test('Vertex merges ADK tracking headers instead of replacing caller values', () async {
      final _CapturingAnthropicTransport transport =
          _CapturingAnthropicTransport();
      final Claude claude = Claude(
        model: 'claude-sonnet-4-20250514',
        environment: <String, String>{'ANTHROPIC_API_KEY': 'test-key'},
        isVertex: true,
        restTransport: transport,
      );
      final LlmRequest request = LlmRequest(
        contents: <Content>[Content.userText('hi')],
        config: GenerateContentConfig(
          httpOptions: HttpOptions(
            headers: <String, String>{
              'User-Agent': 'custom-agent/1.0',
              'X-Goog-Api-Client': 'custom-client/2.0',
              'x-trace': 'abc',
            },
          ),
        ),
      );
      await claude.generateContent(request, stream: false).toList();
      expect(transport.lastHeaders?['user-agent'], contains('custom-agent/1.0'));
      expect(transport.lastHeaders?['user-agent'], contains('google-adk/'));
      expect(
        transport.lastHeaders?['x-goog-api-client'],
        contains('custom-client/2.0'),
      );
      expect(transport.lastHeaders?['x-trace'], 'abc');
    });

    test('AnthropicRestHttpTransport enforces timeout and deduplicates headers case-insensitively', () async {
      final _HangingHttpClient hanging = _HangingHttpClient();
      final AnthropicRestHttpTransport timeoutTransport =
          AnthropicRestHttpTransport(httpClient: hanging);
      await expectLater(
        () => timeoutTransport.createMessage(
          request: const <String, Object?>{'model': 'claude'},
          apiKey: 'k',
          baseUrl: 'https://api.anthropic.com/v1',
          apiVersion: '2023-06-01',
          headers: const <String, String>{},
          timeout: const Duration(milliseconds: 20),
        ),
        throwsA(isA<TimeoutException>()),
      );
      await expectLater(
        () => timeoutTransport
            .streamMessage(
              request: const <String, Object?>{'model': 'claude'},
              apiKey: 'k',
              baseUrl: 'https://api.anthropic.com/v1',
              apiVersion: '2023-06-01',
              headers: const <String, String>{},
              timeout: const Duration(milliseconds: 20),
            )
            .toList(),
        throwsA(isA<TimeoutException>()),
      );

      final _OkHttpClient okClient = _OkHttpClient();
      final AnthropicRestHttpTransport headerTransport =
          AnthropicRestHttpTransport(httpClient: okClient);
      await headerTransport.createMessage(
        request: const <String, Object?>{'model': 'claude'},
        apiKey: 'k',
        baseUrl: 'https://api.anthropic.com/v1',
        apiVersion: '2023-06-01',
        headers: const <String, String>{'Anthropic-Version': '2026-10-21'},
      );
      final List<String> versionKeys = okClient.lastHeaders!.keys
          .where((String k) => k.toLowerCase() == 'anthropic-version')
          .toList();
      expect(versionKeys, hasLength(1));
      expect(okClient.lastHeaders![versionKeys.single], '2026-10-21');
    });
  });

  group('3e0b74184: merge streamed text deltas per step in Interactions API', () {
    test('merges same-step text deltas in final response without mutating partials', () {
      final InteractionsStreamState state = InteractionsStreamState();
      final List<LlmResponse> partials = <LlmResponse>[];
      for (final String chunk in <String>['Hel', 'lo', '!']) {
        final LlmResponse? r = convertInteractionEventToLlmResponse(
          <String, Object?>{
            'event_type': 'step.delta',
            'index': 0,
            'delta': <String, Object?>{'type': 'text', 'text': chunk},
          },
          state.parts,
          interactionId: 'i1',
          streamState: state,
        );
        if (r != null) {
          partials.add(r);
        }
      }
      final LlmResponse? finalResp = convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'interaction.completed',
          'interaction': <String, Object?>{'id': 'i1', 'status': 'completed'},
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );

      expect(partials.map((LlmResponse r) => r.content!.parts.single.text), <String>[
        'Hel',
        'lo',
        '!',
      ]);
      expect(finalResp!.content!.parts, hasLength(1));
      expect(finalResp.content!.parts.single.text, 'Hello!');
    });

    test('keeps different steps, thought flags, and no-index deltas separate', () {
      final InteractionsStreamState state = InteractionsStreamState();
      convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'step.delta',
          'index': 0,
          'delta': <String, Object?>{'type': 'thought_summary', 'text': 'Plan '},
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );
      convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'step.delta',
          'index': 0,
          'delta': <String, Object?>{'type': 'thought_summary', 'text': 'now'},
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );
      convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'step.delta',
          'index': 0,
          'delta': <String, Object?>{'type': 'text', 'text': 'A'},
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );
      convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'step.delta',
          'index': 1,
          'delta': <String, Object?>{'type': 'text', 'text': 'B'},
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );
      convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'step.delta',
          'delta': <String, Object?>{'type': 'text', 'text': 'u1'},
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );
      convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'step.delta',
          'delta': <String, Object?>{'type': 'text', 'text': 'u2'},
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );
      final LlmResponse? finalResp = convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'interaction.status_update',
          'status': 'completed',
        },
        state.parts,
        interactionId: 'i1',
        streamState: state,
      );

      final List<Part> parts = finalResp!.content!.parts;
      expect(parts, hasLength(5));
      expect(parts[0].thought, isTrue);
      expect(parts[0].text, 'Plan now');
      expect(parts[1].text, 'A');
      expect(parts[2].text, 'B');
      expect(parts[3].text, 'u1');
      expect(parts[4].text, 'u2');
    });

    test('does not merge two keyed parts when both carry thought signatures', () {
      final InteractionsStreamState state = InteractionsStreamState();
      final Part p1 = Part(text: 'A', thoughtSignature: <int>[1]);
      final Part p2 = Part(text: 'B', thoughtSignature: <int>[2]);
      state.parts.addAll(<Part>[p1, p2]);
      state.textPartStepIndex[p1] = 0;
      state.textPartStepIndex[p2] = 0;
      final LlmResponse? finalResp = convertInteractionEventToLlmResponse(
        const <String, Object?>{
          'event_type': 'interaction.completed',
          'interaction': <String, Object?>{'id': 'i2', 'status': 'completed'},
        },
        state.parts,
        interactionId: 'i2',
        streamState: state,
      );
      expect(finalResp!.content!.parts, hasLength(2));
      expect(finalResp.content!.parts[0].thoughtSignature, <int>[1]);
      expect(finalResp.content!.parts[1].thoughtSignature, <int>[2]);
    });
  });
}
