/// Final-response scoring evaluator implementations.
library;

import 'conversation_scenarios.dart';
import 'eval_case.dart';
import 'eval_metrics.dart';
import 'evaluator.dart';
import 'final_response_match_v1.dart';
import 'vertex_ai_eval_facade.dart';

/// Evaluator for final-response matching metrics.
class ResponseEvaluator extends Evaluator {
  /// Creates a response evaluator from threshold values or [evalMetric].
  ResponseEvaluator({
    double? threshold,
    String? metricName,
    EvalMetricSpec? evalMetric,
    VertexAiEvalInvoker? evalInvoker,
  }) : _evalInvoker = evalInvoker {
    if ((threshold != null && evalMetric != null) ||
        (metricName != null && evalMetric != null)) {
      throw ArgumentError(
        'Either evalMetric should be specified or both threshold and metricName should be specified.',
      );
    }

    if (evalMetric != null) {
      _threshold = getMetricThreshold(evalMetric);
      _metricName = evalMetric.metricName;
    } else {
      if (threshold == null) {
        throw ArgumentError('A response evaluation threshold is required.');
      }
      _threshold = threshold;
      _metricName = metricName ?? PrebuiltMetricNames.responseMatchScore;
    }

    if (_metricName != PrebuiltMetricNames.responseEvaluationScore &&
        _metricName != PrebuiltMetricNames.responseMatchScore) {
      throw ArgumentError('`$_metricName` is not supported.');
    }
  }

  late final String _metricName;
  late final double _threshold;
  final VertexAiEvalInvoker? _evalInvoker;

  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    if (_metricName == PrebuiltMetricNames.responseMatchScore) {
      return RougeEvaluator(
        EvalMetricSpec(metricName: _metricName, threshold: _threshold),
      ).evaluateInvocations(
        actualInvocations: actualInvocations,
        expectedInvocations: expectedInvocations,
        conversationScenario: conversationScenario,
      );
    }

    return VertexAiEvalFacade(
      threshold: _threshold,
      metricName: 'coherence',
      expectedInvocationsRequired: true,
      evalInvoker: _evalInvoker,
    ).evaluateInvocations(
      actualInvocations: actualInvocations,
      expectedInvocations: expectedInvocations,
      conversationScenario: conversationScenario,
    );
  }
}
