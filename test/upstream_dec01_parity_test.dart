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

class _EchoTestAgent extends BaseAgent {
  _EchoTestAgent() : super(name: 'echo_test_agent');

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText('pong'),
    );
  }
}

class _NullScoreInformationalEvaluator extends Evaluator {
  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    return EvaluationResult(
      overallScore: null,
      overallEvalStatus: EvalStatus.informational,
      perInvocationResults: actualInvocations
          .map(
            (Invocation inv) => PerInvocationResult(
              actualInvocation: inv,
              score: null,
              evalStatus: EvalStatus.informational,
            ),
          )
          .toList(growable: false),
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

    group('URI-backed artifact displayName preservation (6700fc9cc)', () {
      test(
        'GcsArtifactService in-memory preserves FileData.displayName and leaves omitted null',
        () async {
          final GcsArtifactService service = GcsArtifactService(
            'test-bucket',
            mode: GcsArtifactMode.inMemory,
          );

          final int v0 = await service.saveArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'report.pdf',
            artifact: Part.fromFileData(
              fileUri: 'gs://source-bucket/report.pdf',
              mimeType: 'application/pdf',
              displayName: 'Quarterly Report.pdf',
            ),
          );
          final Part? loaded0 = await service.loadArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'report.pdf',
            version: v0,
          );
          expect(loaded0?.fileData?.fileUri, 'gs://source-bucket/report.pdf');
          expect(loaded0?.fileData?.mimeType, 'application/pdf');
          expect(loaded0?.fileData?.displayName, 'Quarterly Report.pdf');

          final int v1 = await service.saveArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'plain.txt',
            artifact: Part.fromFileData(
              fileUri: 'gs://source-bucket/plain.txt',
              mimeType: 'text/plain',
            ),
          );
          final Part? loaded1 = await service.loadArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'plain.txt',
            version: v1,
          );
          expect(loaded1?.fileData?.fileUri, 'gs://source-bucket/plain.txt');
          expect(loaded1?.fileData?.displayName, isNull);
        },
      );

      test(
        'GcsArtifactService live HTTP preserves FileData.displayName via adkDisplayName metadata',
        () async {
          final Map<String, Map<String, Object?>> storedObjects =
              <String, Map<String, Object?>>{};
          final GcsArtifactService live = GcsArtifactService(
            'my-bucket',
            authHeadersProvider: () async => const <String, String>{
              'authorization': 'Bearer tok',
            },
            httpRequestProvider: (GcsArtifactHttpRequest req) async {
              if (req.method == 'GET' &&
                  req.uri.path == '/storage/v1/b/my-bucket/o') {
                return GcsArtifactHttpResponse(
                  statusCode: 200,
                  bodyBytes: utf8.encode(
                    jsonEncode(<String, Object?>{'items': <Object?>[]}),
                  ),
                );
              }
              if (req.method == 'POST' &&
                  req.uri.path == '/upload/storage/v1/b/my-bucket/o') {
                if (req.uri.queryParameters['uploadType'] == 'multipart') {
                  final String bodyText = utf8.decode(
                    req.bodyBytes,
                    allowMalformed: true,
                  );
                  final int jsonStart = bodyText.indexOf('{');
                  final int jsonEnd = bodyText.indexOf('\r\n--', jsonStart);
                  final Map<String, Object?> meta =
                      jsonDecode(bodyText.substring(jsonStart, jsonEnd).trim())
                          as Map<String, Object?>;
                  final String name = meta['name']! as String;
                  storedObjects[name] = <String, Object?>{
                    'name': name,
                    'contentType': meta['contentType'],
                    'metadata': meta['metadata'] ?? <String, Object?>{},
                  };
                  return GcsArtifactHttpResponse(statusCode: 200);
                }
                final String name = req.uri.queryParameters['name']!;
                storedObjects[name] = <String, Object?>{
                  'name': name,
                  'contentType': req.headers['content-type'],
                  'metadata': <String, Object?>{},
                };
                return GcsArtifactHttpResponse(statusCode: 200);
              }
              if (req.method == 'PATCH' &&
                  req.uri.path.startsWith('/storage/v1/b/my-bucket/o/')) {
                final String encodedName = req.uri.path.substring(
                  '/storage/v1/b/my-bucket/o/'.length,
                );
                final String name = Uri.decodeComponent(encodedName);
                final Map<String, Object?> body =
                    jsonDecode(utf8.decode(req.bodyBytes))
                        as Map<String, Object?>;
                storedObjects[name]!['metadata'] = body['metadata'];
                if (body.containsKey('contentType')) {
                  storedObjects[name]!['contentType'] = body['contentType'];
                }
                return GcsArtifactHttpResponse(statusCode: 200);
              }
              if (req.method == 'GET' &&
                  req.uri.path.startsWith('/storage/v1/b/my-bucket/o/')) {
                final String encodedName = req.uri.path.substring(
                  '/storage/v1/b/my-bucket/o/'.length,
                );
                final String name = Uri.decodeComponent(encodedName);
                final Map<String, Object?>? obj = storedObjects[name];
                if (obj == null) {
                  return GcsArtifactHttpResponse(statusCode: 404);
                }
                return GcsArtifactHttpResponse(
                  statusCode: 200,
                  bodyBytes: utf8.encode(jsonEncode(obj)),
                );
              }
              return GcsArtifactHttpResponse(statusCode: 404);
            },
          );

          await live.saveArtifact(
            appName: 'app',
            userId: 'u1',
            sessionId: 's1',
            filename: 'doc.pdf',
            artifact: Part.fromFileData(
              fileUri: 'gs://other-bucket/doc.pdf',
              mimeType: 'application/pdf',
              displayName: 'Live Report.pdf',
            ),
          );

          final Part? loaded = await live.loadArtifact(
            appName: 'app',
            userId: 'u1',
            sessionId: 's1',
            filename: 'doc.pdf',
            version: 0,
          );
          expect(loaded?.fileData?.fileUri, 'gs://other-bucket/doc.pdf');
          expect(loaded?.fileData?.mimeType, 'application/pdf');
          expect(loaded?.fileData?.displayName, 'Live Report.pdf');
        },
      );

      test(
        'FsspecArtifactService preserves FileData.displayName on metadata-capable backends',
        () async {
          overrideFeatureEnabled(FeatureName.fsspecArtifactService, true);
          addTearDown(
            () =>
                overrideFeatureEnabled(FeatureName.fsspecArtifactService, false),
          );
          final InMemoryFsspecFilesystem fs = InMemoryFsspecFilesystem(
            protocol: const <String>['gs'],
          );
          final FsspecArtifactService service = FsspecArtifactService(
            'gs://test-bucket',
            fs: fs,
          );

          await service.saveArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'uri_with_name.pdf',
            artifact: Part.fromFileData(
              fileUri: 'gs://external/uri_with_name.pdf',
              mimeType: 'application/pdf',
              displayName: 'External Report.pdf',
            ),
          );
          final Part? withName = await service.loadArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'uri_with_name.pdf',
          );
          expect(
            withName?.fileData?.fileUri,
            'gs://external/uri_with_name.pdf',
          );
          expect(withName?.fileData?.mimeType, 'application/pdf');
          expect(withName?.fileData?.displayName, 'External Report.pdf');

          await service.saveArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'uri_without_name.pdf',
            artifact: Part.fromFileData(
              fileUri: 'gs://external/uri_without_name.pdf',
              mimeType: 'application/pdf',
            ),
          );
          final Part? withoutName = await service.loadArtifact(
            appName: 'app',
            userId: 'user',
            sessionId: 'sess',
            filename: 'uri_without_name.pdf',
          );
          expect(
            withoutName?.fileData?.fileUri,
            'gs://external/uri_without_name.pdf',
          );
          expect(withoutName?.fileData?.displayName, isNull);
        },
      );
    });

    group('Eval detail formatting with null score/threshold (0cbbe7ca4)', () {
      test(
        'formatDetailedResultRows renders null score and threshold as empty cells',
        () {
          final EvalCaseResult runResult = EvalCaseResult(
            evalSetId: 'set-1',
            evalId: 'case-1',
            finalEvalStatus: EvalStatus.informational,
            evalMetricResultPerInvocation: <EvalMetricResultPerInvocation>[
              EvalMetricResultPerInvocation(
                actualInvocation: Invocation(
                  userContent: <String, Object?>{
                    'role': 'user',
                    'parts': <Object?>[
                      <String, Object?>{'text': 'hello'},
                    ],
                  },
                  finalResponse: <String, Object?>{
                    'role': 'model',
                    'parts': <Object?>[
                      <String, Object?>{'text': 'world'},
                    ],
                  },
                ),
                evalMetricResults: <EvalMetricResultSpec>[
                  EvalMetricResultSpec(
                    metricName: 'invocation_duration_v1',
                    score: null,
                    threshold: null,
                    evalStatus: EvalStatus.informational,
                  ),
                ],
              ),
            ],
            overallEvalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: 'invocation_duration_v1',
                score: null,
                threshold: null,
                evalStatus: EvalStatus.informational,
              ),
            ],
          );

          final List<Map<String, Object?>> rows =
              AgentEvaluator.formatDetailedResultRows(runResult: runResult);
          expect(rows, hasLength(1));
          expect(rows.single['eval_status'], 'informational');
          expect(rows.single['score'], '');
          expect(rows.single['threshold'], '');
          expect(rows.single['prompt'], 'hello');
          expect(rows.single['actual_response'], 'world');
        },
      );

      test(
        'evaluateEvalSet with printDetailedResults: true preserves results when score or threshold is null',
        () async {
          final EvalSet evalSet = EvalSet(
            evalSetId: 'set-null-detail',
            evalCases: <EvalCase>[
              EvalCase(
                evalId: 'case-info',
                conversation: <Invocation>[
                  Invocation(
                    userContent: <String, Object?>{
                      'role': 'user',
                      'parts': <Object?>[
                        <String, Object?>{'text': 'ping'},
                      ],
                    },
                    finalResponse: <String, Object?>{
                      'role': 'model',
                      'parts': <Object?>[
                        <String, Object?>{'text': 'pong'},
                      ],
                    },
                  ),
                ],
              ),
            ],
          );

          final _EchoTestAgent agent = _EchoTestAgent();
          final MetricEvaluatorRegistry registry = defaultMetricEvaluatorRegistry
              .fork();
          registry.registerEvaluator(
            metricInfo: MetricInfo(
              metricName: 'custom_info_metric',
              description: 'Informational metric with null score/threshold',
              metricValueInfo: MetricValueInfo(
                interval: Interval(minValue: 0.0, maxValue: 1.0),
              ),
            ),
            evaluatorFactory: (_) => _NullScoreInformationalEvaluator(),
          );
          final List<AgentEvalCaseSummary> summaries =
              await AgentEvaluator.evaluateEvalSet(
                rootAgent: agent,
                evalSet: evalSet,
                evalConfig: EvalConfig(
                  criteria: <String, Object?>{'custom_info_metric': 0.0},
                ),
                numRuns: 1,
                printDetailedResults: true,
                metricRegistry: registry,
              );

          expect(summaries, hasLength(1));
          expect(summaries.single.evalCaseId, 'case-info');
          expect(summaries.single.passed, isTrue);
          expect(
            summaries.single.metrics
                .where(
                  (AgentMetricAggregate m) =>
                      m.metricName == 'custom_info_metric',
                )
                .single
                .evalStatus,
            EvalStatus.informational,
          );
        },
      );
    });

    group('Bounded & creator-scoped A2A task store (a4929329c)', () {
      A2aTask makeTask(
        String id, {
        A2aTaskState state = A2aTaskState.submitted,
      }) {
        return A2aTask(
          id: id,
          contextId: 'ctx-$id',
          status: A2aTaskStatus(state: state),
        );
      }

      A2aCallContext authContext(String userName) => A2aCallContext(
        user: A2aUser(userName: userName, isAuthenticated: true),
      );

      A2aCallContext unauthContext(String userName) => A2aCallContext(
        user: A2aUser(userName: userName, isAuthenticated: false),
      );

      test('authenticated user can save, get, list, and delete own tasks', () async {
        final BoundedA2aTaskStore store = BoundedA2aTaskStore(
          InMemoryA2aTaskStore(),
        );
        final A2aCallContext alice = authContext('alice');
        final A2aTask t1 = makeTask('t1');

        await store.save(t1, context: alice);
        expect((await store.get('t1', context: alice))?.id, 't1');
        expect((await store.list(context: alice)).map((t) => t.id), <String>[
          't1',
        ]);

        await store.delete('t1', context: alice);
        expect(await store.get('t1', context: alice), isNull);
        expect(await store.list(context: alice), isEmpty);
      });

      test('tasks are isolated across users and anonymous callers cannot spoof authenticated users', () async {
        final BoundedA2aTaskStore store = BoundedA2aTaskStore(
          InMemoryA2aTaskStore(),
        );
        final A2aCallContext alice = authContext('alice');
        final A2aCallContext bob = authContext('bob');
        final A2aCallContext spoofedAlice = unauthContext('alice');
        final A2aCallContext anonOther = unauthContext('other');

        await store.save(makeTask('alice-task'), context: alice);
        await store.save(makeTask('anon-task'), context: null);

        // Bob and unauthenticated callers (even with userName == 'alice') cannot see Alice's task.
        expect(await store.get('alice-task', context: bob), isNull);
        expect(await store.get('alice-task', context: spoofedAlice), isNull);
        expect(await store.get('alice-task'), isNull);
        expect(await store.list(context: bob), isEmpty);

        // Bob cannot overwrite or delete Alice's task.
        await store.save(
          makeTask('alice-task', state: A2aTaskState.canceled),
          context: bob,
        );
        expect(
          (await store.get('alice-task', context: alice))?.status.state,
          A2aTaskState.submitted,
        );
        await store.delete('alice-task', context: bob);
        expect(await store.get('alice-task', context: alice), isNotNull);

        // Unauthenticated callers share one anonymous scope.
        expect((await store.get('anon-task', context: anonOther))?.id, 'anon-task');
        expect((await store.list(context: spoofedAlice)).map((t) => t.id), <String>[
          'anon-task',
        ]);
      });

      test('terminal tasks expire after TTL while non-terminal tasks persist', () async {
        double now = 100.0;
        final BoundedA2aTaskStore store = BoundedA2aTaskStore(
          InMemoryA2aTaskStore(),
          clock: () => now,
        );
        final A2aCallContext alice = authContext('alice');

        await store.save(
          makeTask('done', state: A2aTaskState.completed),
          context: alice,
        );
        await store.save(
          makeTask('working', state: A2aTaskState.working),
          context: alice,
        );
        await store.save(
          makeTask('reopened', state: A2aTaskState.failed),
          context: alice,
        );
        // Transitioning back to non-terminal clears expiry.
        await store.save(
          makeTask('reopened', state: A2aTaskState.working),
          context: alice,
        );

        now += 3599.0;
        expect(await store.get('done', context: alice), isNotNull);

        now += 1.0; // Total 3600s elapsed.
        expect(await store.get('done', context: alice), isNull);
        expect(await store.get('working', context: alice), isNotNull);
        expect(await store.get('reopened', context: alice), isNotNull);
      });

      test('evicts least-recently-saved task when exceeding maxTasks', () async {
        final BoundedA2aTaskStore store = BoundedA2aTaskStore(
          InMemoryA2aTaskStore(),
          maxTasks: 2,
        );
        final A2aCallContext alice = authContext('alice');

        await store.save(makeTask('t1'), context: alice);
        await store.save(makeTask('t2'), context: alice);
        // Refresh t1 so t2 becomes least-recently-saved.
        await store.save(makeTask('t1'), context: alice);
        await store.save(makeTask('t3'), context: alice);

        expect(await store.get('t2', context: alice), isNull);
        expect(await store.get('t1', context: alice), isNotNull);
        expect(await store.get('t3', context: alice), isNotNull);
      });

      test('toA2a defaults to BoundedA2aTaskStore and preserves custom a2aTaskStore', () async {
        final _EchoTestAgent agent = _EchoTestAgent();
        final A2aApplication defaultApp = await toA2a(agent);
        expect(defaultApp.a2aTaskStore, isA<BoundedA2aTaskStore>());

        final InMemoryA2aTaskStore customStore = InMemoryA2aTaskStore();
        final A2aApplication customApp = await toA2a(
          agent,
          a2aTaskStore: customStore,
        );
        expect(identical(customApp.a2aTaskStore, customStore), isTrue);
      });
    });
  });
}
