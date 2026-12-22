import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _FakeGcsStorageStore implements GcsStorageStore {
  _FakeGcsStorageStore(this.blobs);

  final Map<String, String> blobs;

  @override
  Future<bool> blobExists(String bucketName, String blobName) async =>
      blobs.containsKey(blobName);

  @override
  Future<bool> bucketExists(String bucketName) async => true;

  @override
  Future<String?> downloadText(String bucketName, String blobName) async =>
      blobs[blobName];

  @override
  Future<List<String>> listBlobNames(
    String bucketName, {
    String? prefix,
  }) async {
    final String effectivePrefix = prefix ?? '';
    return blobs.keys.where((String k) => k.startsWith(effectivePrefix)).toList();
  }

  @override
  Future<void> uploadText(
    String bucketName,
    String blobName,
    String contents,
  ) async {
    blobs[blobName] = contents;
  }
}

class _FakeJudgeLlm extends BaseLlm {
  _FakeJudgeLlm({super.model = 'custom-judge', required this.responseText});

  final String responseText;
  int callCount = 0;
  String? lastRequestModel;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {
    callCount += 1;
    lastRequestModel = llmRequest.model;
    yield LlmResponse(content: Content.modelText(responseText));
  }
}

class _RecordingEvalService extends BaseEvalService {
  final List<InferenceRequest> receivedRequests = <InferenceRequest>[];

  @override
  Stream<EvalCaseResult> evaluate(EvaluateRequest request) async* {}

  @override
  Stream<InferenceResult> performInference(InferenceRequest request) async* {
    receivedRequests.add(request);
    for (int rep = 0; rep < request.inferenceConfig.numRuns; rep += 1) {
      yield InferenceResult(
        appName: request.appName,
        evalSetId: request.evalSetId,
        evalCaseId: 'c1',
        userInput: 'hi',
        responseText: 'ok',
        sessionId: 's-$rep',
        status: InferenceStatus.success,
        repetitionIndex: rep,
      );
    }
  }
}

class _DirectBaseCriterionJudge extends LlmAsJudge<BaseCriterion> {
  _DirectBaseCriterionJudge(EvalMetricSpec evalMetric)
    : super(
        evalMetric: evalMetric,
        expectedInvocationsRequired: false,
      );

  @override
  Type get criterionType => BaseCriterion;

  @override
  String formatAutoRaterPrompt(
    Invocation actualInvocation,
    Invocation? expectedInvocation,
  ) => 'judge';

  @override
  AutoRaterScore convertAutoRaterResponseToScore(
    LlmResponse autoRaterResponse,
  ) => AutoRaterScore(score: 1.0);

  @override
  PerInvocationResult aggregatePerInvocationSamples(
    List<PerInvocationResult> perInvocationSamples,
  ) => perInvocationSamples.single;

  @override
  EvaluationResult aggregateInvocationResults(
    List<PerInvocationResult> perInvocationResults,
  ) => EvaluationResult(
    overallScore: perInvocationResults.single.score,
    overallEvalStatus: perInvocationResults.single.evalStatus,
    perInvocationResults: perInvocationResults,
  );
}

class _EchoAgent extends BaseAgent {
  _EchoAgent() : super(name: 'echo');

  @override
  Stream<Event> runAsyncImpl(InvocationContext ctx) async* {
    yield Event(
      invocationId: ctx.invocationId,
      author: name,
      content: Content.modelText('echo'),
    );
  }

  @override
  Stream<Event> runLiveImpl(InvocationContext ctx) => runAsyncImpl(ctx);
}

