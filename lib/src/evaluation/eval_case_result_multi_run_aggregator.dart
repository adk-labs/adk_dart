/// Multi-run aggregation of per-repetition [EvalCaseResult]s.
library;

import 'dart:math' as math;

import 'efficiency_evaluators.dart';
import 'eval_config.dart';
import 'eval_metric.dart';
import 'eval_metrics.dart';
import 'eval_result.dart';
import 'multi_run_aggregation_methods.dart';

export 'eval_result.dart' show MethodResult, MultiRunCaseSummary;

/// Aggregated cross-run result for one `(evalSetId, evalId)` pair.
class MultiRunCaseResult {
  /// Creates an aggregated multi-run case result.
  MultiRunCaseResult({
    required this.evalSetId,
    required this.evalId,
    required this.finalEvalStatus,
    List<EvalMetricResultSpec>? overallEvalMetricResults,
    List<EvalCaseResult>? runs,
    Map<String, MethodResult>? metricMethods,
    List<MethodResult>? crossRunResults,
    this.maxCrashedRuns = 0,
  }) : overallEvalMetricResults =
           overallEvalMetricResults ?? <EvalMetricResultSpec>[],
       runs = runs ?? <EvalCaseResult>[],
       metricMethods = metricMethods ?? <String, MethodResult>{},
       crossRunResults = crossRunResults ?? <MethodResult>[];

  /// Eval-set identifier.
  final String evalSetId;

  /// Eval-case identifier.
  final String evalId;

  /// Alias for [evalId].
  String get evalCaseId => evalId;

  /// Final aggregated evaluation status across runs.
  final EvalStatus finalEvalStatus;

  /// Aggregated per-metric evaluation results.
  final List<EvalMetricResultSpec> overallEvalMetricResults;

  /// Aggregated metric results exposed as [EvalMetricResult] values.
  List<EvalMetricResult> get metrics => overallEvalMetricResults
      .map(
        (EvalMetricResultSpec spec) => EvalMetricResult(
          metric: EvalMetric.values.firstWhere(
            (EvalMetric m) => m.name == spec.metricName,
            orElse: () => EvalMetric.finalResponseExactMatch,
          ),
          metricNameOverride: spec.metricName,
          score: spec.score ?? 0.0,
          threshold: spec.threshold ?? spec.criterion?.threshold,
          evalStatus: spec.evalStatus,
        ),
      )
      .toList(growable: false);

  /// Individual per-repetition [EvalCaseResult]s in repetition order.
  final List<EvalCaseResult> runs;

  /// Per-metric aggregation method results keyed by metric name.
  final Map<String, MethodResult> metricMethods;

  /// Case-level cross-run criterion results.
  final List<MethodResult> crossRunResults;

  /// Maximum number of crashed runs tolerated for this eval case.
  final int maxCrashedRuns;
}

/// The mean of one cross-run criterion's values over the cases of an eval set.
///
/// Averaged over the eval cases, `pass@k` and `pass^k` show what no single case
/// can: whether failures are concentrated in a few cases or spread across all
/// of them. Two eval sets with the same mean pass rate can differ widely here.
class CrossRunCriterionSummary {
  /// Creates a cross-run criterion summary.
  const CrossRunCriterionSummary({
    required this.name,
    required this.mean,
    required this.numCasesWithValue,
    required this.numCases,
  });

  /// The criterion's name as shown in output, e.g. `"pass^3"`.
  final String name;

  /// The mean of the per-case values, or `null` if no case had a value.
  final double? mean;

  /// How many cases had a value and so were averaged.
  final int numCasesWithValue;

  /// How many cases the eval set has.
  final int numCases;

  /// Encodes this summary to JSON.
  Map<String, Object?> toJson() => <String, Object?>{
    'name': name,
    'mean': mean,
    'num_cases_with_value': numCasesWithValue,
    'num_cases': numCases,
  };

  @override
  bool operator ==(Object other) {
    return other is CrossRunCriterionSummary &&
        other.name == name &&
        other.mean == mean &&
        other.numCasesWithValue == numCasesWithValue &&
        other.numCases == numCases;
  }

  @override
  int get hashCode => Object.hash(name, mean, numCasesWithValue, numCases);

  @override
  String toString() =>
      'CrossRunCriterionSummary(name: $name, mean: $mean, '
      'numCasesWithValue: $numCasesWithValue, numCases: $numCases)';
}

