import 'package:adk/src/cli/cli_eval.dart';
import 'package:adk_dart/adk_dart.dart' show EvalCaseResult, EvalStatus;
import 'package:adk_dart/src/evaluation/eval_metrics.dart'
    show EvalMetricResultSpec, PrebuiltMetricNames;
import 'package:test/test.dart';

void main() {
  test('formatSummaryMetricLine formats time_to_first_response_token_v1 in seconds', () {
    final EvalMetricResultSpec metric = EvalMetricResultSpec(
      metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
      score: 0.423,
      evalStatus: EvalStatus.informational,
    );
    final List<EvalCaseResult> runs = <EvalCaseResult>[
      EvalCaseResult(
        evalSetId: 'set1',
        evalId: 'case1',
        finalEvalStatus: EvalStatus.passed,
        overallEvalMetricResults: <EvalMetricResultSpec>[
          EvalMetricResultSpec(
            metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
            score: 0.35,
            evalStatus: EvalStatus.informational,
          ),
        ],
      ),
      EvalCaseResult(
        evalSetId: 'set1',
        evalId: 'case1',
        finalEvalStatus: EvalStatus.passed,
        overallEvalMetricResults: <EvalMetricResultSpec>[
          EvalMetricResultSpec(
            metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
            score: 0.496,
            evalStatus: EvalStatus.informational,
          ),
        ],
      ),
    ];

    final String line = formatSummaryMetricLine(metric, runs);
    expect(
      line,
      '    time_to_first_response_token_v1: 0.42s (runs: [0.35s, 0.50s])',
    );
  });
}
