/// High-level agent evaluation orchestration utilities.
library;

import 'dart:convert';
import 'dart:io';

import '../agents/base_agent.dart';
import '../apps/app.dart';
import '../artifacts/base_artifact_service.dart';
import '../types/content.dart';
import '../utils/content_utils.dart';
import 'base_eval_service.dart';
import 'constants.dart';
import 'eval_case.dart';
import 'eval_config.dart';
import 'eval_metric.dart';
import 'eval_metrics.dart';
import 'eval_result.dart';
import 'eval_set.dart';
import 'eval_set_results_manager.dart';
import 'in_memory_eval_sets_manager.dart';
import 'local_eval_service.dart';
import 'local_eval_sets_manager.dart' as local_eval_sets_manager;
import 'metric_evaluator_registry.dart';
import 'simulation/user_simulator_provider.dart';

const String _toolTrajectoryScoreKey =
    PrebuiltMetricNames.toolTrajectoryAvgScore;
const String _responseEvaluationScoreKey =
    PrebuiltMetricNames.responseEvaluationScore;
const String _responseMatchScoreKey = PrebuiltMetricNames.responseMatchScore;
const String _safetyV1Key = PrebuiltMetricNames.safetyV1;

const List<String> _allowedCriteria = <String>[
  _toolTrajectoryScoreKey,
  _responseEvaluationScoreKey,
  _responseMatchScoreKey,
  _safetyV1Key,
];

const String _queryColumn = 'query';
const String _referenceColumn = 'reference';
const String _expectedToolUseColumn = 'expected_tool_use';

/// Loads a root [BaseAgent] from a module name.
typedef AgentModuleLoader = Future<BaseAgent> Function(String moduleName);

/// Aggregated metric result for one metric across repeated runs.
class AgentMetricAggregate {
  /// Creates an aggregated metric result.
  AgentMetricAggregate({
    required this.metricName,
    required this.threshold,
    required this.averageScore,
    required this.passed,
    this.hasScore = true,
    this.evalStatus = EvalStatus.passed,
  });

  /// The metric identifier.
  final String metricName;

  /// The pass threshold applied to [averageScore].
  final double threshold;

  /// The mean score across runs for this metric.
  final double averageScore;

  /// Whether [averageScore] meets or exceeds [threshold].
  final bool passed;

  /// Whether a valid score was produced for this metric.
  final bool hasScore;

  /// The evaluation status.
  final EvalStatus evalStatus;
}

/// Evaluation summary for a single eval case.
class AgentEvalCaseSummary {
  /// Creates an eval case summary.
  AgentEvalCaseSummary({
    required this.evalCaseId,
    required this.metrics,
    required this.passed,
  });

  /// The eval case identifier.
  final String evalCaseId;

  /// Per-metric aggregate results.
  final List<AgentMetricAggregate> metrics;

  /// Whether all metrics in [metrics] passed.
  final bool passed;
}

/// Utilities for loading eval sets and evaluating agents against them.
///
/// ```dart
/// final summaries = await AgentEvaluator.evaluate(
///   rootAgent: myAgent,
///   evalDatasetFilePathOrDir: 'test/evals/weather_agent.test.json',
/// );
/// ```
class AgentEvaluator {
  /// The default number of repeated runs per eval case.
  static const int numRuns = 2;
  static final Map<String, Object Function()> _registeredAgentModules =
      <String, Object Function()>{};
  static AgentModuleLoader? _agentModuleLoader;

  /// Registers a root agent or app factory for [moduleName].
  static void registerAgentModule(
    String moduleName,
    Object Function() rootAgentFactory,
  ) {
    final String normalized = moduleName.trim();
    if (normalized.isEmpty) {
      throw ArgumentError('moduleName must not be empty.');
    }
    _registeredAgentModules[normalized] = rootAgentFactory;
  }

  /// Unregisters a previously registered [moduleName].
  static void unregisterAgentModule(String moduleName) {
    _registeredAgentModules.remove(moduleName.trim());
  }

  /// Clears all registered agent module factories.
  static void clearAgentModules() {
    _registeredAgentModules.clear();
  }

  /// Sets a [loader] used to resolve agent module values at runtime.
  static void setAgentModuleLoader(AgentModuleLoader loader) {
    _agentModuleLoader = loader;
  }

  /// Clears the configured runtime agent module loader.
  static void clearAgentModuleLoader() {
    _agentModuleLoader = null;
  }

  /// Loads `test_config.json` from the directory containing [testFile].
  static EvalConfig findConfigForTestFile(String testFile) {
    final File file = File(testFile);
    final String testFolder = file.parent.path;
    final String configPath = '$testFolder/test_config.json';
    return getEvaluationCriteriaOrDefault(configPath);
  }

