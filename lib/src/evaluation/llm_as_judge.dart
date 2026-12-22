/// Shared judge-model evaluation workflow and scoring helpers.
library;

import '../models/base_llm.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../models/registry.dart';
import '../types/content.dart';
import '_judge_model_utils.dart';
import '_retry_options_utils.dart';
import 'conversation_scenarios.dart';
import 'eval_case.dart';
import 'eval_metrics.dart';
import 'eval_result.dart';
import 'eval_rubrics.dart';
import 'evaluator.dart';
import 'llm_as_judge_utils.dart';

/// Function signature used to invoke the auto-rater model.
typedef AutoRaterInvoker =
    Future<LlmResponse> Function({
      required String prompt,
      required JudgeModelOptions judgeModelOptions,
    });

/// Parsed scoring output from one auto-rater response.
class AutoRaterScore {
  /// Creates an auto-rater score payload.
  AutoRaterScore({this.score, this.rationale, this.rubricScores});

  /// Scalar score assigned by the auto-rater.
  final double? score;

  /// Judge's explanation behind the score, if parsed.
  final String? rationale;

  /// Optional rubric-level scores from the auto-rater response.
  final List<RubricScore>? rubricScores;
}

/// Base evaluator that delegates scoring to a judge LLM.
abstract class LlmAsJudge<C extends BaseCriterion> extends Evaluator {
  /// Creates a judge-based evaluator from [evalMetric].
  LlmAsJudge({
    required EvalMetricSpec evalMetric,
    required this.expectedInvocationsRequired,
    C Function(BaseCriterion)? parseCriterion,
    AutoRaterInvoker? autoRaterInvoker,
  }) : _autoRaterInvoker = autoRaterInvoker,
       _evalMetric = evalMetric {
    if (evalMetric.criterion == null) {
      throw ArgumentError(
        '`${evalMetric.metricName}` metric requires criterion for judge-based evaluation.',
      );
    }
    final BaseCriterion rawCriterion = evalMetric.criterion!;
    _criterion = parseCriterion != null
        ? parseCriterion(rawCriterion)
        : rawCriterion as C;
    _judgeModelOptions = _extractJudgeOptions(_criterion);
    _judgeModel = _setupAutoRater();
  }

  /// Whether this evaluator requires expected invocations.
  final bool expectedInvocationsRequired;
  final AutoRaterInvoker? _autoRaterInvoker;
  final EvalMetricSpec _evalMetric;

  late final C _criterion;
  late final JudgeModelOptions _judgeModelOptions;
  late final BaseLlm _judgeModel;

  /// Criterion used to interpret judge scores.
  C get criterion => _criterion;

  /// Judge model settings used for auto-rater requests.
  JudgeModelOptions get judgeModelOptions => _judgeModelOptions;

  Future<LlmResponse> _invokeAutoRater(String prompt) async {
    final AutoRaterInvoker? invoker = _autoRaterInvoker;
    if (invoker != null) {
      return invoker(prompt: prompt, judgeModelOptions: _judgeModelOptions);
    }

    final GenerateContentConfig config = buildJudgeRequestConfig(
      _judgeModelOptions.judgeModelConfig,
    );
    final LlmRequest llmRequest = LlmRequest(
      model: getJudgeModelName(_judgeModelOptions.judgeModel),
      contents: <Content>[Content.userText(prompt)],
      config: config,
    );
    addDefaultRetryOptionsIfNotPresent(llmRequest);

    final LlmResponse? response = await generateContentWithTimeoutRetry(
      model: _judgeModel,
      llmRequest: llmRequest,
    );
    if (response != null) {
      return response;
    }

    throw StateError(
      'LLM evaluation failed: no response received from judge model',
    );
  }

  BaseLlm _setupAutoRater() {
    final Object judgeModel = _judgeModelOptions.judgeModel;
    if (judgeModel is BaseLlm) {
      return judgeModel;
    }
    return LLMRegistry.newLlm(judgeModel as String);
  }

  /// Formats the prompt sent to the auto-rater model.
  String formatAutoRaterPrompt(
    Invocation actualInvocation,
    Invocation? expectedInvocation,
  );

  /// Converts one auto-rater response into score data.
  AutoRaterScore convertAutoRaterResponseToScore(LlmResponse autoRaterResponse);

  /// Converts one auto-rater response into score data for a specific invocation.
  ///
  /// [evaluateInvocations] formats the prompts of all invocations before any
  /// judge response arrives. Subclasses that maintain per-invocation state while
  /// formatting a prompt can override this method to restore that state before
  /// the response is parsed.
  AutoRaterScore convertAutoRaterResponseToScoreForInvocation(
    LlmResponse autoRaterResponse, {
    required Invocation actual,
    required Invocation? expected,
  }) {
    return convertAutoRaterResponseToScore(autoRaterResponse);
  }

  /// Aggregates repeated samples for a single invocation.
  PerInvocationResult aggregatePerInvocationSamples(
    List<PerInvocationResult> perInvocationSamples,
  );

