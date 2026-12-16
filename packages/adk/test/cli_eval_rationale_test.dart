import 'package:adk/src/cli/cli_eval.dart';
import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  test(
    'prettyPrintEvalResult prints rationale for overall and per-invocation metrics',
    () {
      final EvalCaseResult caseResult = EvalCaseResult(
        evalSetId: 'set-1',
        evalCaseId: 'case-1',
        finalEvalStatus: EvalStatus.passed,
        overallEvalMetricResults: <EvalMetricResultSpec>[
          EvalMetricResultSpec(
            metricName: 'final_response_match_v2',
            threshold: 0.5,
            score: 1.0,
            evalStatus: EvalStatus.passed,
            details: EvalMetricResultDetails(
              rationale: 'Overall judge reasoning.',
            ),
          ),
        ],
        evalMetricResultPerInvocation: <EvalMetricResultPerInvocation>[
          EvalMetricResultPerInvocation(
            actualInvocation: Invocation(
              userContent: <String, Object?>{
                'parts': <Map<String, Object?>>[
                  <String, Object?>{'text': 'hi'},
                ],
              },
              finalResponse: <String, Object?>{
                'parts': <Map<String, Object?>>[
                  <String, Object?>{'text': 'hello'},
                ],
              },
            ),
            evalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: 'final_response_match_v2',
                threshold: 0.5,
                score: 1.0,
                evalStatus: EvalStatus.passed,
                details: EvalMetricResultDetails(
                  rationale: 'Turn 0 judge reasoning.',
                ),
              ),
            ],
          ),
        ],
      );

      final String printed = prettyPrintEvalResult(caseResult);
      expect(printed, contains('Overall judge reasoning.'));
      expect(printed, contains('Turn 0 judge reasoning.'));
    },
  );
}