/// Aggregator that combines per-repetition [EvalCaseResult] instances into
/// [MultiRunCaseResult] summaries.
///
/// ```dart
/// final results = EvalCaseResultMultiRunAggregator.aggregate(
///   perRunResults,
///   multiRunConfig: MultiRunConfig(numRuns: 3),
/// );
/// ```
class EvalCaseResultMultiRunAggregator {
  /// Creates a multi-run aggregator with an optional [multiRunConfig].
  const EvalCaseResultMultiRunAggregator({this.multiRunConfig});

  /// Optional configuration controlling cross-run scoring and criteria.
  final MultiRunConfig? multiRunConfig;

  /// Aggregates [evalCaseResults] using [multiRunConfig].
  List<MultiRunCaseResult> aggregateResults(
    List<EvalCaseResult> evalCaseResults,
  ) {
    return aggregateEvalCaseResults(
      evalCaseResults,
      multiRunConfig: multiRunConfig,
    );
  }

  /// Static helper that delegates to [aggregateEvalCaseResults].
  static List<MultiRunCaseResult> aggregate(
    List<EvalCaseResult> evalCaseResults, {
    MultiRunConfig? multiRunConfig,
  }) {
    return aggregateEvalCaseResults(
      evalCaseResults,
      multiRunConfig: multiRunConfig,
    );
  }
}

bool _isCrashed(EvalCaseResult evalCaseResult) {
  return evalCaseResult.finalEvalStatus == EvalStatus.failed &&
      evalCaseResult.overallEvalMetricResults.isEmpty &&
      evalCaseResult.metrics.isEmpty &&
      !evalCaseResult.evalMetricResultPerInvocation.any(
        (EvalMetricResultPerInvocation inv) =>
            inv.evalMetricResults.isNotEmpty,
      );
}

/// Computes the overall [EvalStatus] of a single [evalCaseResult] across its metrics.
EvalStatus getRunStatus(EvalCaseResult evalCaseResult) {
  if (_isCrashed(evalCaseResult)) {
    return EvalStatus.notEvaluated;
  }
  if (evalCaseResult.finalEvalStatus == EvalStatus.failed) {
    return EvalStatus.failed;
  }
  if (evalCaseResult.overallEvalMetricResults.any(
    (EvalMetricResultSpec metricResult) =>
        metricResult.evalStatus == EvalStatus.notEvaluated,
  )) {
    return EvalStatus.notEvaluated;
  }
  if (evalCaseResult.finalEvalStatus == EvalStatus.passed) {
    return EvalStatus.passed;
  }
  final List<EvalStatus> metricStatuses = <EvalStatus>[
    for (final EvalMetricResultSpec metricResult
        in evalCaseResult.overallEvalMetricResults)
      if (metricResult.evalStatus != EvalStatus.notEvaluated &&
          metricResult.evalStatus != EvalStatus.informational)
        metricResult.evalStatus,
  ];
  if (metricStatuses.isEmpty) {
    return EvalStatus.notEvaluated;
  }
  if (metricStatuses.every((EvalStatus status) => status == EvalStatus.passed)) {
    return EvalStatus.passed;
  }
  return EvalStatus.failed;
}

/// Returns `true` when [multiRunConfig] configures any pass-count rule or gated cross-run criterion.
bool hasPassCountRules(MultiRunConfig? multiRunConfig) {
  if (multiRunConfig == null) {
    return false;
  }
  return multiRunConfig.crossRunScoring is MultiRunCriterion ||
      (multiRunConfig.crossRunScoringByMetric?.values.any(
            (Object rule) => rule is MultiRunCriterion,
          ) ??
          false) ||
      (multiRunConfig.crossRunCriteria?.any(
            (MultiRunCriterion c) => c.threshold != null,
          ) ??
          false);
}

