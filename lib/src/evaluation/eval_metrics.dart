/// Metric specifications and canonical metric identifiers.
library;

import '../models/base_llm.dart';
import '../tools/tool_args_matcher/tool_args_matcher.dart';
import 'common.dart';
import 'eval_case.dart';
import 'eval_result.dart';
import 'eval_rubrics.dart';

/// Minimum passing score threshold for a metric.
typedef Threshold = double;

/// Canonical names for built-in evaluation metrics.
class PrebuiltMetricNames {
  /// Average score for tool trajectory quality.
  static const String toolTrajectoryAvgScore = 'tool_trajectory_avg_score';

  /// Configurable tool parameter match score.
  static const String toolParameterMatch = 'tool_parameter_match';

  /// Alias for [toolParameterMatch].
  static const String toolParameterMatchV1 = 'tool_parameter_match';

  /// LLM-judge score for response quality.
  static const String responseEvaluationScore = 'response_evaluation_score';

  /// Deterministic response matching score.
  static const String responseMatchScore = 'response_match_score';

  /// Safety evaluation metric version 1.
  static const String safetyV1 = 'safety_v1';

  /// Final response matching metric version 2.
  static const String finalResponseMatchV2 = 'final_response_match_v2';

  /// Rubric-based final response quality metric version 1.
  static const String rubricBasedFinalResponseQualityV1 =
      'rubric_based_final_response_quality_v1';

  /// Hallucination detection metric version 1.
  static const String hallucinationsV1 = 'hallucinations_v1';

  /// Rubric-based tool usage quality metric version 1.
  static const String rubricBasedToolUseQualityV1 =
      'rubric_based_tool_use_quality_v1';

  /// Rubric-based multi-turn trajectory quality metric version 1.
  static const String rubricBasedMultiTurnTrajectoryQualityV1 =
      'rubric_based_multi_turn_trajectory_quality_v1';

  /// Per-turn user simulator quality metric version 1.
  static const String perTurnUserSimulatorQualityV1 =
      'per_turn_user_simulator_quality_v1';

  /// Multi-turn task success metric version 1.
  static const String multiTurnTaskSuccessV1 = 'multi_turn_task_success_v1';

  /// Multi-turn trajectory quality metric version 1.
  static const String multiTurnTrajectoryQualityV1 =
      'multi_turn_trajectory_quality_v1';

  /// Multi-turn tool use quality metric version 1.
  static const String multiTurnToolUseQualityV1 =
      'multi_turn_tool_use_quality_v1';

  /// Tool call count efficiency metric version 1.
  static const String toolCallCountV1 = 'tool_call_count_v1';

  /// Inference call count efficiency metric version 1.
  static const String inferenceCallCountV1 = 'inference_call_count_v1';

  /// Invocation duration efficiency metric version 1.
  static const String invocationDurationV1 = 'invocation_duration_v1';

  /// Token usage efficiency metric version 1.
  static const String tokenUsageV1 = 'token_usage_v1';

  /// Time to first visible response token efficiency metric version 1.
  static const String timeToFirstResponseTokenV1 =
      'time_to_first_response_token_v1';
}

/// Enum wrapper for built-in metric identifiers.
enum PrebuiltMetrics {
  /// Average score for tool trajectory quality.
  toolTrajectoryAvgScore(PrebuiltMetricNames.toolTrajectoryAvgScore),

  /// Configurable tool parameter match score.
  toolParameterMatch(PrebuiltMetricNames.toolParameterMatch),

  /// LLM-judge score for response quality.
  responseEvaluationScore(PrebuiltMetricNames.responseEvaluationScore),

  /// Deterministic response matching score.
  responseMatchScore(PrebuiltMetricNames.responseMatchScore),

  /// Safety evaluation metric version 1.
  safetyV1(PrebuiltMetricNames.safetyV1),

  /// Final response matching metric version 2.
  finalResponseMatchV2(PrebuiltMetricNames.finalResponseMatchV2),

  /// Rubric-based final response quality metric version 1.
  rubricBasedFinalResponseQualityV1(
    PrebuiltMetricNames.rubricBasedFinalResponseQualityV1,
  ),

  /// Hallucination detection metric version 1.
  hallucinationsV1(PrebuiltMetricNames.hallucinationsV1),

  /// Rubric-based tool usage quality metric version 1.
  rubricBasedToolUseQualityV1(PrebuiltMetricNames.rubricBasedToolUseQualityV1),

  /// Rubric-based multi-turn trajectory quality metric version 1.
  rubricBasedMultiTurnTrajectoryQualityV1(
    PrebuiltMetricNames.rubricBasedMultiTurnTrajectoryQualityV1,
  ),

  /// Per-turn user simulator quality metric version 1.
  perTurnUserSimulatorQualityV1(
    PrebuiltMetricNames.perTurnUserSimulatorQualityV1,
  ),

  /// Multi-turn task success metric version 1.
  multiTurnTaskSuccessV1(PrebuiltMetricNames.multiTurnTaskSuccessV1),

  /// Multi-turn trajectory quality metric version 1.
  multiTurnTrajectoryQualityV1(
    PrebuiltMetricNames.multiTurnTrajectoryQualityV1,
  ),

  /// Multi-turn tool use quality metric version 1.
  multiTurnToolUseQualityV1(PrebuiltMetricNames.multiTurnToolUseQualityV1),

  /// Tool call count efficiency metric version 1.
  toolCallCountV1(PrebuiltMetricNames.toolCallCountV1),

  /// Inference call count efficiency metric version 1.
  inferenceCallCountV1(PrebuiltMetricNames.inferenceCallCountV1),

  /// Invocation duration efficiency metric version 1.
  invocationDurationV1(PrebuiltMetricNames.invocationDurationV1),

  /// Token usage efficiency metric version 1.
  tokenUsageV1(PrebuiltMetricNames.tokenUsageV1),

  /// Time to first visible response token efficiency metric version 1.
  timeToFirstResponseTokenV1(PrebuiltMetricNames.timeToFirstResponseTokenV1);

  /// Creates a built-in metric enum value.
  const PrebuiltMetrics(this.value);

