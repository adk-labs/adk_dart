/// Internal helpers for judge-model resolution and criterion coercion.
library;

import '../models/base_llm.dart';
import 'eval_metrics.dart';

/// Returns the string model name for a judge model ID or [BaseLlm] instance.
String getJudgeModelName(Object judgeModel) {
  if (judgeModel is BaseLlm) {
    return judgeModel.model;
  }
  if (judgeModel is String) {
    return judgeModel;
  }
  throw ArgumentError.value(
    judgeModel,
    'judgeModel',
    'Expected a String model name or a BaseLlm instance.',
  );
}

/// Returns an isolated copy of [criterion] as [T] while preserving live
/// [BaseLlm] instances inside `judgeModelOptions`.
///
/// Calling `criterion.toJson()` before `fromJson(...)` serializes live
/// [BaseLlm] instances down to their string model names. This helper carries
/// live [JudgeModelOptions] / [BaseLlm] values directly across coercion.
T coerceCriterion<T extends BaseCriterion>(
  BaseCriterion criterion,
  T Function(Map<String, Object?> data, {JudgeModelOptions? judgeModelOptions})
  factory,
) {
  if (criterion is T) {
    return _cloneCriterion(criterion, factory);
  }
  final Map<String, Object?> data = Map<String, Object?>.from(criterion.extra);
  if (criterion.hasExplicitThreshold) {
    data['threshold'] = criterion.threshold;
  }
  if (criterion.includeIntermediateResponsesInFinal) {
    data['include_intermediate_responses_in_final'] = true;
  }
  final JudgeModelOptions? liveOptions = _extractLiveJudgeModelOptions(
    criterion,
  );
  if (liveOptions != null) {
    data.remove('judge_model_options');
    data.remove('judgeModelOptions');
  }
  return factory(data, judgeModelOptions: liveOptions);
}

JudgeModelOptions? _extractLiveJudgeModelOptions(BaseCriterion criterion) {
  if (criterion is LlmAsAJudgeCriterion) {
    return _cloneJudgeModelOptions(criterion.judgeModelOptions);
  }
  if (criterion is RubricsBasedCriterion) {
    return _cloneJudgeModelOptions(criterion.judgeModelOptions);
  }
  if (criterion is HallucinationsCriterion) {
    return _cloneJudgeModelOptions(criterion.judgeModelOptions);
  }
  final Object? raw =
      criterion.extra['judge_model_options'] ??
      criterion.extra['judgeModelOptions'];
  if (raw is JudgeModelOptions) {
    return _cloneJudgeModelOptions(raw);
  }
  if (raw is Map) {
    return JudgeModelOptions.fromJson(
      raw.map<String, Object?>(
        (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
      ),
    );
  }
  return null;
}

JudgeModelOptions _cloneJudgeModelOptions(JudgeModelOptions options) {
  return JudgeModelOptions(
    judgeModel: options.judgeModel,
    judgeModelConfig: options.judgeModelConfig,
    numSamples: options.numSamples,
    parallelismLimit: options.parallelismLimit,
  );
}

T _cloneCriterion<T extends BaseCriterion>(
  T criterion,
  T Function(Map<String, Object?> data, {JudgeModelOptions? judgeModelOptions})
  factory,
) {
  final Map<String, Object?> data = Map<String, Object?>.from(criterion.extra);
  if (criterion.hasExplicitThreshold) {
    data['threshold'] = criterion.threshold;
  }
  if (criterion.includeIntermediateResponsesInFinal) {
    data['include_intermediate_responses_in_final'] = true;
  }
  JudgeModelOptions? liveOptions;
  if (criterion is LlmAsAJudgeCriterion) {
    liveOptions = _cloneJudgeModelOptions(criterion.judgeModelOptions);
    if (criterion is LlmBackedUserSimulatorCriterion) {
      data['stop_signal'] = criterion.stopSignal;
    }
  } else if (criterion is RubricsBasedCriterion) {
    liveOptions = _cloneJudgeModelOptions(criterion.judgeModelOptions);
    data['rubrics'] = criterion.rubrics.map((r) => r.toJson()).toList();
  } else if (criterion is HallucinationsCriterion) {
    liveOptions = _cloneJudgeModelOptions(criterion.judgeModelOptions);
    data['evaluate_intermediate_nl_responses'] =
        criterion.evaluateIntermediateNlResponses;
  }
  return factory(data, judgeModelOptions: liveOptions);
}
