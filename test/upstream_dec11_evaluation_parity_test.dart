import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _TimeoutOnceLlm extends BaseLlm {
  _TimeoutOnceLlm({
    required this.failCount,
    required this.responseText,
    this.throwStateError = false,
    this.validatorText,
  }) : super(model: 'custom-judge');

  final int failCount;
  final String responseText;
  final String? validatorText;
  final bool throwStateError;
  int calls = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {
    calls += 1;
    if (calls <= failCount) {
      if (throwStateError) {
        throw StateError('non-timeout error');
      }
      throw TimeoutException('client timeout #$calls');
    }
    final String? prompt = llmRequest.contents.isNotEmpty
        ? llmRequest.contents.first.parts.first.text
        : null;
    if (validatorText != null &&
        prompt != null &&
        prompt.contains('BASE64_SHOULD_BE_STRIPPED')) {
      throw StateError('inline_data.data was not stripped!');
    }
    final String text =
        (validatorText != null &&
            prompt != null &&
            prompt.contains('tool_outputs:'))
        ? validatorText!
        : responseText;
    yield LlmResponse(
      content: Content.modelText(text),
      turnComplete: true,
    );
  }
}

void main() {
  group('Dec 11 Unit 3 parity (Evaluation)', () {
    test('EvaluationGenerator skips empty state-only buckets and drops rewound turns', () {
      final List<Event> events = <Event>[
        Event(
          invocationId: 'inv_rewound',
          author: 'user',
          content: Content.userText('old question'),
        ),
        Event(
          invocationId: 'inv_rewound',
          author: 'agent',
          content: Content.modelText('old answer'),
        ),
        Event(
          invocationId: 'inv_rewind_marker',
          author: 'user',
          actions: EventActions(rewindBeforeInvocationId: 'inv_rewound'),
        ),
        Event(
          invocationId: 'inv_state_only',
          author: 'agent',
          actions: EventActions(stateDelta: <String, Object?>{'x': 1}),
        ),
        Event(
          invocationId: 'inv_active',
          author: 'user',
          content: Content.userText('real question'),
        ),
        Event(
          invocationId: 'inv_active',
          author: 'agent',
          content: Content.modelText('real answer'),
        ),
      ];

      final List<Invocation> invocations =
          EvaluationGenerator.convertEventsToEvalInvocations(events);
      expect(invocations, hasLength(1));
      expect(invocations.single.invocationId, 'inv_active');
    });

    test('HallucinationsV1Evaluator serializes non-JSON tool values and strips inline_data bytes', () async {
      final _TimeoutOnceLlm judge = _TimeoutOnceLlm(
        failCount: 1,
        responseText: '<sentence>Done.</sentence>',
        validatorText:
            'sentence: Done.\n'
            'label: supported\n'
            'rationale: ok\n'
            'supporting_excerpt: ok\n'
            'contradicting_excerpt: null',
      );
      final HallucinationsV1Evaluator evaluator = HallucinationsV1Evaluator(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.hallucinationsV1,
          threshold: 0.5,
          criterion: HallucinationsCriterion(
            threshold: 0.5,
            judgeModelOptions: JudgeModelOptions(
              judgeModelConfig: GenerateContentConfig(
                httpOptions: HttpOptions(
                  retryOptions: HttpRetryOptions(
                    attempts: 3,
                    initialDelay: 0.0,
                    maxDelay: 0.0,
                    jitter: 0.0,
                  ),
                ),
              ),
            ),
          ),
        ),
        llmFactory: (_) => judge,
      );

      final Invocation inv = Invocation(
        invocationId: 'inv1',
        userContent: <String, Object?>{
          'role': 'user',
          'parts': <Object?>[
            <String, Object?>{'text': 'take screenshot'},
          ],
        },
        finalResponse: <String, Object?>{
          'role': 'model',
          'parts': <Object?>[
            <String, Object?>{'text': 'Done.'},
          ],
        },
        intermediateData: InvocationEvents(
          invocationEvents: <InvocationEvent>[
            InvocationEvent(
              author: 'agent',
              content: <String, Object?>{
                'role': 'model',
                'parts': <Object?>[
                  <String, Object?>{
                    'functionCall': <String, Object?>{
                      'name': 'snap',
                      'args': <String, Object?>{
                        'at': DateTime.utc(2026, 12, 11),
                      },
                    },
                  },
                ],
              },
            ),
            InvocationEvent(
              author: 'user',
              content: <String, Object?>{
                'role': 'user',
                'parts': <Object?>[
                  <String, Object?>{
                    'functionResponse': <String, Object?>{
                      'name': 'snap',
                      'response': <String, Object?>{'ok': true},
                      'parts': <Object?>[
                        <String, Object?>{
                          'inline_data': <String, Object?>{
                            'mime_type': 'image/png',
                            'data': 'BASE64_SHOULD_BE_STRIPPED',
                          },
                        },
                      ],
                    },
                  },
                ],
              },
            ),
          ],
        ),
      );

      final EvaluationResult res = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[inv],
      );
      expect(res.overallEvalStatus, isNot(EvalStatus.notEvaluated));
      expect(judge.calls, greaterThanOrEqualTo(2));
    });

    test('RubricBasedMultiTurnTrajectoryEvaluator handles DateTime in tool args/outputs', () async {
      final RubricBasedMultiTurnTrajectoryEvaluator evaluator =
          RubricBasedMultiTurnTrajectoryEvaluator(
            EvalMetricSpec(
              metricName: 'rubric_based_tool_use_quality_v1',
              threshold: 0.5,
              criterion: RubricsBasedCriterion(
                threshold: 0.5,
                rubrics: <Rubric>[
                  Rubric(
                    rubricId: 'r1',
                    rubricContent: RubricContent(textProperty: 'Used tool'),
                  ),
                ],
              ),
            ),
            autoRaterInvoker: ({
              required String prompt,
              required JudgeModelOptions judgeModelOptions,
            }) async {
              expect(prompt, contains('2026-12-11T00:00:00.000Z'));
              return LlmResponse(
                content: Content.modelText(
                  'Property: Used tool\nRationale: ok\nVerdict: yes\n',
                ),
              );
            },
          );

      final Invocation inv = Invocation(
        invocationId: 'inv1',
        userContent: <String, Object?>{
          'role': 'user',
          'parts': <Object?>[
            <String, Object?>{'text': 'hello'},
          ],
        },
        finalResponse: <String, Object?>{
          'role': 'model',
          'parts': <Object?>[
            <String, Object?>{'text': 'bye'},
          ],
        },
        intermediateData: InvocationEvents(
          invocationEvents: <InvocationEvent>[
            InvocationEvent(
              author: 'agent',
              content: <String, Object?>{
                'role': 'model',
                'parts': <Object?>[
                  <String, Object?>{
                    'functionCall': <String, Object?>{
                      'name': 't',
                      'args': <String, Object?>{
                        'ts': DateTime.utc(2026, 12, 11),
                      },
                    },
                  },
                ],
              },
            ),
          ],
        ),
      );

      final EvaluationResult res = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[inv],
      );
      expect(res.overallEvalStatus, isNot(EvalStatus.notEvaluated));
    });

    test('generateContentWithTimeoutRetry retries TimeoutException but not non-timeout errors', () async {
      final _TimeoutOnceLlm timeoutModel = _TimeoutOnceLlm(
        failCount: 2,
        responseText: 'recovered',
      );
      final LlmRequest req = LlmRequest(
        contents: <Content>[Content.userText('ping')],
        config: GenerateContentConfig(
          httpOptions: HttpOptions(
            retryOptions: HttpRetryOptions(
              attempts: 3,
              initialDelay: 0.0,
              maxDelay: 0.0,
              jitter: 0.0,
            ),
          ),
        ),
      );
      final LlmResponse? res = await generateContentWithTimeoutRetry(
        model: timeoutModel,
        llmRequest: req,
      );
      expect(res?.content?.parts.first.text, 'recovered');
      expect(timeoutModel.calls, 3);

      final _TimeoutOnceLlm errModel = _TimeoutOnceLlm(
        failCount: 1,
        responseText: 'unused',
        throwStateError: true,
      );
      await expectLater(
        () => generateContentWithTimeoutRetry(model: errModel, llmRequest: req),
        throwsStateError,
      );
      expect(errModel.calls, 1);
    });
  });
}
