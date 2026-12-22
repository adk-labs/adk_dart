import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/models/gemini_rest_api_client.dart'
    show GeminiRestTransport;
import 'package:test/test.dart';

class _PollingGeminiRestTransport extends GeminiRestTransport {
  _PollingGeminiRestTransport({
    required this.initialResponse,
    this.polledResponse,
  });

  final Map<String, Object?> initialResponse;
  final Map<String, Object?>? polledResponse;
  int getCalls = 0;

  @override
  Future<Map<String, Object?>> generateContent({
    required String model,
    required String apiKey,
    required Map<String, Object?> payload,
    String? baseUrl,
    required String apiVersion,
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async {
    throw UnsupportedError('unused');
  }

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
  }) async => initialResponse;

  @override
  Future<Map<String, Object?>> getInteraction({
    required String apiKey,
    required String interactionId,
    String? baseUrl,
    String apiVersion = 'v1beta',
    Map<String, String>? headers,
    HttpRetryOptions? retryOptions,
  }) async {
    getCalls += 1;
    return polledResponse ?? initialResponse;
  }
}

void main() {
  group('31ddb1ec1: buildInteractionsEventLog status and error details', () {
    test('logs status from nested interaction and top level', () {
      expect(
        buildInteractionsEventLog(<String, Object?>{
          'event_type': 'interaction.completed',
          'interaction': <String, Object?>{'status': 'completed'},
        }),
        contains('status: completed'),
      );
      expect(
        buildInteractionsEventLog(<String, Object?>{
          'event_type': 'interaction.requires_action',
          'interaction': <String, Object?>{'status': 'requires_action'},
        }),
        contains('status: requires_action'),
      );
      expect(
        buildInteractionsEventLog(<String, Object?>{
          'event_type': 'interaction.status_update',
          'status': 'in_progress',
        }),
        contains('status: in_progress'),
      );
    });

    test('logs error code and message from nested error and top level', () {
      expect(
        buildInteractionsEventLog(<String, Object?>{
          'event_type': 'error',
          'error': <String, Object?>{
            'code': 'RESOURCE_EXHAUSTED',
            'message': 'quota hit',
          },
        }),
        contains('error: RESOURCE_EXHAUSTED - quota hit'),
      );
      expect(
        buildInteractionsEventLog(<String, Object?>{
          'event_type': 'interaction.error',
          'code': 'INTERNAL',
          'message': 'boom',
        }),
        contains('error: INTERNAL - boom'),
      );
    });
  });

  group('3063223d7: drop echoed input steps from polled deferred interactions', () {
    test('strips user_input and function_result steps on polled responses only', () async {
      final _PollingGeminiRestTransport polledTransport =
          _PollingGeminiRestTransport(
            initialResponse: <String, Object?>{
              'id': 'int-1',
              'status': 'queued',
            },
            polledResponse: <String, Object?>{
              'id': 'int-1',
              'status': 'completed',
              'steps': <Object?>[
                <String, Object?>{'type': 'user_input', 'text': 'hi'},
                <String, Object?>{
                  'type': 'function_result',
                  'name': 'lookup',
                  'result': <String, Object?>{'v': 1},
                },
                <String, Object?>{
                  'type': 'model_output',
                  'content': <Object?>[
                    <String, Object?>{'type': 'text', 'text': 'final answer'},
                  ],
                },
              ],
            },
          );

      final List<LlmResponse> polled = await generateContentViaInteractions(
        llmRequest: LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[Content.userText('hi')],
        ),
        stream: false,
        restTransport: polledTransport,
        apiKey: 'k',
      ).toList();
      expect(polledTransport.getCalls, 1);
      expect(polled.single.content!.parts, hasLength(1));
      expect(polled.single.content!.parts.single.text, 'final answer');
      expect(polled.single.content!.parts.single.functionResponse, isNull);

      final _PollingGeminiRestTransport immediateTransport =
          _PollingGeminiRestTransport(
            initialResponse: <String, Object?>{
              'id': 'int-2',
              'status': 'completed',
              'steps': <Object?>[
                <String, Object?>{
                  'type': 'function_result',
                  'name': 'echo_fn',
                  'result': <String, Object?>{'v': 1},
                },
                <String, Object?>{
                  'type': 'model_output',
                  'content': <Object?>[
                    <String, Object?>{'type': 'text', 'text': 'ok'},
                  ],
                },
              ],
            },
          );
      final List<LlmResponse> immediate = await generateContentViaInteractions(
        llmRequest: LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[Content.userText('echo')],
        ),
        stream: false,
        restTransport: immediateTransport,
        apiKey: 'k',
      ).toList();
      expect(immediateTransport.getCalls, 0);
      expect(
        immediate.single.content!.parts.any(
          (Part p) => p.functionResponse?.name == 'echo_fn',
        ),
        isTrue,
      );
    });
  });

  group('57f9620d1: skip task-mode RemoteA2aAgent release events when unwinding', () {
    test('cancelling stream after error event does not emit release events or mark endOfAgent', () async {
      final RemoteA2aAgent agent = RemoteA2aAgent(
        name: 'remote_worker',
        mode: 'task',
        agentCard: AgentCard(
          name: 'remote_worker',
          description: 'Remote task worker',
          url: 'http://127.0.0.1:1/unreachable',
          version: '1.0.0',
        ),
      );
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'user',
          content: Content.userText('do work'),
        ),
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-1',
        agent: agent,
        session: session,
        sessionService: sessionService,
      );

      final List<Event> collected = <Event>[];
      final Completer<void> done = Completer<void>();
      late StreamSubscription<Event> sub;
      sub = agent.runAsync(ctx).listen(
        (Event event) {
          collected.add(event);
          // Cancel immediately on the first emitted error event.
          sub.cancel().then((_) {
            if (!done.isCompleted) {
              done.complete();
            }
          });
        },
        onDone: () {
          if (!done.isCompleted) {
            done.complete();
          }
        },
      );
      await done.future;

      expect(collected, hasLength(1));
      expect(
        collected.any(
          (Event e) =>
              e.content?.parts.any((Part p) => p.functionCall?.name == 'finish_task') ??
              false,
        ),
        isFalse,
      );
      expect(ctx.agentStates[agent.name]?['end_of_agent'], isNot(true));
    });
  });

  group('b663337d5: compaction measures non-ASCII tool I/O without escaping inflation', () {
    test('CJK and Cyrillic tool args/responses are not inflated into \\uXXXX escapes', () async {
      final String cjk = '안녕하세요세계가나다라마바사아자차카타파하';
      final String cyrillic = 'Приветмиртестоваястрока';
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'agent',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                id: 'fc-1',
                name: 't',
                args: <String, dynamic>{'q': '$cjk $cyrillic'},
              ),
            ],
          ),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'user',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                id: 'fc-1',
                name: 't',
                response: <String, dynamic>{'a': '$cjk $cyrillic'},
              ),
            ],
          ),
        ),
      );
      final bool compacted = await runCompactionForTokenThresholdConfig(
        config: EventsCompactionConfig(
          tokenThreshold: 40,
          eventRetentionSize: 1,
          summarizer: (List<Event> _) async => Content.modelText('summary'),
        ),
        session: session,
        sessionService: sessionService,
        agentName: 'agent',
      );
      // Native Unicode length is ~108 chars (~27 tokens < 40), whereas
      // \uXXXX escaping would inflate it past 550 chars (~137 tokens >= 40).
      expect(compacted, isFalse);
    });
  });
}