/// Validates that any `pass@k` or `pass^k` criterion has `k <= numRuns`.
///
/// Checked against the effective `num_runs` (after `--num_runs` CLI override),
/// not `MultiRunConfig.numRuns`, so a config with `k: 5` works when `--num_runs 5`
/// is passed on the command line.
void checkPassKCriteriaAgainstNumRuns(
  MultiRunConfig? multiRunConfig,
  int numRuns,
) {
  if (multiRunConfig == null || multiRunConfig.crossRunCriteria == null) {
    return;
  }
  for (int i = 0; i < multiRunConfig.crossRunCriteria!.length; i += 1) {
    final MultiRunCriterion criterion = multiRunConfig.crossRunCriteria![i];
    if (criterion is PassKMultiRunCriterion && criterion.k > numRuns) {
      throw ArgumentError(
        'multi_run_config.cross_run_criteria[$i]: k=${criterion.k} '
        'is more than the $numRuns run(s) of each eval case. '
        'Lower k, or raise num_runs in the eval config or with --num_runs.',
      );
    }
  }
}

/// Returns the map of built-in and custom [AggregationMethod]s for [multiRunConfig].
Map<String, AggregationMethod> loadAggregationMethods(
  MultiRunConfig? multiRunConfig,
) {
  final Map<String, AggregationMethod> methods = getBuiltInAggregationMethods();
  if (multiRunConfig != null && multiRunConfig.customMethods != null) {
    for (final MapEntry<String, CustomCrossRunMethodConfig> entry
        in multiRunConfig.customMethods!.entries) {
      methods[entry.key] = loadCustomAggregationMethod(entry.key, entry.value);
    }
  }
  return methods;
}

/// Counts runs in [perCaseResults] that failed during inference before metrics ran.
int countRunsFailedWithoutMetricResults(List<EvalCaseResult> perCaseResults) {
  int count = 0;
  for (final EvalCaseResult result in perCaseResults) {
    if (_isCrashed(result)) {
      count += 1;
    }
  }
  return count;
}

/// Formats a human-readable summary of run [statuses] and [crashed] counts.
String describeRunStatuses(List<EvalStatus> statuses, {int crashed = 0}) {
  final int passed = statuses
      .where((EvalStatus s) => s == EvalStatus.passed)
      .length;
  final int rawFailed = statuses
      .where((EvalStatus s) => s == EvalStatus.failed)
      .length;
  final int rawNotEval = statuses
      .where((EvalStatus s) => s == EvalStatus.notEvaluated)
      .length;
  final int failed = rawFailed >= crashed ? rawFailed - crashed : rawFailed;
  final int notEval = rawFailed < crashed && rawNotEval >= crashed
      ? rawNotEval - crashed
      : rawNotEval;
  final List<String> parts = <String>[];
  if (passed > 0 || (failed == 0 && notEval == 0 && crashed == 0)) {
    parts.add('$passed passed');
  }
  if (failed > 0) {
    parts.add('$failed failed');
  }
  if (crashed > 0) {
    parts.add('$crashed crashed');
  }
  if (notEval > 0) {
    parts.add('$notEval not evaluated');
  }
  return parts.isNotEmpty ? parts.join(', ') : '0 runs';
}

EvalStatus _compareScore(
  double? value,
  double threshold, {
  bool higherIsBetter = true,
}) {
  if (value == null) {
    return EvalStatus.notEvaluated;
  }
  final bool meetsThreshold = higherIsBetter
      ? value >= threshold
      : value <= threshold;
  return meetsThreshold ? EvalStatus.passed : EvalStatus.failed;
}

bool _higherIsBetter(
  List<EvalCaseResult> runs,
  String metricName,
  double threshold,
) {
  Set<bool> directions(Iterable<EvalMetricResultSpec> results) {
    final Set<bool> shown = <bool>{};
    for (final EvalMetricResultSpec result in results) {
      final double? score = result.score;
      if (score == null ||
          score == threshold ||
          (result.evalStatus != EvalStatus.passed &&
              result.evalStatus != EvalStatus.failed)) {
        continue;
      }
      shown.add((score > threshold) == (result.evalStatus == EvalStatus.passed));
    }
    return shown;
  }

  final Set<bool> invDirections = directions(<EvalMetricResultSpec>[
    for (final EvalCaseResult run in runs)
      for (final EvalMetricResultPerInvocation inv
          in run.evalMetricResultPerInvocation)
        for (final EvalMetricResultSpec m in inv.evalMetricResults)
          if (m.metricName == metricName) m,
  ]);
  final Set<bool> shown = invDirections.isNotEmpty
      ? invDirections
      : directions(<EvalMetricResultSpec>[
          for (final EvalCaseResult run in runs)
            for (final EvalMetricResultSpec m in run.overallEvalMetricResults)
              if (m.metricName == metricName) m,
        ]);
  return !(shown.length == 1 && shown.contains(false));
}

