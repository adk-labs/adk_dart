/// Local in-memory implementation of [BaseEvalService].
library;

import 'dart:async';
import 'dart:convert';

import '../agents/base_agent.dart';
import '../apps/app.dart';
import '../artifacts/artifact_util.dart' show newRewindTombstone;
import '../artifacts/base_artifact_service.dart';
import '../artifacts/in_memory_artifact_service.dart';
import '../errors/input_validation_error.dart';
import '../errors/not_found_error.dart';
import '../memory/base_memory_service.dart';
import '../platform/uuid.dart';
import '../sessions/base_session_service.dart';
import '../sessions/in_memory_session_service.dart';
import '../sessions/session.dart';
import '../types/content.dart';
import '../utils/client_labels_utils.dart';
import '../workflow/workflow.dart';
import '_sse_streaming_utils.dart';
import 'base_eval_service.dart';
import 'conversation_scenarios.dart';
import 'efficiency_evaluators.dart';
import 'eval_case.dart';
import 'eval_case_result_multi_run_aggregator.dart';
import 'eval_config.dart';
import 'eval_metric.dart';
import 'eval_metrics.dart';
import 'eval_result.dart';
import 'eval_set.dart';
import 'eval_set_results_manager.dart';
import 'eval_sets_manager.dart';
import 'evaluation_generator.dart';
import 'evaluator.dart';
import 'llm_as_judge_utils.dart';
import 'metric_evaluator_registry.dart';
import 'simulation/user_simulator.dart';
import 'simulation/user_simulator_provider.dart';

BaseAgent _coerceEvalRootAgent(Object rootAgent) {
  if (rootAgent is BaseAgent) {
    return rootAgent;
  }
  if (rootAgent is BaseNode) {
    return Workflow(
      name: rootAgent.name,
      description: rootAgent.description,
      nodes: <BaseNode>[rootAgent],
      edges: <Edge>[Edge(fromNode: START, toNode: rootAgent)],
    );
  }
  throw ArgumentError.value(
    rootAgent,
    'rootAgent',
    'Expected a BaseAgent or BaseNode.',
  );
}

/// Prefix used for generated evaluation session IDs.
const String evalSessionIdPrefix = 'adk-eval-session-';

String _defaultEvalSessionIdSupplier() => '$evalSessionIdPrefix${newUuid()}';

EvalCase _withoutPinnedSessionId(EvalCase evalCase) {
  final SessionInput? sessionInput = evalCase.sessionInput;
  if (sessionInput == null ||
      sessionInput.sessionId == null ||
      sessionInput.sessionId!.isEmpty) {
    return evalCase;
  }
  return EvalCase(
    evalId: evalCase.evalId,
    input: evalCase.input,
    expectedOutput: evalCase.expectedOutput,
    conversation: evalCase.conversation,
    conversationScenario: evalCase.conversationScenario,
    sessionInput: SessionInput(
      appName: sessionInput.appName,
      userId: sessionInput.userId,
      state: sessionInput.state,
      sessionId: null,
      events: sessionInput.events,
    ),
    creationTimestamp: evalCase.creationTimestamp,
    rubrics: evalCase.rubrics,
  );
}

Future<void> _copySessionArtifacts(
  BaseArtifactService artifactService, {
  required String appName,
  required String userId,
  required String fromSessionId,
  required String toSessionId,
}) async {
  final List<String> filenames;
  try {
    filenames = await artifactService.listArtifactKeys(
      appName: appName,
      userId: userId,
      sessionId: fromSessionId,
    );
  } on InputValidationError {
    // A scope the artifact service rejects cannot hold artifacts to copy.
    return;
  }
  for (final String filename in filenames) {
    if (filename.startsWith('user:')) {
      continue;
    }
    final List<ArtifactVersion> artifactVersions = await artifactService
        .listArtifactVersions(
          appName: appName,
          userId: userId,
          filename: filename,
          sessionId: fromSessionId,
        );
    final List<ArtifactVersion> sortedVersions =
        List<ArtifactVersion>.from(artifactVersions)
          ..sort((ArtifactVersion a, ArtifactVersion b) {
            return a.version.compareTo(b.version);
          });
    for (final ArtifactVersion artifactVersion in sortedVersions) {
      final Part? artifact = await artifactService.loadArtifact(
        appName: appName,
        userId: userId,
        filename: filename,
        sessionId: fromSessionId,
        version: artifactVersion.version,
      );
      await artifactService.saveArtifact(
        appName: appName,
        userId: userId,
        filename: filename,
        artifact: artifact ?? newRewindTombstone(),
        sessionId: toSessionId,
        customMetadata: artifactVersion.customMetadata,
      );
    }
  }
}