  /// Runs [inferenceRequest] against [evalService] for [numRuns] (or
  /// [repeatNum]) repetitions in a single request so the service handles
  /// fresh sessions and parallelism across repeats.
  static Future<List<InferenceResult>> generateInferences({
    required BaseEvalService evalService,
    required InferenceRequest inferenceRequest,
    int? numRuns,
    int? repeatNum,
  }) async {
    final int effectiveNumRuns = numRuns ?? repeatNum ?? AgentEvaluator.numRuns;
    final InferenceRequest effectiveRequest = InferenceRequest(
      appName: inferenceRequest.appName,
      evalSetId: inferenceRequest.evalSetId,
      evalCases: inferenceRequest.evalCases,
      evalCaseIds: inferenceRequest.evalCaseIds,
      userId: inferenceRequest.userId,
      inferenceConfig: inferenceRequest.inferenceConfig.copyWith(
        numRuns: effectiveNumRuns,
      ),
    );
    final List<InferenceResult> inferenceResults = <InferenceResult>[];
    await for (final InferenceResult inference
        in evalService.performInference(effectiveRequest)) {
      inferenceResults.add(inference);
    }
    return inferenceResults;
  }

  /// Evaluates all discovered eval set files under [evalDatasetFilePathOrDir].
  ///
  /// Returns summaries for all evaluated cases.
  ///
  /// Throws a [StateError] when [failOnFailure] is true and any case fails.
  static Future<List<AgentEvalCaseSummary>> evaluate({
    BaseAgent? rootAgent,
    Object? agentModule,
    required String evalDatasetFilePathOrDir,
    int? numRuns,
    int? repeatNum,
    int? parallelism,
    String? agentName,
    String? initialSessionFile,
    bool printDetailedResults = true,
    bool failOnFailure = true,
    MetricEvaluatorRegistry? metricRegistry,
    AgentModuleLoader? agentModuleLoader,
    BaseArtifactService? artifactService,
    String? outputFile,
  }) async {
    final int resolvedNumRuns = numRuns ?? repeatNum ?? AgentEvaluator.numRuns;
    if (resolvedNumRuns < 1) {
      throw ArgumentError.value(
        resolvedNumRuns,
        numRuns != null ? 'numRuns' : 'repeatNum',
        'Input should be greater than or equal to 1',
      );
    }
    if (parallelism != null && parallelism < 1) {
      throw ArgumentError.value(
        parallelism,
        'parallelism',
        'Input should be greater than or equal to 1',
      );
    }
    final (BaseAgent agentForEval, App? appForEval) =
        await _getAgentAndAppForEval(
          rootAgent: rootAgent,
          agentModule: agentModule,
          agentName: agentName,
          agentModuleLoader: agentModuleLoader,
        );

    final List<String> testFiles = _discoverTestFiles(evalDatasetFilePathOrDir);
    final Map<String, Object?> initialSession = _getInitialSession(
      initialSessionFile,
    );

    final List<AgentEvalCaseSummary> allSummaries = <AgentEvalCaseSummary>[];
    final List<String> failures = <String>[];

    for (final String testFile in testFiles) {
      final EvalConfig evalConfig = findConfigForTestFile(testFile);
      final EvalSet evalSet = loadEvalSetFromFile(
        evalSetFile: testFile,
        evalConfig: evalConfig,
        initialSession: initialSession,
      );

      final List<AgentEvalCaseSummary> summaries = await evaluateEvalSet(
        rootAgent: appForEval == null ? agentForEval : null,
        agentModule: appForEval ?? agentModule,
        evalSet: evalSet,
        evalConfig: evalConfig,
        numRuns: resolvedNumRuns,
        parallelism: parallelism,
        printDetailedResults: printDetailedResults,
        metricRegistry: metricRegistry,
        artifactService: artifactService,
        agentModuleLoader: agentModuleLoader,
        outputFile: outputFile,
      );
      allSummaries.addAll(summaries);

      if (failOnFailure) {
        for (final AgentEvalCaseSummary summary in summaries) {
          if (!summary.passed) {
            final String label = _agentLabel(agentModule, summary.evalCaseId);
            final List<String> metricFailures = <String>[];
            for (final AgentMetricAggregate metric in summary.metrics) {
              if (metric.evalStatus == EvalStatus.informational) {
                continue;
              }
              if (metric.evalStatus == EvalStatus.notEvaluated) {
                metricFailures.add(
                  '${metric.metricName} for $label was not evaluated. '
                  'No score was produced, so the threshold of ${metric.threshold} was never '
                  'checked and this is not a score regression. See the logs for why the metric could not run.',
                );
              } else if (!metric.passed) {
                metricFailures.add(
                  '${metric.metricName} for $label Failed. '
                  'Expected ${metric.threshold}, but got ${metric.averageScore}.',
                );
              }
            }
            final String metricDump = metricFailures.isNotEmpty
                ? metricFailures.join('; ')
                : (summary.metrics.isEmpty
                      ? 'Agent run failed or crashed during inference.'
                      : summary.metrics
                            .where(
                              (AgentMetricAggregate m) =>
                                  m.evalStatus != EvalStatus.informational,
                            )
                            .map((AgentMetricAggregate metric) {
                              return '${metric.metricName}(${metric.averageScore} < ${metric.threshold})';
                            })
                            .join(', '));
            failures.add(
              'Eval case `${summary.evalCaseId}` failed in `$testFile`: $metricDump',
            );
          }
        }
      }
    }

    if (failOnFailure && failures.isNotEmpty) {
      throw StateError(
        'Following are all the test failures.\n${failures.join('\n')}',
      );
    }

    return allSummaries;
  }