double? _computeMetricMethod(
  AggregationMethod method,
  List<RunResult> runResults, {
  required bool higherIsBetter,
}) {
  if ((identical(method.compute, minOverRuns) ||
          method.name == 'min_over_runs') &&
      !higherIsBetter) {
    final List<double> scores = <double>[
      for (final RunResult run in runResults)
        if (run.score != null && run.score!.isFinite) run.score!,
    ];
    return scores.isEmpty ? null : scores.reduce(math.max);
  }
  return method.compute(runResults);
}

bool _isInformationalMetric(
  EvalMetricResultSpec template,
  List<RunResult> runs,
) {
  if (template.evalStatus == EvalStatus.informational) {
    return true;
  }
  if (template.threshold == null &&
      template.criterion?.threshold == null &&
      runs.any((RunResult r) => r.status == EvalStatus.informational)) {
    return true;
  }
  return false;
}

MethodResult _runAggregationMethod(
  AggregationMethod method,
  List<RunResult> runs,
  double? threshold, {
  String? note,
  bool informationalWhenNoThreshold = false,
  bool higherIsBetter = true,
}) {
  final double? value = _computeMetricMethod(
    method,
    runs,
    higherIsBetter: higherIsBetter,
  );
  final EvalStatus status;
  if (threshold == null && informationalWhenNoThreshold) {
    status = EvalStatus.informational;
  } else if (threshold == null) {
    status = EvalStatus.informational;
  } else {
    status = _compareScore(value, threshold, higherIsBetter: higherIsBetter);
  }
  return MethodResult(
    name: method.name,
    value: value,
    threshold: threshold,
    status: status,
    note: note,
  );
}

List<RunResult> _buildMetricRuns(
  String metricName,
  List<EvalCaseResult> perCaseResults,
) {
  final List<RunResult> runs = <RunResult>[];
  for (final EvalCaseResult caseResult in perCaseResults) {
    EvalMetricResultSpec? overall;
    for (final EvalMetricResultSpec m in caseResult.overallEvalMetricResults) {
      if (m.metricName == metricName) {
        overall = m;
        break;
      }
    }
    final List<double?> invScores = <double?>[];
    for (final EvalMetricResultPerInvocation perInv
        in caseResult.evalMetricResultPerInvocation) {
      for (final EvalMetricResultSpec m in perInv.evalMetricResults) {
        if (m.metricName == metricName) {
          invScores.add(m.score);
        }
      }
    }
    if (overall == null && invScores.isEmpty) {
      continue;
    }
    runs.add(
      RunResult(
        status: overall?.evalStatus ?? EvalStatus.notEvaluated,
        score: overall?.score,
        invocationScores: invScores,
      ),
    );
  }
  return runs;
}

(AggregationMethod, double?, bool) _resolveMetricRule(
  String metricName,
  EvalMetricResultSpec template,
  MultiRunConfig? multiRunConfig,
  Map<String, AggregationMethod> methods,
) {
  Object rule = defaultAggregationMethod.name;
  if (multiRunConfig != null) {
    if (multiRunConfig.crossRunScoringByMetric != null &&
        multiRunConfig.crossRunScoringByMetric!.containsKey(metricName)) {
      rule = multiRunConfig.crossRunScoringByMetric![metricName]!;
    } else {
      rule = multiRunConfig.crossRunScoring;
    }
  }
  if (rule is MultiRunCriterion) {
    return (methods[rule.method]!, rule.threshold, true);
  }
  final String ruleName = rule as String;
  final double? metricThreshold =
      template.threshold ?? template.criterion?.threshold;
  return (methods[ruleName]!, metricThreshold, false);
}

