import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _RecordingAnthropicTransport implements AnthropicRestTransport {
  Map<String, Object?>? lastRequest;
  String? lastApiKey;
  String? lastBaseUrl;
  String? lastApiVersion;
  Map<String, String>? lastHeaders;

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
    lastApiKey = apiKey;
    lastBaseUrl = baseUrl;
    lastApiVersion = apiVersion;
    lastHeaders = Map<String, String>.from(headers);
    return <String, Object?>{
      'content': <Object?>[
        <String, Object?>{'type': 'text', 'text': 'transport-ok'},
      ],
      'usage': <String, Object?>{'input_tokens': 3, 'output_tokens': 4},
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
  }) {
    throw UnimplementedError();
  }
}

void main() {
  group('anthropic runtime parity', () {
    test(
      'non-streaming transport omits stream flag and returns runtime output',
      () async {
        final _RecordingAnthropicTransport transport =
            _RecordingAnthropicTransport();
        final AnthropicLlm llm = AnthropicLlm(
          model: 'claude-sonnet-4-20250514',
          restTransport: transport,
          environment: <String, String>{'ANTHROPIC_API_KEY': 'test-key'},
        );

        final List<LlmResponse> responses = await llm
            .generateContent(
              LlmRequest(
                model: 'claude-sonnet-4-20250514',
                contents: <Content>[Content.userText('hello')],
                config: GenerateContentConfig(systemInstruction: 'be helpful'),
              ),
            )
            .toList();

        expect(responses, hasLength(1));
        expect(responses.single.content?.parts.single.text, 'transport-ok');
        expect(responses.single.turnComplete, isTrue);
        expect(transport.lastRequest, isNotNull);
        expect(transport.lastRequest!.containsKey('stream'), isFalse);
        expect(transport.lastRequest!['system'], 'be helpful');
        expect(transport.lastApiKey, 'test-key');
        expect(transport.lastBaseUrl, 'https://api.anthropic.com/v1');
        expect(transport.lastApiVersion, '2023-06-01');
      },
    );

    test(
      'thinking config is translated to Anthropic request payload',
      () async {
        final _RecordingAnthropicTransport transport =
            _RecordingAnthropicTransport();
        final AnthropicLlm llm = AnthropicLlm(
          model: 'claude-sonnet-4-20250514',
          restTransport: transport,
          environment: <String, String>{'ANTHROPIC_API_KEY': 'test-key'},
        );

        await llm
            .generateContent(
              LlmRequest(
                model: 'claude-sonnet-4-20250514',
                contents: <Content>[Content.userText('think')],
                config: GenerateContentConfig(
                  thinkingConfig: <String, Object?>{'thinkingBudget': 1024},
                ),
              ),
            )
            .toList();

        expect(transport.lastRequest!['thinking'], <String, Object?>{
          'type': 'enabled',
          'budget_tokens': 1024,
        });
      },
    );

    test(
      'streaming text yields partial chunks and a final aggregated response',
      () async {
        final AnthropicLlm llm = AnthropicLlm(
          model: 'claude-sonnet-4-20250514',
          streamInvoker: ({required Map<String, Object?> request}) {
            expect(request['stream'], isTrue);
            return Stream<Map<String, Object?>>.fromIterable(
              <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'message_start',
                  'message': <String, Object?>{
                    'usage': <String, Object?>{
                      'input_tokens': 10,
                      'output_tokens': 0,
                    },
                  },
                },
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 0,
                  'content_block': <String, Object?>{
                    'type': 'text',
                    'text': '',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 0,
                  'delta': <String, Object?>{
                    'type': 'text_delta',
                    'text': 'Hello ',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 0,
                  'delta': <String, Object?>{
                    'type': 'text_delta',
                    'text': 'world!',
                  },
                },
                <String, Object?>{
                  'type': 'message_delta',
                  'usage': <String, Object?>{'output_tokens': 5},
                },
                <String, Object?>{'type': 'message_stop'},
              ],
            );
          },
        );

        final List<LlmResponse> responses = await llm
            .generateContent(
              LlmRequest(
                model: 'claude-sonnet-4-20250514',
                contents: <Content>[Content.userText('Hi')],
                config: GenerateContentConfig(systemInstruction: 'Test'),
              ),
              stream: true,
            )
            .toList();

        expect(responses, hasLength(3));
        expect(responses[0].partial, isTrue);
        expect(responses[0].content?.parts.single.text, 'Hello ');
        expect(responses[1].partial, isTrue);
        expect(responses[1].content?.parts.single.text, 'world!');
        expect(responses[2].partial, isFalse);
        expect(responses[2].turnComplete, isTrue);
        expect(responses[2].content?.parts.single.text, 'Hello world!');
        expect(responses[2].usageMetadata, <String, Object?>{
          'prompt_token_count': 10,
          'candidates_token_count': 5,
          'total_token_count': 15,
        });
      },
    );

    test(
      'streaming tool use accumulates final function call arguments',
      () async {
        final AnthropicLlm llm = AnthropicLlm(
          model: 'claude-sonnet-4-20250514',
          streamInvoker: ({required Map<String, Object?> request}) {
            expect(request['stream'], isTrue);
            return Stream<Map<String, Object?>>.fromIterable(
              <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'message_start',
                  'message': <String, Object?>{
                    'usage': <String, Object?>{
                      'input_tokens': 20,
                      'output_tokens': 0,
                    },
                  },
                },
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 0,
                  'content_block': <String, Object?>{
                    'type': 'text',
                    'text': '',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 0,
                  'delta': <String, Object?>{
                    'type': 'text_delta',
                    'text': 'Checking.',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 1,
                  'content_block': <String, Object?>{
                    'type': 'tool_use',
                    'id': 'toolu_abc',
                    'name': 'get_weather',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 1,
                  'delta': <String, Object?>{
                    'type': 'input_json_delta',
                    'partial_json': '{"city":"Paris"}',
                  },
                },
                <String, Object?>{
                  'type': 'message_delta',
                  'usage': <String, Object?>{'output_tokens': 12},
                },
                <String, Object?>{'type': 'message_stop'},
              ],
            );
          },
        );

        final List<LlmResponse> responses = await llm
            .generateContent(
              LlmRequest(
                model: 'claude-sonnet-4-20250514',
                contents: <Content>[Content.userText('Weather?')],
                config: GenerateContentConfig(systemInstruction: 'Test'),
              ),
              stream: true,
            )
            .toList();

        expect(responses, hasLength(4));
        expect(responses.first.partial, isTrue);
        expect(responses.first.content?.parts.single.text, 'Checking.');
        expect(responses[1].partial, isTrue);
        expect(responses[1].content?.parts.single.functionCall?.name, 'get_weather');
        expect(responses[2].partial, isTrue);
        expect(responses[2].content?.parts.single.functionCall?.partialArgs, isNotEmpty);
        expect(responses.last.partial, isFalse);
        expect(responses.last.content?.parts, hasLength(2));
        expect(responses.last.content?.parts[0].text, 'Checking.');
        expect(
          responses.last.content?.parts[1].functionCall?.name,
          'get_weather',
        );
        expect(responses.last.content?.parts[1].functionCall?.id, 'toolu_abc');
        expect(
          responses.last.content?.parts[1].functionCall?.args,
          <String, dynamic>{'city': 'Paris'},
        );
      },
    );

    test(
      'streaming thinking yields partial thought and final signed thought part',
      () async {
        final AnthropicLlm llm = AnthropicLlm(
          model: 'claude-sonnet-4-20250514',
          streamInvoker: ({required Map<String, Object?> request}) {
            return Stream<Map<String, Object?>>.fromIterable(
              <Map<String, Object?>>[
                <String, Object?>{
                  'type': 'message_start',
                  'message': <String, Object?>{
                    'usage': <String, Object?>{
                      'input_tokens': 8,
                      'output_tokens': 0,
                    },
                  },
                },
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 0,
                  'content_block': <String, Object?>{
                    'type': 'thinking',
                    'thinking': '',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 0,
                  'delta': <String, Object?>{
                    'type': 'thinking_delta',
                    'thinking': 'reason ',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 0,
                  'delta': <String, Object?>{
                    'type': 'thinking_delta',
                    'thinking': 'step',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 0,
                  'delta': <String, Object?>{
                    'type': 'signature_delta',
                    'signature': 'sig-thinking',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_start',
                  'index': 1,
                  'content_block': <String, Object?>{
                    'type': 'text',
                    'text': '',
                  },
                },
                <String, Object?>{
                  'type': 'content_block_delta',
                  'index': 1,
                  'delta': <String, Object?>{
                    'type': 'text_delta',
                    'text': 'answer',
                  },
                },
                <String, Object?>{
                  'type': 'message_delta',
                  'usage': <String, Object?>{'output_tokens': 6},
                },
                <String, Object?>{'type': 'message_stop'},
              ],
            );
          },
        );

        final List<LlmResponse> responses = await llm
            .generateContent(
              LlmRequest(
                model: 'claude-sonnet-4-20250514',
                contents: <Content>[Content.userText('Hi')],
              ),
              stream: true,
            )
            .toList();

        expect(responses.first.content?.parts.single.thought, isTrue);
        expect(responses.first.content?.parts.single.text, 'reason ');
        final List<Part> finalParts = responses.last.content!.parts;
        expect(finalParts, hasLength(2));
        expect(finalParts.first.thought, isTrue);
        expect(finalParts.first.text, 'reason step');
        expect(finalParts.first.thoughtSignature, 'sig-thinking'.codeUnits);
        expect(finalParts.last.text, 'answer');
      },
    );

    test('messageToLlmResponse sets modelVersion from concrete message model', () {
      final Map<String, Object?> message = <String, Object?>{
        'id': 'msg_1',
        'model': 'claude-sonnet-4-20250514',
        'content': <Object?>[
          <String, Object?>{'type': 'text', 'text': 'hi'},
        ],
        'usage': <String, Object?>{'input_tokens': 100, 'output_tokens': 20},
        'stop_reason': 'end_turn',
      };

      final LlmResponse response = AnthropicLlm.messageToLlmResponse(message);
      expect(response.modelVersion, 'claude-sonnet-4-20250514');
    });

    test('streaming sets modelVersion on partial deltas and final response', () async {
      final AnthropicLlm llm = AnthropicLlm(
        model: 'claude-3-5-sonnet-latest',
        streamInvoker: ({required Map<String, Object?> request}) {
          return Stream<Map<String, Object?>>.fromIterable(
            <Map<String, Object?>>[
              <String, Object?>{
                'type': 'message_start',
                'message': <String, Object?>{
                  'model': 'claude-sonnet-4-20250514',
                  'usage': <String, Object?>{
                    'input_tokens': 10,
                    'output_tokens': 0,
                  },
                },
              },
              <String, Object?>{
                'type': 'content_block_start',
                'index': 0,
                'content_block': <String, Object?>{
                  'type': 'text',
                  'text': '',
                },
              },
              <String, Object?>{
                'type': 'content_block_delta',
                'index': 0,
                'delta': <String, Object?>{
                  'type': 'text_delta',
                  'text': 'Hi',
                },
              },
              <String, Object?>{'type': 'content_block_stop', 'index': 0},
              <String, Object?>{
                'type': 'message_delta',
                'delta': <String, Object?>{'stop_reason': 'end_turn'},
                'usage': <String, Object?>{'output_tokens': 5},
              },
              <String, Object?>{'type': 'message_stop'},
            ],
          );
        },
      );

      final List<LlmResponse> responses = await llm
          .generateContent(
            LlmRequest(
              model: 'claude-3-5-sonnet-latest',
              contents: <Content>[Content.userText('Hi')],
            ),
            stream: true,
          )
          .toList();

      expect(responses, hasLength(2));
      final LlmResponse partial = responses[0];
      final LlmResponse finalResp = responses[1];
      expect(partial.partial, isTrue);
      expect(partial.modelVersion, 'claude-sonnet-4-20250514');
      expect(finalResp.partial, isFalse);
      expect(finalResp.modelVersion, 'claude-sonnet-4-20250514');
    });
  });
}