  /// Evaluates a single [evalSet] and returns per-case summaries.
  ///
  /// Uses [criteria] when provided, otherwise falls back to [evalConfig].
  static Future<List<AgentEvalCaseSummary>> evaluateEvalSet({
    BaseAgent? rootAgent,
    Object? agentModule,
    required EvalSet evalSet,
    Map<String, double>? criteria,
    EvalConfig? evalConfig,
    int? numRuns,
    int? repeatNum,
    int? parallelism,
    String? agentName,
    bool printDetailedResults = true,
    MetricEvaluatorRegistry? metricRegistry,
    AgentModuleLoader? agentModuleLoader,
    BaseArtifactService? artifactService,
    String? appName,
    EvalSetResultsManager? evalSetResultsManager,
    String? outputFile,
  }) async {
    if (evalSet.evalCases.isEmpty) {
      throw ArgumentError('evalSet.evalCases must not be empty.');
    }
    final int resolvedNumRuns = numRuns ?? repeatNum ?? AgentEvaluator.numRuns;
    if (resolvedNumRuns < 1) {
      throw ArgumentError.value(
        resolvedNumRuns,
        numRuns != null ? 'numRuns' : 'repeatNum',
        'Input should be greater than or equal to 1',
      );
    }
    if (parallelism != null && parallelism < 1) {
      throw ArgumentError.value(
        parallelism,
        'parallelism',
        'Input should be greater than or equal to 1',
      );
    }
    if (evalSetResultsManager != null &&
        (appName == null || appName.isEmpty)) {
      throw ArgumentError(
        'appName is required when evalSetResultsManager is provided.',
      );
    }
    final (BaseAgent agentForEval, App? appForEval) =
        await _getAgentAndAppForEval(
          rootAgent: rootAgent,
          agentModule: agentModule,
          agentName: agentName,
          agentModuleLoader: agentModuleLoader,
        );

    final EvalConfig effectiveConfig;
    if (criteria != null && criteria.isNotEmpty) {
      effectiveConfig = EvalConfig(
        criteria: criteria.map(
          (String key, double value) => MapEntry(key, value),
        ),
        parallelism: evalConfig?.parallelism,
        liveModelConfig: evalConfig?.liveModelConfig,
        userSimulatorConfig: evalConfig?.userSimulatorConfig,
        multiRunConfig: evalConfig?.multiRunConfig,
        enableSseStreaming: evalConfig?.enableSseStreaming ?? false,
      );
    } else {
      effectiveConfig = evalConfig ?? getEvaluationCriteriaOrDefault(null);
    }

    final List<EvalMetricSpec> evalMetrics = getEvalMetricsFromConfig(
      effectiveConfig,
    );
    final UserSimulatorProvider userSimulatorProvider = UserSimulatorProvider(
      userSimulatorConfig: effectiveConfig.userSimulatorConfig,
    );
    final MetricEvaluatorRegistry registry = registerCustomMetricsFromConfig(
      effectiveConfig,
      metricRegistry ?? defaultMetricEvaluatorRegistry.fork(),
    );

    final String resolvedAppName =
        (appName != null && appName.isNotEmpty) ? appName : 'test_app';
    final InMemoryEvalSetsManager evalSetsManager = InMemoryEvalSetsManager();
    final String resolvedEvalSetId = evalSet.evalSetId.isNotEmpty
        ? evalSet.evalSetId
        : 'eval_set';
    await evalSetsManager.createEvalSet(resolvedAppName, resolvedEvalSetId);
    for (final EvalCase evalCase in evalSet.evalCases) {
      final EvalCase normalizedCase =
          (evalCase.conversation != null ||
              evalCase.conversationScenario != null)
          ? evalCase
          : EvalCase(
              evalId: evalCase.evalId,
              input: evalCase.input,
              expectedOutput: evalCase.expectedOutput,
              conversation: _resolveExpectedInvocations(evalCase),
              sessionInput: evalCase.sessionInput,
              creationTimestamp: evalCase.creationTimestamp,
              rubrics: evalCase.rubrics,
            );
      await evalSetsManager.addEvalCase(
        resolvedAppName,
        resolvedEvalSetId,
        normalizedCase,
      );
    }

    final LocalEvalService localEvalService = LocalEvalService(
      rootAgent: agentForEval,
      app: appForEval,
      appName: resolvedAppName,
      evalSetsManager: evalSetsManager,
      evalSetResultsManager: evalSetResultsManager,
      artifactService: artifactService,
      metricEvaluatorRegistry: registry,
      userSimulatorProvider: userSimulatorProvider,
    );

    final int effectiveParallelism =
        parallelism ?? effectiveConfig.parallelism ?? 4;
    final LiveModelConfig? liveModelConfig = effectiveConfig.liveModelConfig;

    final List<InferenceResult> inferenceResults = await localEvalService
        .performInference(
          InferenceRequest(
            appName: resolvedAppName,
            evalSetId: resolvedEvalSetId,
            inferenceConfig: InferenceConfig(
              numRuns: resolvedNumRuns,
              parallelism: effectiveParallelism,
              useLive: liveModelConfig != null,
              liveTimeoutSeconds:
                  liveModelConfig?.timeoutSeconds ?? defaultLiveTimeoutSeconds,
              enableSseStreaming: effectiveConfig.enableSseStreaming,
            ),
          ),
        )
        .toList();

    final List<EvalCaseResult> evalCaseResults = await localEvalService
        .evaluate(
          EvaluateRequest(
            inferenceResults: inferenceResults,
            evaluateConfig: EvaluateConfig(
              evalMetricSpecs: evalMetrics,
              parallelism: effectiveParallelism,
              multiRunConfig: effectiveConfig.multiRunConfig,
            ),
          ),
        )
        .toList();

    final Map<String, List<EvalCaseResult>> resultsByEvalId =
        <String, List<EvalCaseResult>>{};
    for (final EvalCaseResult result in evalCaseResults) {
      resultsByEvalId
          .putIfAbsent(result.evalId, () => <EvalCaseResult>[])
          .add(result);
    }

    final List<AgentEvalCaseSummary> summaries = <AgentEvalCaseSummary>[];
    final List<Map<String, Object?>> csvRows = <Map<String, Object?>>[];
    for (final EvalCase evalCase in evalSet.evalCases) {
      final List<EvalCaseResult> caseResults =
          resultsByEvalId[evalCase.evalId] ?? const <EvalCaseResult>[];
      final bool hasCrashedRun = caseResults.any(
        (EvalCaseResult r) =>
            r.finalEvalStatus == EvalStatus.failed &&
            r.overallEvalMetricResults.isEmpty,
      );

      final List<AgentMetricAggregate> metricSummaries =
          <AgentMetricAggregate>[];
      for (final EvalMetricSpec metric in evalMetrics) {
        final double threshold =
            metric.threshold ?? metric.criterion?.threshold ?? 0.0;
        final List<double> runScores = <double>[];
        final List<EvalStatus> runStatuses = <EvalStatus>[];
        final Set<bool> inferredDirections = <bool>{};

        void recordDirection(double? score, EvalStatus evalStatus) {
          if (score == null ||
              score == threshold ||
              (evalStatus != EvalStatus.passed &&
                  evalStatus != EvalStatus.failed)) {
            return;
          }
          inferredDirections.add(
            (score > threshold) == (evalStatus == EvalStatus.passed),
          );
        }

        for (final EvalCaseResult runResult in caseResults) {
          for (final EvalMetricResultPerInvocation perInv
              in runResult.evalMetricResultPerInvocation) {
            for (final EvalMetricResultSpec m in perInv.evalMetricResults) {
              if (m.metricName == metric.metricName) {
                recordDirection(m.score, m.evalStatus);
              }
            }
          }
          final List<EvalMetricResultSpec> overallMetrics =
              runResult.overallEvalMetricResults;
          for (final EvalMetricResultSpec m in overallMetrics) {
            if (m.metricName == metric.metricName) {
              runStatuses.add(m.evalStatus);
              recordDirection(m.score, m.evalStatus);
              if (m.score != null) {
                runScores.add(m.score!);
              }
            }
          }
        }

        final double? average = runScores.isEmpty
            ? null
            : runScores.reduce((double a, double b) => a + b) /
                  runScores.length;

        final bool allInformational =
            runStatuses.isNotEmpty &&
            runStatuses.every((EvalStatus s) => s == EvalStatus.informational);
        final EvalStatus status;
        if (allInformational) {
          status = EvalStatus.informational;
        } else if (average != null) {
          final bool higherIsBetter = inferredDirections.length == 1
              ? inferredDirections.first
              : true;
          final bool meetsThreshold = higherIsBetter
              ? average >= threshold
              : average <= threshold;
          status = meetsThreshold ? EvalStatus.passed : EvalStatus.failed;
        } else {
          status = EvalStatus.notEvaluated;
        }

        metricSummaries.add(
          AgentMetricAggregate(
            metricName: metric.metricName,
            threshold: threshold,
            averageScore: average ?? 0.0,
            hasScore: average != null,
            passed:
                status == EvalStatus.passed ||
                status == EvalStatus.informational,
            evalStatus: status,
          ),
        );
      }

      if (outputFile != null && outputFile.isNotEmpty) {
        for (final EvalCaseResult runResult in caseResults) {
          csvRows.addAll(
            _getResultsAsRows(
              evalSetId: evalSet.evalSetId,
              evalId: evalCase.evalId,
              runResult: runResult,
            ),
          );
        }
      }

      final bool allMetricsPassed = metricSummaries.every(
        (AgentMetricAggregate metric) =>
            metric.passed || metric.evalStatus == EvalStatus.informational,
      );
      summaries.add(
        AgentEvalCaseSummary(
          evalCaseId: evalCase.evalId,
          metrics: metricSummaries,
          passed: !hasCrashedRun && allMetricsPassed,
        ),
      );
    }

    if (outputFile != null && outputFile.isNotEmpty) {
      _writeResultsToCsv(rows: csvRows, outputFile: outputFile);
    }

    // Parity note: Python conditionally prints tabulated metric diagnostics.
    // Dart keeps evaluation deterministic/non-verbose by default while
    // formatting detailed rows safely when requested so null scores/thresholds
    // never throw or discard evaluation results.
    if (printDetailedResults) {
      for (final EvalCaseResult runResult in evalCaseResults) {
        formatDetailedResultRows(runResult: runResult);
      }
    }
    return summaries;
  }

