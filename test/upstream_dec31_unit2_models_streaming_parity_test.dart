import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('StreamingResponseAggregator (d7a90997e, c74616f99)', () {
    test('non-progressive holds back text on all-inlineData and flushes on mixed chunk', () async {
      overrideFeatureEnabled(FeatureName.progressiveSseStreaming, false);
      addTearDown(() => clearFeatureOverride(FeatureName.progressiveSseStreaming));

      final StreamingResponseAggregator aggregator =
          StreamingResponseAggregator();
      final List<LlmResponse> first = await aggregator
          .processResponse(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[Part.text('Hello ')],
              ),
            ),
          )
          .toList();
      expect(first.single.partial, isTrue);

      final List<LlmResponse> allAudio = await aggregator
          .processResponse(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromInlineData(
                    mimeType: 'audio/pcm',
                    data: Uint8List.fromList(<int>[1, 2]),
                  ),
                  Part.fromInlineData(
                    mimeType: 'audio/pcm',
                    data: Uint8List.fromList(<int>[3, 4]),
                  ),
                ],
              ),
            ),
          )
          .toList();
      expect(allAudio, hasLength(1));
      expect(allAudio.single.content?.parts.every((Part p) => p.inlineData != null), isTrue);

      final List<LlmResponse> mixed = await aggregator
          .processResponse(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromInlineData(
                    mimeType: 'audio/pcm',
                    data: Uint8List.fromList(<int>[5]),
                  ),
                  Part.fromFunctionCall(name: 'ping', args: const <String, dynamic>{}),
                ],
              ),
            ),
          )
          .toList();
      expect(mixed, hasLength(2));
      expect(mixed.first.content?.parts.single.text, 'Hello ');
      expect(mixed.first.partial, isFalse);
      expect(mixed.last.content?.parts.last.functionCall?.name, 'ping');
    });

    test('non-progressive keeps functionCall-first chunk as single non-partial event', () async {
      overrideFeatureEnabled(FeatureName.progressiveSseStreaming, false);
      addTearDown(() => clearFeatureOverride(FeatureName.progressiveSseStreaming));

      final StreamingResponseAggregator aggregator =
          StreamingResponseAggregator();
      final List<LlmResponse> results = await aggregator
          .processResponse(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(name: 'get_weather', args: const <String, dynamic>{}),
                  Part.text('Checking...'),
                ],
              ),
            ),
          )
          .toList();
      expect(results, hasLength(1));
      expect(results.single.partial, isFalse);
      expect(results.single.content?.parts.first.functionCall?.name, 'get_weather');
      expect(results.single.content?.parts.last.text, 'Checking...');
    });

    test('progressive drops plain empty text chunks and keeps signed empty text', () async {
      overrideFeatureEnabled(FeatureName.progressiveSseStreaming, true);
      addTearDown(() => clearFeatureOverride(FeatureName.progressiveSseStreaming));

      final StreamingResponseAggregator merged = StreamingResponseAggregator();
      await merged
          .processResponse(
            LlmResponse(
              content: Content(role: 'model', parts: <Part>[Part.text('hel')]),
            ),
          )
          .drain<void>();
      await merged
          .processResponse(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[Part.text('', thought: true)],
              ),
            ),
          )
          .drain<void>();
      await merged
          .processResponse(
            LlmResponse(
              content: Content(role: 'model', parts: <Part>[Part.text('lo')]),
            ),
          )
          .drain<void>();
      final LlmResponse? closed = merged.close();
      expect(closed?.content?.parts.map((Part p) => p.text).toList(), <String?>['hello']);

      // Only empty text chunks -> emits one empty text part.
      final StreamingResponseAggregator onlyEmpty = StreamingResponseAggregator();
      await onlyEmpty
          .processResponse(
            LlmResponse(
              content: Content(role: 'model', parts: <Part>[Part.text('')]),
            ),
          )
          .drain<void>();
      await onlyEmpty
          .processResponse(
            LlmResponse(
              content: Content(role: 'model', parts: <Part>[Part.text('')]),
            ),
          )
          .drain<void>();
      expect(onlyEmpty.close()?.content?.parts.single.text, '');

      // Signed empty text after function call with STOP is preserved.
      final StreamingResponseAggregator signedAgg = StreamingResponseAggregator();
      await signedAgg
          .processResponse(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(name: 'fn', args: const <String, dynamic>{}, id: 'c1'),
                ],
              ),
            ),
          )
          .drain<void>();
      final List<int> sig = <int>[1, 2, 3, 4];
      await signedAgg
          .processResponse(
            LlmResponse(
              finishReason: 'STOP',
              content: Content(
                role: 'model',
                parts: <Part>[Part(text: '', thoughtSignature: sig)],
              ),
            ),
          )
          .drain<void>();
      final List<Part> finalParts = signedAgg.close()!.content!.parts;
      expect(finalParts, hasLength(2));
      expect(finalParts.last.thoughtSignature, sig);
    });
  });

  group('AnthropicLlm invalid-ID pairing with ID-less tool results (709e67c66)', () {
    test('pairs ID-less tool result with invalid-ID call without stealing answered calls', () async {
      Map<String, Object?>? captured;
      final AnthropicLlm model = AnthropicLlm(
        apiInvoker: ({
          required Map<String, Object?> request,
          required bool stream,
        }) async {
          captured = request;
          return <Map<String, Object?>>[
            <String, Object?>{
              'content': <Object?>[
                <String, Object?>{'type': 'text', 'text': 'ok'},
              ],
              'usage': <String, Object?>{
                'input_tokens': 1,
                'output_tokens': 1,
              },
              'stop_reason': 'end_turn',
            },
          ];
        },
      );

      final LlmRequest request = LlmRequest(
        model: 'claude-3-5-sonnet-20241022',
        contents: <Content>[
          Content.userText('run tool'),
          Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                name: 'lookup',
                args: const <String, dynamic>{'q': 'first'},
                id: 'bad id 1',
              ),
            ],
          ),
          Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'lookup',
                response: const <String, dynamic>{'res': '1'},
              ),
            ],
          ),
        ],
      );

      await model.generateContent(request).toList();
      final List<Object?> messages = captured!['messages']! as List<Object?>;
      final List<Object?> assistantContent =
          (messages[1]! as Map<String, Object?>)['content']! as List<Object?>;
      final List<Object?> userResultContent =
          (messages[2]! as Map<String, Object?>)['content']! as List<Object?>;
      final String callId =
          (assistantContent.single! as Map<String, Object?>)['id']! as String;
      final String resultId =
          (userResultContent.single! as Map<String, Object?>)['tool_use_id']!
              as String;
      expect(resultId, callId);
    });
  });

  group('LiteLlm extraBody merge (66bcdb655)', () {
    test('shallow-merges httpOptions.extraBody over constructor extraBody without mutation', () async {
      final Map<String, Object?> ctorExtra = <String, Object?>{
        'seed': 42,
        'priority': 'low',
        'litellm_session_id': 'sess-ctor',
      };
      Map<String, Object?>? capturedPayload;
      final LiteLlm llm = LiteLlm(
        model: 'openai/gpt-4o',
        extraBody: ctorExtra,
        completionsInvoker: ({
          required Map<String, Object?> payload,
          required bool stream,
        }) async {
          capturedPayload = payload;
          return <Map<String, Object?>>[
            <String, Object?>{
              'model': 'openai/gpt-4o',
              'choices': <Object?>[
                <String, Object?>{
                  'finish_reason': 'stop',
                  'message': <String, Object?>{
                    'role': 'assistant',
                    'content': 'ok',
                  },
                },
              ],
            },
          ];
        },
      );

      final LlmRequest request = LlmRequest(
        contents: <Content>[Content.userText('hi')],
        config: GenerateContentConfig(
          httpOptions: HttpOptions(
            extraBody: <String, Object?>{'priority': 'high', 'custom': true},
          ),
        ),
      );
      await llm.generateContent(request).toList();

      expect(capturedPayload?['seed'], 42);
      expect(capturedPayload?['priority'], 'high');
      expect(capturedPayload?['custom'], isTrue);
      expect(ctorExtra['priority'], 'low');
      expect(ctorExtra.containsKey('custom'), isFalse);

      // Empty httpOptions.extraBody must preserve constructor keys in headers.
      final Map<String, String> headers = llm.buildRequestHeaders(
        effectiveModel: 'litellm_proxy/gpt-4o',
        payload: const <String, Object?>{},
        sessionId: 'sess-req',
        httpOptions: HttpOptions(extraBody: const <String, Object?>{}),
      );
      expect(headers.containsKey('x-litellm-session-id'), isFalse);
    });
  });
}
