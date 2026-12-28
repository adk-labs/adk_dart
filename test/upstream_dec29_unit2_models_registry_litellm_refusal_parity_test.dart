import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _CustomGemini extends Gemini {
  _CustomGemini({required super.model});
}

class _CustomGemma extends GemmaLlm {
  _CustomGemma({required super.model});
}

class _ExplicitResourceModel extends BaseLlm {
  _ExplicitResourceModel({required super.model});

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('explicit'));
  }
}

void main() {
  group('LLMRegistry Gemini resource name fallback (e5b1391bf)', () {
    setUp(() {
      LLMRegistry.clear();
    });

    test('resolves models/<gemini> preserving original spelling', () {
      final BaseLlm llm = LLMRegistry.newLlm('models/gemini-2.5-flash');
      expect(llm, isA<Gemini>());
      expect(llm.model, 'models/gemini-2.5-flash');

      final BaseLlm gemma4 = LLMRegistry.newLlm('models/gemma-4-31b-it');
      expect(gemma4, isA<Gemini>());
      expect(gemma4.model, 'models/gemma-4-31b-it');
    });

    test('rejects Gemma 3, non-Gemini, unknown, and non-bare resource names', () {
      for (final String model in <String>[
        'models/gemma-3-27b-it',
        'models/claude-3-5-sonnet-20241022',
        'models/unknown-model',
        'models/a/b',
        'models/gemini-2.5-flash:generateContent',
        'models/',
      ]) {
        expect(
          () => LLMRegistry.resolve(model),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              contains(model),
            ),
          ),
          reason: 'Expected $model to be rejected',
        );
      }
    });

    test('explicit registration for models/<name> wins over fallback', () {
      LLMRegistry.register(
        supportedModels: <RegExp>[RegExp(r'models/gemini-2\.5-flash')],
        factory: (String model) => _ExplicitResourceModel(model: model),
      );

      final BaseLlm llm = LLMRegistry.newLlm('models/gemini-2.5-flash');
      expect(llm, isA<_ExplicitResourceModel>());
      expect(llm.model, 'models/gemini-2.5-flash');
    });

    test('allows custom Gemini subclass fallback and rejects custom Gemma subclass', () {
      LLMRegistry.register(
        supportedModels: <RegExp>[RegExp(r'my-gemini-.*')],
        factory: (String model) => _CustomGemini(model: model),
      );
      LLMRegistry.register(
        supportedModels: <RegExp>[RegExp(r'my-gemma-.*')],
        factory: (String model) => _CustomGemma(model: model),
      );

      final BaseLlm customGemini = LLMRegistry.newLlm('models/my-gemini-1');
      expect(customGemini, isA<_CustomGemini>());
      expect(customGemini.model, 'models/my-gemini-1');

      expect(
        () => LLMRegistry.resolve('models/my-gemma-1'),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('LiteLlm refusal text preservation (084fd508d)', () {
    test('non-streaming preserves message.refusal and provider_specific_fields.refusal', () {
      final LlmResponse direct = LiteLlm.parseCompletionResponse(
        <String, Object?>{
          'model': 'openai/gpt-4o',
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'content': null,
                'refusal': 'I cannot help with that request.',
              },
            },
          ],
        },
      );
      expect(
        direct.content?.parts.map((Part p) => p.text).toList(),
        <String?>['I cannot help with that request.'],
      );
      expect(direct.finishReason, 'STOP');

      final LlmResponse providerField = LiteLlm.parseCompletionResponse(
        <String, Object?>{
          'model': 'openai/gpt-4o',
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'provider_specific_fields': <String, Object?>{
                  'refusal': 'Blocked by provider policy.',
                },
              },
            },
          ],
        },
      );
      expect(
        providerField.content?.parts.map((Part p) => p.text).toList(),
        <String?>['Blocked by provider policy.'],
      );
    });

    test('non-streaming appends refusal after content and never parses inline tool calls', () {
      const String jsonLikeRefusal = '{"name":"foo","arguments":{}}';
      final LlmResponse combined = LiteLlm.parseCompletionResponse(
        <String, Object?>{
          'model': 'openai/gpt-4o',
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'content': 'Partial note.',
                'refusal': jsonLikeRefusal,
              },
            },
          ],
        },
      );
      expect(combined.content?.parts, hasLength(2));
      expect(combined.content?.parts[0].text, 'Partial note.');
      expect(combined.content?.parts[1].text, jsonLikeRefusal);
      expect(combined.content?.parts[1].functionCall, isNull);
    });

    test('streaming preserves delta.refusal chunks and finalizes cleanly', () async {
      final LiteLlm llm = LiteLlm(
        model: 'openai/gpt-4o',
        completionsInvoker: ({
          required Map<String, Object?> payload,
          required bool stream,
        }) async {
          return <Map<String, Object?>>[
            <String, Object?>{
              'model': 'openai/gpt-4o',
              'choices': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'delta': <String, Object?>{'refusal': 'Cannot '},
                },
              ],
            },
            <String, Object?>{
              'model': 'openai/gpt-4o',
              'choices': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'delta': <String, Object?>{
                    'provider_specific_fields': <String, Object?>{
                      'refusal': '{"name":"foo","arguments":{}}',
                    },
                  },
                  'finish_reason': 'stop',
                },
              ],
            },
          ];
        },
      );

      final List<LlmResponse> responses = await llm
          .generateContent(
            LlmRequest(contents: <Content>[Content.userText('Hi')]),
            stream: true,
          )
          .toList();

      expect(responses, hasLength(3));
      expect(responses[0].partial, isTrue);
      expect(responses[0].content?.parts.single.text, 'Cannot ');
      expect(responses[1].partial, isTrue);
      expect(
        responses[1].content?.parts.single.text,
        '{"name":"foo","arguments":{}}',
      );
      expect(responses[2].partial, isFalse);
      expect(
        responses[2].content?.parts.single.text,
        'Cannot {"name":"foo","arguments":{}}',
      );
      expect(responses[2].content?.parts.single.functionCall, isNull);
      expect(responses[2].finishReason, 'STOP');
    });

    test('streaming preserves refusal alongside content and stop chunk', () async {
      final LiteLlm llm = LiteLlm(
        model: 'openai/gpt-4o',
        completionsInvoker: ({
          required Map<String, Object?> payload,
          required bool stream,
        }) async {
          return <Map<String, Object?>>[
            <String, Object?>{
              'model': 'openai/gpt-4o',
              'choices': <Object?>[
                <String, Object?>{
                  'index': 0,
                  'delta': <String, Object?>{
                    'content': 'Prefix. ',
                    'refusal': 'Refused.',
                  },
                  'finish_reason': 'stop',
                },
              ],
            },
          ];
        },
      );

      final List<LlmResponse> responses = await llm
          .generateContent(
            LlmRequest(contents: <Content>[Content.userText('Hi')]),
            stream: true,
          )
          .toList();

      final LlmResponse finalResponse = responses.last;
      expect(finalResponse.partial, isFalse);
      expect(
        finalResponse.content?.parts.map((Part p) => p.text).toList(),
        <String?>['Prefix. ', 'Refused.'],
      );
      expect(finalResponse.finishReason, 'STOP');
    });
  });
}
