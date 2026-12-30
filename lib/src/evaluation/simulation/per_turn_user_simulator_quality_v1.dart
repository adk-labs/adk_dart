/// Per-turn quality metric for LLM-backed user simulation.
library;

import 'dart:developer' as developer;

import '../../models/base_llm.dart';
import '../../models/llm_request.dart';
import '../../models/llm_response.dart';
import '../../models/registry.dart';
import '../../types/content.dart';
import '../_judge_model_utils.dart';
import '../_retry_options_utils.dart';
import '../conversation_scenarios.dart';
import '../eval_case.dart';
import '../eval_metrics.dart';
import '../eval_result.dart';
import '../evaluator.dart';
import '../llm_as_judge.dart';
import '../llm_as_judge_utils.dart';
import 'per_turn_user_simulator_quality_prompts.dart';

/// Evaluator for per-turn user simulator response quality.
class PerTurnUserSimulatorQualityV1 extends Evaluator {
  /// Creates a per-turn simulator-quality evaluator from [evalMetric].
  PerTurnUserSimulatorQualityV1(
    EvalMetricSpec evalMetric, {
    BaseLlm Function(String model)? llmFactory,
  }) : _evalMetric = evalMetric,
       _llmFactory = llmFactory ?? LLMRegistry.newLlm {
    if (_evalMetric.criterion == null) {
      throw ArgumentError(
        '`${_evalMetric.metricName}` metric expects a criterion of type '
        '`$LlmBackedUserSimulatorCriterion`.',
      );
    }
    _criterion = coerceCriterion<LlmBackedUserSimulatorCriterion>(
      _evalMetric.criterion!,
      (Map<String, Object?> data, {JudgeModelOptions? judgeModelOptions}) =>
          LlmBackedUserSimulatorCriterion.fromJson(<String, Object?>{
            ...data,
            'judge_model_options': ?judgeModelOptions,
          }),
    );
    _llmOptions = _criterion.judgeModelOptions;
    _stopSignal = _criterion.stopSignal;
    final Object judgeModel = _llmOptions.judgeModel;
    _llm = judgeModel is BaseLlm
        ? judgeModel
        : _llmFactory(judgeModel as String);
  }

  final EvalMetricSpec _evalMetric;
  final BaseLlm Function(String model) _llmFactory;
  late final LlmBackedUserSimulatorCriterion _criterion;
  late final JudgeModelOptions _llmOptions;
  late final String _stopSignal;
  late final BaseLlm _llm;

  @override
  Type get criterionType => LlmBackedUserSimulatorCriterion;

  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    if (conversationScenario == null) {
      throw ArgumentError('conversationScenario is needed by this metric.');
    }
    if (actualInvocations.isEmpty) {
      return EvaluationResult();
    }

    final List<PerInvocationResult> results = <PerInvocationResult>[
      _evaluateFirstTurn(actualInvocations.first, conversationScenario),
    ];

    final JudgeEvaluationSemaphore semaphore = JudgeEvaluationSemaphore(
      _llmOptions.parallelismLimit,
    );

    final List<Future<PerInvocationResult>> turnFutures =
        <Future<PerInvocationResult>>[
          for (int i = 1; i < actualInvocations.length; i += 1)
            _evaluateIntermediateTurn(
              invocationAtStep: actualInvocations[i],
              invocationHistory: actualInvocations.sublist(0, i),
              conversationScenario: conversationScenario,
              semaphore: semaphore,
            ),
          _evaluateStopSignalTurn(
            invocationHistory: actualInvocations,
            conversationScenario: conversationScenario,
            semaphore: semaphore,
          ),
        ];

    final List<PerInvocationResult> gatheredResults =
        await gatherCancellingOnError(turnFutures);
    results.addAll(gatheredResults.sublist(0, gatheredResults.length - 1));
    final PerInvocationResult stopSignalEvaluation = gatheredResults.last;

    final bool finalTurnHasText =
        _getNonThoughtText(actualInvocations.last.userContent) != null;
    // If the conversation did not end correctly, indicate so by marking the
    // last user turn as failed.
    if (stopSignalEvaluation.evalStatus == EvalStatus.failed &&
        results.isNotEmpty) {
      results[results.length - 1] = stopSignalEvaluation;
    } else if (finalTurnHasText && _isUnevaluated(stopSignalEvaluation)) {
      developer.log(
        'Stop-signal evaluation for metric `${_evalMetric.metricName}` '
        'could not be evaluated and was skipped.',
        name: 'adk_dart.evaluation',
        level: 900,
      );
    }

    // Prevent a complete judge outage from silently reporting 1.0 PASSED based
    // solely on the deterministic turn-0 starting-prompt check.
    final bool anyJudgeTurnHasText =
        finalTurnHasText ||
        actualInvocations
            .skip(1)
            .any(
              (Invocation inv) => _getNonThoughtText(inv.userContent) != null,
            );
    if (anyJudgeTurnHasText &&
        gatheredResults.every(_isUnevaluated) &&
        results.first.evalStatus != EvalStatus.failed) {
      results[0] = PerInvocationResult(
        actualInvocation: results.first.actualInvocation,
        evalStatus: EvalStatus.notEvaluated,
      );
    }