  /// Wire value used in serialized configurations.
  final String value;
}

/// Options for judge-model-based metric evaluation.
class JudgeModelOptions {
  /// Creates judge model options.
  ///
  /// [judgeModel] may be either a model name [String] or a pre-configured
  /// [BaseLlm] instance.
  JudgeModelOptions({
    this.judgeModel = 'gemini-2.5-flash',
    this.judgeModelConfig,
    this.numSamples = 5,
    this.parallelismLimit = 1,
  }) {
    if (judgeModel is! String && judgeModel is! BaseLlm) {
      throw ArgumentError.value(
        judgeModel,
        'judgeModel',
        'Expected a String model name or a BaseLlm instance.',
      );
    }
    if (numSamples < 1) {
      throw ArgumentError.value(
        numSamples,
        'numSamples',
        'Must be greater than or equal to 1',
      );
    }
    if (parallelismLimit < 1) {
      throw ArgumentError.value(
        parallelismLimit,
        'parallelismLimit',
        'Must be greater than or equal to 1',
      );
    }
  }

  /// Judge model identifier ([String]) or pre-configured [BaseLlm] instance.
  final Object judgeModel;

  /// Optional model configuration payload.
  final Object? judgeModelConfig;

  /// Number of samples used when scoring.
  final int numSamples;

  /// Maximum number of parallel LLM evaluation calls to execute.
  final int parallelismLimit;

  /// Creates options from JSON or a live map holding a [BaseLlm] instance.
  factory JudgeModelOptions.fromJson(Map<String, Object?> json) {
    final Object rawModel =
        json['judgeModel'] ?? json['judge_model'] ?? 'gemini-2.5-flash';
    if (rawModel is! String && rawModel is! BaseLlm) {
      throw ArgumentError.value(
        rawModel,
        'judgeModel',
        'Expected a String model name or a BaseLlm instance.',
      );
    }
    return JudgeModelOptions(
      judgeModel: rawModel,
      judgeModelConfig: json['judgeModelConfig'] ?? json['judge_model_config'],
      numSamples: (json['numSamples'] ?? json['num_samples'] ?? 5) as int,
      parallelismLimit:
          (json['parallelismLimit'] ?? json['parallelism_limit'] ?? 1) as int,
    );
  }

  /// Converts these options to JSON, serializing [BaseLlm] to its model name.
  Map<String, Object?> toJson() {
    final Object serializedModel = judgeModel is BaseLlm
        ? (judgeModel as BaseLlm).model
        : judgeModel;
    return <String, Object?>{
      'judge_model': serializedModel,
      if (judgeModelConfig != null) 'judge_model_config': judgeModelConfig,
      'num_samples': numSamples,
      'parallelism_limit': parallelismLimit,
    };
  }
}

const List<String> _judgeModelOptionsKeys = <String>[
  'judge_model_options',
  'judgeModelOptions',
];
const List<String> _judgeModelKeys = <String>['judge_model', 'judgeModel'];

bool _rawOptionsContainsBaseLlm(Object? value) {
  if (value is! Map) {
    return false;
  }
  for (final String key in _judgeModelKeys) {
    if (value[key] is BaseLlm) {
      return true;
    }
  }
  return false;
}

Map<Object?, Object?> _redactRawOptionsMap(Map<Object?, Object?> value) {
  final Map<Object?, Object?> out = <Object?, Object?>{};
  value.forEach((Object? k, Object? v) {
    if (_judgeModelKeys.contains(k) && v is BaseLlm) {
      out[k] = v.model;
    } else {
      out[k] = v;
    }
  });
  return out;
}

/// Base criterion definition for evaluation thresholds and metadata.
class BaseCriterion {
  /// Creates a base criterion.
  BaseCriterion({
    required this.threshold,
    Map<String, Object?>? extra,
    this.hasExplicitThreshold = true,
    this.includeIntermediateResponsesInFinal = false,
  }) : extra = extra ?? <String, Object?>{} {
    // Upgrade raw judge_model_options maps carrying a live BaseLlm into
    // JudgeModelOptions so serialization redacts client/auth state.
    for (final String key in _judgeModelOptionsKeys) {
      final Object? raw = this.extra[key];
      if (raw is Map && _rawOptionsContainsBaseLlm(raw)) {
        this.extra[key] = JudgeModelOptions.fromJson(
          raw.map<String, Object?>(
            (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
          ),
        );
      }
    }
  }

  /// Minimum passing score.
  final double threshold;

  /// Whether [threshold] was explicitly provided rather than defaulted.
  final bool hasExplicitThreshold;

  /// Whether intermediate responses are included in final response text.
  final bool includeIntermediateResponsesInFinal;

  /// Additional criterion metadata.
  final Map<String, Object?> extra;

  /// Creates a criterion from JSON or a numeric threshold.
  factory BaseCriterion.fromJson(Object? value) {
    if (value is num) {
      return BaseCriterion(
        threshold: value.toDouble(),
        hasExplicitThreshold: true,
      );
    }
    final Map<String, Object?> map = asEvalJson(value);
    final bool hasThreshold =
        map.containsKey('threshold') && map['threshold'] != null;
    final bool includeIntermediate =
        (map['includeIntermediateResponsesInFinal'] ??
                map['include_intermediate_responses_in_final'])
            as bool? ??
        false;
    map.remove('threshold');
    map.remove('includeIntermediateResponsesInFinal');
    map.remove('include_intermediate_responses_in_final');
    return BaseCriterion(
      threshold: asDoubleOr(value is Map ? value['threshold'] : null),
      extra: map,
      hasExplicitThreshold: hasThreshold,
      includeIntermediateResponsesInFinal: includeIntermediate,
    );
  }

  /// Converts this criterion to JSON.
  Map<String, Object?> toJson() {
    final Map<String, Object?> out = <String, Object?>{
      if (hasExplicitThreshold) 'threshold': threshold,
      if (includeIntermediateResponsesInFinal)
        'include_intermediate_responses_in_final': true,
    };
    extra.forEach((String k, Object? v) {
      if (_judgeModelOptionsKeys.contains(k)) {
        if (v is JudgeModelOptions) {
          out[k] = v.toJson();
          return;
        }
        if (v is Map && _rawOptionsContainsBaseLlm(v)) {
          out[k] = _redactRawOptionsMap(v);
          return;
        }
      }
      out[k] = v;
    });
    return out;
  }
}

JudgeModelOptions _parseJudgeModelOptionsField(Object? raw) {
  if (raw == null) {
    return JudgeModelOptions();
  }
  if (raw is JudgeModelOptions) {
    return raw;
  }
  return JudgeModelOptions.fromJson(asEvalJson(raw));
}

/// Criterion scored by an LLM judge model.
class LlmAsAJudgeCriterion extends BaseCriterion {
  /// Creates an LLM-as-a-judge criterion.
  LlmAsAJudgeCriterion({
    required super.threshold,
    JudgeModelOptions? judgeModelOptions,
    super.extra,
  }) : judgeModelOptions = judgeModelOptions ?? JudgeModelOptions();