  /// Formats per-invocation detail rows for [runResult], rendering `null`
  /// `score` and `threshold` values as empty strings (`''`).
  static List<Map<String, Object?>> formatDetailedResultRows({
    required EvalCaseResult runResult,
  }) {
    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    for (final EvalMetricResultPerInvocation perInv
        in runResult.evalMetricResultPerInvocation) {
      final Invocation? expected = perInv.expectedInvocation;
      final Invocation actual = perInv.actualInvocation;
      for (final EvalMetricResultSpec metricResult in perInv.evalMetricResults) {
        final double? score = metricResult.score;
        final double? threshold = metricResult.threshold;
        rows.add(<String, Object?>{
          'eval_status': metricResult.evalStatus.name,
          'score': score ?? '',
          'threshold': threshold ?? '',
          'prompt': _contentToText(
            expected?.userContent ?? actual.userContent,
          ),
          'expected_response': _contentToText(expected?.finalResponse),
          'actual_response': _contentToText(actual.finalResponse),
          'expected_tool_calls': _toolCallsToText(expected?.intermediateData),
          'actual_tool_calls': _toolCallsToText(actual.intermediateData),
        });
      }
    }
    return rows;
  }

  static List<Map<String, Object?>> _getResultsAsRows({
    required String evalSetId,
    required String evalId,
    required EvalCaseResult runResult,
  }) {
    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    for (final EvalMetricResultPerInvocation perInv
        in runResult.evalMetricResultPerInvocation) {
      final Invocation? expected = perInv.expectedInvocation;
      final Invocation actual = perInv.actualInvocation;
      for (final EvalMetricResultSpec metricResult in perInv.evalMetricResults) {
        rows.add(<String, Object?>{
          'eval_set_id': evalSetId,
          'eval_id': evalId,
          'metric_name': metricResult.metricName,
          'threshold': metricResult.threshold,
          'score': metricResult.score,
          'eval_status': metricResult.evalStatus.name,
          'prompt': _contentToText(
            expected?.userContent ?? actual.userContent,
          ),
          'expected_response': _contentToText(expected?.finalResponse),
          'actual_response': _contentToText(actual.finalResponse),
          'expected_tool_calls': _toolCallsToText(expected?.intermediateData),
          'actual_tool_calls': _toolCallsToText(actual.intermediateData),
        });
      }
    }
    return rows;
  }

