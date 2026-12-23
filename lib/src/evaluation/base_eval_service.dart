/// Base contracts for inference and metric evaluation services.
library;

import 'eval_case.dart';
import 'constants.dart';
import 'eval_metric.dart';
import 'eval_result.dart';

/// Options that control how inference is generated for eval cases.
class InferenceConfig {
  /// Creates inference configuration.
  const InferenceConfig({
    this.useLive = false,
    this.liveTimeoutSeconds = defaultLiveTimeoutSeconds,
    this.numRuns = 1,
    this.parallelism = 4,
    this.labels,
    this.enableSseStreaming = false,
  }) : assert(numRuns >= 1, 'Input should be greater than or equal to 1'),
       assert(
         !(useLive && enableSseStreaming),
         'InferenceConfig cannot combine use_live=true with '
         'enable_sse_streaming=true.',
       );

  /// Whether to use bidirectional live streaming inference.
  final bool useLive;

  /// Timeout for waiting for model turn completion in live mode.
  final int liveTimeoutSeconds;

  /// Number of times to run each eval case during inference.
  final int numRuns;

  /// Maximum number of eval cases or repetitions to run in parallel.
  final int parallelism;

  /// Optional key-value labels attached to the inference run.
  final Map<String, String>? labels;

  /// Whether to stream non-live inference over SSE to measure turn TTFT.
  ///
  /// Cannot be combined with [useLive].
  final bool enableSseStreaming;

  /// Creates a copy of this configuration with the given fields replaced.
  InferenceConfig copyWith({
    bool? useLive,
    int? liveTimeoutSeconds,
    int? numRuns,
    int? parallelism,
    Map<String, String>? labels,
    bool? enableSseStreaming,
  }) {
    final bool nextUseLive = useLive ?? this.useLive;
    final bool nextEnableSseStreaming =
        enableSseStreaming ?? this.enableSseStreaming;
    if (nextUseLive && nextEnableSseStreaming) {
      throw ArgumentError(
        'InferenceConfig cannot combine use_live=true with '
        'enable_sse_streaming=true.',
      );
    }
    return InferenceConfig(
      useLive: nextUseLive,
      liveTimeoutSeconds: liveTimeoutSeconds ?? this.liveTimeoutSeconds,
      numRuns: numRuns ?? this.numRuns,
      parallelism: parallelism ?? this.parallelism,
      labels: labels ?? this.labels,
      enableSseStreaming: nextEnableSseStreaming,
    );
  }

  /// Decodes an [InferenceConfig] from JSON.
  factory InferenceConfig.fromJson(Map<String, Object?> json) {
    final Object? rawNumRuns = json['numRuns'] ?? json['num_runs'];
    final Object? rawParallelism = json['parallelism'];
    final Object? rawLabels = json['labels'];
    final Object? rawEnableSseStreaming = json.containsKey('enableSseStreaming')
        ? json['enableSseStreaming']
        : json['enable_sse_streaming'];
    if (rawEnableSseStreaming != null && rawEnableSseStreaming is! bool) {
      throw ArgumentError(
        'InferenceConfig.enable_sse_streaming must be a bool.',
      );
    }
    final bool useLive =
        ((json['useLive'] ?? json['use_live']) as bool?) ?? false;
    final bool enableSseStreaming = (rawEnableSseStreaming as bool?) ?? false;
    if (useLive && enableSseStreaming) {
      throw ArgumentError(
        'InferenceConfig cannot combine use_live=true with '
        'enable_sse_streaming=true.',
      );
    }
    return InferenceConfig(
      useLive: useLive,
      liveTimeoutSeconds:
          ((json['liveTimeoutSeconds'] ?? json['live_timeout_seconds'])
              as int?) ??
          defaultLiveTimeoutSeconds,
      numRuns: rawNumRuns is int ? rawNumRuns : 1,
      parallelism: rawParallelism is int ? rawParallelism : 4,
      labels: rawLabels is Map
          ? rawLabels.map(
              (Object? k, Object? v) => MapEntry('$k', '$v'),
            )
          : null,
      enableSseStreaming: enableSseStreaming,
    );
  }

  /// Encodes this configuration to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'use_live': useLive,
      'live_timeout_seconds': liveTimeoutSeconds,
      'num_runs': numRuns,
      'parallelism': parallelism,
      if (labels != null) 'labels': labels,
      'enable_sse_streaming': enableSseStreaming,
    };
  }
}

/// Input for evaluation inference runs.
class InferenceRequest {
  /// Creates an inference request.
  InferenceRequest({
    required this.appName,
    this.evalSetId = '',
    List<EvalCase>? evalCases,
    this.evalCaseIds,
    this.userId = 'eval_user',
    InferenceConfig? inferenceConfig,
  }) : evalCases = evalCases ?? const <EvalCase>[],
       inferenceConfig = inferenceConfig ?? InferenceConfig();

  /// App module name used for execution.
  final String appName;

  /// Eval set identifier used when resolving cases from an `EvalSetsManager`.
  final String evalSetId;

  /// Evaluation cases to run through the app.
  final List<EvalCase> evalCases;

  /// Optional subset of eval case IDs to run from [evalSetId].
  final List<String>? evalCaseIds;

  /// User identifier used for generated sessions.
  final String userId;

  /// Inference runtime options.
  final InferenceConfig inferenceConfig;
}

/// Input for metric evaluation after inference completes.
class EvaluateRequest {
  /// Creates an evaluation request.
  EvaluateRequest({
    required this.inferenceResults,
    Map<String, EvalCase>? evalCasesById,
    required this.evaluateConfig,
  }) : evalCasesById = evalCasesById ?? const <String, EvalCase>{};

  /// Inference outputs to score.
  final List<InferenceResult> inferenceResults;

  /// Eval cases indexed by case identifier.
  final Map<String, EvalCase> evalCasesById;

  /// Metric configuration to apply.
  final EvaluateConfig evaluateConfig;
}

/// Runs inference and metric scoring pipelines for eval workloads.
abstract class BaseEvalService {
  /// Executes agent inference for each case in [request].
  Stream<InferenceResult> performInference(InferenceRequest request);

  /// Scores inference outputs using the criteria in [request].
  Stream<EvalCaseResult> evaluate(EvaluateRequest request);
}