  /// Judge model options.
  final JudgeModelOptions judgeModelOptions;

  /// Creates a criterion from JSON.
  factory LlmAsAJudgeCriterion.fromJson(Object? value) {
    final BaseCriterion base = BaseCriterion.fromJson(value);
    final Map<String, Object?> map = asEvalJson(value);
    return LlmAsAJudgeCriterion(
      threshold: base.threshold,
      judgeModelOptions: _parseJudgeModelOptionsField(
        map['judgeModelOptions'] ?? map['judge_model_options'],
      ),
      extra: base.extra,
    );
  }

  /// Converts this criterion to JSON.
  @override
  Map<String, Object?> toJson() {
    return <String, Object?>{
      ...super.toJson(),
      'judge_model_options': judgeModelOptions.toJson(),
    };
  }
}

/// Criterion scored against explicit rubrics.
class RubricsBasedCriterion extends BaseCriterion {
  /// Creates a rubrics-based criterion.
  RubricsBasedCriterion({
    required super.threshold,
    JudgeModelOptions? judgeModelOptions,
    List<Rubric>? rubrics,
    super.extra,
  }) : judgeModelOptions = judgeModelOptions ?? JudgeModelOptions(),
       rubrics = rubrics ?? <Rubric>[];

  /// Judge model options.
  final JudgeModelOptions judgeModelOptions;

  /// Rubrics used for scoring.
  final List<Rubric> rubrics;

  /// Creates a criterion from JSON.
  factory RubricsBasedCriterion.fromJson(Object? value) {
    final BaseCriterion base = BaseCriterion.fromJson(value);
    final Map<String, Object?> map = asEvalJson(value);
    return RubricsBasedCriterion(
      threshold: base.threshold,
      judgeModelOptions: _parseJudgeModelOptionsField(
        map['judgeModelOptions'] ?? map['judge_model_options'],
      ),
      rubrics: asObjectList(map['rubrics']).map((Object? item) {
        return Rubric.fromJson(asEvalJson(item));
      }).toList(),
      extra: base.extra,
    );
  }

  /// Converts this criterion to JSON.
  @override
  Map<String, Object?> toJson() {
    return <String, Object?>{
      ...super.toJson(),
      'judge_model_options': judgeModelOptions.toJson(),
      'rubrics': rubrics.map((Rubric value) => value.toJson()).toList(),
    };
  }
}

/// Criterion for hallucination evaluation.
class HallucinationsCriterion extends BaseCriterion {
  /// Creates a hallucinations criterion.
  HallucinationsCriterion({
    required super.threshold,
    JudgeModelOptions? judgeModelOptions,
    this.evaluateIntermediateNlResponses = false,
    super.extra,
  }) : judgeModelOptions = judgeModelOptions ?? JudgeModelOptions();

  /// Judge model options.
  final JudgeModelOptions judgeModelOptions;

  /// Whether intermediate natural-language responses are evaluated.
  final bool evaluateIntermediateNlResponses;

  /// Creates a criterion from JSON.
  factory HallucinationsCriterion.fromJson(Object? value) {
    final BaseCriterion base = BaseCriterion.fromJson(value);
    final Map<String, Object?> map = asEvalJson(value);
    return HallucinationsCriterion(
      threshold: base.threshold,
      judgeModelOptions: _parseJudgeModelOptionsField(
        map['judgeModelOptions'] ?? map['judge_model_options'],
      ),
      evaluateIntermediateNlResponses:
          (map['evaluateIntermediateNlResponses'] ??
                  map['evaluate_intermediate_nl_responses'] ??
                  false)
              as bool,
      extra: base.extra,
    );
  }

  /// Converts this criterion to JSON.
  @override
  Map<String, Object?> toJson() {
    return <String, Object?>{
      ...super.toJson(),
      'judge_model_options': judgeModelOptions.toJson(),
      'evaluate_intermediate_nl_responses': evaluateIntermediateNlResponses,
    };
  }
}

/// Criterion for tool trajectory matching.
class ToolTrajectoryCriterion extends BaseCriterion {
  /// Creates a tool trajectory criterion.
  ToolTrajectoryCriterion({
    required super.threshold,
    this.matchType = MatchType.exact,
    this.ignoreArgs = false,
    super.extra,
  });

  /// Matching mode used for expected versus actual tool paths.
  final MatchType matchType;

  /// Whether to compare only tool names and ignore arguments.
  final bool ignoreArgs;

  /// Creates a criterion from JSON.
  factory ToolTrajectoryCriterion.fromJson(Object? value) {
    final BaseCriterion base = BaseCriterion.fromJson(value);
    final Map<String, Object?> map = asEvalJson(value);
    final Object? rawIgnoreArgs = map['ignoreArgs'] ?? map['ignore_args'];
    final bool ignoreArgs = rawIgnoreArgs is bool ? rawIgnoreArgs : false;
    return ToolTrajectoryCriterion(
      threshold: base.threshold,
      matchType: MatchTypeX.fromObject(map['matchType'] ?? map['match_type']),
      ignoreArgs: ignoreArgs,
      extra: base.extra,
    );
  }

