import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

enum _TestCodeLang { python, languageUnspecified }

void main() {
  group('Dec 17 Gemini 3+ built-in and function tool combination parity', () {
    LlmRequest mixedToolRequest(
      String model, {
      LlmToolConfig? toolConfig,
      bool useFileSearch = false,
    }) {
      return LlmRequest(
        model: model,
        contents: <Content>[Content.userText('hello')],
        config: GenerateContentConfig(
          toolConfig: toolConfig,
          tools: <ToolDeclaration>[
            ToolDeclaration(
              googleSearch: useFileSearch ? null : <String, Object?>{},
              fileSearch: useFileSearch
                  ? <String, Object?>{
                      'stores': <String>['s1'],
                    }
                  : null,
            ),
            ToolDeclaration(
              functionDeclarations: <FunctionDeclaration>[
                FunctionDeclaration(name: 'get_weather', description: 'weather'),
              ],
            ),
          ],
        ),
      );
    }

    test(
      'enables includeServerSideToolInvocations for Gemini 3+, aliases, and non-Gemini',
      () async {
        for (final String modelName in <String>[
          'gemini-3.1-pro-preview',
          'gemini-flash-latest',
          'gemma-4-31b-it',
        ]) {
          Map<String, Object?>? capturedBody;
          final HttpServer server = await HttpServer.bind(
            InternetAddress.loopbackIPv4,
            0,
          );
          addTearDown(server.close);
          server.listen((HttpRequest req) async {
            capturedBody =
                jsonDecode(await utf8.decoder.bind(req).join())
                    as Map<String, Object?>;
            req.response.headers.contentType = ContentType.json;
            req.response.write(
              jsonEncode(<String, Object?>{
                'candidates': <Object?>[
                  <String, Object?>{
                    'content': <String, Object?>{
                      'role': 'model',
                      'parts': <Object?>[
                        <String, Object?>{'text': 'ok'},
                      ],
                    },
                    'finishReason': 'STOP',
                  },
                ],
              }),
            );
            await req.response.close();
          });

          final Gemini gemini = Gemini(
            model: modelName,
            baseUrl: 'http://127.0.0.1:${server.port}',
            environment: const <String, String>{'GOOGLE_API_KEY': 'test-key'},
          );
          final LlmRequest request = mixedToolRequest(
            modelName,
            useFileSearch: modelName == 'gemini-3.1-pro-preview',
          );
          await gemini.generateContent(request).toList();
          final Map<String, Object?>? toolConfig =
              capturedBody?['toolConfig'] as Map<String, Object?>?;
          expect(
            toolConfig?['includeServerSideToolInvocations'],
            isTrue,
            reason: 'Expected enabled for $modelName',
          );
        }
      },
    );

    test('serializes fileSearch', () {
      final Map<String, dynamic> serialized = serializeGeminiToolDeclaration(
        ToolDeclaration(
          fileSearch: <String, Object?>{
            'stores': <String>['s1'],
          },
        ),
      );
      expect(
        serialized['fileSearch'],
        equals(<String, Object?>{
          'stores': <String>['s1'],
        }),
      );
    });
  });

  group('Dec 17 LiteLLM empty function call args parity', () {
    test('serializes empty object {} when FunctionCall args omitted/null', () async {
      Map<String, Object?>? capturedBody;
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(server.close);
      server.listen((HttpRequest req) async {
        capturedBody =
            jsonDecode(await utf8.decoder.bind(req).join())
                as Map<String, Object?>;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, Object?>{
            'choices': <Object?>[
              <String, Object?>{
                'message': <String, Object?>{'role': 'assistant', 'content': 'ok'},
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
      await llm
          .generateContent(
            LlmRequest(
              model: 'openai/gpt-4o-mini',
              contents: <Content>[
                Content(
                  role: 'model',
                  parts: <Part>[
                    Part.fromFunctionCall(
                      name: 'get_time',
                      args: null,
                      id: 'call_1',
                    ),
                  ],
                ),
                Content.userText('continue'),
              ],
            ),
          )
          .toList();

      final List<Object?> messages =
          capturedBody!['messages']! as List<Object?>;
      final Map<String, Object?> assistantMsg =
          messages.first as Map<String, Object?>;
      final List<Object?> toolCalls =
          assistantMsg['tool_calls']! as List<Object?>;
      final Map<String, Object?> fn =
          (toolCalls.single as Map<String, Object?>)['function']!
              as Map<String, Object?>;
      expect(fn['arguments'], equals('{}'));
    });
  });

  group('Dec 17 GeminiDecisionsClassifier default model parity', () {
    test('defaults to gemini-decision-2', () {
      expect(
        GeminiDecisionsClassifier.defaultModel,
        equals('gemini-decision-2'),
      );
      expect(
        GeminiDecisionsClassifier(apiKey: 'k').model,
        equals('gemini-decision-2'),
      );
    });
  });

  group('Dec 17 example_util Python literal escaping parity', () {
    test(
      'escapes quotes, backslashes, and newlines while keeping plain single quotes',
      () {
        final String rendered = convertExamplesToText(<Example>[
          Example(
            input: Content.userText('q'),
            output: <Content>[
              Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: 'fn',
                    args: <String, dynamic>{
                      'plain': 'Seoul',
                      'apos': "O'Reilly",
                      'dquote': 'say "hi"',
                      'nl': 'line1\nline2',
                      'bs': r'back\slash',
                    },
                  ),
                ],
              ),
            ],
          ),
        ], null);

        expect(rendered, contains("plain='Seoul'"));
        expect(rendered, contains('apos="O\'Reilly"'));
        expect(rendered, contains('dquote=\'say "hi"\''));
        expect(rendered, contains(r"nl='line1\nline2'"));
        expect(rendered, contains(r"bs='back\\slash'"));
      },
    );
  });

  group('Dec 17 debug_output code language parity', () {
    test('formats readable language and unknown fallback', () {
      final List<String> lines = <String>[];
      printEvent(
        Event(
          invocationId: 'i1',
          author: 'coder',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part(executableCode: <String, Object?>{'language': 'PYTHON'}),
              Part(
                executableCode: <String, Object?>{
                  'language': _TestCodeLang.python,
                },
              ),
              Part(
                executableCode: <String, Object?>{
                  'language': 'LANGUAGE_UNSPECIFIED',
                },
              ),
              Part(
                executableCode: <String, Object?>{
                  'language': _TestCodeLang.languageUnspecified,
                },
              ),
              Part(executableCode: <String, Object?>{}),
            ],
          ),
        ),
        verbose: true,
        sink: lines.add,
      );

      expect(lines[0], equals('coder > [Executing PYTHON code...]'));
      expect(lines[1], equals('coder > [Executing python code...]'));
      expect(
        lines[2],
        equals('coder > [Executing code (language unknown)...]'),
      );
      expect(
        lines[3],
        equals('coder > [Executing code (language unknown)...]'),
      );
      expect(
        lines[4],
        equals('coder > [Executing code (language unknown)...]'),
      );
    });
  });

  group('Dec 17 workflow RequestInput result field resume parity', () {
    test(
      'resumes RequestInput whose object schema has a field named result',
      () async {
        Object? capturedResume;
        final FunctionNode askNode = FunctionNode(
          name: 'ask',
          rerunOnResume: true,
          function: (WorkflowContext ctx, Object? input) {
            final Object? resumeValue = ctx.resumeInputs['ask_input'];
            if (resumeValue == null) {
              return RequestInput(
                interruptId: 'ask_input',
                message: 'Provide result',
                responseSchema: <String, Object?>{
                  'type': 'object',
                  'properties': <String, Object?>{
                    'result': <String, Object?>{'type': 'string'},
                  },
                  'required': <String>['result'],
                },
              );
            }
            capturedResume = resumeValue;
            return resumeValue;
          },
        );
        final Workflow workflow = Workflow(
          name: 'wf_result_field',
          nodes: <BaseNode>[askNode],
          edges: <Edge>[Edge(fromNode: START, toNode: 'ask')],
        );

        final BaseSessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
        );
        final Runner runner = Runner(
          agent: workflow,
          appName: 'app',
          sessionService: sessionService,
        );

        final List<Event> firstTurn = await runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('start'),
            )
            .toList();
        final FunctionCall askFc = firstTurn
            .expand((Event e) => e.getFunctionCalls())
            .first;

        await runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFunctionResponse(
                    id: askFc.id ?? '',
                    name: askFc.name,
                    response: <String, dynamic>{'result': 'pass'},
                  ),
                ],
              ),
            )
            .toList();
        expect(capturedResume, equals(<String, Object?>{'result': 'pass'}));
      },
    );
  });
}