  static String _contentToText(Object? content) {
    if (content == null) {
      return '';
    }
    if (content is String) {
      return content;
    }
    if (content is Content) {
      return extractTextFromContent(content, separator: '\n') ?? '';
    }
    if (content is Map) {
      final Object? parts = content['parts'];
      if (parts is List) {
        return parts
            .whereType<Map>()
            .where((Map p) => p['thought'] != true)
            .map((Map p) => p['text'])
            .whereType<String>()
            .where((String t) => t.isNotEmpty)
            .join('\n');
      }
    }
    try {
      final dynamic dyn = content;
      final Object? parts = dyn.parts;
      if (parts is List) {
        final List<String> texts = <String>[];
        for (final Object? part in parts) {
          try {
            if ((part as dynamic).thought == true) {
              continue;
            }
          } catch (_) {}
          try {
            final Object? text = (part as dynamic).text;
            if (text is String && text.isNotEmpty) {
              texts.add(text);
            }
          } catch (_) {}
        }
        return texts.join('\n');
      }
    } catch (_) {}
    return '$content';
  }

  static String _toolCallsToText(Object? intermediateData) {
    if (intermediateData == null) {
      return '';
    }
    try {
      final List<EvalJsonMap> calls = getAllToolCalls(intermediateData);
      if (calls.isEmpty) {
        return '';
      }
      return jsonEncode(calls);
    } catch (_) {
      return '';
    }
  }