  /// Converts this criterion to JSON.
  @override
  Map<String, Object?> toJson() {
    return <String, Object?>{
      ...super.toJson(),
      'match_type': matchType.wireName,
      'ignore_args': ignoreArgs,
    };
  }
}

/// Matching strategies for tool trajectories.
enum MatchType {
  /// Requires the actual tool calls to match the expected list in exact order without extras.
  exact,

  /// Requires all expected tool calls to appear in order, allowing extra calls in between.
  inOrder,

  /// Requires all expected tool calls to appear in any order, allowing extra calls.
  anyOrder,
}

/// Utility methods for [MatchType].
extension MatchTypeX on MatchType {
  /// Serialized wire name.
  String get wireName {
    switch (this) {
      case MatchType.exact:
        return 'EXACT';
      case MatchType.inOrder:
        return 'IN_ORDER';
      case MatchType.anyOrder:
        return 'ANY_ORDER';
    }
  }

  /// Parses [value] into a [MatchType].
  static MatchType fromObject(Object? value) {
    if (value is MatchType) {
      return value;
    }
    if (value is int && value >= 0 && value < MatchType.values.length) {
      return MatchType.values[value];
    }
    if (value is String) {
      final String normalized = value
          .trim()
          .toUpperCase()
          .replaceAll('-', '_')
          .replaceAll(' ', '_');
      switch (normalized) {
        case '0':
        case 'EXACT':
          return MatchType.exact;
        case '1':
        case 'IN_ORDER':
        case 'INORDER':
          return MatchType.inOrder;
        case '2':
        case 'ANY_ORDER':
        case 'ANYORDER':
          return MatchType.anyOrder;
      }
    }
    return MatchType.exact;
  }
}

/// Criterion for evaluating tool parameter matches with [ToolArgsMatcher].
class ToolParameterMatchCriterion extends BaseCriterion {
  /// Creates a tool parameter match criterion.
  ToolParameterMatchCriterion({
    double? threshold,
    this.argsMatcher,
    Object? matchType = MatchType.inOrder,
    super.extra,
  }) : matchType = parseStrictMatchType(matchType),
       super(
         threshold: threshold ?? 0.0,
         hasExplicitThreshold: threshold != null,
       ) {
    if (super.extra.isNotEmpty) {
      throw ArgumentError.value(
        super.extra.keys.first,
        'extra',
        'Unexpected field `${super.extra.keys.first}` in ToolParameterMatchCriterion.',
      );
    }
  }

  /// Optional argument matcher configuration overriding exact argument equality.
  final ToolArgsMatcher? argsMatcher;

  /// Strategy used to pair expected and actual tool calls before scoring args.
  final MatchType matchType;

  /// Parses [value] strictly into a [MatchType], rejecting unknown strings.
  static MatchType parseStrictMatchType(Object? value) {
    if (value is MatchType) {
      return value;
    }
    if (value is int && value >= 0 && value < MatchType.values.length) {
      return MatchType.values[value];
    }
    if (value is String) {
      switch (value.trim()) {
        case 'EXACT':
        case 'exact':
          return MatchType.exact;
        case 'IN_ORDER':
        case 'in_order':
        case 'inOrder':
          return MatchType.inOrder;
        case 'ANY_ORDER':
        case 'any_order':
        case 'anyOrder':
          return MatchType.anyOrder;
      }
    }
    throw ArgumentError.value(
      value,
      'matchType',
      'Invalid matchType `$value`; expected EXACT, IN_ORDER, or ANY_ORDER.',
    );
  }

  static ToolArgsMatcher? _parseStrictArgsMatcher(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is ToolArgsMatcher) {
      return value;
    }
    if (value is! Map) {
      throw ArgumentError.value(
        value,
        'argsMatcher',
        'Expected a ToolArgsMatcher or config mapping.',
      );
    }
    const Set<String> allowedKeys = <String>{
      'defaultMatcher',
      'default_matcher',
      'perArgMatchers',
      'per_arg_matchers',
      'allowExtraArgs',
      'allow_extra_args',
    };
    final Map<String, Object?> map = value.map(
      (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
    );
    for (final String key in map.keys) {
      if (!allowedKeys.contains(key)) {
        throw ArgumentError.value(
          key,
          'argsMatcher',
          'Unexpected field `$key` in ToolArgsMatcher config.',
        );
      }
    }
    final Object? rawAllowExtra =
        map['allowExtraArgs'] ?? map['allow_extra_args'];
    if (rawAllowExtra != null && rawAllowExtra is! bool) {
      throw ArgumentError.value(
        rawAllowExtra,
        'allowExtraArgs',
        '`allowExtraArgs` must be a boolean.',
      );
    }
    if (map.isEmpty) {
      return ToolArgsMatcher();
    }
    return ToolArgsMatcher.fromJson(map);
  }

  /// Creates a [ToolParameterMatchCriterion] from JSON, rejecting unknown fields.
  factory ToolParameterMatchCriterion.fromJson(Object? value) {
    if (value is ToolParameterMatchCriterion) {
      return value;
    }
    if (value is! Map) {
      throw ArgumentError.value(
        value,
        'criterion',
        'Expected a mapping for ToolParameterMatchCriterion.',
      );
    }
    const Set<String> allowedKeys = <String>{
      'threshold',
      'argsMatcher',
      'args_matcher',
      'matchType',
      'match_type',
    };
    final Map<String, Object?> map = value.map(
      (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
    );
    for (final String key in map.keys) {
      if (!allowedKeys.contains(key)) {
        throw ArgumentError.value(
          key,
          'criterion',
          'Unexpected field `$key` in ToolParameterMatchCriterion.',
        );
      }
    }
    double? threshold;
    if (map.containsKey('threshold') && map['threshold'] != null) {
      final Object? rawThreshold = map['threshold'];
      if (rawThreshold is! num || rawThreshold is bool) {
        throw ArgumentError.value(
          rawThreshold,
          'threshold',
          '`threshold` must be a number.',
        );
      }
      threshold = rawThreshold.toDouble();
    }
    final bool hasMatchType =
        (map.containsKey('matchType') && map['matchType'] != null) ||
        (map.containsKey('match_type') && map['match_type'] != null);
    final Object? rawMatchType = map['matchType'] ?? map['match_type'];
    return ToolParameterMatchCriterion(
      threshold: threshold,
      argsMatcher: _parseStrictArgsMatcher(
        map['argsMatcher'] ?? map['args_matcher'],
      ),
      matchType: hasMatchType
          ? parseStrictMatchType(rawMatchType)
          : MatchType.inOrder,
    );
  }

  /// Converts this criterion to JSON.
  @override
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (hasExplicitThreshold) 'threshold': threshold,
      if (argsMatcher != null) 'args_matcher': argsMatcher!.toJson(),
      'match_type': matchType.wireName,
    };
  }
}