EvalJsonMap _copyRubricMap(EvalJsonMap source) {
  return EvalJsonMap.from(
    jsonDecode(jsonEncode(source)) as Map<String, Object?>,
  );
}

bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) {
      return false;
    }
    for (final MapEntry<Object?, Object?> entry in a.entries) {
      if (!b.containsKey(entry.key) ||
          !_deepEquals(entry.value, b[entry.key])) {
        return false;
      }
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i += 1) {
      if (!_deepEquals(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

bool _rubricMapsEqual(EvalJsonMap a, EvalJsonMap b) {
  return _deepEquals(a, b);
}

List<Invocation> _prepareActualInvocationsWithRubrics({
  required EvalCase? evalCase,
  required List<Invocation>? expectedInvocations,
  required List<Invocation> actualInvocations,
}) {
  final List<EvalJsonMap> caseRubrics = evalCase?.rubrics ?? const <EvalJsonMap>[];
  final Set<String> caseRubricIds = <String>{};
  for (final EvalJsonMap rubric in caseRubrics) {
    final String rubricId = '${rubric['rubric_id'] ?? rubric['rubricId'] ?? ''}';
    if (rubricId.isNotEmpty && !caseRubricIds.add(rubricId)) {
      throw ArgumentError("Rubric with rubric_id '$rubricId' already exists.");
    }
  }

  final List<Invocation> prepared = <Invocation>[];
  for (int i = 0; i < actualInvocations.length; i += 1) {
    final Invocation actual = actualInvocations[i];
    final Invocation? expected =
        expectedInvocations != null && i < expectedInvocations.length
        ? expectedInvocations[i]
        : null;
    final List<EvalJsonMap> turnRubrics =
        expected?.rubrics ?? const <EvalJsonMap>[];

    final List<EvalJsonMap> evalRubrics = <EvalJsonMap>[...caseRubrics];
    final Set<String> seenEvalIds = Set<String>.from(caseRubricIds);
    for (final EvalJsonMap rubric in turnRubrics) {
      final String rubricId =
          '${rubric['rubric_id'] ?? rubric['rubricId'] ?? ''}';
      if (rubricId.isNotEmpty && !seenEvalIds.add(rubricId)) {
        throw ArgumentError(
          "Rubric with rubric_id '$rubricId' already exists.",
        );
      }
      evalRubrics.add(rubric);
    }

    final Map<String, EvalJsonMap> existingById = <String, EvalJsonMap>{};
    final List<EvalJsonMap> mergedRubrics = <EvalJsonMap>[];
    for (final EvalJsonMap rubric in actual.rubrics) {
      final String rubricId =
          '${rubric['rubric_id'] ?? rubric['rubricId'] ?? ''}';
      if (rubricId.isNotEmpty) {
        if (existingById.containsKey(rubricId)) {
          throw ArgumentError(
            "Rubric with rubric_id '$rubricId' already exists.",
          );
        }
        existingById[rubricId] = rubric;
      }
      mergedRubrics.add(_copyRubricMap(rubric));
    }

    for (final EvalJsonMap rubric in evalRubrics) {
      final String rubricId =
          '${rubric['rubric_id'] ?? rubric['rubricId'] ?? ''}';
      if (rubricId.isEmpty) {
        mergedRubrics.add(_copyRubricMap(rubric));
        continue;
      }
      final EvalJsonMap? existing = existingById[rubricId];
      if (existing == null) {
        final EvalJsonMap copy = _copyRubricMap(rubric);
        existingById[rubricId] = copy;
        mergedRubrics.add(copy);
      } else if (!_rubricMapsEqual(existing, rubric)) {
        throw ArgumentError(
          "Rubric with rubric_id '$rubricId' already exists.",
        );
      }
    }

    prepared.add(
      Invocation(
        invocationId: actual.invocationId,
        userContent: actual.userContent,
        finalResponse: actual.finalResponse,
        intermediateData: actual.intermediateData,
        creationTimestamp: actual.creationTimestamp,
        rubrics: mergedRubrics,
        duration: actual.duration,
        modelDuration: actual.modelDuration,
        toolDuration: actual.toolDuration,
        timeToFirstResponseToken: actual.timeToFirstResponseToken,
        appDetails: actual.appDetails,
      )..inferenceCallCount = actual.inferenceCallCount,
    );
  }
  return prepared;
}

/// Local evaluation service that runs eval cases with an in-memory runner.
class LocalEvalService extends BaseEvalService {
  /// Creates a local eval service bound to [rootAgent] ([BaseAgent] or [BaseNode]).
  LocalEvalService({
    required Object rootAgent,
    String appName = 'eval_app',
    EvalSetsManager? evalSetsManager,
    EvalSetResultsManager? evalSetResultsManager,
    BaseSessionService? sessionService,
    BaseArtifactService? artifactService,
    BaseMemoryService? memoryService,
    MetricEvaluatorRegistry? metricEvaluatorRegistry,
    String Function()? sessionIdSupplier,
    UserSimulatorProvider? userSimulatorProvider,
    App? app,
  }) : _rootAgent = _coerceEvalRootAgent(rootAgent),
       _app = app,
       _defaultAppName = app?.name ?? appName,
       _sessionService = sessionService ?? InMemorySessionService(),
       _artifactService = artifactService ?? InMemoryArtifactService(),
       _memoryService = memoryService,
       _evalSetsManager = evalSetsManager,
       _evalSetResultsManager = evalSetResultsManager,
       _metricEvaluatorRegistry =
           metricEvaluatorRegistry ?? defaultMetricEvaluatorRegistry,
       _sessionIdSupplier = sessionIdSupplier ?? _defaultEvalSessionIdSupplier,
       _userSimulatorProvider =
           userSimulatorProvider ?? UserSimulatorProvider();

  final BaseAgent _rootAgent;
  final App? _app;
  final String _defaultAppName;
  final BaseSessionService _sessionService;
  final BaseArtifactService _artifactService;
  final BaseMemoryService? _memoryService;
  final EvalSetsManager? _evalSetsManager;
  final EvalSetResultsManager? _evalSetResultsManager;
  final MetricEvaluatorRegistry _metricEvaluatorRegistry;
  final String Function() _sessionIdSupplier;
  final UserSimulatorProvider _userSimulatorProvider;

  /// Session service used to store and retrieve evaluation sessions.
  BaseSessionService get sessionService => _sessionService;

  @override
  Stream<InferenceResult> performInference(InferenceRequest request) async* {
    final int numRuns = request.inferenceConfig.numRuns;
    final int parallelism = request.inferenceConfig.parallelism;
    if (parallelism < 1) {
      throw ArgumentError(
        '`parallelism` must be at least 1, got $parallelism.',
      );
    }
    final bool enableSseStreaming = request.inferenceConfig.enableSseStreaming;
    if (request.inferenceConfig.useLive && enableSseStreaming) {
      throw ArgumentError(
        'Cannot combine use_live=true with enable_sse_streaming=true.',
      );
    }
    validateEnableSseStreaming(enableSseStreaming);

    List<EvalCase> resolvedEvalCases = request.evalCases;
    if (resolvedEvalCases.isEmpty &&
        _evalSetsManager != null &&
        request.evalSetId.isNotEmpty) {
      final EvalSet? evalSet = await _evalSetsManager.getEvalSet(
        request.appName,
        request.evalSetId,
      );
      if (evalSet == null) {
        throw NotFoundError(
          'Eval set with id ${request.evalSetId} not found for app '
          '${request.appName}',
        );
      }
      final Set<String>? filterIds =
          request.evalCaseIds != null && request.evalCaseIds!.isNotEmpty
          ? request.evalCaseIds!.toSet()
          : null;
      resolvedEvalCases = filterIds == null
          ? evalSet.evalCases
          : evalSet.evalCases
                .where((EvalCase c) => filterIds.contains(c.evalId))
                .toList(growable: false);
    }

    List<(EvalCase, String?)> casesToRun = resolvedEvalCases
        .map<(EvalCase, String?)>((EvalCase c) => (c, null))
        .toList(growable: false);
    if (numRuns > 1) {
      casesToRun = resolvedEvalCases
          .map<(EvalCase, String?)>(
            (EvalCase c) => (
              _withoutPinnedSessionId(c),
              c.sessionInput?.sessionId,
            ),
          )
          .toList(growable: false);
    }

    Future<InferenceResult> runOne(
      EvalCase evalCase,
      int rep,
      String? artifactSourceSessionId,
    ) async {
      final int? repetitionIndex = numRuns > 1 ? rep : null;
      final SessionInput? initialSession = evalCase.sessionInput;
      final String? pinnedSessionId = initialSession?.sessionId;
      final String? generatedSessionId =
          (pinnedSessionId != null && pinnedSessionId.isNotEmpty)
          ? null
          : _sessionIdSupplier();
      final String sessionId =
          (pinnedSessionId != null && pinnedSessionId.isNotEmpty)
          ? pinnedSessionId
          : generatedSessionId!;
      final String effectiveAppName = request.appName.isNotEmpty
          ? request.appName
          : _defaultAppName;

      try {
        if (artifactSourceSessionId != null &&
            artifactSourceSessionId.isNotEmpty &&
            generatedSessionId != null &&
            generatedSessionId.isNotEmpty) {
          final String artifactAppName =
              initialSession?.appName != null &&
                  initialSession!.appName.isNotEmpty
              ? initialSession.appName
              : effectiveAppName;
          final String artifactUserId =
              initialSession?.userId != null &&
                  initialSession!.userId.isNotEmpty
              ? initialSession.userId
              : request.userId;
          await _copySessionArtifacts(
            _artifactService,
            appName: artifactAppName,
            userId: artifactUserId,
            fromSessionId: artifactSourceSessionId,
            toSessionId: generatedSessionId,
          );
        }
        final List<Invocation> inferences = await _runWithEvalClientLabel(() {
          final UserSimulator? userSimulator =
              (evalCase.conversation != null ||
                  evalCase.conversationScenario != null)
              ? _userSimulatorProvider.provide(evalCase)
              : null;
          if (request.inferenceConfig.useLive) {
            return EvaluationGenerator.generateInferencesFromRootAgentLive(
              rootAgent: _rootAgent,
              userSimulator: userSimulator,
              evalCase: evalCase,
              initialSession: initialSession,
              sessionId: generatedSessionId,
              sessionService: _sessionService,
              artifactService: _artifactService,
              memoryService: _memoryService,
              liveTimeoutSeconds: request.inferenceConfig.liveTimeoutSeconds,
              app: _app,
              appName: effectiveAppName,
              userId: request.userId,
            );
          }
          return EvaluationGenerator.generateInferencesFromRootAgent(
            rootAgent: _rootAgent,
            userSimulator: userSimulator,
            evalCase: evalCase,
            initialSession: initialSession,
            sessionId: generatedSessionId,
            sessionService: _sessionService,
            artifactService: _artifactService,
            memoryService: _memoryService,
            app: _app,
            appName: effectiveAppName,
            userId: request.userId,
            enableSseStreaming: enableSseStreaming,
          );
        });
        final String response = _finalAgentTextFromInvocations(inferences);
        return InferenceResult(
          appName: request.appName,
          evalSetId: request.evalSetId,
          evalCaseId: evalCase.evalId,
          userInput: evalCase.input,
          inferences: inferences,
          responseText: response,
          sessionId: sessionId,
          status: InferenceStatus.success,
          repetitionIndex: repetitionIndex,
        );
      } catch (error) {
        return InferenceResult(
          appName: request.appName,
          evalSetId: request.evalSetId,
          evalCaseId: evalCase.evalId,
          userInput: evalCase.input,
          sessionId: sessionId,
          status: InferenceStatus.failure,
          errorMessage: '$error',
          repetitionIndex: repetitionIndex,
        );
      }
    }

    final List<(EvalCase, int, String?)> tasks = <(EvalCase, int, String?)>[
      for (final (EvalCase evalCase, String? artifactSourceSessionId)
          in casesToRun)
        for (int rep = 0; rep < numRuns; rep += 1)
          (evalCase, rep, artifactSourceSessionId),
    ];

    if (parallelism == 1 || tasks.length <= 1) {
      for (final (EvalCase evalCase, int rep, String? artifactSourceSessionId)
          in tasks) {
        yield await runOne(evalCase, rep, artifactSourceSessionId);
      }
      return;
    }

    final List<InferenceResult?> results = List<InferenceResult?>.filled(
      tasks.length,
      null,
    );
    int nextIndex = 0;
    Future<void> worker() async {
      while (true) {
        final int current = nextIndex;
        if (current >= tasks.length) {
          return;
        }
        nextIndex += 1;
        final (EvalCase evalCase, int rep, String? artifactSourceSessionId) =
            tasks[current];
        results[current] = await runOne(
          evalCase,
          rep,
          artifactSourceSessionId,
        );
      }
    }

    final int workerCount = parallelism < tasks.length
        ? parallelism
        : tasks.length;
    await Future.wait(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
    for (final InferenceResult? result in results) {
      if (result != null) {
        yield result;
      }
    }
  }

  @override
  Stream<EvalCaseResult> evaluate(EvaluateRequest request) async* {
    final int parallelism = request.evaluateConfig.parallelism;
    if (parallelism < 1) {
      throw ArgumentError(
        '`parallelism` must be at least 1, got $parallelism.',
      );
    }

    final List<InferenceResult> items = request.inferenceResults;
    if (items.isEmpty) {
      return;
    }

    final Map<String, List<(String, EvalCaseResult)>> resultsBySet =
        <String, List<(String, EvalCaseResult)>>{};

    void recordForPersistence(InferenceResult inference, EvalCaseResult result) {
      final String appName = inference.appName.isNotEmpty
          ? inference.appName
          : _defaultAppName;
      resultsBySet
          .putIfAbsent(inference.evalSetId, () => <(String, EvalCaseResult)>[])
          .add((appName, result));
    }

    if (parallelism == 1 || items.length == 1) {
      for (final InferenceResult inference in items) {
        final EvalCaseResult evalCaseResult =
            await _evaluateSingleInferenceResult(
              inference: inference,
              request: request,
            );
        recordForPersistence(inference, evalCaseResult);
        yield evalCaseResult;
      }
    } else {
      final List<EvalCaseResult?> results = List<EvalCaseResult?>.filled(
        items.length,
        null,
      );
      int nextIndex = 0;
      Future<void> worker() async {
        while (true) {
          final int current = nextIndex;
          if (current >= items.length) {
            return;
          }
          nextIndex += 1;
          results[current] = await _evaluateSingleInferenceResult(
            inference: items[current],
            request: request,
          );
        }
      }

      final int workerCount =
          parallelism < items.length ? parallelism : items.length;
      await Future.wait(
        List<Future<void>>.generate(workerCount, (_) => worker()),
      );
      for (int i = 0; i < results.length; i += 1) {
        final EvalCaseResult? result = results[i];
        if (result != null) {
          recordForPersistence(items[i], result);
          yield result;
        }
      }
    }

    if (_evalSetResultsManager != null) {
      final MultiRunConfig? multiRunConfig =
          request.evaluateConfig.multiRunConfig;
      for (final MapEntry<String, List<(String, EvalCaseResult)>> entry
          in resultsBySet.entries) {
        final String evalSetId =
            entry.key.isEmpty ? 'default' : entry.key;
        final String appName = entry.value.first.$1;
        final List<EvalCaseResult> cases = <EvalCaseResult>[
          for (final (String _, EvalCaseResult item) in entry.value) item,
        ];
        final bool hasMultipleRuns =
            cases.length > <String>{for (final EvalCaseResult c in cases) c.evalId}.length;
        if (multiRunConfig != null || hasMultipleRuns) {
          final List<MultiRunCaseSummary> summaries = summarizeEvalCaseResults(
            cases,
            multiRunConfig: multiRunConfig,
          );
          await _evalSetResultsManager.saveEvalSetResult(
            appName,
            evalSetId,
            cases,
            multiRunCaseSummaries: summaries,
          );
        } else {
          await _evalSetResultsManager.saveEvalSetResult(
            appName,
            evalSetId,
            cases,
          );
        }
      }
    }
  }

  Future<EvalCaseResult> _evaluateSingleInferenceResult({
    required InferenceResult inference,
    required EvaluateRequest request,
  }) async {
    EvalCase? evalCase = request.evalCasesById[inference.evalCaseId];
    if (evalCase == null &&
        _evalSetsManager != null &&
        inference.evalSetId.isNotEmpty) {
      evalCase = await _evalSetsManager.getEvalCase(
        inference.appName,
        inference.evalSetId,
        inference.evalCaseId,
      );
    }

    if (inference.status == InferenceStatus.failure) {
      final Session? sessionDetails = await _lookupSessionDetails(
        sessionId: inference.sessionId,
        evalCase: evalCase,
        inferenceAppName: inference.appName,
      );
      final (String _, String defaultSessionUserId) =
          getEvalSessionAppNameAndUserId(evalCase?.sessionInput);
      return EvalCaseResult(
        evalSetId: inference.evalSetId,
        evalCaseId: inference.evalCaseId,
        metrics: const <EvalMetricResult>[],
        overallEvalMetricResults: const <EvalMetricResultSpec>[],
        finalEvalStatus: EvalStatus.failed,
        sessionId: inference.sessionId ?? '',
        sessionDetails: sessionDetails,
        userId: sessionDetails?.userId ?? defaultSessionUserId,
        repetitionIndex: inference.repetitionIndex,
      );
    }

    final String expected = evalCase?.expectedOutput ?? '';
    final String actual = inference.responseText ?? '';
    final String expectedNormalized = expected.trim().toLowerCase();
    final String actualNormalized = actual.trim().toLowerCase();

    final List<EvalMetricResult> metrics = <EvalMetricResult>[];
    for (final EvalMetric metric in request.evaluateConfig.evalMetrics) {
      switch (metric) {
        case EvalMetric.finalResponseExactMatch:
          final bool match =
              expectedNormalized.isNotEmpty &&
              actualNormalized == expectedNormalized;
          metrics.add(
            EvalMetricResult(
              metric: metric,
              score: match ? 1 : 0,
              passed: match,
              detail: 'Exact match against expected output.',
            ),
          );
          break;
        case EvalMetric.finalResponseContains:
          final bool contains =
              expectedNormalized.isNotEmpty &&
              actualNormalized.contains(expectedNormalized);
          metrics.add(
            EvalMetricResult(
              metric: metric,
              score: contains ? 1 : 0,
              passed: contains,
              detail: 'Response contains expected output.',
            ),
          );
          break;
      }
    }

    final List<EvalMetricResultSpec> overallEvalMetricResults =
        <EvalMetricResultSpec>[];
    final List<EvalMetricResultPerInvocation> evalMetricResultPerInvocation =
        <EvalMetricResultPerInvocation>[];

    if (request.evaluateConfig.evalMetricSpecs.isNotEmpty) {
      final List<Invocation> actualInvocations =
          inference.inferences ??
          <Invocation>[
            Invocation(
              userContent: <String, Object?>{
                'role': 'user',
                'parts': <Object?>[
                  <String, Object?>{'text': inference.userInput},
                ],
              },
              finalResponse: inference.responseText == null
                  ? null
                  : <String, Object?>{
                      'role': 'model',
                      'parts': <Object?>[
                        <String, Object?>{'text': inference.responseText},
                      ],
                    },
            ),
          ];
      final List<Invocation>? expectedInvocations = evalCase?.conversation;
      if (inference.inferences != null &&
          evalCase != null &&
          evalCase.conversationScenario == null &&
          expectedInvocations != null &&
          actualInvocations.length != expectedInvocations.length) {
        throw ArgumentError(
          'Inferences should match conversations in eval case. Found '
          '${actualInvocations.length} inferences and '
          '${expectedInvocations.length} conversations in eval case.',
        );
      }

      final List<Invocation> scoringInvocations =
          _prepareActualInvocationsWithRubrics(
            evalCase: evalCase,
            expectedInvocations: expectedInvocations,
            actualInvocations: actualInvocations,
          );

      for (int idx = 0; idx < scoringInvocations.length; idx += 1) {
        evalMetricResultPerInvocation.add(
          EvalMetricResultPerInvocation(
            actualInvocation: scoringInvocations[idx],
            expectedInvocation:
                expectedInvocations != null && idx < expectedInvocations.length
                ? expectedInvocations[idx]
                : null,
            evalMetricResults: <EvalMetricResultSpec>[],
          ),
        );
      }

      for (final EvalMetricSpec spec
          in request.evaluateConfig.evalMetricSpecs) {
        EvaluationResult evaluationResult;
        try {
          evaluationResult = await _runWithEvalClientLabel(
            () => _evaluateMetric(
              evalMetric: spec,
              actualInvocations: scoringInvocations,
              expectedInvocations: expectedInvocations,
              conversationScenario: evalCase?.conversationScenario,
            ),
          );
        } catch (_) {
          evaluationResult = EvaluationResult(
            overallEvalStatus: EvalStatus.notEvaluated,
          );
        }

        final double? score = evaluationResult.overallScore;
        final double threshold =
            spec.threshold ?? spec.criterion?.threshold ?? 0.0;
        final EvalStatus evalStatus =
            evaluationResult.overallEvalStatus != EvalStatus.notEvaluated
            ? evaluationResult.overallEvalStatus
            : (score != null
                  ? (score >= threshold
                        ? EvalStatus.passed
                        : EvalStatus.failed)
                  : EvalStatus.notEvaluated);
        overallEvalMetricResults.add(
          EvalMetricResultSpec(
            metricName: spec.metricName,
            threshold: spec.threshold,
            criterion: spec.criterion,
            customFunctionPath: spec.customFunctionPath,
            score: score,
            evalStatus: evalStatus,
            details: EvalMetricResultDetails(
              rubricScores: evaluationResult.overallRubricScores,
              tokenUsageDetails: evaluationResult.overallTokenUsageDetails,
              durationDetails: evaluationResult.overallDurationDetails,
            ),
          ),
        );
        metrics.add(
          EvalMetricResult(
            metric: EvalMetric.finalResponseExactMatch,
            metricNameOverride: spec.metricName,
            score: score ?? 0.0,
            threshold: spec.threshold,
            evalStatus: evalStatus,
            passed: evalStatus == EvalStatus.passed,
          ),
        );

        if (evaluationResult.overallEvalStatus != EvalStatus.notEvaluated &&
            evaluationResult.overallEvalStatus != EvalStatus.informational &&
            evaluationResult.perInvocationResults.length !=
                evalMetricResultPerInvocation.length) {
          throw ArgumentError(
            'Eval metric should return results for each invocation. Found '
            '${evaluationResult.perInvocationResults.length} results for '
            '${evalMetricResultPerInvocation.length} invocations.',
          );
        }

        final bool hasPerInvocation =
            evaluationResult.perInvocationResults.length ==
            evalMetricResultPerInvocation.length;
        for (int idx = 0; idx < evalMetricResultPerInvocation.length; idx += 1) {
          final PerInvocationResult invResult = hasPerInvocation
              ? evaluationResult.perInvocationResults[idx]
              : PerInvocationResult(
                  actualInvocation:
                      evalMetricResultPerInvocation[idx].actualInvocation,
                );
          evalMetricResultPerInvocation[idx].evalMetricResults.add(
            EvalMetricResultSpec(
              metricName: spec.metricName,
              threshold: spec.threshold,
              criterion: spec.criterion,
              customFunctionPath: spec.customFunctionPath,
              score: invResult.score,
              evalStatus: invResult.evalStatus,
              details: EvalMetricResultDetails(
                rationale: invResult.rationale,
                rubricScores: invResult.rubricScores,
                tokenUsageDetails: invResult.tokenUsageDetails,
                durationDetails: invResult.durationDetails,
                metadata: invResult.metadata,
              ),
            ),
          );
        }
      }
    }

    EvalStatus? finalStatus;
    if (overallEvalMetricResults.isNotEmpty) {
      finalStatus = _generateFinalEvalStatus(overallEvalMetricResults);
    }

    final Session? sessionDetails = await _lookupSessionDetails(
      sessionId: inference.sessionId,
      evalCase: evalCase,
      inferenceAppName: inference.appName,
    );
    final (String _, String defaultSessionUserId) =
        getEvalSessionAppNameAndUserId(evalCase?.sessionInput);

    return EvalCaseResult(
      evalSetId: inference.evalSetId,
      evalCaseId: inference.evalCaseId,
      metrics: metrics,
      overallEvalMetricResults: overallEvalMetricResults.isEmpty
          ? null
          : overallEvalMetricResults,
      evalMetricResultPerInvocation: evalMetricResultPerInvocation,
      finalEvalStatus: finalStatus ?? EvalStatus.notEvaluated,
      sessionId: inference.sessionId ?? '',
      sessionDetails: sessionDetails,
      userId: sessionDetails?.userId ?? defaultSessionUserId,
      repetitionIndex: inference.repetitionIndex,
    );
  }

  Future<Session?> _lookupSessionDetails({
    required String? sessionId,
    required EvalCase? evalCase,
    required String inferenceAppName,
  }) async {
    if (sessionId == null || sessionId.isEmpty) {
      return null;
    }
    final (String primaryAppName, String primaryUserId) =
        getEvalSessionAppNameAndUserId(evalCase?.sessionInput);
    final List<(String, String)> candidates = <(String, String)>[
      (primaryAppName, primaryUserId),
      if (evalCase?.sessionInput == null) ...<(String, String)>[
        (inferenceAppName, primaryUserId),
        (_defaultAppName, primaryUserId),
      ],
    ];
    final Set<(String, String)> seen = <(String, String)>{};
    for (final (String appName, String userId) in candidates) {
      if (!seen.add((appName, userId))) {
        continue;
      }
      final Session? found = await _sessionService.getSession(
        appName: appName,
        userId: userId,
        sessionId: sessionId,
      );
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  Future<T> _runWithEvalClientLabel<T>(Future<T> Function() action) {
    if (getClientLabels().contains(evalClientLabel)) {
      return action();
    }
    return clientLabelContext(evalClientLabel, action);
  }

  EvalStatus _generateFinalEvalStatus(
    List<EvalMetricResultSpec> overallEvalMetricResults,
  ) {
    EvalStatus finalEvalStatus = EvalStatus.notEvaluated;
    for (final EvalMetricResultSpec result in overallEvalMetricResults) {
      if (result.evalStatus == EvalStatus.passed) {
        finalEvalStatus = EvalStatus.passed;
      } else if (result.evalStatus == EvalStatus.notEvaluated ||
          result.evalStatus == EvalStatus.informational) {
        continue;
      } else if (result.evalStatus == EvalStatus.failed) {
        finalEvalStatus = EvalStatus.failed;
        break;
      }
    }
    return finalEvalStatus;
  }

  Future<EvaluationResult> _evaluateMetric({
    required EvalMetricSpec evalMetric,
    required List<Invocation> actualInvocations,
    required List<Invocation>? expectedInvocations,
    required ConversationScenario? conversationScenario,
  }) async {
    final Evaluator metricEvaluator = _metricEvaluatorRegistry.getEvaluator(
      evalMetric,
    );
    return Future<EvaluationResult>(() async {
      final FutureOr<EvaluationResult> result = metricEvaluator
          .evaluateInvocations(
            actualInvocations: actualInvocations,
            expectedInvocations: expectedInvocations,
            conversationScenario: conversationScenario,
          );
      return await result;
    });
  }

  String _finalAgentTextFromInvocations(List<Invocation> invocations) {
    for (int i = invocations.length - 1; i >= 0; i -= 1) {
      final String? text = getTextFromContent(invocations[i].finalResponse);
      if (text != null && text.trim().isNotEmpty) {
        return text.trim();
      }
    }
    return '';
  }
}