  static String _escapeCsvField(Object? value) {
    if (value == null) {
      return '';
    }
    final String text = '$value';
    if (text.contains(',') ||
        text.contains('"') ||
        text.contains('\n') ||
        text.contains('\r')) {
      return '"${text.replaceAll('"', '""')}"';
    }
    return text;
  }

  static void _writeResultsToCsv({
    required List<Map<String, Object?>> rows,
    required String outputFile,
  }) {
    const List<String> columns = <String>[
      'eval_set_id',
      'eval_id',
      'metric_name',
      'threshold',
      'score',
      'eval_status',
      'prompt',
      'expected_response',
      'actual_response',
      'expected_tool_calls',
      'actual_tool_calls',
    ];
    final File file = File(outputFile);
    if (!file.parent.existsSync()) {
      file.parent.createSync(recursive: true);
    }
    final bool fileExists = file.existsSync() && file.lengthSync() > 0;
    final StringBuffer buffer = StringBuffer();
    if (!fileExists) {
      buffer.writeln(columns.map(_escapeCsvField).join(','));
    }
    for (final Map<String, Object?> row in rows) {
      buffer.writeln(
        columns.map((String col) => _escapeCsvField(row[col])).join(','),
      );
    }
    file.writeAsStringSync(
      buffer.toString(),
      mode: fileExists ? FileMode.append : FileMode.write,
    );
  }

  static String _agentLabel(Object? agentModule, String fallback) {
    if (agentModule is String && agentModule.trim().isNotEmpty) {
      return agentModule.trim();
    }
    if (agentModule is App) {
      return agentModule.name;
    }
    if (agentModule is BaseAgent) {
      return agentModule.name;
    }
    return fallback;
  }

  static BaseAgent _extractRootAgentFromObject(Object moduleOrAgent) {
    if (moduleOrAgent is BaseAgent) {
      return moduleOrAgent;
    }
    if (moduleOrAgent is App) {
      return moduleOrAgent.rootAgent;
    }
    if (moduleOrAgent is Map) {
      if (moduleOrAgent.containsKey('root_agent') ||
          moduleOrAgent.containsKey('rootAgent')) {
        final Object? candidate =
            moduleOrAgent['root_agent'] ?? moduleOrAgent['rootAgent'];
        if (candidate is BaseAgent) {
          return candidate;
        }
        throw ArgumentError(
          '`root_agent` is not an instance of `BaseAgent`, found '
          '`${candidate.runtimeType}`.',
        );
      }
      if (moduleOrAgent.containsKey('app')) {
        final Object? candidate = moduleOrAgent['app'];
        if (candidate is App) {
          return candidate.rootAgent;
        }
        throw ArgumentError(
          '`app` is not an instance of `App`, found '
          '`${candidate.runtimeType}`.',
        );
      }
      throw ArgumentError(
        'Neither `root_agent` nor `app` was found in the agent module.',
      );
    }

    final dynamic dynamicModule = moduleOrAgent;
    try {
      final Object? candidate = dynamicModule.rootAgent;
      if (candidate is BaseAgent) {
        return candidate;
      }
      throw ArgumentError(
        '`root_agent` is not an instance of `BaseAgent`, found '
        '`${candidate.runtimeType}`.',
      );
    } on NoSuchMethodError {
      // Fall through.
    }
    try {
      final Object? candidate = dynamicModule.root_agent;
      if (candidate is BaseAgent) {
        return candidate;
      }
      throw ArgumentError(
        '`root_agent` is not an instance of `BaseAgent`, found '
        '`${candidate.runtimeType}`.',
      );
    } on NoSuchMethodError {
      // Fall through.
    }
    try {
      final Object? candidate = dynamicModule.app;
      if (candidate is App) {
        return candidate.rootAgent;
      }
      throw ArgumentError(
        '`app` is not an instance of `App`, found '
        '`${candidate.runtimeType}`.',
      );
    } on NoSuchMethodError {
      // Fall through.
    }

    throw ArgumentError(
      'Neither `root_agent` nor `app` was found in the agent module.',
    );
  }

  static Future<(BaseAgent, App?)> _getAgentAndAppForEval({
    BaseAgent? rootAgent,
    Object? agentModule,
    String? agentName,
    AgentModuleLoader? agentModuleLoader,
  }) async {
    App? resolvedApp;
    if (agentModule is App) {
      resolvedApp = agentModule;
    } else if (agentModule is Map && agentModule['app'] is App) {
      resolvedApp = agentModule['app'] as App;
    }

    final BaseAgent resolvedRoot = await _resolveRootAgent(
      rootAgent: rootAgent,
      agentModule: agentModule,
      agentModuleLoader: agentModuleLoader,
    );

    if (agentName == null || agentName.isEmpty) {
      return (resolvedRoot, resolvedApp);
    }

    final BaseAgent? target = resolvedRoot.findAgent(agentName);
    if (target == null) {
      throw ArgumentError('Sub-Agent `$agentName` not found.');
    }
    return (target, null);
  }