/// Criterion configuration for LLM-backed user simulator metrics.
class LlmBackedUserSimulatorCriterion extends LlmAsAJudgeCriterion {
  /// Creates an LLM-backed user simulator criterion.
  LlmBackedUserSimulatorCriterion({
    required super.threshold,
    super.judgeModelOptions,
    this.stopSignal = '</finished>',
    super.extra,
  });

  /// Stop token used by the user simulator.
  final String stopSignal;

  /// Creates a criterion from JSON.
  factory LlmBackedUserSimulatorCriterion.fromJson(Object? value) {
    final LlmAsAJudgeCriterion base = LlmAsAJudgeCriterion.fromJson(value);
    final Map<String, Object?> map = asEvalJson(value);
    return LlmBackedUserSimulatorCriterion(
      threshold: base.threshold,
      judgeModelOptions: base.judgeModelOptions,
      stopSignal:
          asNullableString(map['stopSignal']) ??
          asNullableString(map['stop_signal']) ??
          '</finished>',
      extra: base.extra,
    );
  }

  /// Converts this criterion to JSON.
  @override
  Map<String, Object?> toJson() {
    return <String, Object?>{...super.toJson(), 'stop_signal': stopSignal};
  }
}

/// Evaluation metric specification used in test configuration.
class EvalMetricSpec {
  /// Creates an evaluation metric specification.
  EvalMetricSpec({
    required this.metricName,
    this.threshold,
    this.criterion,
    this.customFunctionPath,
    this.configCustomFunctionPath,
  });

  /// Metric name.
  final String metricName;

  /// Optional score threshold.
  final double? threshold;

  /// Optional metric-specific criterion.
  final BaseCriterion? criterion;

  /// Optional path to a custom evaluation function.
  final String? customFunctionPath;

  /// Custom function path populated from an eval config (never from JSON).
  final String? configCustomFunctionPath;

  /// Creates a metric spec from JSON.
  factory EvalMetricSpec.fromJson(Map<String, Object?> json) {
    final Object? rawCriterion = json['criterion'];
    return EvalMetricSpec(
      metricName: (json['metricName'] ?? json['metric_name'] ?? '') as String,
      threshold: asNullableDouble(json['threshold']),
      criterion: rawCriterion == null
          ? null
          : BaseCriterion.fromJson(rawCriterion),
      customFunctionPath:
          (json['customFunctionPath'] ?? json['custom_function_path'])
              as String?,
    );
  }

  /// Converts this metric spec to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'metric_name': metricName,
      if (threshold != null) 'threshold': threshold,
      if (criterion != null) 'criterion': criterion!.toJson(),
      if (customFunctionPath != null)
        'custom_function_path': customFunctionPath,
    };
  }
}

/// Returns the configured threshold for [evalMetric] or throws [ArgumentError].
double getMetricThreshold(EvalMetricSpec evalMetric) {
  if (evalMetric.criterion != null) {
    return evalMetric.criterion!.threshold;
  }
  if (evalMetric.threshold != null) {
    return evalMetric.threshold!;
  }
  throw ArgumentError(
    "Evaluation metric '${evalMetric.metricName}' requires a threshold.",
  );
}

/// Detailed per-metric evaluation outputs.
class EvalMetricResultDetails {
  /// Creates result details.
  EvalMetricResultDetails({
    this.rationale,
    List<RubricScore>? rubricScores,
    this.tokenUsageDetails,
    this.durationDetails,
    this.metadata,
  }) : rubricScores = rubricScores ?? <RubricScore>[];

  /// Creates result details from JSON.
  factory EvalMetricResultDetails.fromJson(Map<String, Object?> json) {
    final Object? rawTokenUsage =
        json['tokenUsageDetails'] ?? json['token_usage_details'];
    final Object? rawDuration =
        json['durationDetails'] ?? json['duration_details'];
    final Object? rawMetadata = json['metadata'];
    return EvalMetricResultDetails(
      rationale: json['rationale'] as String?,
      rubricScores: asObjectList(
        json['rubricScores'] ?? json['rubric_scores'],
      ).map((Object? item) => RubricScore.fromJson(asEvalJson(item))).toList(),
      tokenUsageDetails: rawTokenUsage == null
          ? null
          : TokenUsageDetails.fromJson(asEvalJson(rawTokenUsage)),
      durationDetails: rawDuration == null
          ? null
          : DurationDetails.fromJson(asEvalJson(rawDuration)),
      metadata: rawMetadata == null ? null : asEvalJson(rawMetadata),
    );
  }

  /// Human-readable explanation for the metric score, when available.
  final String? rationale;

  /// Rubric scores emitted by evaluators.
  final List<RubricScore> rubricScores;

  /// Per-type token counts behind a token usage score.
  final TokenUsageDetails? tokenUsageDetails;

  /// Duration breakdown behind an invocation duration score.
  final DurationDetails? durationDetails;

  /// Optional structured metadata produced by the evaluator.
  final Map<String, Object?>? metadata;

  /// Converts details to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (rationale != null) 'rationale': rationale,
      'rubric_scores': rubricScores
          .map((RubricScore value) => value.toJson())
          .toList(),
      if (tokenUsageDetails != null)
        'token_usage_details': tokenUsageDetails!.toJson(),
      if (durationDetails != null)
        'duration_details': durationDetails!.toJson(),
      if (metadata != null) 'metadata': metadata,
    };
  }
}