(List<EvalMetricResultSpec>, Map<String, MethodResult>)
_aggregateMetricsForCase(
  List<EvalCaseResult> perCaseResults,
  MultiRunConfig? multiRunConfig,
  Map<String, AggregationMethod> methods,
) {
  final Map<String, EvalMetricResultSpec> metricTemplates =
      <String, EvalMetricResultSpec>{};
  for (final EvalCaseResult caseResult in perCaseResults) {
    for (final EvalMetricResultSpec m in caseResult.overallEvalMetricResults) {
      metricTemplates.putIfAbsent(m.metricName, () => m);
    }
  }

  final int crashed = countRunsFailedWithoutMetricResults(perCaseResults);
  final List<EvalMetricResultSpec> aggregatedMetrics = <EvalMetricResultSpec>[];
  final Map<String, MethodResult> metricMethods = <String, MethodResult>{};

  for (final MapEntry<String, EvalMetricResultSpec> entry
      in metricTemplates.entries) {
    final String metricName = entry.key;
    final EvalMetricResultSpec template = entry.value;
    final List<RunResult> runs = _buildMetricRuns(metricName, perCaseResults);
    final bool informational = _isInformationalMetric(template, runs);
    final (AggregationMethod resolvedMethod, double? resolvedThreshold, bool isCriterionRule) =
        _resolveMetricRule(
      metricName,
      template,
      multiRunConfig,
      methods,
    );
    final AggregationMethod method =
        informational && isCriterionRule
        ? defaultAggregationMethod
        : resolvedMethod;
    final double? threshold = informational ? null : resolvedThreshold;

    bool higherIsBetter = true;
    if (informational && lowerIsBetterEfficiencyMetrics.contains(metricName)) {
      higherIsBetter = false;
    } else if (threshold != null && !isCriterionRule) {
      higherIsBetter = _higherIsBetter(perCaseResults, metricName, threshold);
    }

    final String? note;
    if (!method.usesScores && threshold != null) {
      note = describeRunStatuses(
        <EvalStatus>[for (final RunResult r in runs) r.status],
        crashed: crashed,
      );
    } else if (!higherIsBetter) {
      note = 'lower is better';
    } else {
      note = null;
    }

    final MethodResult methodResult = _runAggregationMethod(
      method,
      runs,
      threshold,
      note: note,
      informationalWhenNoThreshold: informational,
      higherIsBetter: higherIsBetter,
    );
    metricMethods[metricName] = methodResult;

    final double? score = method.usesScores
        ? methodResult.value
        : defaultAggregationMethod.compute(runs);
    final List<EvalStatus> evaluatedRunStatuses = <EvalStatus>[
      for (final RunResult r in runs)
        if (r.status != EvalStatus.notEvaluated) r.status,
    ];
    final EvalStatus evalStatus = informational
        ? EvalStatus.informational
        : (methodResult.status == EvalStatus.informational
              ? (evaluatedRunStatuses.isEmpty
                    ? EvalStatus.notEvaluated
                    : (evaluatedRunStatuses.every(
                            (EvalStatus s) => s == EvalStatus.passed,
                          )
                          ? EvalStatus.passed
                          : EvalStatus.failed))
              : methodResult.status);

    aggregatedMetrics.add(
      EvalMetricResultSpec(
        metricName: template.metricName,
        threshold: template.threshold,
        criterion: template.criterion,
        customFunctionPath: template.customFunctionPath,
        score: score,
        evalStatus: evalStatus,
      ),
    );
  }

  return (aggregatedMetrics, metricMethods);
}

List<MethodResult> _evaluateCrossRunCriteria(
  List<EvalCaseResult> perCaseResults,
  MultiRunConfig? multiRunConfig,
  Map<String, AggregationMethod> methods,
) {
  if (multiRunConfig == null ||
      multiRunConfig.crossRunCriteria == null ||
      multiRunConfig.crossRunCriteria!.isEmpty) {
    return <MethodResult>[];
  }
  final List<RunResult> caseRuns = <RunResult>[
    for (final EvalCaseResult r in perCaseResults)
      RunResult(status: getRunStatus(r)),
  ];
  final String runBreakdown = describeRunStatuses(
    <EvalStatus>[for (final RunResult r in caseRuns) r.status],
    crashed: countRunsFailedWithoutMetricResults(perCaseResults),
  );
  final List<MethodResult> results = <MethodResult>[];
  for (final MultiRunCriterion criterion in multiRunConfig.crossRunCriteria!) {
    AggregationMethod method = methods[criterion.method]!;
    if (criterion is PassKMultiRunCriterion) {
      method = method.withK(criterion.k);
    }
    results.add(
      _runAggregationMethod(
        method,
        caseRuns,
        criterion.threshold,
        note: runBreakdown,
        informationalWhenNoThreshold: true,
      ),
    );
  }
  return results;
}