  static Future<BaseAgent> _resolveRootAgent({
    BaseAgent? rootAgent,
    Object? agentModule,
    AgentModuleLoader? agentModuleLoader,
  }) async {
    if (rootAgent != null) {
      return rootAgent;
    }

    if (agentModule != null && agentModule is! String) {
      return _extractRootAgentFromObject(agentModule);
    }

    final String normalizedModule = ((agentModule as String?) ?? '').trim();
    if (normalizedModule.isEmpty) {
      throw ArgumentError('Either rootAgent or agentModule must be provided.');
    }

    final AgentModuleLoader? loader = agentModuleLoader ?? _agentModuleLoader;
    if (loader != null) {
      return loader(normalizedModule);
    }

    final Object Function()? factory =
        _registeredAgentModules[normalizedModule];
    if (factory == null) {
      throw ArgumentError(
        'Module `$normalizedModule` is not registered. '
        'Use registerAgentModule or pass agentModuleLoader.',
      );
    }
    return _extractRootAgentFromObject(factory());
  }

  /// Converts a legacy eval dataset file into the modern EvalSet schema.
  static void migrateEvalDataToNewSchema({
    required String oldEvalDataFile,
    required String newEvalDataFile,
    String? initialSessionFile,
  }) {
    if (oldEvalDataFile.isEmpty || newEvalDataFile.isEmpty) {
      throw ArgumentError(
        'One of oldEvalDataFile or newEvalDataFile is empty.',
      );
    }

    final EvalConfig evalConfig = findConfigForTestFile(oldEvalDataFile);
    final Map<String, Object?> initialSession = _getInitialSession(
      initialSessionFile,
    );
    final EvalSet evalSet = _getEvalSetFromOldFormat(
      evalSetFile: oldEvalDataFile,
      evalConfig: evalConfig,
      initialSession: initialSession,
    );

    final File target = File(newEvalDataFile);
    target.parent.createSync(recursive: true);
    target.writeAsStringSync(
      const JsonEncoder.withIndent(
        '  ',
      ).convert(evalSet.toJson(includeNulls: false)),
    );
  }

  /// Loads an eval set from [evalSetFile] in modern or legacy JSON format.
  static EvalSet loadEvalSetFromFile({
    required String evalSetFile,
    required EvalConfig evalConfig,
    Map<String, Object?>? initialSession,
  }) {
    final Map<String, Object?> safeInitialSession =
        initialSession ?? <String, Object?>{};

    final File file = File(evalSetFile);
    if (!file.existsSync()) {
      throw ArgumentError('Eval set file `$evalSetFile` does not exist.');
    }

    final String content = file.readAsStringSync();
    final Object? decoded = jsonDecode(content);
    if (decoded is Map) {
      if (safeInitialSession.isNotEmpty) {
        throw ArgumentError(
          'Initial session should be specified as a part of EvalSet file.',
        );
      }
      try {
        return EvalSet.fromJson(_asJsonMap(decoded));
      } on Object catch (error, stackTrace) {
        Error.throwWithStackTrace(
          FormatException(
            'Failed to parse modern EvalSet JSON in `$evalSetFile`.',
            error,
          ),
          stackTrace,
        );
      }
    }

    if (decoded is List) {
      return _getEvalSetFromOldFormat(
        evalSetFile: evalSetFile,
        evalConfig: evalConfig,
        initialSession: safeInitialSession,
      );
    }

    throw ArgumentError(
      'Unsupported eval set format in `$evalSetFile`. '
      'Expected a JSON object (modern) or list (legacy).',
    );
  }

  static EvalSet _getEvalSetFromOldFormat({
    required String evalSetFile,
    required EvalConfig evalConfig,
    required Map<String, Object?> initialSession,
  }) {
    final List<Map<String, Object?>> data = _loadDataset(evalSetFile).first;
    _validateInput(<List<Map<String, Object?>>>[data], evalConfig.criteria);

    final List<dynamic> legacyContainer = <dynamic>[
      <String, Object?>{
        'name': evalSetFile,
        'data': data,
        'initial_session': initialSession,
      },
    ];

    final String evalSetId =
        'evalset_${DateTime.now().microsecondsSinceEpoch.toString()}';
    return local_eval_sets_manager.convertEvalSetToModernSchema(
      evalSetId,
      legacyContainer,
    );
  }

