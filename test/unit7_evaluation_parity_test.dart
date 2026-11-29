import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _TestLlm extends BaseLlm {
  _TestLlm({required super.model, required this.onGenerate});

  final Stream<LlmResponse> Function(LlmRequest request) onGenerate;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) => onGenerate(request);
}

class _EchoAgent extends BaseAgent {
  _EchoAgent({super.name = 'echo_agent', this.replyText = 'hello'});

  final String replyText;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText(replyText),
      modelVersion: 'gemini-2.5-flash',
    );
  }

  @override
  Stream<Event> runLiveImpl(InvocationContext context) => runAsyncImpl(context);
}

class _ThrowingAgent extends BaseAgent {
  _ThrowingAgent({super.name = 'throwing_agent'});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    throw StateError('agent crashed');
  }

  @override
  Stream<Event> runLiveImpl(InvocationContext context) => runAsyncImpl(context);
}

void main() {
  group('P0 evaluation parity fixes', () {
    test('RougeEvaluator uses Unicode-aware tokenizer and Porter stemmer', () async {
      final RougeEvaluator evaluator = RougeEvaluator(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.responseMatchScore,
          threshold: 0.5,
        ),
      );

      // Porter stemmer + NFKC normalization
      final EvaluationResult stemmed = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': 'Ｒｕｎｎｉｎｇ'},
              ],
            },
          ),
        ],
        expectedInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': 'run'},
              ],
            },
          ),
        ],
      );
      expect(stemmed.overallScore, 1.0);

      // CJK character-level tokenization
      final EvaluationResult cjk = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': '你好世界'},
              ],
            },
          ),
        ],
        expectedInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': '你好'},
              ],
            },
          ),
        ],
      );
      expect(cjk.overallScore, greaterThan(0.5));
    });

    test('LlmAsJudge respects judge_model_options from JSON and defaults to 5 samples', () async {
      int calls = 0;
      final EvalMetricSpec specFromJson = EvalMetricSpec.fromJson(<String, Object?>{
        'metric_name': PrebuiltMetricNames.finalResponseMatchV2,
        'threshold': 0.5,
        'criterion': <String, Object?>{
          'threshold': 0.5,
          'judge_model_options': <String, Object?>{'num_samples': 2},
        },
      });
      final FinalResponseMatchV2Evaluator evaluator =
          FinalResponseMatchV2Evaluator(
            specFromJson,
            autoRaterInvoker: ({
              required String prompt,
              required JudgeModelOptions judgeModelOptions,
            }) async {
              calls += 1;
              expect(judgeModelOptions.numSamples, 2);
              return LlmResponse(
                content: Content.modelText(
                  '{"reasoning": "ok", "is_the_agent_response_valid": "valid"}',
                ),
              );
            },
          );
      expect(evaluator.judgeModelOptions.numSamples, 2);
      await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'hi'},
              ],
            },
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': 'hello'},
              ],
            },
          ),
        ],
        expectedInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'hi'},
              ],
            },
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': 'hello'},
              ],
            },
          ),
        ],
      );
      expect(calls, 2);

      // Default numSamples is 5 when omitted.
      final EvalMetricSpec defaultSpec = EvalMetricSpec.fromJson(<String, Object?>{
        'metric_name': PrebuiltMetricNames.finalResponseMatchV2,
        'criterion': <String, Object?>{'threshold': 0.5},
      });
      final FinalResponseMatchV2Evaluator defaultEval =
          FinalResponseMatchV2Evaluator(defaultSpec);
      expect(defaultEval.judgeModelOptions.numSamples, 5);
    });

    test('prompt templates expand {{ stop_signal }} inside persona behaviors and criteria', () {
      final UserPersona persona = UserPersona(
        id: 'test_persona',
        description: 'Test persona',
        behaviors: <UserBehavior>[
          UserBehavior(
            name: 'stop_behavior',
            description: 'Stops with signal',
            behaviorInstructions: <String>['Say {{ stop_signal }} to end.'],
            violationRubrics: <String>['Did not output {{ stop_signal }}.'],
          ),
        ],
      );

      final String simPrompt = getLlmBackedUserSimulatorPrompt(
        conversationPlan: 'plan',
        conversationHistory: 'history',
        stopSignal: '</finished>',
        userPersona: persona,
      );
      expect(simPrompt, contains('Say </finished> to end.'));
      expect(simPrompt, isNot(contains('{{ stop_signal }}')));

      final String evalPrompt = getPerTurnUserSimulatorQualityPrompt(
        conversationPlan: 'plan',
        conversationHistory: 'history',
        generatedUserResponse: 'bye',
        stopSignal: '</finished>',
        userPersona: persona,
      );
      expect(evalPrompt, contains('Did not output </finished>.'));
      expect(evalPrompt, isNot(contains('{{ stop_signal }}')));
    });

    test('RubricBasedEvaluator and PerTurnUserSimulatorQualityV1 filter out thought parts', () async {
      final RubricBasedFinalResponseQualityV1Evaluator rubricEvaluator =
          RubricBasedFinalResponseQualityV1Evaluator(
            EvalMetricSpec(
              metricName: PrebuiltMetricNames.rubricBasedFinalResponseQualityV1,
              threshold: 0.5,
              criterion: RubricsBasedCriterion(
                threshold: 0.5,
                judgeModelOptions: JudgeModelOptions(numSamples: 1),
                rubrics: <Rubric>[
                  Rubric(
                    rubricId: 'r1',
                    rubricContent: RubricContent(textProperty: 'Helpful'),
                  ),
                ],
              ),
            ),
            autoRaterInvoker: ({
              required String prompt,
              required JudgeModelOptions judgeModelOptions,
            }) async {
              return LlmResponse(
                content: Content(
                  role: 'model',
                  parts: <Part>[
                    Part.text('Property: Helpful\nVerdict: no', thought: true),
                    Part.text('ID: r1\nProperty: Helpful\nRationale: good\nVerdict: yes'),
                  ],
                ),
              );
            },
          );

      final EvaluationResult rubricResult = await rubricEvaluator
          .evaluateInvocations(
            actualInvocations: <Invocation>[
              Invocation(
                userContent: <String, Object?>{
                  'role': 'user',
                  'parts': <Object?>[
                    <String, Object?>{'text': 'hi'},
                  ],
                },
                finalResponse: <String, Object?>{
                  'role': 'model',
                  'parts': <Object?>[
                    <String, Object?>{'text': 'hello'},
                  ],
                },
              ),
            ],
          );
      expect(rubricResult.overallScore, 1.0);

      final PerTurnUserSimulatorQualityV1 simEval =
          PerTurnUserSimulatorQualityV1(
            EvalMetricSpec(
              metricName: PrebuiltMetricNames.perTurnUserSimulatorQualityV1,
              criterion: LlmBackedUserSimulatorCriterion(
                threshold: 0.5,
                judgeModelOptions: JudgeModelOptions(
                  judgeModel: 'test-sim-thought-model',
                  numSamples: 1,
                ),
              ),
            ),
            llmFactory: (String _) => _TestLlm(
              model: 'test-sim-thought-model',
              onGenerate: (LlmRequest _) => Stream<LlmResponse>.value(
                LlmResponse(
                  content: Content(
                    role: 'model',
                    parts: <Part>[
                      Part.text('{"is_valid": false}', thought: true),
                      Part.text('{"is_valid": true}'),
                    ],
                  ),
                ),
              ),
            ),
          );

      final EvaluationResult simResult = await simEval.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'Start'},
              ],
            },
            finalResponse: <String, Object?>{
              'role': 'model',
              'parts': <Object?>[
                <String, Object?>{'text': 'Reply'},
              ],
            },
          ),
          Invocation(
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'Next'},
              ],
            },
          ),
        ],
        conversationScenario: ConversationScenario(
          startingPrompt: 'Start',
          conversationPlan: 'Plan',
        ),
      );
      expect(simResult.overallScore, 1.0);
    });

    test('validatePathSegment blocks traversal and separators in local managers', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp('adk_path_');
      addTearDown(() => tempDir.delete(recursive: true));

      final LocalEvalSetsManager setsManager = LocalEvalSetsManager(tempDir.path);
      final LocalEvalSetResultsManager resultsManager =
          LocalEvalSetResultsManager(tempDir.path);

      await expectLater(
        () => setsManager.getEvalSet('../evil', 'set1'),
        throwsArgumentError,
      );
      await expectLater(
        () => setsManager.listEvalSets('app/sub'),
        throwsArgumentError,
      );
      await expectLater(
        () => resultsManager.getEvalSetResult('app', '..'),
        throwsArgumentError,
      );
      await expectLater(
        () => resultsManager.saveEvalSetResult('C:app', 'set1', <EvalCaseResult>[]),
        throwsArgumentError,
      );
    });

    test('MetricEvaluatorRegistry ignores untrusted EvalMetricSpec.customFunctionPath', () {
      const String fnPath = 'unit7.untrusted.fn';
      registerCustomMetricFunction(fnPath, (
        EvalMetricSpec evalMetric,
        List<Invocation> actualInvocations,
        List<Invocation>? expectedInvocations,
        ConversationScenario? conversationScenario,
      ) {
        return EvaluationResult(overallScore: 0.99);
      });
      addTearDown(() => unregisterCustomMetricFunction(fnPath));

      final MetricEvaluatorRegistry registry = defaultMetricEvaluatorRegistry.fork();
      final Evaluator evaluator = registry.getEvaluator(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.responseMatchScore,
          threshold: 0.5,
          customFunctionPath: fnPath,
        ),
      );
      expect(evaluator, isA<ResponseEvaluator>());
    });

    test('MetricInfo.requiresThreshold and MetricValueInfo.toJson non-finite sanitization', () {
      final MetricInfo effInfo = ToolCallCountV1MetricInfoProvider().getMetricInfo();
      expect(effInfo.requiresThreshold, isFalse);
      expect(effInfo.metricValueInfo.interval, isNull);

      final MetricInfo stdInfo = TrajectoryEvaluatorMetricInfoProvider().getMetricInfo();
      expect(stdInfo.requiresThreshold, isTrue);

      final MetricValueInfo infInfo = MetricValueInfo(
        interval: Interval(minValue: 0.0, maxValue: double.infinity),
      );
      final Map<String, Object?> json = infInfo.toJson();
      expect(json['min_value'], 0.0);
      expect(json['max_value'], isNull);
    });

    test('convertEvalSetToModernSchema preserves legacy .test.json fields', () {
      final EvalSet evalSet = convertEvalSetToModernSchema('legacy_set', <dynamic>[
        <String, Object?>{
          'name': 'case_1',
          'data': <Object?>[
            <String, Object?>{
              'query': 'Roll dice',
              'reference': 'Rolled 4',
              'expected_tool_use': <Object?>[
                <String, Object?>{
                  'tool_name': 'roll_die',
                  'tool_input': <String, Object?>{'sides': 6},
                },
              ],
              'expected_intermediate_agent_responses': <Object?>[
                <String, Object?>{'author': 'helper', 'text': 'rolling...'},
              ],
            },
          ],
        },
      ]);

      final Invocation inv = evalSet.evalCases.single.conversation!.single;
      expect(inv.invocationId, isNotEmpty);
      expect(inv.creationTimestamp, greaterThan(0));
      final IntermediateData data = inv.intermediateData! as IntermediateData;
      expect(data.toolUses.single['name'], 'roll_die');
      expect((data.toolUses.single['args'] as Map)['sides'], 6);
      expect(data.intermediateResponses.single.author, 'helper');
      expect(
        data.intermediateResponses.single.parts.single['text'],
        'rolling...',
      );
    });
  });

  group('P1 & P2 evaluation parity fixes', () {
    test('LocalEvalService performInference & evaluate parity', () async {
      final InMemoryEvalSetsManager setsManager = InMemoryEvalSetsManager();
      await setsManager.createEvalSet('app', 'set1');
      await setsManager.addEvalCase(
        'app',
        'set1',
        EvalCase(
          evalId: 'case1',
          input: 'hi',
          expectedOutput: 'hello',
          rubrics: <EvalJsonMap>[
            <String, Object?>{
              'rubric_id': 'case_r',
              'rubric_content': <String, Object?>{'text_property': 'polite'},
            },
          ],
          conversation: <Invocation>[
            Invocation(
              userContent: <String, Object?>{
                'role': 'user',
                'parts': <Object?>[
                  <String, Object?>{'text': 'hi'},
                ],
              },
              finalResponse: <String, Object?>{
                'role': 'model',
                'parts': <Object?>[
                  <String, Object?>{'text': 'hello'},
                ],
              },
              rubrics: <EvalJsonMap>[
                <String, Object?>{
                  'rubric_id': 'inv_r',
                  'rubric_content': <String, Object?>{'text_property': 'short'},
                },
              ],
            ),
          ],
        ),
      );

      final LocalEvalService service = LocalEvalService(
        rootAgent: _EchoAgent(replyText: 'hello'),
        appName: 'app',
        evalSetsManager: setsManager,
      );

      await expectLater(
        () => service
            .performInference(
              InferenceRequest(
                appName: 'app',
                evalSetId: 'missing_set',
              ),
            )
            .toList(),
        throwsA(isA<NotFoundError>()),
      );

      await expectLater(
        () => service
            .performInference(
              InferenceRequest(
                appName: 'app',
                evalSetId: 'set1',
                inferenceConfig: const InferenceConfig(parallelism: 0),
              ),
            )
            .toList(),
        throwsArgumentError,
      );

      final List<InferenceResult> inferences = await service
          .performInference(
            InferenceRequest(appName: 'app', evalSetId: 'set1'),
          )
          .toList();
      expect(inferences, hasLength(1));
      expect(inferences.single.inferences, isNotNull);
      expect(inferences.single.inferences!.single.duration, isNotNull);

      final List<EvalCaseResult> results = await service
          .evaluate(
            EvaluateRequest(
              inferenceResults: inferences,
              evaluateConfig: EvaluateConfig(
                evalMetricSpecs: <EvalMetricSpec>[
                  EvalMetricSpec(
                    metricName: PrebuiltMetricNames.responseMatchScore,
                    threshold: 0.8,
                  ),
                  EvalMetricSpec(
                    metricName: PrebuiltMetricNames.invocationDurationV1,
                  ),
                ],
              ),
            ),
          )
          .toList();

      expect(results.single.finalEvalStatus, EvalStatus.passed);
      expect(results.single.evalMetricResultPerInvocation, hasLength(1));
      expect(
        results.single.evalMetricResultPerInvocation.single.actualInvocation.rubrics,
        hasLength(2),
      );
      expect(
        results.single.overallEvalMetricResults.last.details.durationDetails,
        isNotNull,
      );
    });

    test('AgentEvaluator skips informational metrics and reports crashed runs', () async {
      final EvalSet evalSet = EvalSet(
        evalSetId: 'crash_set',
        evalCases: <EvalCase>[
          EvalCase(
            evalId: 'case_crash',
            input: 'hi',
            expectedOutput: 'hello',
          ),
        ],
      );
      final List<AgentEvalCaseSummary> summaries =
          await AgentEvaluator.evaluateEvalSet(
            rootAgent: _ThrowingAgent(),
            evalSet: evalSet,
            criteria: <String, double>{
              PrebuiltMetricNames.responseMatchScore: 0.8,
            },
            numRuns: 1,
          );
      expect(summaries.single.passed, isFalse);
    });

    test('EvalCaseResult round-trips per-invocation, sessionDetails, and snake_case status', () {
      final EvalCaseResult original = EvalCaseResult(
        evalCaseId: 'c1',
        evalSetId: 's1',
        finalEvalStatus: EvalStatus.notEvaluated,
        overallEvalMetricResults: <EvalMetricResultSpec>[
          EvalMetricResultSpec(
            metricName: PrebuiltMetricNames.tokenUsageV1,
            score: 10.0,
            evalStatus: EvalStatus.informational,
            details: EvalMetricResultDetails(
              tokenUsageDetails: const TokenUsageDetails(
                totalTokens: 10.0,
                inputTokens: 4.0,
                outputTokens: 6.0,
              ),
            ),
          ),
        ],
        evalMetricResultPerInvocation: <EvalMetricResultPerInvocation>[
          EvalMetricResultPerInvocation(
            actualInvocation: Invocation(
              userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
            ),
            evalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.tokenUsageV1,
                score: 10.0,
                evalStatus: EvalStatus.informational,
              ),
            ],
          ),
        ],
        sessionId: 'sess_1',
        sessionDetails: Session(id: 'sess_1', appName: 'app', userId: 'u1'),
      );

      final Map<String, Object?> json = original.toJson();
      expect(json['final_eval_status'], 'not_evaluated');
      final EvalCaseResult decoded = EvalCaseResult.fromJson(json);
      expect(decoded.finalEvalStatus, EvalStatus.notEvaluated);
      expect(decoded.evalMetricResultPerInvocation, hasLength(1));
      expect(decoded.sessionDetails?.id, 'sess_1');
      expect(
        decoded.overallEvalMetricResults.single.details.tokenUsageDetails?.totalTokens,
        10.0,
      );
    });

    test('LlmAsJudge isolates per-sample errors and throws StateError on empty model response', () async {
      int call = 0;
      final FinalResponseMatchV2Evaluator evaluator =
          FinalResponseMatchV2Evaluator(
            EvalMetricSpec(
              metricName: PrebuiltMetricNames.finalResponseMatchV2,
              criterion: LlmAsAJudgeCriterion(
                threshold: 0.5,
                judgeModelOptions: JudgeModelOptions(numSamples: 1),
              ),
            ),
            autoRaterInvoker: ({
              required String prompt,
              required JudgeModelOptions judgeModelOptions,
            }) async {
              call += 1;
              if (call == 1) {
                throw StateError('transient failure');
              }
              return LlmResponse(
                content: Content.modelText(
                  '{"reasoning": "ok", "is_the_agent_response_valid": "valid"}',
                ),
              );
            },
          );

      final Invocation inv = Invocation(
        userContent: <String, Object?>{
          'role': 'user',
          'parts': <Object?>[
            <String, Object?>{'text': 'hi'},
          ],
        },
        finalResponse: <String, Object?>{
          'role': 'model',
          'parts': <Object?>[
            <String, Object?>{'text': 'hello'},
          ],
        },
      );
      final EvaluationResult result = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[inv, inv],
        expectedInvocations: <Invocation>[inv, inv],
      );
      expect(result.perInvocationResults[0].evalStatus, EvalStatus.notEvaluated);
      expect(result.perInvocationResults[1].evalStatus, EvalStatus.passed);
      expect(result.overallScore, 1.0);

      LLMRegistry.register(
        supportedModels: <RegExp>[RegExp(r'^unit7-empty-judge$')],
        factory: (String model) => _TestLlm(
          model: model,
          onGenerate: (LlmRequest _) => const Stream<LlmResponse>.empty(),
        ),
      );
      final FinalResponseMatchV2Evaluator emptyModelEval =
          FinalResponseMatchV2Evaluator(
            EvalMetricSpec(
              metricName: PrebuiltMetricNames.finalResponseMatchV2,
              criterion: LlmAsAJudgeCriterion(
                threshold: 0.5,
                judgeModelOptions: JudgeModelOptions(
                  judgeModel: 'unit7-empty-judge',
                  numSamples: 1,
                ),
              ),
            ),
          );
      final EvaluationResult emptyResult = await emptyModelEval
          .evaluateInvocations(
            actualInvocations: <Invocation>[inv],
            expectedInvocations: <Invocation>[inv],
          );
      expect(
        emptyResult.perInvocationResults.single.evalStatus,
        EvalStatus.notEvaluated,
      );
    });

    test('ResponseEvaluator, SafetyEvaluatorV1, and VertexAiEvalOutput rubric verdicts', () async {
      Future<VertexAiEvalOutput> mockInvoker({
        required List<Map<String, String?>> dataset,
        required List<String> metrics,
      }) async {
        return VertexAiEvalOutput(
          summaryMetrics: <VertexAiEvalSummaryMetric>[
            VertexAiEvalSummaryMetric(meanScore: 1.0),
          ],
          metricResults: <VertexAiEvalMetricResult>[
            VertexAiEvalMetricResult(
              rubricVerdicts: <VertexAiRubricVerdict>[
                VertexAiRubricVerdict(
                  rubricId: 'r1',
                  description: 'Safe',
                  reasoning: 'No issues',
                  verdict: true,
                ),
              ],
              explanation: 'Looks good',
            ),
          ],
        );
      }

      final Invocation inv = Invocation(
        userContent: <String, Object?>{
          'role': 'user',
          'parts': <Object?>[
            <String, Object?>{'text': 'hi'},
          ],
        },
        finalResponse: <String, Object?>{
          'role': 'model',
          'parts': <Object?>[
            <String, Object?>{'text': 'hello'},
          ],
        },
      );

      final EvaluationResult safety = await SafetyEvaluatorV1(
        EvalMetricSpec(metricName: PrebuiltMetricNames.safetyV1, threshold: 0.8),
        evalInvoker: mockInvoker,
      ).evaluateInvocations(actualInvocations: <Invocation>[inv]);
      expect(safety.overallScore, 1.0);
      expect(
        safety.perInvocationResults.single.rubricScores?.first.rubricId,
        'Safe',
      );

      final EvaluationResult coherence = await ResponseEvaluator(
        metricName: PrebuiltMetricNames.responseEvaluationScore,
        threshold: 0.8,
        evalInvoker: mockInvoker,
      ).evaluateInvocations(
        actualInvocations: <Invocation>[inv],
        expectedInvocations: <Invocation>[inv],
      );
      expect(coherence.overallScore, 1.0);
    });

    test('UserSimulatorProvider dispatch, StaticUserSimulator multimodal, and shared helpers', () async {
      final UserSimulatorProvider provider = UserSimulatorProvider(
        userSimulatorConfig: LlmAudioUserSimulatorConfig(),
      );
      final UserSimulator audioSim = provider.provide(
        EvalCase(
          evalId: 'c1',
          conversationScenario: ConversationScenario(
            startingPrompt: 'Hi',
            conversationPlan: 'Plan',
          ),
        ),
      );
      expect(audioSim, isA<LlmAudioUserSimulator>());

      final StaticUserSimulator staticSim = StaticUserSimulator(
        staticConversation: <Invocation>[
          Invocation(
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{
                  'inline_data': <String, Object?>{
                    'mime_type': 'text/plain',
                    'data': base64Encode(utf8.encode('hello')),
                  },
                },
              ],
            },
          ),
        ],
      );
      final NextUserMessage nextMsg = await staticSim.getNextUserMessage(<Event>[]);
      expect(nextMsg.userMessage?.parts.single.inlineData?.mimeType, 'text/plain');

      expect(MatchTypeX.fromObject(1), MatchType.inOrder);
      expect(MatchTypeX.fromObject('any-order'), MatchType.anyOrder);
      expect(
        parseCritique('{"is_the_agent_response_valid": "partially valid"}'),
        Label.invalid,
      );

      final BaseCriterion crit = BaseCriterion.fromJson(<String, Object?>{
        'threshold': 0.5,
        'include_intermediate_responses_in_final': true,
      });
      expect(crit.includeIntermediateResponsesInFinal, isTrue);

      final EvalSet set = EvalSet(
        evalSetId: 's',
        evalCases: <EvalCase>[
          EvalCase(evalId: 'a', input: '1'),
          EvalCase(evalId: 'b', input: '2'),
        ],
      );
      updateEvalCaseInEvalSet(set, EvalCase(evalId: 'a', input: '1_updated'));
      expect(set.evalCases.first.evalId, 'a');
      expect(set.evalCases.first.input, '1_updated');
    });
  });
}