  /// Aggregates invocation-level scores into a final evaluation result.
  EvaluationResult aggregateInvocationResults(
    List<PerInvocationResult> perInvocationResults,
  );

  /// Evaluates actual invocations by prompting a judge model per invocation.
  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    if (conversationScenario != null) {
      // Per-invocation judge metrics currently ignore conversation scenarios.
    }
    if (expectedInvocationsRequired && expectedInvocations == null) {
      throw ArgumentError('expectedInvocations is needed by this metric.');
    }
    validateInvocationLengths(actualInvocations, expectedInvocations);

    final List<Invocation?> expected = expectedInvocations == null
        ? List<Invocation?>.filled(actualInvocations.length, null)
        : expectedInvocations.cast<Invocation?>();

    final int count = actualInvocations.length < expected.length
        ? actualInvocations.length
        : expected.length;
    if (count == 0) {
      return EvaluationResult();
    }

    final JudgeEvaluationSemaphore semaphore = JudgeEvaluationSemaphore(
      _judgeModelOptions.parallelismLimit,
    );
    final List<Future<(PerInvocationResult?, Object?)>> sampleTasks =
        <Future<(PerInvocationResult?, Object?)>>[];
    final List<int> invocationIndices = <int>[];

    for (int i = 0; i < count; i += 1) {
      final Invocation actual = actualInvocations[i];
      final Invocation? expectedInvocation = expected[i];
      final String prompt = formatAutoRaterPrompt(actual, expectedInvocation);
      final int numSamples = _judgeModelOptions.numSamples < 1
          ? 1
          : _judgeModelOptions.numSamples;

      for (int sampleIndex = 0; sampleIndex < numSamples; sampleIndex += 1) {
        invocationIndices.add(i);
        sampleTasks.add(
          semaphore.withPermit(() async {
            try {
              final LlmResponse autoRaterResponse = await _invokeAutoRater(
                prompt,
              );
              final AutoRaterScore score =
                  convertAutoRaterResponseToScoreForInvocation(
                    autoRaterResponse,
                    actual: actual,
                    expected: expectedInvocation,
                  );
              return (
                PerInvocationResult(
                  actualInvocation: actual,
                  expectedInvocation: expectedInvocation,
                  score: score.score,
                  evalStatus: getEvalStatus(
                    score.score,
                    _evalMetric.threshold ?? _criterion.threshold,
                  ),
                  rationale: score.rationale,
                  rubricScores: score.rubricScores,
                ),
                null,
              );
            } catch (error) {
              return (null, error);
            }
          }),
        );
      }
    }

    final List<(PerInvocationResult?, Object?)> allSamples =
        await Future.wait(sampleTasks);
    final Map<int, List<PerInvocationResult>> samplesByInvocation =
        <int, List<PerInvocationResult>>{};
    final Set<int> failedInvocations = <int>{};
    for (int idx = 0; idx < allSamples.length; idx += 1) {
      final int invIdx = invocationIndices[idx];
      final (PerInvocationResult? sample, Object? error) = allSamples[idx];
      if (error != null || sample == null) {
        failedInvocations.add(invIdx);
      } else {
        samplesByInvocation
            .putIfAbsent(invIdx, () => <PerInvocationResult>[])
            .add(sample);
      }
    }

    final List<PerInvocationResult> perInvocationResults =
        <PerInvocationResult>[];
    for (int i = 0; i < count; i += 1) {
      if (failedInvocations.contains(i)) {
        perInvocationResults.add(
          PerInvocationResult(
            actualInvocation: actualInvocations[i],
            expectedInvocation: expected[i],
            score: null,
            evalStatus: EvalStatus.notEvaluated,
          ),
        );
        continue;
      }
      final List<PerInvocationResult>? samples = samplesByInvocation[i];
      if (samples != null && samples.isNotEmpty) {
        perInvocationResults.add(aggregatePerInvocationSamples(samples));
      }
    }

    if (perInvocationResults.isEmpty) {
      return EvaluationResult();
    }
    return aggregateInvocationResults(perInvocationResults);
  }
}

JudgeModelOptions _extractJudgeOptions(BaseCriterion criterion) {
  if (criterion is LlmAsAJudgeCriterion) {
    return criterion.judgeModelOptions;
  }
  if (criterion is RubricsBasedCriterion) {
    return criterion.judgeModelOptions;
  }
  if (criterion is HallucinationsCriterion) {
    return criterion.judgeModelOptions;
  }
  if (criterion is LlmBackedUserSimulatorCriterion) {
    return criterion.judgeModelOptions;
  }
  final Object? rawOptions =
      criterion.extra['judge_model_options'] ??
      criterion.extra['judgeModelOptions'];
  if (rawOptions is JudgeModelOptions) {
    return rawOptions;
  }
  if (rawOptions is Map) {
    return JudgeModelOptions.fromJson(
      rawOptions.map(
        (Object? key, Object? value) => MapEntry<String, Object?>('$key', value),
      ),
    );
  }
  return JudgeModelOptions();
}
