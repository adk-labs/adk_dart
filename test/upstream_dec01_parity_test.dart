import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _RecordingSummarizer extends BaseEventsSummarizer {
  int callCount = 0;

  @override
  Future<Event?> maybeSummarizeEvents({required List<Event> events}) async {
    callCount += 1;
    return Event(
      invocationId: 'compaction_${events.length}',
      author: 'model',
      actions: EventActions(
        compaction: EventCompaction(
          startTimestamp: events.first.timestamp,
          endTimestamp: events.last.timestamp,
          compactedContent: Content.modelText('Compacted ${events.length}'),
        ),
      ),
    );
  }
}

void main() {
  group('Upstream 2026-12-01 parity', () {
    group('Compaction initial_prompt_token_count (9f0ed1f83)', () {
      test(
        'latestPromptTokenCount prefers initial_prompt_token_count over cumulative prompt_token_count',
        () {
          final List<Event> events = <Event>[
            Event(
              invocationId: 'inv-1',
              author: 'user',
              timestamp: 1.0,
              content: Content.userText('hello'),
            ),
            Event(
              invocationId: 'inv-1',
              author: 'my_agent',
              timestamp: 2.0,
              content: Content.modelText('ok'),
              usageMetadata: <String, Object?>{
                'initial_prompt_token_count': 120,
                'prompt_token_count': 9500,
              },
            ),
          ];

          final int? count = latestPromptTokenCount(
            events: events,
            currentBranch: null,
            agentName: 'my_agent',
          );
          // 120 from initial_prompt_token_count + trailing estimate of inv-1 model response ('ok')
          expect(count, isNotNull);
          expect(count!, lessThan(500));
        },
      );

      test(
        'latestPromptTokenCount supports camelCase initialPromptTokenCount and GeminiUsageMetadata',
        () {
          final List<Event> camelEvents = <Event>[
            Event(
              invocationId: 'inv-1',
              author: 'my_agent',
              timestamp: 1.0,
              content: Content.modelText('ok'),
              usageMetadata: <String, Object?>{
                'initialPromptTokenCount': 250,
                'promptTokenCount': 8000,
              },
            ),
          ];
          final int? camelCount = latestPromptTokenCount(
            events: camelEvents,
            currentBranch: null,
            agentName: 'my_agent',
          );
          expect(camelCount, isNotNull);
          expect(camelCount!, lessThan(500));

          final List<Event> typedEvents = <Event>[
            Event(
              invocationId: 'inv-2',
              author: 'my_agent',
              timestamp: 1.0,
              content: Content.modelText('ok'),
              usageMetadata: GeminiUsageMetadata(
                initialPromptTokenCount: 300,
                promptTokenCount: 8000,
              ),
            ),
          ];
          final int? typedCount = latestPromptTokenCount(
            events: typedEvents,
            currentBranch: null,
            agentName: 'my_agent',
          );
          expect(typedCount, isNotNull);
          expect(typedCount!, lessThan(500));
        },
      );

      test(
        'latestPromptTokenCount falls back to prompt_token_count on single-hop responses',
        () {
          final List<Event> events = <Event>[
            Event(
              invocationId: 'inv-1',
              author: 'my_agent',
              timestamp: 1.0,
              content: Content.modelText('ok'),
              usageMetadata: <String, Object?>{'prompt_token_count': 4200},
            ),
          ];

          final int? count = latestPromptTokenCount(
            events: events,
            currentBranch: null,
            agentName: 'my_agent',
          );
          expect(count, isNotNull);
          expect(count!, greaterThanOrEqualTo(4200));
        },
      );

      test(
        'runCompactionForTokenThresholdConfig skips compaction when initial_prompt_token_count is below threshold',
        () async {
          final InMemorySessionService sessionService = InMemorySessionService();
          final Session session = await sessionService.createSession(
            appName: 'app',
            userId: 'user',
          );
          session.events.addAll(<Event>[
            Event(
              invocationId: 'inv-1',
              author: 'user',
              timestamp: 1.0,
              content: Content.userText('hi'),
            ),
            Event(
              invocationId: 'inv-1',
              author: 'agent',
              timestamp: 2.0,
              content: Content.modelText('hello'),
              usageMetadata: <String, Object?>{
                'initial_prompt_token_count': 100,
                'prompt_token_count': 5000,
              },
            ),
          ]);
          final _RecordingSummarizer summarizer = _RecordingSummarizer();
          final bool compacted = await runCompactionForTokenThresholdConfig(
            config: EventsCompactionConfig(
              tokenThreshold: 1000,
              eventRetentionSize: 0,
              summarizer: summarizer,
            ),
            session: session,
            sessionService: sessionService,
            agentName: 'agent',
          );
          expect(compacted, isFalse);
          expect(summarizer.callCount, 0);
        },
      );

      test(
        'runCompactionForTokenThresholdConfig compacts when initial_prompt_token_count meets threshold',
        () async {
          final InMemorySessionService sessionService = InMemorySessionService();
          final Session session = await sessionService.createSession(
            appName: 'app',
            userId: 'user',
          );
          session.events.addAll(<Event>[
            Event(
              invocationId: 'inv-1',
              author: 'user',
              timestamp: 1.0,
              content: Content.userText('hi'),
            ),
            Event(
              invocationId: 'inv-1',
              author: 'agent',
              timestamp: 2.0,
              content: Content.modelText('hello'),
              usageMetadata: <String, Object?>{
                'initial_prompt_token_count': 1200,
                'prompt_token_count': 5000,
              },
            ),
          ]);
          final _RecordingSummarizer summarizer = _RecordingSummarizer();
          final bool compacted = await runCompactionForTokenThresholdConfig(
            config: EventsCompactionConfig(
              tokenThreshold: 1000,
              eventRetentionSize: 0,
              summarizer: summarizer,
            ),
            session: session,
            sessionService: sessionService,
            agentName: 'agent',
          );
          expect(compacted, isTrue);
          expect(summarizer.callCount, 1);
        },
      );
    });

    group('LiteLlm empty-text signed thinking blocks (cd867daa9)', () {
      test(
        'preserves empty-text signed thinking blocks across Anthropic routes',
        () {
          for (final String model in <String>[
            'anthropic/claude-4-sonnet',
            'bedrock/anthropic.claude-sonnet-4-20250514-v1:0',
            'vertex_ai/claude-sonnet-4@20250514',
          ]) {
            final Map<String, Object?> payload = LiteLlm.buildPayload(
              LlmRequest(
                model: model,
                contents: <Content>[
                  Content(
                    role: 'model',
                    parts: <Part>[
                      Part(
                        text: '',
                        thought: true,
                        thoughtSignature: utf8.encode('sig_empty'),
                      ),
                      Part.text('Final answer'),
                    ],
                  ),
                ],
              ),
              stream: false,
            );

            final Map<String, Object?> message =
                (payload['messages'] as List<Object?>).single
                    as Map<String, Object?>;
            expect(message['thinking_blocks'], <Object?>[
              <String, Object?>{
                'type': 'thinking',
                'thinking': '',
                'signature': 'sig_empty',
              },
            ]);
          }
        },
      );

      test(
        'excludes opaque signature-only thought parts with null text from thinking_blocks',
        () {
          final Map<String, Object?> payload = LiteLlm.buildPayload(
            LlmRequest(
              model: 'anthropic/claude-4-sonnet',
              contents: <Content>[
                Content(
                  role: 'model',
                  parts: <Part>[
                    Part(
                      text: null,
                      thought: true,
                      thoughtSignature: utf8.encode('opaque_sig'),
                    ),
                    Part.text('Final answer'),
                  ],
                ),
              ],
            ),
            stream: false,
          );

          final Map<String, Object?> message =
              (payload['messages'] as List<Object?>).single
                  as Map<String, Object?>;
          expect(message.containsKey('thinking_blocks'), isFalse);
          expect(message['content'], 'Final answer');
        },
      );

      test(
        'parses thinking_blocks with null or empty thinking text and round-trips signature',
        () {
          final LlmResponse parsed = LiteLlm.parseCompletionResponse(
            <String, Object?>{
              'model': 'anthropic/claude-4-sonnet',
              'choices': <Object?>[
                <String, Object?>{
                  'finish_reason': 'stop',
                  'message': <String, Object?>{
                    'role': 'assistant',
                    'thinking_blocks': <Object?>[
                      <String, Object?>{
                        'type': 'thinking',
                        'thinking': null,
                        'signature': 'sig_null_text',
                      },
                      <String, Object?>{
                        'type': 'thinking',
                        'thinking': '',
                        'signature': 'sig_empty_text',
                      },
                    ],
                    'content': 'done',
                  },
                },
              ],
              'usage': <String, Object?>{
                'prompt_tokens': 1,
                'completion_tokens': 2,
                'total_tokens': 3,
              },
            },
          );

          final List<Part> parts = parsed.content?.parts ?? const <Part>[];
          expect(parts, hasLength(3));
          expect(parts[0].text, '');
          expect(parts[0].thought, isTrue);
          expect(parts[0].thoughtSignature, utf8.encode('sig_null_text'));
          expect(parts[1].text, '');
          expect(parts[1].thought, isTrue);
          expect(parts[1].thoughtSignature, utf8.encode('sig_empty_text'));
          expect(parts[2].text, 'done');

          final Map<String, Object?> roundTrip = LiteLlm.buildPayload(
            LlmRequest(
              model: 'anthropic/claude-4-sonnet',
              contents: <Content>[parsed.content!],
            ),
            stream: false,
          );
          final Map<String, Object?> msg =
              (roundTrip['messages'] as List<Object?>).single
                  as Map<String, Object?>;
          expect(msg['thinking_blocks'], <Object?>[
            <String, Object?>{
              'type': 'thinking',
              'thinking': '',
              'signature': 'sig_null_text',
            },
            <String, Object?>{
              'type': 'thinking',
              'thinking': '',
              'signature': 'sig_empty_text',
            },
          ]);
        },
      );
    });
  });
}