  static List<List<Map<String, Object?>>> _loadDataset(String inputPath) {
    final FileSystemEntityType entityType = FileSystemEntity.typeSync(
      inputPath,
    );
    if (entityType == FileSystemEntityType.notFound) {
      throw ArgumentError('Input path `$inputPath` is invalid.');
    }

    if (entityType == FileSystemEntityType.directory) {
      final List<List<Map<String, Object?>>> datasets =
          <List<Map<String, Object?>>>[];
      for (final String filePath in _discoverTestFiles(inputPath)) {
        datasets.add(_loadJsonFile(filePath));
      }
      return datasets;
    }

    return <List<Map<String, Object?>>>[_loadJsonFile(inputPath)];
  }

  static List<Map<String, Object?>> _loadJsonFile(String filePath) {
    final Object? decoded = jsonDecode(File(filePath).readAsStringSync());
    if (decoded is! List) {
      throw ArgumentError('$filePath must contain a list of dictionaries.');
    }

    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    for (final Object? row in decoded) {
      if (row is! Map) {
        throw ArgumentError('$filePath must contain a list of dictionaries.');
      }
      rows.add(_asJsonMap(row));
    }
    return rows;
  }

  static void _validateInput(
    List<List<Map<String, Object?>>> evalDataset,
    Map<String, Object?> criteria,
  ) {
    if (evalDataset.isEmpty || evalDataset.first.isEmpty) {
      throw ArgumentError('The evaluation dataset is empty.');
    }

    for (final String key in criteria.keys) {
      if (!_allowedCriteria.contains(key)) {
        throw ArgumentError(
          'Invalid criteria key: $key. Expected one of $_allowedCriteria.',
        );
      }
    }

    final List<Map<String, Object?>> sample = evalDataset.first;
    final Map<String, Object?> firstQuery = sample.first;

    if (criteria.containsKey(_toolTrajectoryScoreKey)) {
      if (!firstQuery.containsKey(_queryColumn) ||
          !firstQuery.containsKey(_expectedToolUseColumn)) {
        throw ArgumentError(
          'Samples for $_toolTrajectoryScoreKey must include `$_queryColumn` '
          'and `$_expectedToolUseColumn` keys.',
        );
      }
    }

    if (criteria.containsKey(_responseEvaluationScoreKey)) {
      if (!firstQuery.containsKey(_queryColumn)) {
        throw ArgumentError(
          'Samples for $_responseEvaluationScoreKey must include '
          '`$_queryColumn` key.',
        );
      }
    }

    if (criteria.containsKey(_responseMatchScoreKey)) {
      if (!firstQuery.containsKey(_queryColumn) ||
          !firstQuery.containsKey(_referenceColumn)) {
        throw ArgumentError(
          'Samples for $_responseMatchScoreKey must include `$_queryColumn` '
          'and `$_referenceColumn` keys.',
        );
      }
    }
  }

  static Map<String, Object?> _getInitialSession(String? initialSessionFile) {
    if (initialSessionFile == null || initialSessionFile.isEmpty) {
      return <String, Object?>{};
    }

    final File file = File(initialSessionFile);
    if (!file.existsSync()) {
      throw ArgumentError(
        'initialSessionFile `$initialSessionFile` does not exist.',
      );
    }

    final Object? decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) {
      throw ArgumentError(
        'initialSessionFile `$initialSessionFile` must contain a JSON object.',
      );
    }
    return _asJsonMap(decoded);
  }

  static List<String> _discoverTestFiles(String evalDatasetFilePathOrDir) {
    final FileSystemEntityType entityType = FileSystemEntity.typeSync(
      evalDatasetFilePathOrDir,
    );
    if (entityType == FileSystemEntityType.notFound) {
      throw ArgumentError('Input path `$evalDatasetFilePathOrDir` is invalid.');
    }

    if (entityType == FileSystemEntityType.directory) {
      final List<String> testFiles = <String>[];
      final Directory directory = Directory(evalDatasetFilePathOrDir);
      for (final FileSystemEntity entity in directory.listSync(
        recursive: true,
      )) {
        if (entity is File && entity.path.endsWith('.test.json')) {
          testFiles.add(entity.path);
        }
      }
      testFiles.sort();
      return testFiles;
    }

    return <String>[evalDatasetFilePathOrDir];
  }

  static List<Invocation> _resolveExpectedInvocations(EvalCase evalCase) {
    if (evalCase.conversation != null && evalCase.conversation!.isNotEmpty) {
      return evalCase.conversation!;
    }
    if (evalCase.expectedOutput != null || evalCase.input.isNotEmpty) {
      return <Invocation>[
        Invocation(
          userContent: <String, Object?>{
            'role': 'user',
            'parts': <Object?>[
              <String, Object?>{'text': evalCase.input},
            ],
          },
          finalResponse: <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              <String, Object?>{'text': evalCase.expectedOutput ?? ''},
            ],
          },
        ),
      ];
    }
    return <Invocation>[];
  }
}

Map<String, Object?> _asJsonMap(Object? value) {
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}