/// Groups [evalCaseResults] by `(evalSetId, evalId)` and aggregates each case across runs.
List<MultiRunCaseResult> aggregateEvalCaseResults(
  List<EvalCaseResult> evalCaseResults, {
  MultiRunConfig? multiRunConfig,
}) {
  final Map<String, AggregationMethod> methods = loadAggregationMethods(
    multiRunConfig,
  );
  final int maxCrashedRuns = multiRunConfig?.maxCrashedRuns ?? 0;

  final List<(String, String)> groupOrder = <(String, String)>[];
  final Map<(String, String), List<(int, EvalCaseResult)>> grouped =
      <(String, String), List<(int, EvalCaseResult)>>{};

  for (int i = 0; i < evalCaseResults.length; i += 1) {
    final EvalCaseResult result = evalCaseResults[i];
    final (String, String) key = (result.evalSetId, result.evalId);
    if (!grouped.containsKey(key)) {
      groupOrder.add(key);
      grouped[key] = <(int, EvalCaseResult)>[];
    }
    grouped[key]!.add((i, result));
  }

  final List<MultiRunCaseResult> aggregated = <MultiRunCaseResult>[];
  for (final (String evalSetId, String evalId) in groupOrder) {
    final List<(int, EvalCaseResult)> indexedGroup =
        grouped[(evalSetId, evalId)]!;
    indexedGroup.sort(((int, EvalCaseResult) a, (int, EvalCaseResult) b) {
      final int aHasRep = a.$2.repetitionIndex != null ? 0 : 1;
      final int bHasRep = b.$2.repetitionIndex != null ? 0 : 1;
      if (aHasRep != bHasRep) {
        return aHasRep.compareTo(bHasRep);
      }
      final int repCompare = (a.$2.repetitionIndex ?? 0).compareTo(
        b.$2.repetitionIndex ?? 0,
      );
      if (repCompare != 0) {
        return repCompare;
      }
      return a.$1.compareTo(b.$1);
    });
    final List<EvalCaseResult> ordered = <EvalCaseResult>[
      for (final (int _, EvalCaseResult item) in indexedGroup) item,
    ];

    final (
      List<EvalMetricResultSpec> aggMetrics,
      Map<String, MethodResult> metricMethods,
    ) = _aggregateMetricsForCase(
      ordered,
      multiRunConfig,
      methods,
    );
    final List<MethodResult> crossRunResults = _evaluateCrossRunCriteria(
      ordered,
      multiRunConfig,
      methods,
    );

    final int crashed = countRunsFailedWithoutMetricResults(ordered);
    final List<EvalStatus> gatedStatuses = <EvalStatus>[
      for (final EvalMetricResultSpec m in aggMetrics)
        if (m.evalStatus != EvalStatus.notEvaluated &&
            m.evalStatus != EvalStatus.informational)
          m.evalStatus,
      for (final MethodResult c in crossRunResults)
        if (c.status != EvalStatus.notEvaluated &&
            c.status != EvalStatus.informational)
          c.status,
    ];

    final EvalStatus finalStatus;
    if (crashed > maxCrashedRuns) {
      finalStatus = EvalStatus.failed;
    } else if (gatedStatuses.isNotEmpty) {
      finalStatus = gatedStatuses.every(
            (EvalStatus s) => s == EvalStatus.passed,
          )
          ? EvalStatus.passed
          : EvalStatus.failed;
    } else if (ordered.any(
      (EvalCaseResult r) => r.finalEvalStatus == EvalStatus.failed,
    )) {
      finalStatus = EvalStatus.failed;
    } else {
      finalStatus = EvalStatus.notEvaluated;
    }

    aggregated.add(
      MultiRunCaseResult(
        evalSetId: evalSetId,
        evalId: evalId,
        finalEvalStatus: finalStatus,
        overallEvalMetricResults: aggMetrics,
        runs: ordered,
        metricMethods: metricMethods,
        crossRunResults: crossRunResults,
        maxCrashedRuns: maxCrashedRuns,
      ),
    );
  }

  return aggregated;
}