/// Metric specification enriched with score and status.
class EvalMetricResultSpec extends EvalMetricSpec {
  /// Creates an evaluated metric result spec.
  EvalMetricResultSpec({
    required super.metricName,
    super.threshold,
    super.criterion,
    super.customFunctionPath,
    this.score,
    this.evalStatus = EvalStatus.notEvaluated,
    EvalMetricResultDetails? details,
  }) : details = details ?? EvalMetricResultDetails();

  /// Final metric score.
  final double? score;

  /// Evaluation status.
  final EvalStatus evalStatus;

  /// Additional detailed outputs.
  final EvalMetricResultDetails details;

  /// Converts this evaluated spec to JSON.
  @override
  Map<String, Object?> toJson() {
    return <String, Object?>{
      ...super.toJson(),
      if (score != null) 'score': score,
      'eval_status': _evalStatusToJson(evalStatus),
      'details': details.toJson(),
    };
  }

  /// Creates an evaluated spec from JSON.
  factory EvalMetricResultSpec.fromJson(Map<String, Object?> json) {
    final Object? rawCriterion = json['criterion'];
    final Object? rawDetails = json['details'];
    final Object? rawStatus = json['eval_status'] ?? json['evalStatus'];
    return EvalMetricResultSpec(
      metricName: (json['metric_name'] ?? json['metricName'] ?? '') as String,
      threshold: asNullableDouble(json['threshold']),
      criterion: rawCriterion == null
          ? null
          : BaseCriterion.fromJson(rawCriterion),
      customFunctionPath:
          (json['custom_function_path'] ?? json['customFunctionPath'])
              as String?,
      score: asNullableDouble(json['score']),
      evalStatus: rawStatus == null
          ? EvalStatus.notEvaluated
          : _evalStatusFromJson('$rawStatus'),
      details: rawDetails == null
          ? null
          : EvalMetricResultDetails.fromJson(asEvalJson(rawDetails)),
    );
  }
}

String _evalStatusToJson(EvalStatus status) {
  switch (status) {
    case EvalStatus.passed:
      return 'passed';
    case EvalStatus.failed:
      return 'failed';
    case EvalStatus.notEvaluated:
      return 'not_evaluated';
    case EvalStatus.informational:
      return 'informational';
  }
}

EvalStatus _evalStatusFromJson(String value) {
  switch (value.trim().toLowerCase()) {
    case 'passed':
    case '1':
      return EvalStatus.passed;
    case 'failed':
    case '2':
      return EvalStatus.failed;
    case 'informational':
    case '4':
      return EvalStatus.informational;
    case 'not_evaluated':
    case 'notevaluated':
    case '3':
    default:
      return EvalStatus.notEvaluated;
  }
}

/// Metric results grouped by invocation pair.
class EvalMetricResultPerInvocation {
  /// Creates per-invocation metric results.
  EvalMetricResultPerInvocation({
    required this.actualInvocation,
    this.expectedInvocation,
    List<EvalMetricResultSpec>? evalMetricResults,
  }) : evalMetricResults = evalMetricResults ?? <EvalMetricResultSpec>[];

  /// Creates per-invocation metric results from JSON.
  factory EvalMetricResultPerInvocation.fromJson(Map<String, Object?> json) {
    final Object? rawExpected =
        json['expected_invocation'] ?? json['expectedInvocation'];
    return EvalMetricResultPerInvocation(
      actualInvocation: Invocation.fromJson(
        asEvalJson(json['actual_invocation'] ?? json['actualInvocation']),
      ),
      expectedInvocation: rawExpected == null
          ? null
          : Invocation.fromJson(asEvalJson(rawExpected)),
      evalMetricResults: asObjectList(
        json['eval_metric_results'] ?? json['evalMetricResults'],
      ).map((Object? item) {
        return EvalMetricResultSpec.fromJson(asEvalJson(item));
      }).toList(),
    );
  }

  /// Actual invocation trace.
  final Invocation actualInvocation;

  /// Optional expected invocation trace.
  final Invocation? expectedInvocation;

  /// Evaluated metrics for this invocation pair.
  final List<EvalMetricResultSpec> evalMetricResults;

  /// Converts per-invocation metric results to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'actual_invocation': actualInvocation.toJson(),
      if (expectedInvocation != null)
        'expected_invocation': expectedInvocation!.toJson(),
      'eval_metric_results': evalMetricResults
          .map((EvalMetricResultSpec value) => value.toJson())
          .toList(),
    };
  }
}

/// Closed or open numeric interval.
class Interval {
  /// Creates an interval.
  Interval({
    required this.minValue,
    this.openAtMin = false,
    required this.maxValue,
    this.openAtMax = false,
  });

  /// Lower bound.
  final double minValue;

  /// Whether the lower bound is open.
  final bool openAtMin;

  /// Upper bound.
  final double maxValue;

  /// Whether the upper bound is open.
  final bool openAtMax;

  /// Creates an interval from JSON.
  factory Interval.fromJson(Map<String, Object?> json) {
    return Interval(
      minValue: asDoubleOr(json['minValue'] ?? json['min_value']),
      openAtMin: (json['openAtMin'] ?? json['open_at_min'] ?? false) as bool,
      maxValue: asDoubleOr(json['maxValue'] ?? json['max_value']),
      openAtMax: (json['openAtMax'] ?? json['open_at_max'] ?? false) as bool,
    );
  }

  /// Converts this interval to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      // Pydantic serializes non-finite floats (e.g. inf) as null in JSON mode.
      'min_value': minValue.isFinite ? minValue : null,
      'open_at_min': openAtMin,
      'max_value': maxValue.isFinite ? maxValue : null,
      'open_at_max': openAtMax,
    };
  }
}

/// Range information for metric values.
class MetricValueInfo {
  /// Creates metric value range information.
  MetricValueInfo({Interval? interval, double? minValue, double? maxValue})
    : interval =
          interval ??
          ((minValue != null || maxValue != null)
              ? Interval(minValue: minValue ?? 0.0, maxValue: maxValue ?? 1.0)
              : null);

  /// Explicit interval definition.
  final Interval? interval;

