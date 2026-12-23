import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/models/gemini_rest_api_client.dart'
    show GeminiRestTransport;
import 'package:test/test.dart';

class _SingleResponseLlm extends BaseLlm {
  _SingleResponseLlm(this.response) : super(model: 'fake-model');

  final LlmResponse response;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {
    yield response;
  }
}

class _FakeInteractionsRestTransport extends GeminiRestTransport {
  _FakeInteractionsRestTransport(this.interaction);

  final Map<String, Object?> interaction;

  @override
  Future<Map<String, Object?>> generateContent({
    required String model,
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    required String apiVersion,
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async => throw UnsupportedError('unused');

  @override
  Stream<Map<String, Object?>> streamGenerateContent({
    required String model,
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    required String apiVersion,
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async* {
    throw UnsupportedError('unused');
  }

  @override
  Future<Map<String, Object?>> createInteraction({
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    String apiVersion = 'v1beta',
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async {
    return interaction;
  }
}

void main() {
  group('LlmEventSummarizer incomplete summary guard (adk-python 636c3bc77)', () {
    final List<Event> sampleEvents = <Event>[
      Event(
        author: 'user',
        invocationId: 'inv-1',
        timestamp: 1.0,
        content: Content.userText('Hello'),
      ),
      Event(
        author: 'agent',
        invocationId: 'inv-1',
        timestamp: 2.0,
        content: Content(
          role: 'model',
          parts: <Part>[Part.text('Hi there!')],
        ),
      ),
    ];

    for (final String finishReason in <String>[
      'MAX_TOKENS',
      'SAFETY',
      'RECITATION',
    ]) {
      test('skips compaction when finishReason is $finishReason', () async {
        final LlmEventSummarizer summarizer = LlmEventSummarizer(
          llm: _SingleResponseLlm(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[Part.text('Partial summary')],
              ),
              finishReason: finishReason,
            ),
          ),
        );

        final Event? result = await summarizer.maybeSummarizeEvents(
          events: sampleEvents,
        );
        expect(result, isNull);
      });
    }

    for (final String? finishReason in <String?>[
      null,
      '',
      'STOP',
      'FINISH_REASON_UNSPECIFIED',
      'stop',
    ]) {
      test('accepts compaction when finishReason is "$finishReason"', () async {
        final LlmEventSummarizer summarizer = LlmEventSummarizer(
          llm: _SingleResponseLlm(
            LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[Part.text('Conversation Language: English\nDone.')],
              ),
              finishReason: finishReason,
            ),
          ),
        );

        final Event? result = await summarizer.maybeSummarizeEvents(
          events: sampleEvents,
        );
        expect(result, isNotNull);
        expect(
          result!.actions.compaction!.compactedContent.parts.first.text,
          contains('Done.'),
        );
      });
    }

    test('skips compaction for thought-only content', () async {
      final LlmEventSummarizer summarizer = LlmEventSummarizer(
        llm: _SingleResponseLlm(
          LlmResponse(
            content: Content(
              role: 'model',
              parts: <Part>[Part.text('internal reasoning', thought: true)],
            ),
            finishReason: 'STOP',
          ),
        ),
      );

      final Event? result = await summarizer.maybeSummarizeEvents(
        events: sampleEvents,
      );
      expect(result, isNull);
    });

    test('skips compaction for whitespace-only or empty content', () async {
      final LlmEventSummarizer blankSummarizer = LlmEventSummarizer(
        llm: _SingleResponseLlm(
          LlmResponse(
            content: Content(
              role: 'model',
              parts: <Part>[Part.text('   \n\t  ')],
            ),
            finishReason: 'STOP',
          ),
        ),
      );
      expect(
        await blankSummarizer.maybeSummarizeEvents(events: sampleEvents),
        isNull,
      );

      final LlmEventSummarizer emptySummarizer = LlmEventSummarizer(
        llm: _SingleResponseLlm(
          LlmResponse(
            content: Content(role: 'model', parts: <Part>[]),
            finishReason: 'STOP',
          ),
        ),
      );
      expect(
        await emptySummarizer.maybeSummarizeEvents(events: sampleEvents),
        isNull,
      );
    });

    test('accepts compaction when thought part accompanies real text', () async {
      final LlmEventSummarizer summarizer = LlmEventSummarizer(
        llm: _SingleResponseLlm(
          LlmResponse(
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.text('internal reasoning', thought: true),
                Part.text('Summary text.'),
              ],
            ),
            finishReason: 'STOP',
          ),
        ),
      );

      final Event? result = await summarizer.maybeSummarizeEvents(
        events: sampleEvents,
      );
      expect(result, isNotNull);
    });
  });

  group('buildInteractionsResponseLog (adk-python f5bc04b6c)', () {
    test('formats outputs with text, function_call, and truncation', () {
      final String longText = List<String>.filled(320, 'a').join();
      final String log = buildInteractionsResponseLog(<String, Object?>{
        'id': 'int-1',
        'status': 'completed',
        'outputs': <Object?>[
          <String, Object?>{'type': 'text', 'text': longText},
          <String, Object?>{
            'type': 'function_call',
            'name': 'lookup',
            'arguments': <String, Object?>{'city': 'Seoul'},
          },
          <String, Object?>{'type': 'image'},
        ],
      });

      expect(log, contains('Interactions Response [id: int-1, status: completed]:'));
      expect(log, contains('  text: "${'a' * 300}..."'));
      expect(log, contains('  function_call: lookup({city: Seoul})'));
      expect(log, contains('  image: ...'));
    });

    test('formats model_output steps including text truncation and non-text items', () {
      final String longModelText = List<String>.filled(305, 'b').join();
      final String log = buildInteractionsResponseLog(<String, Object?>{
        'id': 'int-2',
        'status': 'completed',
        'steps': <Object?>[
          <String, Object?>{
            'type': 'model_output',
            'content': <Object?>[
              <String, Object?>{'type': 'thought', 'summary': 'thinking'},
              <String, Object?>{'type': 'text', 'text': longModelText},
              <String, Object?>{'type': 'function_call', 'name': 'ping'},
            ],
          },
          <String, Object?>{'type': 'function_result'},
        ],
      });

      expect(log, contains('Interactions Response [id: int-2, status: completed]:'));
      expect(log, contains('  thought: ...'));
      expect(log, contains('  text: "${'b' * 300}..."'));
      expect(log, contains('  function_call: ...'));
      expect(log, contains('  function_result: ...'));
    });

    test('generateContentViaInteractions non-streaming handles model_output steps', () async {
      final _FakeInteractionsRestTransport transport =
          _FakeInteractionsRestTransport(<String, Object?>{
            'id': 'int-3',
            'status': 'completed',
            'steps': <Object?>[
              <String, Object?>{
                'type': 'model_output',
                'content': <Object?>[
                  <String, Object?>{'type': 'text', 'text': 'Hello interactions'},
                ],
              },
            ],
          });

      final List<LlmResponse> responses = await generateContentViaInteractions(
        llmRequest: LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[Content.userText('hi')],
        ),
        stream: false,
        restTransport: transport,
        apiKey: 'test-key',
      ).toList();

      expect(responses, hasLength(1));
      expect(responses.single.content?.parts.first.text, 'Hello interactions');
    });
  });
}