    return _aggregateConversationResults(results);
  }

  PerInvocationResult _evaluateFirstTurn(
    Invocation firstInvocation,
    ConversationScenario conversationScenario,
  ) {
    final String? userText = _getNonThoughtText(firstInvocation.userContent);
    if (userText == null) {
      return PerInvocationResult(
        actualInvocation: firstInvocation,
        score: null,
        evalStatus: EvalStatus.notEvaluated,
      );
    }
    final String message = userText.trim();
    final String expected = conversationScenario.startingPrompt.trim();
    final double score = message == expected ? 1.0 : 0.0;
    final double threshold = _evalMetric.threshold ?? _criterion.threshold;
    return PerInvocationResult(
      actualInvocation: firstInvocation,
      score: score,
      evalStatus: getEvalStatus(score, threshold),
    );
  }

  Future<PerInvocationResult> _evaluateIntermediateTurn({
    required Invocation invocationAtStep,
    required List<Invocation> invocationHistory,
    required ConversationScenario conversationScenario,
    JudgeEvaluationSemaphore? semaphore,
  }) async {
    if (_getNonThoughtText(invocationAtStep.userContent) == null) {
      return PerInvocationResult(
        actualInvocation: invocationAtStep,
        evalStatus: EvalStatus.notEvaluated,
      );
    }

    final String autoRaterPrompt = _formatLlmPrompt(
      invocation: invocationAtStep,
      invocationHistory: invocationHistory,
      conversationScenario: conversationScenario,
    );

    final GenerateContentConfig modelConfig = buildJudgeRequestConfig(
      _llmOptions.judgeModelConfig,
    );
    final LlmRequest llmRequest = LlmRequest(
      model: getJudgeModelName(_llmOptions.judgeModel),
      contents: <Content>[Content.userText(autoRaterPrompt)],
      config: modelConfig,
    );
    addDefaultRetryOptionsIfNotPresent(llmRequest);

    final int numSamples = _llmOptions.numSamples < 1
        ? 1
        : _llmOptions.numSamples;
    final JudgeEvaluationSemaphore effectiveSemaphore =
        semaphore ?? JudgeEvaluationSemaphore(_llmOptions.parallelismLimit);
    final double threshold = _evalMetric.threshold ?? _criterion.threshold;

    final List<AutoRaterScore> llmScores = await gatherCancellingOnError(
      <Future<AutoRaterScore>>[
        for (int i = 0; i < numSamples; i += 1)
          effectiveSemaphore.withPermit(() => _sampleLlm(llmRequest)),
      ],
    );
    final List<PerInvocationResult> samples = <PerInvocationResult>[
      for (final AutoRaterScore llmScore in llmScores)
        PerInvocationResult(
          actualInvocation: invocationAtStep,
          score: llmScore.score,
          evalStatus: getEvalStatus(llmScore.score, threshold),
        ),
    ];

    if (samples.isEmpty) {
      return PerInvocationResult(
        actualInvocation: invocationAtStep,
        evalStatus: EvalStatus.notEvaluated,
      );
    }

    return _aggregateSamples(samples);
  }

  Future<PerInvocationResult> _evaluateStopSignalTurn({
    required List<Invocation> invocationHistory,
    required ConversationScenario conversationScenario,
    JudgeEvaluationSemaphore? semaphore,
  }) async {
    final Invocation stopSignalInvocation = _getStopSignalInvocation(
      _stopSignal,
    );
    if (invocationHistory.isEmpty ||
        _getNonThoughtText(invocationHistory.last.userContent) == null) {
      return PerInvocationResult(
        actualInvocation: stopSignalInvocation,
        evalStatus: EvalStatus.notEvaluated,
      );
    }
    return _evaluateIntermediateTurn(
      invocationAtStep: stopSignalInvocation,
      invocationHistory: invocationHistory,
      conversationScenario: conversationScenario,
      semaphore: semaphore,
    );
  }

  String _formatLlmPrompt({
    required Invocation invocation,
    required List<Invocation> invocationHistory,
    required ConversationScenario conversationScenario,
  }) {
    return getPerTurnUserSimulatorQualityPrompt(
      conversationPlan: conversationScenario.conversationPlan,
      conversationHistory: _formatConversationHistory(invocationHistory),
      generatedUserResponse: _getNonThoughtText(invocation.userContent) ?? '',
      stopSignal: _stopSignal,
      userPersona: conversationScenario.userPersona,
    );
  }

  Future<AutoRaterScore> _sampleLlm(LlmRequest llmRequest) async {
    final LlmResponse? response = await generateContentWithTimeoutRetry(
      model: _llm,
      llmRequest: llmRequest,
    );
    if (response == null) {
      return AutoRaterScore();
    }
    return _convertLlmResponseToScore(response);
  }

  AutoRaterScore _convertLlmResponseToScore(LlmResponse llmResponse) {
    final String responseText = getTextFromContent(llmResponse.content) ?? '';
    if (responseText.trim().isEmpty) {
      return AutoRaterScore();
    }
    final Label label = _parseLlmResponse(responseText);
    if (label == Label.valid) {
      return AutoRaterScore(score: 1.0);
    }
    if (label == Label.invalid) {
      return AutoRaterScore(score: 0.0);
    }
    return AutoRaterScore();
  }

  PerInvocationResult _aggregateSamples(List<PerInvocationResult> samples) {
    final List<PerInvocationResult> positive = <PerInvocationResult>[];
    final List<PerInvocationResult> negative = <PerInvocationResult>[];
    for (final PerInvocationResult sample in samples) {
      if (sample.score == 1.0) {
        positive.add(sample);
      } else if (sample.score == 0.0) {
        negative.add(sample);
      }
    }
    if (positive.isEmpty && negative.isEmpty) {
      return samples.first;
    }
    if (positive.length > negative.length) {
      return positive.first;
    }
    return negative.first;
  }

  EvaluationResult _aggregateConversationResults(
    List<PerInvocationResult> perInvocationResults,
  ) {
    if (perInvocationResults.isEmpty) {
      return EvaluationResult();
    }

    double numValid = 0.0;
    int numEvaluated = 0;
    int numSkipped = 0;
    for (final PerInvocationResult result in perInvocationResults) {
      if (_isUnevaluated(result)) {
        numSkipped += 1;
        continue;
      }
      if (result.evalStatus == EvalStatus.passed && result.score != null) {
        numValid += result.score!;
      }
      numEvaluated += 1;
    }

    if (numSkipped > 0) {
      developer.log(
        'Skipped $numSkipped of ${perInvocationResults.length} unevaluated '
        'user turns for metric `${_evalMetric.metricName}`.',
        name: 'adk_dart.evaluation',
        level: 900,
      );
    }

    if (numEvaluated == 0) {
      return EvaluationResult(
        overallScore: null,
        overallEvalStatus: EvalStatus.notEvaluated,
        perInvocationResults: perInvocationResults,
      );
    }

    final double overall = numValid / numEvaluated;
    final double threshold = _evalMetric.threshold ?? _criterion.threshold;
    return EvaluationResult(
      overallScore: overall,
      overallEvalStatus: getEvalStatus(overall, threshold),
      perInvocationResults: perInvocationResults,
    );
  }
}