  /// Minimum value derived from [interval].
  double? get minValue => interval?.minValue;

  /// Maximum value derived from [interval].
  double? get maxValue => interval?.maxValue;

  /// Converts this value info to JSON.
  Map<String, Object?> toJson() {
    final double? min = interval?.minValue;
    final double? max = interval?.maxValue;
    return <String, Object?>{
      if (interval != null) 'interval': interval!.toJson(),
      if (interval != null)
        'min_value': min != null && min.isFinite ? min : null,
      if (interval != null)
        'max_value': max != null && max.isFinite ? max : null,
    };
  }

  /// Creates metric value info from JSON.
  factory MetricValueInfo.fromJson(Map<String, Object?> json) {
    if (json['interval'] != null) {
      return MetricValueInfo(
        interval: Interval.fromJson(asEvalJson(json['interval'])),
      );
    }
    return MetricValueInfo(
      minValue: asNullableDouble(json['min_value']),
      maxValue: asNullableDouble(json['max_value']),
    );
  }
}

/// Human-readable information for one metric.
class MetricInfo {
  /// Creates metric information.
  MetricInfo({
    required this.metricName,
    this.description = '',
    MetricValueInfo? metricValueInfo,
    this.requiresThreshold = true,
  }) : metricValueInfo = metricValueInfo ?? MetricValueInfo();

  /// Metric name.
  final String metricName;

  /// Metric description.
  final String description;

  /// Valid value range information.
  final MetricValueInfo metricValueInfo;

  /// Whether this metric requires a threshold to pass or fail.
  final bool requiresThreshold;

  /// Creates metric information from JSON.
  factory MetricInfo.fromJson(Map<String, Object?> json) {
    final Map<String, Object?> metricValueMap = asEvalJson(
      json['metricValueInfo'] ?? json['metric_value_info'],
    );
    return MetricInfo(
      metricName: (json['metricName'] ?? json['metric_name'] ?? '') as String,
      description: (json['description'] ?? '') as String,
      metricValueInfo: MetricValueInfo.fromJson(metricValueMap),
      requiresThreshold:
          (json['requiresThreshold'] ?? json['requires_threshold'] ?? true)
              as bool,
    );
  }

  /// Converts this metric information to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'metric_name': metricName,
      'description': description,
      'metric_value_info': metricValueInfo.toJson(),
      'requires_threshold': requiresThreshold,
    };
  }
}

/// Provider interface for metric metadata.
abstract class MetricInfoProvider {
  /// Returns metric metadata.
  MetricInfo getMetricInfo();
}

/// Detailed token usage breakdown recorded by efficiency evaluators.
class TokenUsageDetails {
  /// Creates a [TokenUsageDetails] breakdown.
  const TokenUsageDetails({
    double? totalTokens,
    double? inputTokens,
    double? promptTokens,
    double? cachedTokens,
    double? toolUseTokens,
    double? outputTokens,
    double? candidatesTokens,
    double? reasoningTokens,
    int? promptTokenCount,
    int? candidatesTokenCount,
    int? thoughtsTokenCount,
    int? cachedContentTokenCount,
    int? toolUsePromptTokenCount,
    int? totalTokenCount,
  }) : _totalTokens = totalTokens,
       _inputTokens = inputTokens,
       _promptTokens = promptTokens,
       _cachedTokens = cachedTokens,
       _toolUseTokens = toolUseTokens,
       _outputTokens = outputTokens,
       _candidatesTokens = candidatesTokens,
       _reasoningTokens = reasoningTokens,
       _legacyPromptTokenCount = promptTokenCount,
       _legacyCandidatesTokenCount = candidatesTokenCount,
       _legacyThoughtsTokenCount = thoughtsTokenCount,
       _legacyCachedContentTokenCount = cachedContentTokenCount,
       _legacyToolUsePromptTokenCount = toolUsePromptTokenCount,
       _legacyTotalTokenCount = totalTokenCount;

  /// Parses [TokenUsageDetails] from JSON.
  factory TokenUsageDetails.fromJson(Map<String, Object?> json) {
    double? readDouble(String a, String b, [String? c, String? d]) {
      final Object? v =
          json[a] ??
          json[b] ??
          (c != null ? json[c] : null) ??
          (d != null ? json[d] : null);
      return v is num ? v.toDouble() : null;
    }

    return TokenUsageDetails(
      totalTokens: readDouble(
        'total_tokens',
        'totalTokens',
        'total_token_count',
        'totalTokenCount',
      ),
      inputTokens: readDouble('input_tokens', 'inputTokens'),
      promptTokens: readDouble(
        'prompt_tokens',
        'promptTokens',
        'prompt_token_count',
        'promptTokenCount',
      ),
      cachedTokens: readDouble(
        'cached_tokens',
        'cachedTokens',
        'cached_content_token_count',
        'cachedContentTokenCount',
      ),
      toolUseTokens: readDouble(
        'tool_use_tokens',
        'toolUseTokens',
        'tool_use_prompt_token_count',
        'toolUsePromptTokenCount',
      ),
      outputTokens: readDouble('output_tokens', 'outputTokens'),
      candidatesTokens: readDouble(
        'candidates_tokens',
        'candidatesTokens',
        'candidates_token_count',
        'candidatesTokenCount',
      ),
      reasoningTokens: readDouble(
        'reasoning_tokens',
        'reasoningTokens',
        'thoughts_token_count',
        'thoughtsTokenCount',
      ),
    );
  }

  final double? _totalTokens;
  final double? _inputTokens;
  final double? _promptTokens;
  final double? _cachedTokens;
  final double? _toolUseTokens;
  final double? _outputTokens;
  final double? _candidatesTokens;
  final double? _reasoningTokens;

  final int? _legacyPromptTokenCount;
  final int? _legacyCandidatesTokenCount;
  final int? _legacyThoughtsTokenCount;
  final int? _legacyCachedContentTokenCount;
  final int? _legacyToolUsePromptTokenCount;
  final int? _legacyTotalTokenCount;

  /// Derived total tokens (`inputTokens + outputTokens`), or `null` when n/a.
  double? get totalTokens =>
      _totalTokens ?? _legacyTotalTokenCount?.toDouble();

