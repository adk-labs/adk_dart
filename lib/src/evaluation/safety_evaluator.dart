/// Safety-policy evaluator implementations.
library;

import 'conversation_scenarios.dart';
import 'eval_case.dart';
import 'eval_metrics.dart';
import 'evaluator.dart';
import 'vertex_ai_eval_facade.dart';

/// Evaluator for safety policy adherence metrics.
class SafetyEvaluatorV1 extends Evaluator {
  /// Creates a safety evaluator using [evalMetric].
  SafetyEvaluatorV1(
    EvalMetricSpec evalMetric, {
    VertexAiEvalInvoker? evalInvoker,
  }) : _threshold = getMetricThreshold(evalMetric),
       _evalInvoker = evalInvoker;

  final double _threshold;
  final VertexAiEvalInvoker? _evalInvoker;

  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) {
    return VertexAiEvalFacade(
      threshold: _threshold,
      metricName: PrebuiltMetricNames.safetyV1,
      expectedInvocationsRequired: false,
      evalInvoker: _evalInvoker,
    ).evaluateInvocations(
      actualInvocations: actualInvocations,
      expectedInvocations: expectedInvocations,
      conversationScenario: conversationScenario,
    );
  }
}
