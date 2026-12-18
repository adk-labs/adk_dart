import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Dec 18 Unit 1 parity (Models, Schemas, Streaming)', () {
    test('isGeminiMajorOrNewer treats unversioned aliases as current models', () {
      expect(isGeminiMajorOrNewer('gemini-flash-latest', 3), isTrue);
      expect(isGeminiMajorOrNewer('gemini-flash-latest', 4), isTrue);
      expect(isGeminiMajorOrNewer('models/gemini-pro-latest', 3), isTrue);
      expect(isGeminiMajorOrNewer('gemini-flash-lite-latest', 3), isTrue);
      expect(isGeminiMajorOrNewer('gemini-early-exp', 3), isTrue);
      expect(isGemini3OrNewer('gemini-flash-latest'), isTrue);
      expect(
        isGemini4OrNewerLive('gemini-flash-live-preview'),
        isTrue,
      );

      // Legacy pre-3 unnumbered names remain pre-3.
      expect(isGeminiMajorOrNewer('gemini-pro', 3), isFalse);
      expect(isGeminiMajorOrNewer('gemini-pro-vision', 3), isFalse);
      expect(isGeminiMajorOrNewer('gemini-ultra', 3), isFalse);
      expect(isGeminiMajorOrNewer('gemini-exp-1206', 3), isFalse);
      expect(
        isGeminiMajorOrNewer('gemini-live-2.5-flash-native-audio', 3),
        isFalse,
      );
      expect(isGeminiMajorOrNewer('gemini-robotics-er-1.5-preview', 3), isFalse);
      expect(isGeminiMajorOrNewer('gemini-', 3), isFalse);
      expect(isGeminiMajorOrNewer('gemini-3.', 3), isFalse);

      // withGemini4ThinkingLevel upgrades unnumbered aliases to thinking_level.
      final GenerateContentConfig cfg = GenerateContentConfig(
        thinkingConfig: <String, Object?>{
          'include_thoughts': false,
          'thinking_budget': 512,
        },
      );
      final GenerateContentConfig adjusted = withGemini4ThinkingLevel(
        cfg,
        model: 'gemini-flash-latest',
        defaultThinkingConfig: <String, Object?>{
          'include_thoughts': false,
          'thinking_budget': 512,
        },
        thinkingLevel: 'LOW',
      );
      expect(
        adjusted.thinkingConfig,
        <String, Object?>{'include_thoughts': false, 'thinking_level': 'LOW'},
      );
    });

    test('AnthropicLlm normalizes inline image/PDF MIME types and drops unsupported tool images', () {
      final Part imagePart = Part.fromInlineData(
        mimeType: ' image/jpeg; name=photo.jpg',
        data: <int>[1, 2, 3],
      );
      final Map<String, Object?> imageBlock = AnthropicLlm.partToMessageBlock(
        imagePart,
      );
      expect((imageBlock['source']! as Map)['media_type'], 'image/jpeg');

      final Part pdfPart = Part.fromInlineData(
        mimeType: ' APPLICATION/PDF ; name=doc.pdf',
        data: <int>[4, 5],
      );
      final Map<String, Object?> pdfBlock = AnthropicLlm.partToMessageBlock(
        pdfPart,
      );
      expect((pdfBlock['source']! as Map)['media_type'], 'application/pdf');

      final Part unsupportedImage = Part.fromInlineData(
        mimeType: 'IMAGE/BMP',
        data: <int>[9],
      );
      expect(
        () => AnthropicLlm.partToMessageBlock(unsupportedImage),
        throwsArgumentError,
      );

      final Part toolRespPart = Part.fromFunctionResponse(
        name: 'my_tool',
        response: <String, Object?>{'result': 'ok'},
        parts: <Part>[
          Part.fromInlineData(mimeType: 'IMAGE/PNG', data: <int>[1]),
          Part.fromInlineData(mimeType: 'IMAGE/BMP', data: <int>[2]),
          Part.fromInlineData(mimeType: 'Application/PDF', data: <int>[3]),
        ],
      );
      final Map<String, Object?> toolBlock = AnthropicLlm.partToMessageBlock(
        toolRespPart,
      );
      final List<Object?> content = toolBlock['content']! as List<Object?>;
      expect(content.length, 3); // text + image/png + application/pdf
      expect((content[1]! as Map)['type'], 'image');
      expect(
        ((content[1]! as Map)['source']! as Map)['media_type'],
        'image/png',
      );
      expect((content[2]! as Map)['type'], 'document');
      expect(
        ((content[2]! as Map)['source']! as Map)['media_type'],
        'application/pdf',
      );
    });

    test('LiteLlm injects x-litellm-session-id only for proxied calls without caller correlation', () {
      final LiteLlm proxied = LiteLlm(model: 'litellm_proxy/openai/gpt-4o');
      final Map<String, String> headers = proxied.buildRequestHeaders(
        effectiveModel: 'litellm_proxy/openai/gpt-4o',
        payload: <String, Object?>{},
        sessionId: 'sess-123',
      );
      expect(headers['x-litellm-session-id'], 'sess-123');

      // Non-proxied model does not inject header.
      final LiteLlm direct = LiteLlm(model: 'openai/gpt-4o');
      final Map<String, String> directHeaders = direct.buildRequestHeaders(
        effectiveModel: 'openai/gpt-4o',
        payload: <String, Object?>{},
        sessionId: 'sess-123',
      );
      expect(directHeaders.containsKey('x-litellm-session-id'), isFalse);

      // Existing correlation header (including baggage session.id) skips injection.
      final Map<String, String> withBaggage = proxied.buildRequestHeaders(
        effectiveModel: 'litellm_proxy/openai/gpt-4o',
        payload: <String, Object?>{},
        sessionId: 'sess-123',
        baseHeaders: <String, String>{'baggage': 'foo=bar, session.id=abc'},
      );
      expect(withBaggage.containsKey('x-litellm-session-id'), isFalse);

      // Existing correlation body skips injection.
      final Map<String, String> withBodyMeta = proxied.buildRequestHeaders(
        effectiveModel: 'litellm_proxy/openai/gpt-4o',
        payload: <String, Object?>{
          'metadata': <String, Object?>{'trace_id': 't-1'},
        },
        sessionId: 'sess-123',
      );
      expect(withBodyMeta.containsKey('x-litellm-session-id'), isFalse);

      // Invalid header value (leading space / newline) is skipped.
      final Map<String, String> invalid = proxied.buildRequestHeaders(
        effectiveModel: 'litellm_proxy/openai/gpt-4o',
        payload: <String, Object?>{},
        sessionId: ' sess-bad',
      );
      expect(invalid.containsKey('x-litellm-session-id'), isFalse);

      // LlmRequest.sanitizedForModelCall preserves sessionId without serializing it.
      final LlmRequest req = LlmRequest(
        model: 'litellm_proxy/openai/gpt-4o',
        sessionId: 'sess-999',
      );
      expect(req.sanitizedForModelCall().sessionId, 'sess-999');
    });

    test('urlContextMetadata propagates across StreamingResponseAggregator, LlmResponse, and Event', () async {
      final StreamingResponseAggregator agg = StreamingResponseAggregator();
      final Map<String, Object?> urlMeta = <String, Object?>{
        'urlMetadata': <Object?>[
          <String, Object?>{
            'retrievedUrl': 'https://example.com',
            'urlRetrievalStatus': 'URL_RETRIEVAL_STATUS_SUCCESS',
          },
        ],
      };

      final List<LlmResponse> out = <LlmResponse>[];
      await for (final LlmResponse r in agg.processResponse(
        LlmResponse(
          content: Content.modelText('Hello '),
          partial: true,
          urlContextMetadata: urlMeta,
        ),
      )) {
        out.add(r);
      }
      await for (final LlmResponse r in agg.processResponse(
        LlmResponse(
          content: Content.modelText('world'),
          partial: false,
          finishReason: 'STOP',
        ),
      )) {
        out.add(r);
      }
      final LlmResponse? closed = agg.close();
      expect(closed, isNotNull);
      expect(closed!.urlContextMetadata, urlMeta);

      final Event event = Event(
        invocationId: 'inv-1',
        author: 'model',
        urlContextMetadata: urlMeta,
      );
      expect(event.copyWith().urlContextMetadata, urlMeta);
    });

    test('LiteLlm avoids double-counting reasoning tokens and clamps out-of-range values', () {
      final LlmResponse normal = LiteLlm.parseCompletionResponse(<String, Object?>{
        'model': 'openai/o3',
        'choices': <Object?>[
          <String, Object?>{
            'finish_reason': 'stop',
            'message': <String, Object?>{'role': 'assistant', 'content': 'ok'},
          },
        ],
        'usage': <String, Object?>{
          'prompt_tokens': 10,
          'completion_tokens': 25,
          'total_tokens': 35,
          'completion_tokens_details': <String, Object?>{'reasoning_tokens': 5},
        },
      });
      expect(
        (normal.usageMetadata! as Map)['candidates_token_count'],
        20,
      );
      expect((normal.usageMetadata! as Map)['thoughts_token_count'], 5);

      final LlmResponse clamped = LiteLlm.parseCompletionResponse(<String, Object?>{
        'model': 'openai/o3',
        'choices': <Object?>[
          <String, Object?>{
            'finish_reason': 'stop',
            'message': <String, Object?>{'role': 'assistant', 'content': 'ok'},
          },
        ],
        'usage': <String, Object?>{
          'prompt_tokens': 10,
          'completion_tokens': 20,
          'total_tokens': 30,
          'completion_tokens_details': <String, Object?>{'reasoning_tokens': 50},
        },
      });
      expect(
        (clamped.usageMetadata! as Map)['candidates_token_count'],
        0,
      );
      expect((clamped.usageMetadata! as Map)['thoughts_token_count'], 20);

      final LlmResponse negative = LiteLlm.parseCompletionResponse(<String, Object?>{
        'model': 'openai/o3',
        'choices': <Object?>[
          <String, Object?>{
            'finish_reason': 'stop',
            'message': <String, Object?>{'role': 'assistant', 'content': 'ok'},
          },
        ],
        'usage': <String, Object?>{
          'prompt_tokens': 10,
          'completion_tokens': 25,
          'total_tokens': 35,
          'completion_tokens_details': <String, Object?>{'reasoning_tokens': -3},
        },
      });
      expect(
        (negative.usageMetadata! as Map)['candidates_token_count'],
        25,
      );
      expect(
        (negative.usageMetadata! as Map).containsKey('thoughts_token_count'),
        isFalse,
      );
    });

    test('lowercaseSchemaTypes preserves nullable values and enforces strict object unions', () {
      final Map<String, Object?> schema = <String, Object?>{
        'type': 'OBJECT',
        'properties': <String, Object?>{
          'name': <String, Object?>{'type': 'STRING', 'nullable': true},
          'status': <String, Object?>{
            'type': 'STRING',
            'enum': <Object?>['OPEN', 'CLOSED'],
            'nullable': true,
          },
          'refField': <String, Object?>{
            r'$ref': r'#/$defs/Child',
            'nullable': true,
          },
          'nonNullable': <String, Object?>{
            'type': 'INTEGER',
            'nullable': false,
          },
          'obj': <String, Object?>{
            'type': 'OBJECT',
            'nullable': true,
            'properties': <String, Object?>{
              'x': <String, Object?>{'type': 'STRING'},
            },
          },
        },
      };
      lowercaseSchemaTypes(schema);
      enforceStrictOpenAiSchema(schema);

      final Map<String, Object?> props =
          schema['properties']! as Map<String, Object?>;
      expect((props['name']! as Map)['type'], <Object?>['string', 'null']);
      expect((props['name']! as Map).containsKey('nullable'), isFalse);
      expect(
        (props['status']! as Map)['enum'],
        <Object?>['OPEN', 'CLOSED', null],
      );
      expect((props['refField']! as Map)['anyOf'], <Object?>[
        <String, Object?>{r'$ref': r'#/$defs/Child'},
        <String, Object?>{'type': 'null'},
      ]);
      expect((props['nonNullable']! as Map)['type'], 'integer');
      expect((props['nonNullable']! as Map).containsKey('nullable'), isFalse);
      expect((props['obj']! as Map)['additionalProperties'], isFalse);
      expect((props['obj']! as Map)['required'], <String>['x']);

      // Gemini models in LiteLlm keep nullable untouched.
      final Map<String, Object?> geminiPayload = LiteLlm.buildPayload(
        LlmRequest(
          model: 'gemini/gemini-2.5-flash',
          config: GenerateContentConfig(
            tools: <ToolDeclaration>[
              ToolDeclaration(
                functionDeclarations: <FunctionDeclaration>[
                  FunctionDeclaration(
                    name: 'do_thing',
                    parameters: <String, Object?>{
                      'type': 'OBJECT',
                      'properties': <String, Object?>{
                        'tag': <String, Object?>{
                          'type': 'STRING',
                          'nullable': true,
                        },
                      },
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
        stream: false,
      );
      final Map<String, Object?> toolParams =
          (((geminiPayload['tools']! as List).first as Map)['function']!
                  as Map)['parameters']!
              as Map<String, Object?>;
      expect(
        ((toolParams['properties']! as Map)['tag']! as Map)['nullable'],
        isTrue,
      );
    });

    test('populateClientFunctionCallId renumbers duplicate call IDs in one response', () {
      final Event event = Event(
        invocationId: 'inv-1',
        author: 'model',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(name: 'tool_a', id: 'dup-id'),
            Part.fromFunctionCall(name: 'tool_b', id: 'dup-id'),
            Part.fromFunctionCall(name: 'tool_c'),
          ],
        ),
      );
      populateClientFunctionCallId(event);
      final List<FunctionCall> calls = event.getFunctionCalls();
      expect(calls[0].id, 'dup-id');
      expect(calls[1].id, isNot('dup-id'));
      expect(calls[1].id, isNotEmpty);
      expect(calls[2].id, isNotEmpty);
      expect(<String?>{calls[0].id, calls[1].id, calls[2].id}.length, 3);
    });

    test('LiteLlm parses DeepSeek-V3.1 inline tool calls and isolates unclosed calls', () {
      const String callsBegin = '<\uff5ctool\u2581calls\u2581begin\uff5c>';
      const String callsEnd = '<\uff5ctool\u2581calls\u2581end\uff5c>';
      const String callBegin = '<\uff5ctool\u2581call\u2581begin\uff5c>';
      const String callEnd = '<\uff5ctool\u2581call\u2581end\uff5c>';
      const String sep = '<\uff5ctool\u2581sep\uff5c>';

      // 1. Standard V3.1 wrapped call
      final LlmResponse v31 = LiteLlm.parseCompletionResponse(<String, Object?>{
        'model': 'deepseek/deepseek-chat',
        'choices': <Object?>[
          <String, Object?>{
            'finish_reason': 'stop',
            'message': <String, Object?>{
              'role': 'assistant',
              'content':
                  'Checking...\n$callsBegin${callBegin}get_weather$sep'
                  '${jsonEncode(<String, Object?>{'city': 'Seoul'})}$callEnd$callsEnd',
            },
          },
        ],
      });
      final List<FunctionCall> v31Calls = v31.content!.parts
          .where((Part p) => p.functionCall != null)
          .map((Part p) => p.functionCall!)
          .toList();
      expect(v31Calls.length, 1);
      expect(v31Calls.first.name, 'get_weather');
      expect(v31Calls.first.args, <String, Object?>{'city': 'Seoul'});

      // 2. Quoted DeepSeek token inside JSON string argument does not break parsing
      final LlmResponse quoted = LiteLlm.parseCompletionResponse(<String, Object?>{
        'model': 'deepseek/deepseek-chat',
        'choices': <Object?>[
          <String, Object?>{
            'finish_reason': 'stop',
            'message': <String, Object?>{
              'role': 'assistant',
              'content':
                  '$callsBegin${callBegin}echo$sep'
                  '${jsonEncode(<String, Object?>{'text': 'contains $callEnd token'})}'
                  '$callEnd$callsEnd',
            },
          },
        ],
      });
      final FunctionCall quotedCall = quoted.content!.parts
          .firstWhere((Part p) => p.functionCall != null)
          .functionCall!;
      expect(quotedCall.args['text'], 'contains $callEnd token');

      // 3. Unclosed call does not swallow the subsequent valid call
      final LlmResponse unclosedThenValid = LiteLlm.parseCompletionResponse(
        <String, Object?>{
          'model': 'deepseek/deepseek-chat',
          'choices': <Object?>[
            <String, Object?>{
              'finish_reason': 'stop',
              'message': <String, Object?>{
                'role': 'assistant',
                'content':
                    '${callBegin}broken$sep{"a": 1'
                    '${callBegin}function_search$sep{"q": "ok"}$callEnd',
              },
            },
          ],
        },
      );
      final List<FunctionCall> recovered = unclosedThenValid.content!.parts
          .where((Part p) => p.functionCall != null)
          .map((Part p) => p.functionCall!)
          .toList();
      expect(recovered.length, 1);
      expect(recovered.first.name, 'function_search');
      expect(recovered.first.args, <String, Object?>{'q': 'ok'});
    });
  });
}