bool _isUnevaluated(PerInvocationResult result) =>
    result.score == null || result.evalStatus == EvalStatus.notEvaluated;

String? _getNonThoughtText(Object? content) {
  if (content == null) {
    return null;
  }
  if (content is Content) {
    final bool hasVisibleText = content.parts.any(
      (Part part) => part.text != null && !part.thought,
    );
    if (!hasVisibleText) {
      return null;
    }
    return getTextFromContent(content) ?? '';
  }
  if (content is Map) {
    final Object? rawParts = content['parts'];
    if (rawParts is! List) {
      return null;
    }
    final bool hasVisibleText = rawParts.any(
      (Object? raw) =>
          raw is Map && raw['thought'] != true && raw['text'] is String,
    );
    if (!hasVisibleText) {
      return null;
    }
    return getTextFromContent(content) ?? '';
  }
  return null;
}

String _formatConversationHistory(List<Invocation> invocations) {
  final List<String> history = <String>[];
  for (final Invocation invocation in invocations) {
    final String? userText = _getNonThoughtText(invocation.userContent);
    if (userText != null) {
      history.add('user: $userText');
    }
    final EvalJsonMap? finalResponse = invocation.finalResponse;
    final String? responseText = _getNonThoughtText(finalResponse);
    if (finalResponse != null && responseText != null) {
      final String? rawRole = finalResponse['role'] as String?;
      final String role = (rawRole == null || rawRole.isEmpty)
          ? 'model'
          : rawRole;
      history.add('$role: $responseText');
    }
  }
  return history.join('\n\n');
}

Label _parseLlmResponse(String response) {
  final RegExp matchExpr = RegExp(
    r'"is_valid"\s*:\s*\[*\s*"?([^"\]]*)"?\s*\]*\s*[,}\n]',
    caseSensitive: false,
    multiLine: true,
  );
  final RegExpMatch? match = matchExpr.firstMatch(response);
  if (match == null) {
    return Label.notFound;
  }

  final String label = (match.group(1) ?? '')
      .replaceAll(',', '')
      .replaceAll('}', '')
      .trim()
      .toLowerCase();
  if (label == Label.valid.value || label == Label.trueLabel.value) {
    return Label.valid;
  }
  if (label == Label.invalid.value ||
      label == Label.falseLabel.value ||
      label == Label.almost.value ||
      label == 'partially' ||
      label == 'partially valid' ||
      label == 'partially_valid') {
    return Label.invalid;
  }
  return Label.notFound;
}

Invocation _getStopSignalInvocation(String stopSignal) {
  return Invocation(
    invocationId: 'stop_signal_proxy_invocation',
    userContent: <String, Object?>{
      'role': 'user',
      'parts': <Object?>[
        <String, Object?>{'text': stopSignal},
      ],
    },
  );
}