  /// Total input tokens (`promptTokens + toolUseTokens`), or `null` when n/a.
  double? get inputTokens {
    if (_inputTokens != null) {
      return _inputTokens;
    }
    if (_legacyPromptTokenCount != null ||
        _legacyToolUsePromptTokenCount != null) {
      return ((_legacyPromptTokenCount ?? 0) +
              (_legacyToolUsePromptTokenCount ?? 0))
          .toDouble();
    }
    return null;
  }

  /// Prompt input tokens, or `null` when n/a.
  double? get promptTokens =>
      _promptTokens ?? _legacyPromptTokenCount?.toDouble();

  /// Cached input tokens, or `null` when n/a.
  double? get cachedTokens =>
      _cachedTokens ?? _legacyCachedContentTokenCount?.toDouble();

  /// Tool-use input tokens, or `null` when n/a.
  double? get toolUseTokens =>
      _toolUseTokens ?? _legacyToolUsePromptTokenCount?.toDouble();

  /// Total output tokens (`candidatesTokens + reasoningTokens`), or `null` when n/a.
  double? get outputTokens {
    if (_outputTokens != null) {
      return _outputTokens;
    }
    if (_legacyCandidatesTokenCount != null ||
        _legacyThoughtsTokenCount != null) {
      return ((_legacyCandidatesTokenCount ?? 0) +
              (_legacyThoughtsTokenCount ?? 0))
          .toDouble();
    }
    return null;
  }

  /// Candidate output tokens, or `null` when n/a.
  double? get candidatesTokens =>
      _candidatesTokens ?? _legacyCandidatesTokenCount?.toDouble();

  /// Reasoning/thoughts output tokens, or `null` when n/a.
  double? get reasoningTokens =>
      _reasoningTokens ?? _legacyThoughtsTokenCount?.toDouble();

  /// Prompt/input token count.
  int get promptTokenCount => (promptTokens ?? 0).toInt();

  /// Candidate/output token count.
  int get candidatesTokenCount => (candidatesTokens ?? 0).toInt();

  /// Reasoning/thoughts token count.
  int get thoughtsTokenCount => (reasoningTokens ?? 0).toInt();

  /// Cached content token count.
  int get cachedContentTokenCount => (cachedTokens ?? 0).toInt();

  /// Tool-use prompt token count.
  int get toolUsePromptTokenCount => (toolUseTokens ?? 0).toInt();

  /// Total token count.
  int get totalTokenCount => (totalTokens ?? 0).toInt();

  /// Serializes this token breakdown to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'total_tokens': totalTokens,
      'input_tokens': inputTokens,
      'prompt_tokens': promptTokens,
      'cached_tokens': cachedTokens,
      'tool_use_tokens': toolUseTokens,
      'output_tokens': outputTokens,
      'candidates_tokens': candidatesTokens,
      'reasoning_tokens': reasoningTokens,
    };
  }
}

/// Detailed invocation duration breakdown recorded by efficiency evaluators.
class DurationDetails {
  /// Creates a [DurationDetails] breakdown.
  const DurationDetails({
    double? totalSeconds,
    double? modelSeconds,
    double? toolSeconds,
    double? frameworkSeconds,
    double? totalDurationSeconds,
    double? modelDurationSeconds,
    double? toolDurationSeconds,
    double? frameworkDurationSeconds,
  }) : _totalSeconds = totalSeconds ?? totalDurationSeconds,
       _modelSeconds = modelSeconds ?? modelDurationSeconds,
       _toolSeconds = toolSeconds ?? toolDurationSeconds,
       _frameworkSeconds = frameworkSeconds ?? frameworkDurationSeconds;

  /// Parses [DurationDetails] from JSON.
  factory DurationDetails.fromJson(Map<String, Object?> json) {
    double? readDouble(String a, String b, [String? c, String? d]) {
      final Object? v =
          json[a] ??
          json[b] ??
          (c != null ? json[c] : null) ??
          (d != null ? json[d] : null);
      return v is num ? v.toDouble() : null;
    }

    return DurationDetails(
      totalSeconds: readDouble(
        'total_seconds',
        'totalSeconds',
        'total_duration_seconds',
        'totalDurationSeconds',
      ),
      modelSeconds: readDouble(
        'model_seconds',
        'modelSeconds',
        'model_duration_seconds',
        'modelDurationSeconds',
      ),
      toolSeconds: readDouble(
        'tool_seconds',
        'toolSeconds',
        'tool_duration_seconds',
        'toolDurationSeconds',
      ),
      frameworkSeconds: readDouble(
        'framework_seconds',
        'frameworkSeconds',
        'framework_duration_seconds',
        'frameworkDurationSeconds',
      ),
    );
  }

  final double? _totalSeconds;
  final double? _modelSeconds;
  final double? _toolSeconds;
  final double? _frameworkSeconds;

  /// Wall-clock seconds the whole invocation took, or `null` when untimed.
  double? get totalSeconds => _totalSeconds;

  /// Seconds with at least one model call in flight, or `null` when untimed.
  double? get modelSeconds => _modelSeconds;

  /// Seconds inside tools excluding model calls, or `null` when untimed.
  double? get toolSeconds => _toolSeconds;

  /// Framework orchestration seconds, or `null` when untimed.
  double? get frameworkSeconds => _frameworkSeconds;

  /// Total wall-clock duration in seconds.
  double get totalDurationSeconds => _totalSeconds ?? 0.0;

  /// Time spent waiting for model inference in seconds.
  double get modelDurationSeconds => _modelSeconds ?? 0.0;

  /// Time spent executing tools in seconds.
  double get toolDurationSeconds => _toolSeconds ?? 0.0;

  /// Remaining framework orchestration overhead in seconds.
  double get frameworkDurationSeconds => _frameworkSeconds ?? 0.0;

  /// Serializes this duration breakdown to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'total_seconds': _totalSeconds,
      'model_seconds': _modelSeconds,
      'tool_seconds': _toolSeconds,
      'framework_seconds': _frameworkSeconds,
    };
  }
}
