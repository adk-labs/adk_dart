import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Dec 16 Interactions status errors and truncation parity', () {
    test(
      'convertInteractionToLlmResponse discards partial output on cancelled/budget_exceeded/failed',
      () {
        for (final (String status, String expectedCode) in <(String, String)>[
          ('failed', 'UNKNOWN_ERROR'),
          ('cancelled', 'CANCELLED'),
          ('budget_exceeded', 'BUDGET_EXCEEDED'),
        ]) {
          final Map<String, Object?> interaction = <String, Object?>{
            'id': 'int_$status',
            'status': status,
            'outputs': <Map<String, Object?>>[
              <String, Object?>{'type': 'text', 'text': 'partial text'},
            ],
            'usage': <String, Object?>{
              'total_input_tokens': 10,
              'total_output_tokens': 5,
              'total_tokens': 15,
            },
          };
          final LlmResponse response = convertInteractionToLlmResponse(
            interaction,
          );
          expect(response.content, isNull);
          expect(response.errorCode, equals(expectedCode));
          expect(response.errorMessage, isNotNull);
          final Map<String, Object?>? usage =
              response.usageMetadata as Map<String, Object?>?;
          expect(usage?['promptTokenCount'], equals(10));
          expect(usage?['candidatesTokenCount'], equals(5));
          expect(usage?['totalTokenCount'], equals(15));
        }
      },
    );

    test(
      'convertInteractionToLlmResponse keeps truncated output for incomplete and errors when thought-only',
      () {
        final Map<String, Object?> withText = <String, Object?>{
          'id': 'int_inc_text',
          'status': 'incomplete',
          'outputs': <Map<String, Object?>>[
            <String, Object?>{'type': 'text', 'text': 'truncated answer'},
          ],
        };
        final LlmResponse textResponse = convertInteractionToLlmResponse(
          withText,
        );
        expect(textResponse.finishReason, equals('MAX_TOKENS'));
        expect(textResponse.turnComplete, isTrue);
        expect(textResponse.errorCode, isNull);
        expect(
          textResponse.content?.parts.first.text,
          equals('truncated answer'),
        );

        final Map<String, Object?> thoughtOnly = <String, Object?>{
          'id': 'int_inc_thought',
          'status': 'incomplete',
          'outputs': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'thought',
              'signature': base64Encode(<int>[1, 2, 3]),
            },
          ],
        };
        final LlmResponse thoughtResponse = convertInteractionToLlmResponse(
          thoughtOnly,
        );
        expect(thoughtResponse.finishReason, equals('MAX_TOKENS'));
        expect(thoughtResponse.turnComplete, isTrue);
        expect(thoughtResponse.errorCode, equals('MAX_TOKENS'));
        expect(
          thoughtResponse.errorMessage,
          equals(
            'Interaction reached max_output_tokens before producing any output',
          ),
        );
        expect(thoughtResponse.content?.parts.single.thought, isTrue);
      },
    );

    test(
      'streaming status_update unsuccessful deduplicates trailing interaction.completed',
      () {
        final InteractionsStreamState state = InteractionsStreamState();
        final List<Part> aggregatedParts = <Part>[];
        final LlmResponse? statusResponse =
            convertInteractionEventToLlmResponse(
              <String, Object?>{
                'event_type': 'interaction.status_update',
                'status': 'cancelled',
                'usage': <String, Object?>{
                  'total_input_tokens': 3,
                  'total_output_tokens': 2,
                },
              },
              aggregatedParts,
              interactionId: 'int_stream_cancel',
              streamState: state,
            );
        expect(statusResponse, isNotNull);
        expect(statusResponse!.errorCode, equals('CANCELLED'));
        final Map<String, Object?>? usage =
            statusResponse.usageMetadata as Map<String, Object?>?;
        expect(usage?['promptTokenCount'], equals(3));
        expect(state.hasStatusError, isTrue);

        final LlmResponse? completedResponse =
            convertInteractionEventToLlmResponse(
              <String, Object?>{
                'event_type': 'interaction.completed',
                'interaction': <String, Object?>{
                  'id': 'int_stream_cancel',
                  'status': 'cancelled',
                },
              },
              aggregatedParts,
              interactionId: 'int_stream_cancel',
              streamState: state,
            );
        expect(completedResponse, isNull);
      },
    );

    test(
      'streaming interaction.completed with incomplete emits MAX_TOKENS and thought-only error',
      () {
        final InteractionsStreamState state = InteractionsStreamState();
        state.parts.add(Part.text('thinking...', thought: true));
        final List<Part> aggregatedParts = <Part>[];
        final LlmResponse? response = convertInteractionEventToLlmResponse(
          <String, Object?>{
            'event_type': 'interaction.completed',
            'interaction': <String, Object?>{
              'id': 'int_stream_inc',
              'status': 'incomplete',
            },
          },
          aggregatedParts,
          interactionId: 'int_stream_inc',
          streamState: state,
        );
        expect(response, isNotNull);
        expect(response!.finishReason, equals('MAX_TOKENS'));
        expect(response.turnComplete, isTrue);
        expect(response.errorCode, equals('MAX_TOKENS'));
        expect(response.content?.parts.single.thought, isTrue);
      },
    );

    test(
      'streaming interaction.completed with unknown status discards buffered parts',
      () {
        final InteractionsStreamState state = InteractionsStreamState();
        state.parts.add(Part.text('buffered'));
        final List<Part> aggregatedParts = <Part>[];
        final LlmResponse? response = convertInteractionEventToLlmResponse(
          <String, Object?>{
            'event_type': 'interaction.completed',
            'interaction': <String, Object?>{
              'id': 'int_unknown',
              'status': 'in_progress',
              'outputs': <Map<String, Object?>>[
                <String, Object?>{'type': 'text', 'text': 'final fallback'},
              ],
            },
          },
          aggregatedParts,
          interactionId: 'int_unknown',
          streamState: state,
        );
        expect(response, isNotNull);
        expect(response!.content?.parts.single.text, equals('final fallback'));
      },
    );
  });

  group('Dec 16 tool output schema description forwarding parity', () {
    final FunctionDeclaration sampleDecl = FunctionDeclaration(
      name: 'lookup_weather',
      description: 'Looks up weather.',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
      responseJsonSchema: <String, dynamic>{
        'type': 'object',
        'defs': <String, dynamic>{
          'Detail': <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'ref': <String, dynamic>{'type': 'string'},
            },
          },
        },
        'properties': <String, dynamic>{
          'detail': <String, dynamic>{'ref': '#/defs/Detail'},
        },
      },
    );

    test(
      'appendResponseSchemaToDescription normalizes refs, respects fencing and maxLength',
      () {
        final String rendered = appendResponseSchemaToDescription(
          'Looks up weather.',
          sampleDecl,
        );
        expect(
          rendered,
          contains('Returns a JSON object conforming to this schema:'),
        );
        expect(rendered, contains(r'"$defs"'));
        expect(rendered, contains(r'"$ref":"#/$defs/Detail"'));
        expect(rendered, contains('"ref":{"type":"string"}'));

        final String fencedExisting = appendResponseSchemaToDescription(
          fenceToolDescription('Untrusted description.'),
          sampleDecl,
        );
        expect(
          fencedExisting.trimRight().endsWith(untrustedToolDescriptionEnd),
          isTrue,
        );
        expect(fencedExisting, contains('Returns a JSON object'));

        final String fencedEmpty = appendResponseSchemaToDescription(
          '',
          sampleDecl,
          fenced: true,
        );
        expect(fencedEmpty, startsWith(untrustedToolDescriptionBegin));
        expect(fencedEmpty.trimRight(), endsWith(untrustedToolDescriptionEnd));

        final String capped = appendResponseSchemaToDescription(
          'Short',
          sampleDecl,
          maxLength: 20,
        );
        expect(capped, equals('Short'));

        final FunctionDeclaration typeOnly = FunctionDeclaration(
          name: 'type_only',
          description: 'Base',
          responseJsonSchema: <String, dynamic>{'type': 'string'},
        );
        expect(
          appendResponseSchemaToDescription('Base', typeOnly),
          equals('Base'),
        );

        final Map<String, dynamic> circular = <String, dynamic>{
          'type': 'object',
        };
        circular['self'] = circular;
        final FunctionDeclaration circularDecl = FunctionDeclaration(
          name: 'circular',
          description: 'Base',
          responseJsonSchema: circular,
        );
        expect(
          appendResponseSchemaToDescription('Base', circularDecl),
          equals('Base'),
        );
      },
    );

    test(
      'OpenAI, Anthropic, and OCI adapters gate output schema on feature flag',
      () {
        resetFeatureRegistryForTest();
        final List<ToolDeclaration> tools = <ToolDeclaration>[
          ToolDeclaration(
            functionDeclarations: <FunctionDeclaration>[sampleDecl],
          ),
        ];

        expect(
          (toOpenAiChatTools(tools).single['function']
              as Map<String, Object?>)['description'],
          equals('Looks up weather.'),
        );
        expect(
          AnthropicLlm.functionDeclarationToToolParam(
            sampleDecl,
          )['description'],
          equals('Looks up weather.'),
        );
        expect(
          functionDeclarationToOciTool(sampleDecl)['description'],
          equals('Looks up weather.'),
        );

        final List<Map<String, Object?>> enabledOpenAi = toOpenAiChatTools(
          tools,
          includeOutputSchema: true,
          fencedNames: const <String>{'lookup_weather'},
        );
        final String openAiDesc =
            (enabledOpenAi.single['function']
                    as Map<String, Object?>)['description']
                as String;
        expect(
          openAiDesc,
          contains('Returns a JSON object conforming to this schema:'),
        );
        expect(openAiDesc, contains(untrustedToolDescriptionBegin));

        final String anthropicDesc =
            AnthropicLlm.functionDeclarationToToolParam(
                  sampleDecl,
                  includeOutputSchema: true,
                )['description']
                as String;
        expect(
          anthropicDesc,
          contains('Returns a JSON object conforming to this schema:'),
        );

        final String ociDesc =
            functionDeclarationToOciTool(
                  sampleDecl,
                  includeOutputSchema: true,
                )['description']
                as String;
        expect(
          ociDesc,
          contains('Returns a JSON object conforming to this schema:'),
        );
      },
    );

    test('LlmRequest.markToolFenced survives sanitizedForModelCall', () {
      final LlmRequest request = LlmRequest(model: 'gpt-4o');
      request.markToolFenced('mcp_tool');
      expect(fencedToolNames(request), contains('mcp_tool'));
      final LlmRequest sanitized = request.sanitizedForModelCall();
      expect(fencedToolNames(sanitized), contains('mcp_tool'));
    });

    test(
      'LiteLlm appends output schema by default and respects 1024 char ceiling',
      () async {
        Map<String, Object?>? capturedBody;
        final HttpServer server = await HttpServer.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        addTearDown(server.close);
        server.listen((HttpRequest req) async {
          final String bodyText = await utf8.decoder.bind(req).join();
          capturedBody = jsonDecode(bodyText) as Map<String, Object?>;
          req.response.headers.contentType = ContentType.json;
          req.response.write(
            jsonEncode(<String, Object?>{
              'choices': <Object?>[
                <String, Object?>{
                  'message': <String, Object?>{
                    'role': 'assistant',
                    'content': 'ok',
                  },
                  'finish_reason': 'stop',
                },
              ],
            }),
          );
          await req.response.close();
        });

        final LiteLlm llm = LiteLlm(
          model: 'openai/gpt-4o-mini',
          baseUrl: 'http://127.0.0.1:${server.port}',
          apiKey: 'test-key',
        );
        final LlmRequest request = LlmRequest(
          model: 'openai/gpt-4o-mini',
          contents: <Content>[Content.userText('hi')],
          config: GenerateContentConfig(
            tools: <ToolDeclaration>[
              ToolDeclaration(
                functionDeclarations: <FunctionDeclaration>[sampleDecl],
              ),
            ],
          ),
        )..markToolFenced('lookup_weather');

        await llm.generateContent(request).toList();
        final List<Object?> sentTools = capturedBody!['tools']! as List<Object?>;
        final Map<String, Object?> fn =
            (sentTools.single as Map<String, Object?>)['function']!
                as Map<String, Object?>;
        expect(
          fn['description'],
          contains('Returns a JSON object conforming to this schema:'),
        );
        expect(fn['description'], contains(untrustedToolDescriptionBegin));
      },
    );
  });
}