/// Converts a [MultiRunCaseResult] into a serializable [MultiRunCaseSummary].
MultiRunCaseSummary summarizeMultiRunCaseResult(MultiRunCaseResult caseResult) {
  final List<EvalCaseResult> runs = caseResult.runs;
  final List<EvalStatus> statuses = <EvalStatus>[
    for (final EvalCaseResult run in runs) getRunStatus(run),
  ];
  final int crashedRuns = countRunsFailedWithoutMetricResults(runs);
  final int passedRuns = statuses
      .where((EvalStatus s) => s == EvalStatus.passed)
      .length;
  final int failedRuns = statuses
      .where((EvalStatus s) => s == EvalStatus.failed)
      .length;
  final int decidedRuns = passedRuns + failedRuns;
  final int notEvaluatedRuns = statuses.length - decidedRuns - crashedRuns;
  final double? passRate = decidedRuns > 0 ? passedRuns / decidedRuns : null;
  return MultiRunCaseSummary(
    evalSetId: caseResult.evalSetId,
    evalId: caseResult.evalId,
    finalEvalStatus: caseResult.finalEvalStatus,
    numRuns: runs.length,
    passedRuns: passedRuns,
    failedRuns: failedRuns,
    crashedRuns: crashedRuns,
    notEvaluatedRuns: notEvaluatedRuns < 0 ? 0 : notEvaluatedRuns,
    passRate: passRate,
    overallEvalMetricResults: List<EvalMetricResultSpec>.from(
      caseResult.overallEvalMetricResults,
    ),
    metricMethods: Map<String, MethodResult>.from(caseResult.metricMethods),
    crossRunResults: List<MethodResult>.from(caseResult.crossRunResults),
    maxCrashedRuns: caseResult.maxCrashedRuns,
  );
}

/// Aggregates per-run [evalCaseResults] into serializable [MultiRunCaseSummary] values.
List<MultiRunCaseSummary> summarizeEvalCaseResults(
  List<EvalCaseResult> evalCaseResults, {
  MultiRunConfig? multiRunConfig,
}) {
  return <MultiRunCaseSummary>[
    for (final MultiRunCaseResult caseResult in aggregateEvalCaseResults(
      evalCaseResults,
      multiRunConfig: multiRunConfig,
    ))
      summarizeMultiRunCaseResult(caseResult),
  ];
}

/// Alias for [summarizeMultiRunCaseResult].
MultiRunCaseSummary buildMultiRunCaseSummary(MultiRunCaseResult caseResult) =>
    summarizeMultiRunCaseResult(caseResult);

/// Alias for [summarizeEvalCaseResults].
List<MultiRunCaseSummary> buildMultiRunCaseSummaries(
  List<EvalCaseResult> evalCaseResults, {
  MultiRunConfig? multiRunConfig,
}) => summarizeEvalCaseResults(
  evalCaseResults,
  multiRunConfig: multiRunConfig,
);

/// Returns the mean of each cross-run criterion over [caseResults].
///
/// The cases come from one eval set judged by one `multiRunConfig`, so the
/// i-th cross-run result of every case is the same criterion, and the summaries
/// keep that order. A case with no value for a criterion is left out of its
/// mean: one with fewer decided runs than the criterion's `k`, or one run once
/// that the config did not judge, which has no cross-run results at all. Each
/// summary says how many cases it averaged, so a mean over few cases is not
/// read as one over all of them.
List<CrossRunCriterionSummary> summarizeCrossRunCriteria(
  List<MultiRunCaseResult> caseResults,
) {
  final Map<(int, String), List<double>> valuesByCriterion =
      <(int, String), List<double>>{};
  for (final MultiRunCaseResult caseResult in caseResults) {
    for (int index = 0; index < caseResult.crossRunResults.length; index += 1) {
      final MethodResult methodResult = caseResult.crossRunResults[index];
      final List<double> values = valuesByCriterion.putIfAbsent(
        (index, methodResult.name),
        () => <double>[],
      );
      if (methodResult.value != null) {
        values.add(methodResult.value!);
      }
    }
  }
  final List<(int, String)> sortedKeys = valuesByCriterion.keys.toList()
    ..sort(((int, String) a, (int, String) b) {
      final int idxCmp = a.$1.compareTo(b.$1);
      return idxCmp != 0 ? idxCmp : a.$2.compareTo(b.$2);
    });
  return <CrossRunCriterionSummary>[
    for (final (int, String) key in sortedKeys)
      () {
        final List<double> values = valuesByCriterion[key]!;
        final double? mean = values.isEmpty
            ? null
            : values.reduce((double a, double b) => a + b) / values.length;
        return CrossRunCriterionSummary(
          name: key.$2,
          mean: mean,
          numCasesWithValue: values.length,
          numCases: caseResults.length,
        );
      }(),
  ];
}