void main() {
  group('59c2e4856: GCS eval listing prefix and nested skip', () {
    test('lists only direct matching files under exact trailing-slash dir', () async {
      final _FakeGcsStorageStore store = _FakeGcsStorageStore(<String, String>{
        'app/evals/eval_history/r1.evalset_result.json': '{}',
        'app/evals/eval_history/nested/r2.evalset_result.json': '{}',
        'app/evals/eval_history_other/r3.evalset_result.json': '{}',
        'app/evals/eval_history/ignore.txt': 'x',
        'app/evals/eval_sets/s1.evalset.json': '{}',
        'app/evals/eval_sets/sub/s2.evalset.json': '{}',
        'app/evals/eval_sets_extra/s3.evalset.json': '{}',
        'app/evals/eval_sets/notes.md': 'x',
      });

      final GcsEvalSetResultsManager resultsManager = GcsEvalSetResultsManager(
        bucketName: 'b',
        storageStore: store,
      );
      final GcsEvalSetsManager setsManager = GcsEvalSetsManager(
        bucketName: 'b',
        storageStore: store,
      );

      expect(await resultsManager.listEvalSetResults('app'), <String>['r1']);
      expect(await setsManager.listEvalSets('app'), <String>['s1']);
    });
  });

  group('e4b2ad8a4 & fe4260f32: ROUGE tokenizer', () {
    test('ignores variation selectors and orphaned combining marks', () async {
      final RougeEvaluator evaluator = RougeEvaluator(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.responseMatchScore,
          threshold: 0.8,
        ),
      );
      final EvaluationResult res = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'q'},
              ],
            },
            finalResponse: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': '❌\uFE0F'},
              ],
            },
          ),
        ],
        expectedInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'q'},
              ],
            },
            finalResponse: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': '✅\uFE0F'},
              ],
            },
          ),
        ],
      );
      expect(res.overallScore, 0.0);
    });

    test('tokenizes CJK Extension B ideographs individually', () async {
      final RougeEvaluator evaluator = RougeEvaluator(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.responseMatchScore,
          threshold: 0.5,
        ),
      );
      final EvaluationResult res = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'q'},
              ],
            },
            finalResponse: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': '\u{20000}\u{20001}'},
              ],
            },
          ),
        ],
        expectedInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'q'},
              ],
            },
            finalResponse: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': '\u{20000}'},
              ],
            },
          ),
        ],
      );
      // With individual tokenization: cand=['𠀀','𠀁'], ref=['𠀀'] -> F1 = 2/3.
      expect(res.overallScore, closeTo(2 / 3, 1e-9));
    });
  });

  group('4219cf346: passAtK exact arithmetic', () {
    test('returns exact 0.2 for 1 pass in 5 runs with k=1', () {
      final List<RunResult> runs = <RunResult>[
        RunResult(status: EvalStatus.passed, score: 1.0),
        RunResult(status: EvalStatus.failed, score: 0.0),
        RunResult(status: EvalStatus.failed, score: 0.0),
        RunResult(status: EvalStatus.failed, score: 0.0),
        RunResult(status: EvalStatus.failed, score: 0.0),
      ];
      expect(passAtK(runs, 1), 0.2);
      expect(passAtK(runs, 1)! >= 0.2, isTrue);
    });
  });

  group('5fb8895f1: single-request numRuns & pinned session artifact copy', () {
    test('AgentEvaluator.generateInferences sends one request with numRuns', () async {
      final _RecordingEvalService svc = _RecordingEvalService();
      final List<InferenceResult> results =
          await AgentEvaluator.generateInferences(
            evalService: svc,
            inferenceRequest: InferenceRequest(
              appName: 'app',
              evalSetId: 'set1',
            ),
            numRuns: 3,
          );
      expect(svc.receivedRequests, hasLength(1));
      expect(svc.receivedRequests.single.inferenceConfig.numRuns, 3);
      expect(results.map((InferenceResult r) => r.repetitionIndex), <int>[
        0,
        1,
        2,
      ]);
    });

    test('LocalEvalService copies session-scoped artifacts (with metadata & tombstone) and skips user: artifacts', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final InMemoryArtifactService artifactService =
          InMemoryArtifactService();
      await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 'pinned-1',
      );
      await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 'pinned-1',
        filename: 'doc.txt',
        artifact: Part.text('v0'),
        customMetadata: const <String, Object?>{'rev': 0},
      );
      await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 'pinned-1',
        filename: 'doc.txt',
        artifact: Part.text('v1'),
        customMetadata: const <String, Object?>{'rev': 1},
      );
      await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 'pinned-1',
        filename: 'gone.txt',
        artifact: Part.text('temp'),
      );
      await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 'pinned-1',
        filename: 'gone.txt',
        artifact: newRewindTombstone(),
      );
      await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 'pinned-1',
        filename: 'user:shared.txt',
        artifact: Part.text('shared'),
      );

      final LocalEvalService service = LocalEvalService(
        rootAgent: _EchoAgent(),
        sessionService: sessionService,
        artifactService: artifactService,
      );
      final List<InferenceResult> results = await service
          .performInference(
            InferenceRequest(
              appName: 'app',
              userId: 'u1',
              evalCases: <EvalCase>[
                EvalCase(
                  evalId: 'case-1',
                  input: 'hello',
                  sessionInput: SessionInput(
                    appName: 'app',
                    userId: 'u1',
                    sessionId: 'pinned-1',
                  ),
                ),
              ],
              inferenceConfig: const InferenceConfig(numRuns: 2, parallelism: 1),
            ),
          )
          .toList();

      expect(results, hasLength(2));
      expect(results[0].sessionId, isNot('pinned-1'));
      expect(results[1].sessionId, isNot('pinned-1'));
      expect(results[0].sessionId, isNot(results[1].sessionId));

      for (final InferenceResult r in results) {
        final String sid = r.sessionId!;
        final List<ArtifactVersion> versions = await artifactService
            .listArtifactVersions(
              appName: 'app',
              userId: 'u1',
              sessionId: sid,
              filename: 'doc.txt',
            );
        expect(versions, hasLength(2));
        expect(versions[0].customMetadata, <String, Object?>{'rev': 0});
        expect(versions[1].customMetadata, <String, Object?>{'rev': 1});
        final Part? loadedV0 = await artifactService.loadArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: sid,
          filename: 'doc.txt',
          version: 0,
        );
        expect(loadedV0!.text, 'v0');
        final Part? loadedGone = await artifactService.loadArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: sid,
          filename: 'gone.txt',
        );
        expect(loadedGone, isNull);
        final List<String> keys = await artifactService.listArtifactKeys(
          appName: 'app',
          userId: 'u1',
          sessionId: sid,
        );
        expect(keys, containsAll(<String>['doc.txt', 'gone.txt']));
        // user: artifacts are shared across sessions rather than copied.
        final List<ArtifactVersion> userVersions = await artifactService
            .listArtifactVersions(
              appName: 'app',
              userId: 'u1',
              sessionId: sid,
              filename: 'user:shared.txt',
            );
        expect(userVersions, hasLength(1));
      }
    });
  });

  group('62f149ef2: BaseLlm instances in JudgeModelOptions', () {
    test('serializes BaseLlm to model name, rejects invalid values, and redacts raw extras without mutation', () {
      final _FakeJudgeLlm llm = _FakeJudgeLlm(
        model: 'enterprise-judge-v1',
        responseText: 'Valid',
      );
      final JudgeModelOptions opts = JudgeModelOptions(judgeModel: llm);
      expect(opts.toJson()['judge_model'], 'enterprise-judge-v1');
      expect(
        () => JudgeModelOptions(judgeModel: <String, Object?>{}),
        throwsArgumentError,
      );
      expect(
        () => JudgeModelOptions.fromJson(<String, Object?>{'judge_model': 42}),
        throwsArgumentError,
      );

      final BaseCriterion rawInit = BaseCriterion(
        threshold: 0.5,
        extra: <String, Object?>{
          'judge_model_options': <String, Object?>{'judge_model': llm},
        },
      );
      expect(rawInit.extra['judge_model_options'], isA<JudgeModelOptions>());
      expect(
        (rawInit.toJson()['judge_model_options']
            as Map<String, Object?>)['judge_model'],
        'enterprise-judge-v1',
      );

      final BaseCriterion postInit = BaseCriterion(threshold: 0.5);
      final Map<String, Object?> mutated = <String, Object?>{
        'judge_model': llm,
      };
      postInit.extra['judgeModelOptions'] = mutated;
      expect(
        (postInit.toJson()['judgeModelOptions']
            as Map<Object?, Object?>)['judge_model'],
        'enterprise-judge-v1',
      );
      expect(mutated['judge_model'], same(llm));
    });

    test('FinalResponseMatchV2Evaluator, HallucinationsV1Evaluator, and PerTurnUserSimulatorQualityV1 use live BaseLlm directly', () async {
      final _FakeJudgeLlm llm = _FakeJudgeLlm(
        model: 'gw-judge',
        responseText: '{"is_the_agent_response_valid": "valid"}',
      );
      final EvalMetricSpec metric = EvalMetricSpec(
        metricName: PrebuiltMetricNames.finalResponseMatchV2,
        threshold: 0.5,
        criterion: BaseCriterion(
          threshold: 0.5,
          extra: <String, Object?>{
            'judge_model_options': JudgeModelOptions(
              judgeModel: llm,
              numSamples: 1,
            ),
          },
        ),
      );
      final FinalResponseMatchV2Evaluator evaluator =
          FinalResponseMatchV2Evaluator(metric);
      final EvaluationResult evalRes = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'hi'},
              ],
            },
            finalResponse: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'hello'},
              ],
            },
          ),
        ],
        expectedInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'hi'},
              ],
            },
            finalResponse: <String, Object?>{
              'parts': <Object?>[
                <String, Object?>{'text': 'hello'},
              ],
            },
          ),
        ],
      );
      expect(llm.callCount, 1);
      expect(llm.lastRequestModel, 'gw-judge');
      expect(evalRes.overallEvalStatus, EvalStatus.passed);

      // Verify HallucinationsV1Evaluator and PerTurnUserSimulatorQualityV1 accept BaseLlm without calling llmFactory.
      final _FakeJudgeLlm hallLlm = _FakeJudgeLlm(
        model: 'hall-gw',
        responseText: 'ok',
      );
      HallucinationsV1Evaluator(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.hallucinationsV1,
          threshold: 0.5,
          criterion: HallucinationsCriterion(
            threshold: 0.5,
            judgeModelOptions: JudgeModelOptions(
              judgeModel: hallLlm,
              numSamples: 1,
            ),
          ),
        ),
        llmFactory: (String _) => fail('llmFactory should not be called'),
      );
      PerTurnUserSimulatorQualityV1(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.perTurnUserSimulatorQualityV1,
          threshold: 0.5,
          criterion: LlmBackedUserSimulatorCriterion(
            threshold: 0.5,
            judgeModelOptions: JudgeModelOptions(
              judgeModel: hallLlm,
              numSamples: 1,
            ),
          ),
        ),
        llmFactory: (String _) => fail('llmFactory should not be called'),
      );

      final List<EvalMetricSpec> specs = getEvalMetricsFromConfig(
        EvalConfig(
          criteria: <String, Object?>{
            PrebuiltMetricNames.finalResponseMatchV2: LlmAsAJudgeCriterion(
              threshold: 0.7,
              judgeModelOptions: JudgeModelOptions(judgeModel: llm),
            ),
          },
        ),
      );
      final EvalMetricSpec resolved = specs.firstWhere(
        (EvalMetricSpec s) =>
            s.metricName == PrebuiltMetricNames.finalResponseMatchV2,
      );
      expect(
        (resolved.criterion! as LlmAsAJudgeCriterion)
            .judgeModelOptions
            .judgeModel,
        same(llm),
      );

      // Direct LlmAsJudge<BaseCriterion> subclass without parseCriterion
      // preserves upgraded JudgeModelOptions carrying a live BaseLlm.
      final _FakeJudgeLlm directLlm = _FakeJudgeLlm(
        model: 'direct-gw-judge',
        responseText: 'ok',
      );
      final _DirectBaseCriterionJudge directJudge = _DirectBaseCriterionJudge(
        EvalMetricSpec(
          metricName: 'direct_metric',
          threshold: 0.5,
          criterion: BaseCriterion(
            threshold: 0.5,
            extra: <String, Object?>{
              'judge_model_options': <String, Object?>{
                'judge_model': directLlm,
                'num_samples': 1,
              },
            },
          ),
        ),
      );
      expect(directJudge.judgeModelOptions.judgeModel, same(directLlm));
      final EvaluationResult directResult = await directJudge
          .evaluateInvocations(
            actualInvocations: <Invocation>[
              Invocation(
                userContent: <String, Object?>{
                  'parts': <Object?>[
                    <String, Object?>{'text': 'hi'},
                  ],
                },
                finalResponse: <String, Object?>{
                  'parts': <Object?>[
                    <String, Object?>{'text': 'hello'},
                  ],
                },
              ),
            ],
          );
      expect(directLlm.callCount, 1);
      expect(directLlm.lastRequestModel, 'direct-gw-judge');
      expect(directResult.overallEvalStatus, EvalStatus.passed);
    });
  });

  group('31bbccc81 & 03ea734a4: EvaluationGenerator event & session replay', () {
    test('preserves initial userContent when later user event has only function responses', () {
      final List<Invocation> invocations =
          EvaluationGenerator.convertEventsToEvalInvocations(<Event>[
            Event(
              invocationId: 'inv-1',
              author: 'user',
              timestamp: 10.0,
              content: Content.userText('What is the weather?'),
            ),
            Event(
              invocationId: 'inv-1',
              author: 'agent',
              timestamp: 11.0,
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    id: 'fc-1',
                    name: 'get_weather',
                    args: const <String, dynamic>{'city': 'Seoul'},
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-1',
              author: 'user',
              timestamp: 12.0,
              content: Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFunctionResponse(
                    id: 'fc-1',
                    name: 'get_weather',
                    response: const <String, dynamic>{'temp': 20},
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-1',
              author: 'agent',
              timestamp: 13.0,
              content: Content.modelText('20C in Seoul'),
            ),
          ]);
      expect(invocations, hasLength(1));
      expect(invocations.single.creationTimestamp, 10.0);
      final List<Object?> parts =
          invocations.single.userContent['parts'] as List<Object?>;
      expect(
        (parts.single as Map<String, Object?>)['text'],
        'What is the weather?',
      );
    });

    test('processQueryWithSession and generateResponsesFromSession keep repeated queries separate', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_eval_replay_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final Session session = Session(
        id: 's1',
        appName: 'app',
        userId: 'u1',
        events: <Event>[
          Event(
            invocationId: 'inv-1',
            author: 'user',
            content: Content.userText('status'),
          ),
          Event(
            invocationId: 'inv-1',
            author: 'agent',
            content: Content.modelText('first'),
          ),
          Event(
            invocationId: 'inv-2',
            author: 'user',
            content: Content.userText('status'),
          ),
          Event(
            invocationId: 'inv-2',
            author: 'agent',
            content: Content.modelText('second'),
          ),
        ],
      );
      final List<Map<String, Object?>> input = <Map<String, Object?>>[
        <String, Object?>{'query': 'status'},
        <String, Object?>{'query': 'status'},
      ];
      final List<Map<String, Object?>> out =
          EvaluationGenerator.processQueryWithSession(
            sessionData: session,
            data: input,
          );
      expect(out[0]['response'], 'first');
      expect(out[1]['response'], 'second');
      // Input maps are not mutated.
      expect(input[0].containsKey('response'), isFalse);

      final File file = File('${dir.path}/session.json');
      await file.writeAsString(
        jsonEncode(<String, Object?>{
          'id': 's1',
          'app_name': 'app',
          'user_id': 'u1',
          'events': <Object?>[
            <String, Object?>{
              'id': 'e1',
              'invocation_id': 'inv-1',
              'author': 'user',
              'content': <String, Object?>{
                'role': 'user',
                'parts': <Object?>[
                  <String, Object?>{'text': 'ping'},
                ],
              },
            },
            <String, Object?>{
              'id': 'e2',
              'invocation_id': 'inv-1',
              'author': 'agent',
              'content': <String, Object?>{
                'role': 'model',
                'parts': <Object?>[
                  <String, Object?>{'text': 'pong'},
                ],
              },
            },
          ],
        }),
      );
      final List<List<Map<String, Object?>>> fromFile =
          EvaluationGenerator.generateResponsesFromSession(
            sessionPath: file.path,
            evalDataset: <List<Map<String, Object?>>>[
              <Map<String, Object?>>[
                <String, Object?>{'query': 'ping'},
              ],
            ],
          );
      expect(fromFile.single.single['response'], 'pong');
    });
  });

  group('34533f60c: AgentEvaluator omits thought parts from detail rows', () {
    test('formatDetailedResultRows filters thought parts in Map responses', () {
      final EvalCaseResult runResult = EvalCaseResult(
        evalSetId: 'set1',
        evalId: 'case1',
        finalEvalStatus: EvalStatus.failed,
        evalMetricResultPerInvocation: <EvalMetricResultPerInvocation>[
          EvalMetricResultPerInvocation(
            actualInvocation: Invocation(
              userContent: <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'ask'},
                ],
              },
              finalResponse: <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'internal thought', 'thought': true},
                  <String, Object?>{'text': 'actual answer'},
                ],
              },
            ),
            expectedInvocation: Invocation(
              userContent: <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'ask'},
                ],
              },
              finalResponse: <String, Object?>{
                'parts': <Object?>[
                  <String, Object?>{'text': 'exp thought', 'thought': true},
                  <String, Object?>{'text': 'expected answer'},
                ],
              },
            ),
            evalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.responseMatchScore,
                threshold: 0.8,
                score: 0.5,
                evalStatus: EvalStatus.failed,
              ),
            ],
          ),
        ],
        overallEvalMetricResults: const <EvalMetricResultSpec>[],
      );
      final List<Map<String, Object?>> rows =
          AgentEvaluator.formatDetailedResultRows(runResult: runResult);
      expect(rows.single['actual_response'], 'actual answer');
      expect(rows.single['expected_response'], 'expected answer');
    });
  });
}
