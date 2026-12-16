import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

Map<String, Object?> _textJson(String text) => <String, Object?>{
  'parts': <Map<String, Object?>>[
    <String, Object?>{'text': text},
  ],
};

class _FakeHallucinationLlm extends BaseLlm {
  _FakeHallucinationLlm() : super(model: 'fake-judge');

  int _callCount = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    _callCount += 1;
    if (_callCount == 1) {
      yield LlmResponse(
        content: Content.modelText(
          '<sentence>Paris is in France.</sentence>\n'
          '<sentence>Mars is made of cheese.</sentence>',
        ),
      );
      return;
    }
    yield LlmResponse(
      content: Content.modelText('''
sentence: Paris is in France.
label: supported
rationale: null
supporting_excerpt: null
contradicting_excerpt: null
sentence: Mars is made of cheese.
label: contradictory
rationale: Mars is rocky, not cheese.
supporting_excerpt: null
contradicting_excerpt: Mars is a terrestrial planet.
'''),
    );
  }
}

void main() {
  group('Dec 16 evaluation rationale and metadata parity', () {
    test('parseReasoning handles raw control characters and escaped quotes', () {
      const String rawJson =
          '{\n'
          '  "reasoning": "Line 1\nLine 2\twith \\"quoted\\" text",\n'
          '  "is_the_agent_response_valid": "valid"\n'
          '}\n';
      expect(
        parseReasoning(rawJson),
        equals('Line 1\nLine 2\twith "quoted" text'),
      );
      expect(
        parseReasoning(
          '{"reasoning": "   ", "is_the_agent_response_valid": "valid"}',
        ),
        isNull,
      );
      expect(
        parseReasoning('{"is_the_agent_response_valid": "invalid"}'),
        isNull,
      );
    });

    test(
      'FinalResponseMatchV2Evaluator populates PerInvocationResult.rationale',
      () async {
        final FinalResponseMatchV2Evaluator evaluator =
            FinalResponseMatchV2Evaluator(
              EvalMetricSpec(
                metricName: 'final_response_match_v2',
                threshold: 0.5,
                criterion: LlmAsAJudgeCriterion(threshold: 0.5),
              ),
              autoRaterInvoker: ({
                required String prompt,
                required JudgeModelOptions judgeModelOptions,
              }) async {
                return LlmResponse(
                  content: Content.modelText(
                    '{"reasoning": "Matches expected facts.", '
                    '"is_the_agent_response_valid": "valid"}',
                  ),
                );
              },
            );

        final EvaluationResult result = await evaluator.evaluateInvocations(
          actualInvocations: <Invocation>[
            Invocation(
              userContent: _textJson('What is 2+2?'),
              finalResponse: _textJson('4'),
            ),
          ],
          expectedInvocations: <Invocation>[
            Invocation(
              userContent: _textJson('What is 2+2?'),
              finalResponse: _textJson('4'),
            ),
          ],
        );

        expect(result.overallScore, equals(1.0));
        expect(result.perInvocationResults, hasLength(1));
        expect(
          result.perInvocationResults.single.rationale,
          equals('Matches expected facts.'),
        );
      },
    );

    test(
      'HallucinationsV1Evaluator populates rationale and metadata sentences',
      () async {
        final _FakeHallucinationLlm fakeLlm = _FakeHallucinationLlm();
        final HallucinationsV1Evaluator evaluator = HallucinationsV1Evaluator(
          EvalMetricSpec(
            metricName: 'hallucinations_v1',
            threshold: 0.5,
            criterion: HallucinationsCriterion(threshold: 0.5),
          ),
          llmFactory: (_) => fakeLlm,
        );

        final EvaluationResult result = await evaluator.evaluateInvocations(
          actualInvocations: <Invocation>[
            Invocation(
              userContent: _textJson('Tell me facts.'),
              finalResponse: _textJson(
                'Paris is in France. Mars is made of cheese.',
              ),
            ),
          ],
        );

        expect(result.overallScore, equals(0.5));
        final PerInvocationResult perInv = result.perInvocationResults.single;
        expect(
          perInv.rationale,
          equals(
            '[supported] Paris is in France.\n'
            '[contradictory] Mars is made of cheese. - Mars is rocky, not cheese.',
          ),
        );
        expect(perInv.metadata, isNotNull);
        final List<Object?> sentences =
            perInv.metadata!['sentences']! as List<Object?>;
        expect(sentences, hasLength(2));
        expect((sentences[0] as Map<String, Object?>)['rationale'], isNull);
        expect((sentences[1] as Map<String, Object?>)['score'], equals(0.0));
      },
    );

    test('EvalMetricResultDetails round-trips rationale and metadata', () {
      final EvalMetricResultDetails details = EvalMetricResultDetails(
        rationale: 'Judge reasoning',
        metadata: <String, Object?>{
          'sentences': <Map<String, Object?>>[
            <String, Object?>{
              'sentence': 'S1',
              'label': 'supported',
              'score': 1.0,
            },
          ],
        },
      );
      final Map<String, Object?> json = details.toJson();
      final EvalMetricResultDetails decoded = EvalMetricResultDetails.fromJson(
        json,
      );
      expect(decoded.rationale, equals('Judge reasoning'));
      expect(decoded.metadata?['sentences'], hasLength(1));
    });
  });

  group('Dec 16 rubric callback agent_details fix parity', () {
    test(
      'does not fall back to another agent instructions when InvocationEvents names missing agent',
      () {
        final RubricBasedFinalResponseQualityV1Evaluator evaluator =
            RubricBasedFinalResponseQualityV1Evaluator(
              EvalMetricSpec(
                metricName: 'rubric_based_final_response_quality_v1',
                threshold: 0.8,
                criterion: RubricsBasedCriterion(
                  threshold: 0.8,
                  rubrics: <Rubric>[
                    Rubric(
                      rubricId: 'r1',
                      rubricContent: RubricContent(textProperty: 'Helpful'),
                    ),
                  ],
                ),
              ),
            );

        final String prompt = evaluator.formatAutoRaterPrompt(
          Invocation(
            userContent: _textJson('hi'),
            finalResponse: _textJson('callback reply'),
            intermediateData: InvocationEvents(
              invocationEvents: <InvocationEvent>[
                InvocationEvent(author: 'short_circuited_agent'),
              ],
            ),
            appDetails: AppDetails(
              agentDetails: <String, AgentDetails>{
                'other_agent': AgentDetails(
                  name: 'other_agent',
                  instructions: 'SECRET_OTHER_AGENT_INSTRUCTIONS',
                ),
              },
            ),
          ),
          null,
        );

        expect(prompt, isNot(contains('SECRET_OTHER_AGENT_INSTRUCTIONS')));
      },
    );
  });

  group('Dec 16 GEPA feature flag parity', () {
    test(
      'FeatureName.gepaOptimizer gates GEPARootAgentOptimizer and GepaRootAgentPromptOptimizer',
      () {
        resetFeatureRegistryForTest();
        final List<String> warnings = <String>[];
        setFeatureWarningEmitter(warnings.add);

        GEPARootAgentOptimizer(GEPARootAgentOptimizerConfig());
        expect(warnings.any((String w) => w.contains('GEPA_OPTIMIZER')), isTrue);

        withTemporaryFeatureOverride(FeatureName.gepaOptimizer, false, () {
          expect(
            () => GEPARootAgentOptimizer(GEPARootAgentOptimizerConfig()),
            throwsStateError,
          );
          expect(
            () => GepaRootAgentPromptOptimizer(
              GepaRootAgentPromptOptimizerConfig(optimizerModel: ''),
            ),
            throwsStateError,
          );
        });
      },
    );
  });
}
