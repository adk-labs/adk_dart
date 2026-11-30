/// OpenTelemetry-compatible ADK metric recording helpers.
library;

import 'dart:convert';

import '../errors/tool_execution_error.dart';
import '../events/event.dart';
import '../models/cache_metadata.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../types/content.dart';
import '../utils/system_environment/system_environment.dart';
import '_adk_attributes.dart';
import '_genai_instrumentor.dart';
import '_hallucination.dart';
import 'tracing.dart' show TelemetryConfig;

/// Metric name for client token usage.
const String genAiClientTokenUsageMetric = 'gen_ai.client.token.usage';

/// Metric name for inference chunk durations.
const String genAiClientInferenceChunkDurationMetric =
    'gen_ai.client.inference.time_per_output_chunk';

/// Metric name for time per output inference chunk.
const String genAiClientInferenceTimePerOutputChunkMetric =
    'gen_ai.client.inference.time_per_output_chunk';

/// Metric name for time to first inference chunk.
const String genAiClientOperationTimeToFirstChunkMetric =
    'gen_ai.client.inference.time_to_first_chunk';

/// Metric name for time to first inference chunk (semconv-aligned).
const String genAiClientInferenceTimeToFirstChunkMetric =
    'gen_ai.client.inference.time_to_first_chunk';

/// Metric name for agent invocation durations.
const String genAiAgentInvocationDurationMetric =
    'gen_ai.invoke_agent.duration';

/// Metric name for agent invocation durations (semconv-aligned).
const String genAiInvokeAgentDurationMetric = 'gen_ai.invoke_agent.duration';

/// Metric name for workflow invocation durations.
const String genAiWorkflowInvocationDurationMetric =
    'gen_ai.invoke_workflow.duration';

/// Metric name for workflow invocation durations (semconv-aligned).
const String genAiInvokeWorkflowDurationMetric =
    'gen_ai.invoke_workflow.duration';

/// Metric name for tool execution durations.
const String genAiToolExecutionDurationMetric = 'gen_ai.execute_tool.duration';

/// Metric name for tool execution durations (semconv-aligned).
const String genAiExecuteToolDurationMetric = 'gen_ai.execute_tool.duration';

/// Metric name for client operation durations.
const String genAiClientOperationDurationMetric =
    'gen_ai.client.operation.duration';

/// Metric name for client inference durations.
const String genAiClientInferenceDurationMetricName =
    'gen_ai.client.inference.duration';

/// Alias for [genAiClientInferenceDurationMetricName].
const String genAiClientInferenceDurationMetric =
    genAiClientInferenceDurationMetricName;

/// Metric name for agent request sizes.
const String genAiAgentRequestSizeMetric = 'gen_ai.agent.request.size';

/// Metric name for agent response sizes.
const String genAiAgentResponseSizeMetric = 'gen_ai.agent.response.size';

/// Metric name for tool request sizes.
const String genAiToolRequestSizeMetric = 'gen_ai.tool.request.size';

/// Metric name for tool response sizes.
const String genAiToolResponseSizeMetric = 'gen_ai.tool.response.size';

/// Metric name for model calls made directly within an agent invocation.
const String genAiInvokeAgentInferenceCallsMetric =
    'gen_ai.invoke_agent.inference_calls';

/// Metric name for tool calls made directly within an agent invocation.
const String genAiInvokeAgentToolCallsMetric = 'gen_ai.invoke_agent.tool_calls';

/// Counter metric name for semconv input token usage.
const String genAiClientInferenceUsageInputTokensMetric =
    'gen_ai.client.inference.usage.input_tokens';

/// Counter metric name for semconv output token usage.
const String genAiClientInferenceUsageOutputTokensMetric =
    'gen_ai.client.inference.usage.output_tokens';

/// Counter metric name for semconv cache-read input token usage.
const String genAiClientInferenceUsageCacheReadInputTokensMetric =
    'gen_ai.client.inference.usage.cache_read.input_tokens';

/// Counter metric name for semconv cache-write input token usage.
const String genAiClientInferenceUsageCacheWriteInputTokensMetric =
    'gen_ai.client.inference.usage.cache_write.input_tokens';

/// Counter metric name for semconv reasoning output token usage.
const String genAiClientInferenceUsageReasoningOutputTokensMetric =
    'gen_ai.client.inference.usage.reasoning.output_tokens';

/// Histogram metric name for semconv per-operation input token counts.
const String genAiClientInferenceOperationInputTokensMetric =
    'gen_ai.client.inference.operation.input_tokens';

/// Histogram metric name for semconv per-operation output token counts.
const String genAiClientInferenceOperationOutputTokensMetric =
    'gen_ai.client.inference.operation.output_tokens';

/// Environment variable pinning the ADK telemetry schema version (`1` vs `2`).
const String adkTelemetrySchemaVersionOptIn =
    'ADK_TELEMETRY_SCHEMA_VERSION_OPT_IN';

/// Legacy telemetry schema version (`1` / `otel_semconv_1_36`).
const int schemaVersionLegacy = 1;

/// Semconv-aligned telemetry schema version (`2` / `otel_semconv_1_44`).
const int schemaVersionSemconvAligned = 2;

/// Explicit histogram bucket boundaries for agent call-count metrics.
const List<int> callCountBucketBounds = <int>[
  0,
  1,
  2,
  3,
  4,
  5,
  6,
  8,
  12,
  16,
  24,
  32,
  64,
  128,
  256,
  512,
];

/// Explicit histogram bucket boundaries for agent invocation durations (s).
const List<double> agentDurationBucketBounds = <double>[
  0.1,
  0.2,
  0.4,
  0.8,
  1.6,
  3.2,
  6.4,
  12.8,
  25.6,
  51.2,
  102.4,
  204.8,
  409.6,
];

/// Explicit histogram bucket boundaries for workflow invocation durations (s).
const List<int> workflowDurationBucketBounds = <int>[
  1,
  5,
  10,
  30,
  60,
  120,
  300,
  600,
  1800,
  3600,
  7200,
];

/// Explicit histogram bucket boundaries for tool and client operation durations (s).
const List<double> operationDurationBucketBounds = <double>[
  0.01,
  0.02,
  0.04,
  0.08,
  0.16,
  0.32,
  0.64,
  1.28,
  2.56,
  5.12,
  10.24,
  20.48,
  40.96,
  81.92,
];

/// Explicit histogram bucket boundaries for token usage counts.
const List<int> tokenUsageBucketBounds = <int>[
  1,
  4,
  16,
  64,
  256,
  1024,
  4096,
  16384,
  65536,
  262144,
  1048576,
  4194304,
  16777216,
  67108864,
];

/// One ADK metric sample.
class AdkMetricRecord {
  /// Creates a metric sample with [name], [value], [unit], and [attributes].
  AdkMetricRecord({
    required this.name,
    required this.value,
    required this.unit,
    required this.description,
    Map<String, Object?>? attributes,
    List<num>? explicitBucketBoundariesAdvisory,
  }) : attributes = Map<String, Object?>.unmodifiable(
         attributes ?? const <String, Object?>{},
       ),
       explicitBucketBoundariesAdvisory =
           explicitBucketBoundariesAdvisory == null
           ? null
           : List<num>.unmodifiable(explicitBucketBoundariesAdvisory);

  /// Canonical OpenTelemetry metric name.
  final String name;

  /// Recorded histogram value.
  final num value;

  /// OpenTelemetry unit, such as `ms`, `By`, or `1`.
  final String unit;

  /// Human-readable metric description.
  final String description;

  /// Attributes attached to this sample.
  final Map<String, Object?> attributes;

  /// Optional explicit histogram bucket boundaries advisory.
  final List<num>? explicitBucketBoundariesAdvisory;
}

/// Sink for ADK metric samples.
abstract class AdkMetricsRecorder {
  /// Records one [metric] sample.
  void record(AdkMetricRecord metric);
}

/// Metrics recorder that intentionally drops all samples.
class NoopAdkMetricsRecorder implements AdkMetricsRecorder {
  /// Creates a recorder that drops samples.
  const NoopAdkMetricsRecorder();

  @override
  void record(AdkMetricRecord metric) {}
}

/// Metrics recorder that stores samples in memory for tests and adapters.
class InMemoryAdkMetricsRecorder implements AdkMetricsRecorder {
  /// Creates an empty in-memory recorder.
  InMemoryAdkMetricsRecorder();

  final List<AdkMetricRecord> _records = <AdkMetricRecord>[];

  /// Recorded samples in insertion order.
  List<AdkMetricRecord> get records =>
      List<AdkMetricRecord>.unmodifiable(_records);

  /// Removes all recorded samples.
  void clear() {
    _records.clear();
  }

  @override
  void record(AdkMetricRecord metric) {
    _records.add(metric);
  }
}

AdkMetricsRecorder _globalAdkMetricsRecorder = const NoopAdkMetricsRecorder();

/// The process-wide metrics recorder used by ADK helpers.
AdkMetricsRecorder get adkMetricsRecorder => _globalAdkMetricsRecorder;

/// Sets the process-wide ADK metrics [recorder].
void setAdkMetricsRecorder(AdkMetricsRecorder recorder) {
  _globalAdkMetricsRecorder = recorder;
}

/// Restores the process-wide metrics recorder to a no-op recorder.
void resetAdkMetricsRecorderForTest() {
  _globalAdkMetricsRecorder = const NoopAdkMetricsRecorder();
}

/// Returns the UTF-8 and inline-data byte size of [content].
int contentSizeBytes(Content? content) {
  if (content == null) {
    return 0;
  }
  int size = 0;
  for (final Part part in content.parts) {
    final String? text = part.text;
    if (text != null) {
      size += utf8.encode(text).length;
    }
    final InlineData? inlineData = part.inlineData;
    if (inlineData != null) {
      size += inlineData.data.length;
    }
  }
  return size;
}

/// Returns the request byte size for string-valued tool arguments.
int toolRequestSizeBytes(Map<String, Object?> functionArgs) {
  int size = 0;
  for (final Object? value in functionArgs.values) {
    if (value is String) {
      size += utf8.encode(value).length;
    }
  }
  return size;
}

/// Records the duration of an agent invocation.
void recordAgentInvocationDuration(
  String agentName,
  Duration duration, {
  Object? error,
  AdkMetricsRecorder? recorder,
}) {
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiInvokeAgentDurationMetric,
      value: duration.inMicroseconds.toDouble() / 1000000.0,
      unit: 's',
      description: 'Duration of agent invocations.',
      attributes: _agentAttributes(agentName, error: error),
      explicitBucketBoundariesAdvisory: agentDurationBucketBounds,
    ),
  );
}

/// Records the duration of a workflow invocation.
void recordWorkflowInvocationDuration(
  String workflowName,
  Duration duration, {
  bool nested = false,
  Object? error,
  AdkMetricsRecorder? recorder,
}) {
  final Map<String, Object?> attrs = <String, Object?>{
    'gen_ai.operation.name': 'invoke_workflow',
    if (nested) 'gen_ai.workflow.nested': true,
    if (error != null) 'error.type': _resolveMetricErrorType(error),
    if (workflowName.isNotEmpty) 'gen_ai.workflow.name': workflowName,
  };
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiInvokeWorkflowDurationMetric,
      value: duration.inMicroseconds.toDouble() / 1000000.0,
      unit: 's',
      description: 'Duration of workflow invocations.',
      attributes: attrs,
      explicitBucketBoundariesAdvisory: workflowDurationBucketBounds,
    ),
  );
}

/// Records the duration of a client operation (e.g., `generate_content`).
void recordClientOperationDuration(
  String agentName,
  Duration duration, {
  String operationName = 'generate_content',
  String? requestModel,
  String? responseModel,
  String? system,
  String? serverAddress,
  int? serverPort,
  List<String>? finishReasons,
  Object? error,
  AdkMetricsRecorder? recorder,
}) {
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiClientOperationDurationMetric,
      value: duration.inMilliseconds.toDouble() / 1000.0,
      unit: 's',
      description: 'GenAI operation duration.',
      attributes: <String, Object?>{
        if (agentName.isNotEmpty) 'gen_ai.agent.name': agentName,
        'gen_ai.operation.name': operationName,
        if (requestModel != null && requestModel.isNotEmpty)
          'gen_ai.request.model': requestModel,
        if (responseModel != null && responseModel.isNotEmpty)
          'gen_ai.response.model': responseModel,
        if (system != null && system.isNotEmpty) 'gen_ai.system': system,
        if (serverAddress != null && serverAddress.isNotEmpty)
          'server.address': serverAddress,
        'server.port': ?serverPort,
        if (finishReasons != null && finishReasons.isNotEmpty)
          'gen_ai.response.finish_reasons': List<String>.unmodifiable(
            finishReasons,
          ),
        if (error != null) 'error.type': _resolveMetricErrorType(error),
      },
      explicitBucketBoundariesAdvisory: operationDurationBucketBounds,
    ),
  );
}

/// Records `gen_ai.client.inference.duration`.
void recordClientInferenceDuration({
  required double elapsedS,
  required LlmRequest llmRequest,
  required List<LlmResponse> responses,
  Object? error,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  final LlmResponse? lastResponse = responses.isEmpty ? null : responses.last;
  final Map<String, Object?> attrs = _inferenceAttributes(
    llmRequest,
    lastResponse,
    environment: environment,
  );
  if (error != null) {
    attrs['error.type'] = _resolveMetricErrorType(error);
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiClientInferenceDurationMetricName,
      value: elapsedS,
      unit: 's',
      description: 'GenAI client inference operation duration.',
      attributes: attrs,
      explicitBucketBoundariesAdvisory: operationDurationBucketBounds,
    ),
  );
}

/// Records the latency of an inference chunk: either time to first chunk or
/// time per output chunk (mutually exclusive).
void recordClientInferenceChunk(
  Duration duration, {
  required bool isFirstChunk,
  String? agentName,
  String operationName = 'generate_content',
  String? requestModel,
  String? responseModel,
  String? system,
  String? providerName,
  String? serverAddress,
  int? serverPort,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  final String resolvedProviderName =
      (providerName != null && providerName.isNotEmpty)
      ? providerName
      : resolveGenAiProviderName(requestModel, environment: environment);
  final Map<String, Object?> attributes = <String, Object?>{
    if (agentName != null && agentName.isNotEmpty)
      'gen_ai.agent.name': agentName,
    'gen_ai.operation.name': operationName,
    'gen_ai.provider.name': resolvedProviderName,
    if (requestModel != null && requestModel.isNotEmpty)
      'gen_ai.request.model': requestModel,
    if (responseModel != null && responseModel.isNotEmpty)
      'gen_ai.response.model': responseModel,
    if (system != null && system.isNotEmpty) 'gen_ai.system': system,
    if (serverAddress != null && serverAddress.isNotEmpty)
      'server.address': serverAddress,
    'server.port': ?serverPort,
  };
  final double durationSeconds =
      duration.inMicroseconds.toDouble() / 1000000.0;
  if (isFirstChunk) {
    _record(
      recorder,
      AdkMetricRecord(
        name: genAiClientInferenceTimeToFirstChunkMetric,
        value: durationSeconds,
        unit: 's',
        description:
            'Time to receive the first chunk, measured from when the client issues the generation request to when the first chunk is received in the response stream.',
        attributes: attributes,
        explicitBucketBoundariesAdvisory: operationDurationBucketBounds,
      ),
    );
    return;
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiClientInferenceTimePerOutputChunkMetric,
      value: durationSeconds,
      unit: 's',
      description:
          'Time per output chunk, recorded for each chunk received after the first one, measured as the time elapsed from the end of the previous chunk to the end of the current chunk.',
      attributes: attributes,
      explicitBucketBoundariesAdvisory: operationDurationBucketBounds,
    ),
  );
}

/// Records the byte size of the user content sent to an agent.
void recordAgentRequestSize(
  String agentName,
  Content? userContent, {
  AdkMetricsRecorder? recorder,
}) {
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiAgentRequestSizeMetric,
      value: contentSizeBytes(userContent),
      unit: 'By',
      description: 'Size of agent requests.',
      attributes: _agentAttributes(agentName),
    ),
  );
}

/// Records the byte size of the last response content authored by an agent.
void recordAgentResponseSize(
  String agentName,
  List<Event>? events, {
  AdkMetricsRecorder? recorder,
}) {
  Content? responseContent;
  if (events != null) {
    for (int i = events.length - 1; i >= 0; i -= 1) {
      final Event event = events[i];
      if (event.author == agentName && event.content != null) {
        responseContent = event.content;
        break;
      }
    }
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiAgentResponseSizeMetric,
      value: contentSizeBytes(responseContent),
      unit: 'By',
      description: 'Size of agent responses.',
      attributes: _agentAttributes(agentName),
    ),
  );
}

/// Records the duration of a tool execution.
void recordToolExecutionDuration(
  String toolName,
  String agentName,
  Duration duration, {
  String? toolType,
  Object? error,
  String? errorType,
  AdkMetricsRecorder? recorder,
}) {
  final Map<String, Object?> attrs = _toolAttributes(
    toolName,
    agentName,
    toolType: toolType,
    error: error,
    errorType: errorType,
  );
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiExecuteToolDurationMetric,
      value: duration.inMicroseconds.toDouble() / 1000000.0,
      unit: 's',
      description: 'Duration of tool executions.',
      attributes: attrs,
      explicitBucketBoundariesAdvisory: operationDurationBucketBounds,
    ),
  );
}

/// Records the byte size of string-valued tool arguments.
void recordToolRequestSize(
  String toolName,
  String agentName,
  Map<String, Object?> functionArgs, {
  AdkMetricsRecorder? recorder,
}) {
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiToolRequestSizeMetric,
      value: toolRequestSizeBytes(functionArgs),
      unit: 'By',
      description: 'Size of tool requests.',
      attributes: _toolAttributes(toolName, agentName),
    ),
  );
}

/// Records the byte size of a tool response event.
void recordToolResponseSize(
  String toolName,
  String agentName,
  Event? responseEvent, {
  AdkMetricsRecorder? recorder,
}) {
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiToolResponseSizeMetric,
      value: contentSizeBytes(responseEvent?.content),
      unit: 'By',
      description: 'Size of tool responses.',
      attributes: _toolAttributes(toolName, agentName),
    ),
  );
}

/// Per-modality token count entry.
class ModalityTokenUsage {
  /// Creates a per-modality token count entry.
  const ModalityTokenUsage(this.modality, this.tokenCount);

  /// Normalized lowercase modality name (e.g., `text`, `image`, `audio`).
  final String modality;

  /// Token count for [modality].
  final int tokenCount;

  @override
  bool operator ==(Object other) =>
      other is ModalityTokenUsage &&
      other.modality == modality &&
      other.tokenCount == tokenCount;

  @override
  int get hashCode => Object.hash(modality, tokenCount);

  @override
  String toString() => 'ModalityTokenUsage($modality: $tokenCount)';
}

int? _mergeTokenBucket(int? current, int? incoming) {
  if (current == null) {
    return incoming;
  }
  if (incoming == null) {
    return current;
  }
  return current + incoming;
}

/// Aggregated token usage extracted from one or more LLM responses.
class TokenUsage {
  /// Creates a token usage summary.
  const TokenUsage({
    this.inputTokens,
    this.outputTokens,
    this.cacheReadInputTokens,
    this.cacheWriteInputTokens,
    this.reasoningOutputTokens,
    this.toolInputTokens,
    this.promptInputTokens,
    this.candidateOutputTokens,
    this.systemInstructionTokens,
    this.inputTokensByModality = const <ModalityTokenUsage>[],
    this.cacheReadInputTokensByModality = const <ModalityTokenUsage>[],
    this.toolInputTokensByModality = const <ModalityTokenUsage>[],
    this.outputTokensByModality = const <ModalityTokenUsage>[],
  });

  /// Total input tokens (prompt + tool input tokens).
  final int? inputTokens;

  /// Total output tokens (candidate + reasoning output tokens).
  final int? outputTokens;

  /// Cached content input tokens.
  final int? cacheReadInputTokens;

  /// Cache creation/write input tokens.
  final int? cacheWriteInputTokens;

  /// Reasoning (thoughts) output tokens.
  final int? reasoningOutputTokens;

  /// Server-side tool use prompt input tokens.
  final int? toolInputTokens;

  /// Prompt input tokens.
  final int? promptInputTokens;

  /// Candidate output tokens.
  final int? candidateOutputTokens;

  /// System instruction tokens.
  final int? systemInstructionTokens;

  /// Per-modality input tokens (prompt + tool input tokens).
  final List<ModalityTokenUsage> inputTokensByModality;

  /// Per-modality cache-read input tokens.
  final List<ModalityTokenUsage> cacheReadInputTokensByModality;

  /// Per-modality tool input tokens.
  final List<ModalityTokenUsage> toolInputTokensByModality;

  /// Per-modality output tokens.
  final List<ModalityTokenUsage> outputTokensByModality;

  /// Total derived tokens (`(inputTokens ?? 0) + (outputTokens ?? 0)`).
  int get totalTokens => (inputTokens ?? 0) + (outputTokens ?? 0);

  /// Folds another call's [usage] into these totals, bucket by bucket.
  TokenUsage add(TokenUsage usage) {
    return TokenUsage(
      inputTokens: _mergeTokenBucket(inputTokens, usage.inputTokens),
      outputTokens: _mergeTokenBucket(outputTokens, usage.outputTokens),
      cacheReadInputTokens: _mergeTokenBucket(
        cacheReadInputTokens,
        usage.cacheReadInputTokens,
      ),
      cacheWriteInputTokens: _mergeTokenBucket(
        cacheWriteInputTokens,
        usage.cacheWriteInputTokens,
      ),
      reasoningOutputTokens: _mergeTokenBucket(
        reasoningOutputTokens,
        usage.reasoningOutputTokens,
      ),
      toolInputTokens: _mergeTokenBucket(toolInputTokens, usage.toolInputTokens),
      promptInputTokens: _mergeTokenBucket(
        promptInputTokens,
        usage.promptInputTokens,
      ),
      candidateOutputTokens: _mergeTokenBucket(
        candidateOutputTokens,
        usage.candidateOutputTokens,
      ),
      systemInstructionTokens: _mergeTokenBucket(
        systemInstructionTokens,
        usage.systemInstructionTokens,
      ),
      inputTokensByModality: inputTokensByModality,
      cacheReadInputTokensByModality: cacheReadInputTokensByModality,
      toolInputTokensByModality: toolInputTokensByModality,
      outputTokensByModality: outputTokensByModality,
    );
  }

  /// Returns a map of OpenTelemetry token usage attributes.
  Map<String, Object?> toAttributes() {
    final Map<String, Object?> attrs = <String, Object?>{};
    if (inputTokens != null) {
      attrs['gen_ai.usage.input_tokens'] = inputTokens;
    }
    if (outputTokens != null) {
      attrs['gen_ai.usage.output_tokens'] = outputTokens;
    }
    if (cacheReadInputTokens != null) {
      attrs['gen_ai.usage.cache_read.input_tokens'] = cacheReadInputTokens;
    }
    if (cacheWriteInputTokens != null) {
      attrs['gen_ai.usage.cache_creation.input_tokens'] = cacheWriteInputTokens;
    }
    if (reasoningOutputTokens != null) {
      attrs['gen_ai.usage.reasoning.output_tokens'] = reasoningOutputTokens;
    }
    if (systemInstructionTokens != null) {
      attrs['gen_ai.usage.experimental.system_instruction_tokens'] =
          systemInstructionTokens;
    }
    return attrs;
  }

  /// Extracts [TokenUsage] from a raw [usageMetadata] map or object.
  static TokenUsage fromUsageMetadata(
    Object? usageMetadata, {
    int? cacheWriteInputTokens,
  }) {
    if (usageMetadata == null) {
      return TokenUsage(cacheWriteInputTokens: cacheWriteInputTokens);
    }
    final int? promptTokens = _readIntField(
      usageMetadata,
      const <String>['prompt_token_count', 'promptTokenCount'],
    );
    final int? toolTokens = _readIntField(
      usageMetadata,
      const <String>[
        'tool_use_prompt_token_count',
        'toolUsePromptTokenCount',
      ],
    );
    final int? candidatesTokens = _readIntField(
      usageMetadata,
      const <String>['candidates_token_count', 'candidatesTokenCount'],
    );
    final int? thoughtsTokens = _readIntField(
      usageMetadata,
      const <String>[
        'thoughts_token_count',
        'thoughtsTokenCount',
        'reasoning_tokens',
        'reasoningTokens',
      ],
    );
    final int? cachedTokens = _readIntField(
      usageMetadata,
      const <String>['cached_content_token_count', 'cachedContentTokenCount'],
    );
    final int? metadataCacheWriteTokens = _readIntField(
      usageMetadata,
      const <String>[
        'cache_creation_input_tokens',
        'cacheCreationInputTokens',
      ],
    );
    final int? resolvedSystemInstructionTokens = _readIntField(
      usageMetadata,
      const <String>['system_instruction_tokens', 'systemInstructionTokens'],
    );

    final List<ModalityTokenUsage> promptByModality = _extractModalityTokens(
      _readObjectField(
        usageMetadata,
        const <String>['prompt_tokens_details', 'promptTokensDetails'],
      ),
    );
    final List<ModalityTokenUsage> cacheReadByModality = _extractModalityTokens(
      _readObjectField(
        usageMetadata,
        const <String>['cache_tokens_details', 'cacheTokensDetails'],
      ),
    );
    final List<ModalityTokenUsage> toolByModality = _extractModalityTokens(
      _readObjectField(
        usageMetadata,
        const <String>[
          'tool_use_prompt_tokens_details',
          'toolUsePromptTokensDetails',
        ],
      ),
    );
    final List<ModalityTokenUsage> outputByModality = _extractModalityTokens(
      _readObjectField(
        usageMetadata,
        const <String>['candidates_tokens_details', 'candidatesTokensDetails'],
      ),
    );

    final Map<String, int> inputTotals = <String, int>{
      for (final ModalityTokenUsage item in promptByModality)
        item.modality: item.tokenCount,
    };
    for (final ModalityTokenUsage item in toolByModality) {
      inputTotals[item.modality] =
          (inputTotals[item.modality] ?? 0) + item.tokenCount;
    }
    final List<ModalityTokenUsage> inputByModality = <ModalityTokenUsage>[
      for (final MapEntry<String, int> entry in inputTotals.entries)
        ModalityTokenUsage(entry.key, entry.value),
    ];

    return TokenUsage(
      inputTokens: promptTokens == null && toolTokens == null
          ? null
          : (promptTokens ?? 0) + (toolTokens ?? 0),
      outputTokens: candidatesTokens == null && thoughtsTokens == null
          ? null
          : (candidatesTokens ?? 0) + (thoughtsTokens ?? 0),
      cacheReadInputTokens: cachedTokens,
      cacheWriteInputTokens: cacheWriteInputTokens ?? metadataCacheWriteTokens,
      reasoningOutputTokens: thoughtsTokens,
      toolInputTokens: toolTokens,
      promptInputTokens: promptTokens,
      candidateOutputTokens: candidatesTokens,
      systemInstructionTokens: resolvedSystemInstructionTokens,
      inputTokensByModality: List<ModalityTokenUsage>.unmodifiable(
        inputByModality,
      ),
      cacheReadInputTokensByModality: List<ModalityTokenUsage>.unmodifiable(
        cacheReadByModality,
      ),
      toolInputTokensByModality: List<ModalityTokenUsage>.unmodifiable(
        toolByModality,
      ),
      outputTokensByModality: List<ModalityTokenUsage>.unmodifiable(
        outputByModality,
      ),
    );
  }

  /// Extracts cumulative [TokenUsage] from [responses], preserving earlier
  /// usage when a trailing response has none.
  static TokenUsage? fromLlmResponses(List<LlmResponse> responses) {
    final List<Object> reported = <Object>[
      for (final LlmResponse response in responses)
        if (response.usageMetadata != null) response.usageMetadata!,
    ];
    final int? cacheWriteTokens = _extractCacheWriteInputTokens(responses);
    if (reported.isEmpty) {
      if (cacheWriteTokens != null) {
        return TokenUsage(cacheWriteInputTokens: cacheWriteTokens);
      }
      return null;
    }
    final TokenUsage usage = fromUsageMetadata(
      reported.last,
      cacheWriteInputTokens: cacheWriteTokens,
    );
    if (usage.inputTokens == null &&
        usage.outputTokens == null &&
        usage.cacheWriteInputTokens == null) {
      return null;
    }
    return usage;
  }
}

int? _extractCacheWriteInputTokens(List<LlmResponse> responses) {
  for (final LlmResponse response in responses) {
    final Object? cacheMeta = response.cacheMetadata;
    final Object? usageMeta = response.usageMetadata;
    if (cacheMeta is CacheMetadata &&
        cacheMeta.cacheName != null &&
        cacheMeta.invocationsUsed == 0 &&
        usageMeta != null) {
      final int? promptTokens = _readIntField(
        usageMeta,
        const <String>['prompt_token_count', 'promptTokenCount'],
      );
      if (promptTokens != null && promptTokens > 0) {
        return promptTokens;
      }
    }
  }
  return null;
}

List<ModalityTokenUsage> _extractModalityTokens(Object? details) {
  if (details is! Iterable) {
    return const <ModalityTokenUsage>[];
  }
  final Map<String, int> totals = <String, int>{};
  for (final Object? item in details) {
    if (item == null) {
      continue;
    }
    final String? modality = _normalizeModalityName(_readModalityField(item));
    final int? tokenCount = _readIntField(
      item,
      const <String>['token_count', 'tokenCount'],
    );
    if (modality == null || tokenCount == null || tokenCount <= 0) {
      continue;
    }
    totals[modality] = (totals[modality] ?? 0) + tokenCount;
  }
  return <ModalityTokenUsage>[
    for (final MapEntry<String, int> entry in totals.entries)
      ModalityTokenUsage(entry.key, entry.value),
  ];
}

String? _normalizeModalityName(Object? rawModality) {
  if (rawModality == null) {
    return null;
  }
  String value;
  if (rawModality is Enum) {
    value = rawModality.name;
  } else {
    value = '$rawModality';
    if (value.contains('.')) {
      value = value.split('.').last;
    }
  }
  value = value.trim().toLowerCase();
  if (value.isEmpty || value == 'modality_unspecified') {
    return null;
  }
  return value;
}

/// Last `opentelemetry-instrumentation-google-genai` version that did not emit
/// `gen_ai.client.token.usage` metrics on its own.
const String lastInstrumentorWithoutInferenceTokenMetrics = '0.7b2';

int _compareInstrumentorVersions(String a, String b) {
  final RegExp tokenRe = RegExp(r'(\d+|[a-zA-Z]+)');
  final List<String> partsA = tokenRe
      .allMatches(a.trim().toLowerCase())
      .map((RegExpMatch m) => m.group(0)!)
      .toList(growable: false);
  final List<String> partsB = tokenRe
      .allMatches(b.trim().toLowerCase())
      .map((RegExpMatch m) => m.group(0)!)
      .toList(growable: false);
  final int maxLen = partsA.length > partsB.length
      ? partsA.length
      : partsB.length;
  for (int i = 0; i < maxLen; i += 1) {
    final String? pa = i < partsA.length ? partsA[i] : null;
    final String? pb = i < partsB.length ? partsB[i] : null;
    if (pa == pb) {
      continue;
    }
    final int? na = pa == null ? null : int.tryParse(pa);
    final int? nb = pb == null ? null : int.tryParse(pb);
    if (na != null && nb != null) {
      return na.compareTo(nb);
    }
    if (pa == null) {
      // If `b` has a pre-release tag (e.g. `b`, `rc`, `a`) after identical numbers,
      // then `a` (final release) is greater than `b`.
      if (nb == null) {
        return 1;
      }
      return (0).compareTo(nb);
    }
    if (pb == null) {
      if (na == null) {
        return -1;
      }
      return na.compareTo(0);
    }
    if (na != null && nb == null) {
      return 1;
    }
    if (na == null && nb != null) {
      return -1;
    }
    final int cmp = pa.compareTo(pb);
    if (cmp != 0) {
      return cmp;
    }
  }
  return 0;
}

bool _instrumentorEmitsInferenceTokenMetrics({
  required bool hasGenAiInstrumentor,
  String? instrumentorVersion,
  required Map<String, String> env,
}) {
  if (!hasGenAiInstrumentor) {
    return false;
  }
  final String? version =
      (instrumentorVersion ??
              env['OTEL_INSTRUMENTATION_GOOGLE_GENAI_VERSION'] ??
              env['ADK_GOOGLE_GENAI_INSTRUMENTOR_VERSION'])
          ?.trim();
  if (version == null || version.isEmpty) {
    return true;
  }
  return _compareInstrumentorVersions(
        version,
        lastInstrumentorWithoutInferenceTokenMetrics,
      ) >
      0;
}

/// Whether ADK should emit `gen_ai.client.token.usage` metrics.
///
/// Under `ADK_GOOGLE_GENAI_INSTRUMENTOR_SCHEMA_VERSION=v1`, when an external
/// Google GenAI OpenTelemetry instrumentor (version > `0.7b2`) is active for
/// Gemini/Vertex AI, token metrics are skipped to avoid duplicate emission.
/// Under schema `v2` (the default), or when the instrumentor version is `<= 0.7b2`,
/// ADK emits inference token metrics.
bool shouldEmitInferenceTokenMetrics({
  String? system,
  bool? hasGenAiInstrumentor,
  String? instrumentorVersion,
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? _safeMetricsEnvironment;
  final String schemaVersion =
      (env['ADK_GOOGLE_GENAI_INSTRUMENTOR_SCHEMA_VERSION'] ?? 'v2')
          .trim()
          .toLowerCase();
  final bool isGoogleGenAiSystem =
      system == 'gcp.gemini' ||
      system == 'gcp.vertex_ai' ||
      system == 'gcp.vertex.agent';
  if (isGoogleGenAiSystem &&
      _instrumentorEmitsInferenceTokenMetrics(
        hasGenAiInstrumentor: hasGenAiInstrumentor ?? false,
        instrumentorVersion: instrumentorVersion,
        env: env,
      ) &&
      schemaVersion == 'v1') {
    return false;
  }
  return true;
}

/// Resolves the active ADK telemetry schema version (`1` or `2`).
int resolveTelemetrySchemaVersion({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? _safeMetricsEnvironment;
  final String optIn = (env[adkTelemetrySchemaVersionOptIn] ?? '').trim();
  if (optIn == '1' || optIn == 'otel_semconv_1_36') {
    return schemaVersionLegacy;
  }
  return schemaVersionSemconvAligned;
}

/// Returns `true` when [model] refers to a Google Gemini model.
bool isGeminiModelName(String? model) {
  if (model == null || model.isEmpty) {
    return false;
  }
  return model.startsWith('gemini-') || model.contains('/models/gemini-');
}

bool _useVertexAi(Map<String, String> env) {
  final String raw = (env['GOOGLE_GENAI_USE_VERTEXAI'] ?? '')
      .trim()
      .toLowerCase();
  return raw == '1' || raw == 'true';
}

const Set<String> _resourceCollectionSegments = <String>{
  'endpoints',
  'locations',
  'models',
  'projects',
  'publishers',
  'tunedmodels',
};

String _extractBareModelName(String model) {
  final List<String> segments = model.split('/');
  final int modelsIndex = segments.lastIndexOf('models');
  if (modelsIndex >= 0 && modelsIndex + 1 < segments.length) {
    return segments.sublist(modelsIndex + 1).join('/');
  }
  return model;
}

String _guessGeminiSystemName(Map<String, String> env) {
  return _useVertexAi(env) ? 'vertex_ai' : 'gemini';
}

/// Resolves the legacy schema v1 `gen_ai.system` / provider name for [model].
String resolveGenAiSystemNameV1(
  String? model, {
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? _safeMetricsEnvironment;
  if (model == null || model.isEmpty) {
    return _guessGeminiSystemName(env);
  }
  if (isGeminiModelName(model)) {
    return _guessGeminiSystemName(env);
  }
  final String modelName = _extractBareModelName(model);
  final String lowered = modelName.toLowerCase();
  if (lowered.startsWith('claude-') || lowered.startsWith('claude.')) {
    return 'anthropic';
  }
  final int slashIndex = modelName.indexOf('/');
  if (slashIndex > 0) {
    final String provider = modelName.substring(0, slashIndex).toLowerCase();
    if (provider.isNotEmpty &&
        !_resourceCollectionSegments.contains(provider)) {
      return provider;
    }
  }
  return _guessGeminiSystemName(env);
}

/// Resolves the semconv `gen_ai.provider.name` value for [model].
String resolveGenAiProviderName(
  String? model, {
  Map<String, String>? environment,
}) {
  final String systemName = resolveGenAiSystemNameV1(
    model,
    environment: environment,
  );
  if (systemName == 'gemini') {
    return 'gcp.gemini';
  }
  if (systemName == 'vertex_ai') {
    return 'gcp.vertex_ai';
  }
  return systemName;
}

/// Records the number of model calls made directly within an agent invocation.
void recordInvokeAgentInferenceCalls(
  String agentName,
  int count, {
  AdkMetricsRecorder? recorder,
}) {
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiInvokeAgentInferenceCallsMetric,
      value: count,
      unit: '{inference_call}',
      description:
          'Model calls made directly within an agent invocation, excluding sub-agents.',
      attributes: <String, Object?>{
        'gen_ai.operation.name': 'invoke_agent',
        'gen_ai.agent.name': agentName,
      },
      explicitBucketBoundariesAdvisory: callCountBucketBounds,
    ),
  );
}

/// Records the number of tool calls made directly within an agent invocation.
void recordInvokeAgentToolCalls(
  String agentName,
  int count, {
  AdkMetricsRecorder? recorder,
}) {
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiInvokeAgentToolCallsMetric,
      value: count,
      unit: '{tool_call}',
      description:
          'Tool calls made directly within an agent invocation, excluding sub-agents.',
      attributes: <String, Object?>{
        'gen_ai.operation.name': 'invoke_agent',
        'gen_ai.agent.name': agentName,
      },
      explicitBucketBoundariesAdvisory: callCountBucketBounds,
    ),
  );
}

/// Computes elapsed duration in seconds from recorded span times when present,
/// falling back to `[fallbackStartMicros, fallbackEndMicros ?? now]`.
double getElapsedSeconds({
  int? spanStartTimeUnixNano,
  int? spanEndTimeUnixNano,
  required int fallbackStartMicros,
  int? fallbackEndMicros,
}) {
  if (spanStartTimeUnixNano != null && spanEndTimeUnixNano != null) {
    final int deltaNanos = spanEndTimeUnixNano - spanStartTimeUnixNano;
    return deltaNanos > 0 ? deltaNanos / 1000000000.0 : 0.0;
  }
  final int endMicros =
      fallbackEndMicros ?? DateTime.now().microsecondsSinceEpoch;
  final int deltaMicros = endMicros - fallbackStartMicros;
  return deltaMicros > 0 ? deltaMicros / 1000000.0 : 0.0;
}

/// Whether ADK should emit the 7 semconv-genai `gen_ai.client.inference.*`
/// token metrics for [model].
///
/// Emitted in every ADK telemetry schema version (`1` and `2`), except when an
/// active `opentelemetry-util-genai` version (`> 1.3b0`) already records them
/// for a Gemini model. When `opentelemetry-util-genai` is not installed or its
/// version is unknown, ADK emits the metrics.
bool shouldEmitSemconvInferenceTokenMetrics(
  String? model, {
  required bool hasGenAiInstrumentor,
  String? utilGenAiVersion,
  String? instrumentorVersion,
  Map<String, String>? environment,
}) {
  if (!hasGenAiInstrumentor || !isGeminiModelName(model)) {
    return true;
  }
  final Map<String, String> env = environment ?? _safeMetricsEnvironment;
  final String? version =
      (utilGenAiVersion ??
              getUtilGenAiVersionForTest() ??
              env['OTEL_UTIL_GENAI_VERSION'] ??
              env['ADK_OTEL_UTIL_GENAI_VERSION'])
          ?.trim();
  if (version == null || version.isEmpty) {
    return true;
  }
  return _compareInstrumentorVersions(
        version,
        lastUtilGenAiWithoutInferenceTokenMetrics,
      ) <=
      0;
}

/// Records semconv-genai inference token usage samples from [tokenUsage],
/// including detail and modality breakdowns, and optional [error] attributes
/// for failed inference calls.
void recordInferenceTokenUsage({
  required TokenUsage? tokenUsage,
  String? agentName,
  String operationName = 'generate_content',
  String? requestModel,
  String? responseModel,
  String? system,
  String? providerName,
  String? serverAddress,
  int? serverPort,
  List<String>? finishReasons,
  Object? error,
  AdkMetricsRecorder? recorder,
}) {
  if (tokenUsage == null) {
    return;
  }
  final Map<String, Object?> baseAttributes = <String, Object?>{
    if (agentName != null && agentName.isNotEmpty)
      'gen_ai.agent.name': agentName,
    'gen_ai.operation.name': operationName,
    if (requestModel != null && requestModel.isNotEmpty)
      'gen_ai.request.model': requestModel,
    if (responseModel != null && responseModel.isNotEmpty)
      'gen_ai.response.model': responseModel,
    if (system != null && system.isNotEmpty) 'gen_ai.system': system,
    if (providerName != null && providerName.isNotEmpty)
      'gen_ai.provider.name': providerName,
    if (serverAddress != null && serverAddress.isNotEmpty)
      'server.address': serverAddress,
    'server.port': ?serverPort,
    if (finishReasons != null && finishReasons.isNotEmpty)
      'gen_ai.response.finish_reasons': List<String>.unmodifiable(
        finishReasons,
      ),
    if (error != null)
      'error.type': error is String ? error : error.runtimeType.toString(),
  };

  void emitTokenSample(
    int? count, {
    required String tokenType,
    String? detail,
    String? modality,
  }) {
    if (count == null || count <= 0) {
      return;
    }
    _record(
      recorder,
      AdkMetricRecord(
        name: genAiClientTokenUsageMetric,
        value: count,
        unit: '{token}',
        description: 'Number of input and output tokens used.',
        attributes: <String, Object?>{
          ...baseAttributes,
          'gen_ai.token.type': tokenType,
          'gen_ai.token.type.detail': ?detail,
          'gen_ai.usage.experimental.modality': ?modality,
        },
        explicitBucketBoundariesAdvisory: tokenUsageBucketBounds,
      ),
    );
  }

  emitTokenSample(tokenUsage.inputTokens, tokenType: 'input');
  for (final ModalityTokenUsage item in tokenUsage.inputTokensByModality) {
    emitTokenSample(
      item.tokenCount,
      tokenType: 'input',
      modality: item.modality,
    );
  }

  emitTokenSample(
    tokenUsage.cacheReadInputTokens,
    tokenType: 'input',
    detail: 'cache_read',
  );
  for (final ModalityTokenUsage item
      in tokenUsage.cacheReadInputTokensByModality) {
    emitTokenSample(
      item.tokenCount,
      tokenType: 'input',
      detail: 'cache_read',
      modality: item.modality,
    );
  }

  emitTokenSample(
    tokenUsage.cacheWriteInputTokens,
    tokenType: 'input',
    detail: 'cache_write',
  );

  emitTokenSample(
    tokenUsage.toolInputTokens,
    tokenType: 'input',
    detail: 'tool',
  );
  for (final ModalityTokenUsage item in tokenUsage.toolInputTokensByModality) {
    emitTokenSample(
      item.tokenCount,
      tokenType: 'input',
      detail: 'tool',
      modality: item.modality,
    );
  }

  emitTokenSample(tokenUsage.outputTokens, tokenType: 'output');
  for (final ModalityTokenUsage item in tokenUsage.outputTokensByModality) {
    emitTokenSample(
      item.tokenCount,
      tokenType: 'output',
      modality: item.modality,
    );
  }

  emitTokenSample(
    tokenUsage.reasoningOutputTokens,
    tokenType: 'output',
    detail: 'reasoning',
  );
}

/// Records client token usage metrics from [responses], keeping usage from
/// earlier responses when the final response carries none.
void recordClientTokenUsage({
  required String agentName,
  required LlmRequest llmRequest,
  required List<LlmResponse> responses,
  String? system,
  String? serverAddress,
  int? serverPort,
  Object? error,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (responses.isEmpty) {
    return;
  }
  final TokenUsage? tokenUsage = TokenUsage.fromLlmResponses(responses);
  if (tokenUsage == null) {
    return;
  }

  String? responseModel;
  final List<String> finishReasons = <String>[];
  for (final LlmResponse response in responses) {
    if (response.modelVersion != null && response.modelVersion!.isNotEmpty) {
      responseModel = response.modelVersion;
    }
    if (response.finishReason != null && response.finishReason!.isNotEmpty) {
      final String lowered = response.finishReason!.toLowerCase();
      if (!finishReasons.contains(lowered)) {
        finishReasons.add(lowered);
      }
    }
  }
  responseModel ??= llmRequest.model;

  final int schemaVer = resolveTelemetrySchemaVersion(environment: environment);
  final String providerName = schemaVer < schemaVersionSemconvAligned
      ? resolveGenAiSystemNameV1(llmRequest.model, environment: environment)
      : resolveGenAiProviderName(llmRequest.model, environment: environment);

  final Map<String, Object?> baseAttributes = <String, Object?>{
    if (agentName.isNotEmpty) 'gen_ai.agent.name': agentName,
    'gen_ai.operation.name': 'generate_content',
    'gen_ai.provider.name': providerName,
    if (llmRequest.model != null && llmRequest.model!.isNotEmpty)
      'gen_ai.request.model': llmRequest.model,
    if (responseModel != null && responseModel.isNotEmpty)
      'gen_ai.response.model': responseModel,
    if (system != null && system.isNotEmpty) 'gen_ai.system': system,
    if (serverAddress != null && serverAddress.isNotEmpty)
      'server.address': serverAddress,
    'server.port': ?serverPort,
    if (finishReasons.isNotEmpty)
      'gen_ai.response.finish_reasons': List<String>.unmodifiable(
        finishReasons,
      ),
    if (error != null) 'error.type': _resolveMetricErrorType(error),
  };

  final int inputTokenCount = tokenUsage.inputTokens ?? 0;
  final int outputTokenCount = tokenUsage.outputTokens ?? 0;
  if (inputTokenCount > 0) {
    _record(
      recorder,
      AdkMetricRecord(
        name: genAiClientTokenUsageMetric,
        value: inputTokenCount,
        unit: '{token}',
        description: 'Number of input and output tokens used.',
        attributes: <String, Object?>{
          ...baseAttributes,
          'gen_ai.token.type': 'input',
        },
        explicitBucketBoundariesAdvisory: tokenUsageBucketBounds,
      ),
    );
  }
  if (outputTokenCount > 0) {
    _record(
      recorder,
      AdkMetricRecord(
        name: genAiClientTokenUsageMetric,
        value: outputTokenCount,
        unit: '{token}',
        description: 'Number of input and output tokens used.',
        attributes: <String, Object?>{
          ...baseAttributes,
          'gen_ai.token.type': 'output',
        },
        explicitBucketBoundariesAdvisory: tokenUsageBucketBounds,
      ),
    );
  }
}

List<ModalityTokenUsage> _extractSemconvModalityTokens(Object? details) {
  if (details is! Iterable) {
    return const <ModalityTokenUsage>[];
  }
  final Map<String, int> totals = <String, int>{};
  for (final Object? item in details) {
    if (item == null) {
      continue;
    }
    final Object? rawModality = _readModalityField(item);
    if (rawModality == null) {
      continue;
    }
    String modality;
    if (rawModality is Enum) {
      modality = rawModality.name;
    } else {
      modality = '$rawModality';
      if (modality.contains('.')) {
        modality = modality.split('.').last;
      }
    }
    modality = modality.trim().toLowerCase();
    if (modality.isEmpty) {
      continue;
    }
    if (modality == 'modality_unspecified') {
      modality = 'text';
    }
    final int tokenCount =
        _readIntField(item, const <String>['token_count', 'tokenCount']) ?? 0;
    if (tokenCount > 0) {
      totals[modality] = (totals[modality] ?? 0) + tokenCount;
    }
  }
  return <ModalityTokenUsage>[
    for (final MapEntry<String, int> entry in totals.entries)
      ModalityTokenUsage(entry.key, entry.value),
  ];
}

Map<String, int> _splitByModality(
  int total,
  List<ModalityTokenUsage>? details,
) {
  final Map<String, int> byModality = <String, int>{};
  int sumDetails = 0;
  if (details != null) {
    for (final ModalityTokenUsage entry in details) {
      if (entry.modality.isEmpty || entry.tokenCount <= 0) {
        continue;
      }
      byModality[entry.modality] =
          (byModality[entry.modality] ?? 0) + entry.tokenCount;
      sumDetails += entry.tokenCount;
    }
  }
  final int unknown = total - sumDetails;
  if (unknown > 0) {
    byModality['unknown'] = (byModality['unknown'] ?? 0) + unknown;
  }
  byModality.removeWhere((String _, int count) => count == 0);
  return byModality;
}

/// Records the 7 semconv-genai inference token metrics (`gen_ai.client.inference.*`).
///
/// Every model call records each metric once, including failed calls (`0` when
/// unreported). Always uses the semconv `gen_ai.provider.name` regardless of
/// `ADK_TELEMETRY_SCHEMA_VERSION_OPT_IN`.
void recordSemconvInferenceTokenUsage({
  required LlmRequest llmRequest,
  required List<LlmResponse> responses,
  Object? error,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  final LlmResponse? lastResponse = responses.isEmpty ? null : responses.last;
  final TokenUsage tokenUsage =
      TokenUsage.fromLlmResponses(responses) ?? const TokenUsage();

  Object? lastUsageMeta;
  for (final LlmResponse response in responses) {
    if (response.usageMetadata != null) {
      lastUsageMeta = response.usageMetadata;
    }
  }
  List<ModalityTokenUsage> inputDetails = tokenUsage.inputTokensByModality;
  List<ModalityTokenUsage> outputDetails = tokenUsage.outputTokensByModality;
  List<ModalityTokenUsage> cacheReadDetails =
      tokenUsage.cacheReadInputTokensByModality;
  if (lastUsageMeta != null) {
    final List<ModalityTokenUsage> promptDetails =
        _extractSemconvModalityTokens(
          _readObjectField(
            lastUsageMeta,
            const <String>['prompt_tokens_details', 'promptTokensDetails'],
          ),
        );
    final List<ModalityTokenUsage> toolDetails = _extractSemconvModalityTokens(
      _readObjectField(
        lastUsageMeta,
        const <String>[
          'tool_use_prompt_tokens_details',
          'toolUsePromptTokensDetails',
        ],
      ),
    );
    final Map<String, int> combinedInput = <String, int>{
      for (final ModalityTokenUsage item in promptDetails)
        item.modality: item.tokenCount,
    };
    for (final ModalityTokenUsage item in toolDetails) {
      combinedInput[item.modality] =
          (combinedInput[item.modality] ?? 0) + item.tokenCount;
    }
    inputDetails = <ModalityTokenUsage>[
      for (final MapEntry<String, int> entry in combinedInput.entries)
        ModalityTokenUsage(entry.key, entry.value),
    ];
    outputDetails = _extractSemconvModalityTokens(
      _readObjectField(
        lastUsageMeta,
        const <String>['candidates_tokens_details', 'candidatesTokensDetails'],
      ),
    );
    cacheReadDetails = _extractSemconvModalityTokens(
      _readObjectField(
        lastUsageMeta,
        const <String>['cache_tokens_details', 'cacheTokensDetails'],
      ),
    );
  }

  final Map<String, Object?> inferenceAttrs = _inferenceAttributes(
    llmRequest,
    lastResponse,
    environment: environment,
  );

  final Map<String, Object?> histogramAttrs = <String, Object?>{
    ...inferenceAttrs,
    if (error != null) 'error.type': _resolveMetricErrorType(error),
  };

  _record(
    recorder,
    AdkMetricRecord(
      name: genAiClientInferenceOperationInputTokensMetric,
      value: tokenUsage.inputTokens ?? 0,
      unit: '{token}',
      description: 'Input tokens used in a GenAI inference operation.',
      attributes: histogramAttrs,
      explicitBucketBoundariesAdvisory: tokenUsageBucketBounds,
    ),
  );
  _record(
    recorder,
    AdkMetricRecord(
      name: genAiClientInferenceOperationOutputTokensMetric,
      value: tokenUsage.outputTokens ?? 0,
      unit: '{token}',
      description: 'Output tokens generated in a GenAI inference operation.',
      attributes: histogramAttrs,
      explicitBucketBoundariesAdvisory: tokenUsageBucketBounds,
    ),
  );

  void addByModality({
    required String metricName,
    required String description,
    required int? tokens,
    required List<ModalityTokenUsage>? details,
  }) {
    Map<String, int> byModality = _splitByModality(tokens ?? 0, details);
    if (byModality.isEmpty) {
      byModality = <String, int>{'unknown': 0};
    }
    for (final MapEntry<String, int> entry in byModality.entries) {
      _record(
        recorder,
        AdkMetricRecord(
          name: metricName,
          value: entry.value,
          unit: '{token}',
          description: description,
          attributes: <String, Object?>{
            ...inferenceAttrs,
            'gen_ai.token.modality': entry.key,
          },
        ),
      );
    }
  }

  addByModality(
    metricName: genAiClientInferenceUsageInputTokensMetric,
    description: 'Cumulative input tokens used across GenAI inference calls.',
    tokens: tokenUsage.inputTokens,
    details: inputDetails,
  );
  addByModality(
    metricName: genAiClientInferenceUsageOutputTokensMetric,
    description:
        'Cumulative output tokens generated across GenAI inference calls.',
    tokens: tokenUsage.outputTokens,
    details: outputDetails,
  );
  addByModality(
    metricName: genAiClientInferenceUsageCacheReadInputTokensMetric,
    description:
        'Cumulative cached input tokens read across GenAI inference calls.',
    tokens: tokenUsage.cacheReadInputTokens,
    details: cacheReadDetails,
  );
  addByModality(
    metricName: genAiClientInferenceUsageCacheWriteInputTokensMetric,
    description:
        'Cumulative cache-creation input tokens written across GenAI inference calls.',
    tokens: tokenUsage.cacheWriteInputTokens,
    details: null,
  );
  addByModality(
    metricName: genAiClientInferenceUsageReasoningOutputTokensMetric,
    description:
        'Cumulative reasoning output tokens generated across GenAI inference calls.',
    tokens: tokenUsage.reasoningOutputTokens,
    details: null,
  );
}

int? _readIntField(Object source, List<String> keys) {
  if (source is Map) {
    for (final String key in keys) {
      final Object? value = source[key];
      if (value is int) {
        return value;
      }
      if (value is num) {
        return value.toInt();
      }
    }
    return null;
  }
  final dynamic dyn = source;
  for (final String key in keys) {
    try {
      Object? value;
      switch (key) {
        case 'prompt_token_count':
          value = dyn.prompt_token_count;
        case 'promptTokenCount':
          value = dyn.promptTokenCount;
        case 'tool_use_prompt_token_count':
          value = dyn.tool_use_prompt_token_count;
        case 'toolUsePromptTokenCount':
          value = dyn.toolUsePromptTokenCount;
        case 'candidates_token_count':
          value = dyn.candidates_token_count;
        case 'candidatesTokenCount':
          value = dyn.candidatesTokenCount;
        case 'thoughts_token_count':
          value = dyn.thoughts_token_count;
        case 'thoughtsTokenCount':
          value = dyn.thoughtsTokenCount;
        case 'reasoning_tokens':
          value = dyn.reasoning_tokens;
        case 'reasoningTokens':
          value = dyn.reasoningTokens;
        case 'cached_content_token_count':
          value = dyn.cached_content_token_count;
        case 'cachedContentTokenCount':
          value = dyn.cachedContentTokenCount;
        case 'cache_creation_input_tokens':
          value = dyn.cache_creation_input_tokens;
        case 'cacheCreationInputTokens':
          value = dyn.cacheCreationInputTokens;
        case 'system_instruction_tokens':
          value = dyn.system_instruction_tokens;
        case 'systemInstructionTokens':
          value = dyn.systemInstructionTokens;
        case 'token_count':
          value = dyn.token_count;
        case 'tokenCount':
          value = dyn.tokenCount;
      }
      if (value is int) {
        return value;
      }
      if (value is num) {
        return value.toInt();
      }
    } catch (_) {}
  }
  return null;
}

Object? _readObjectField(Object source, List<String> keys) {
  if (source is Map) {
    for (final String key in keys) {
      if (source.containsKey(key)) {
        return source[key];
      }
    }
    return null;
  }
  final dynamic dyn = source;
  for (final String key in keys) {
    try {
      switch (key) {
        case 'prompt_tokens_details':
          return dyn.prompt_tokens_details;
        case 'promptTokensDetails':
          return dyn.promptTokensDetails;
        case 'cache_tokens_details':
          return dyn.cache_tokens_details;
        case 'cacheTokensDetails':
          return dyn.cacheTokensDetails;
        case 'tool_use_prompt_tokens_details':
          return dyn.tool_use_prompt_tokens_details;
        case 'toolUsePromptTokensDetails':
          return dyn.toolUsePromptTokensDetails;
        case 'candidates_tokens_details':
          return dyn.candidates_tokens_details;
        case 'candidatesTokensDetails':
          return dyn.candidatesTokensDetails;
      }
    } catch (_) {}
  }
  return null;
}

Object? _readModalityField(Object source) {
  if (source is Map) {
    return source['modality'];
  }
  try {
    return (source as dynamic).modality;
  } catch (_) {
    return null;
  }
}

Map<String, String> get _safeMetricsEnvironment {
  try {
    return readSystemEnvironment();
  } catch (_) {
    return const <String, String>{};
  }
}

void _record(AdkMetricsRecorder? recorder, AdkMetricRecord metric) {
  (recorder ?? _globalAdkMetricsRecorder).record(metric);
}

String _resolveMetricErrorType(Object error) {
  if (error is String) {
    return error;
  }
  if (error is ToolExecutionError &&
      error.errorType != null &&
      error.errorType!.isNotEmpty) {
    return error.errorType!;
  }
  return error.runtimeType.toString();
}

Map<String, Object?> _inferenceAttributes(
  LlmRequest llmRequest,
  LlmResponse? lastResponse, {
  Map<String, String>? environment,
}) {
  final Map<String, Object?> attrs = <String, Object?>{
    'gen_ai.operation.name': 'generate_content',
    'gen_ai.provider.name': resolveGenAiProviderName(
      llmRequest.model,
      environment: environment,
    ),
    if (llmRequest.model != null && llmRequest.model!.isNotEmpty)
      'gen_ai.request.model': llmRequest.model,
  };
  if (lastResponse != null) {
    final String? responseModel =
        (lastResponse.modelVersion != null &&
            lastResponse.modelVersion!.isNotEmpty)
        ? lastResponse.modelVersion
        : llmRequest.model;
    if (responseModel != null && responseModel.isNotEmpty) {
      attrs['gen_ai.response.model'] = responseModel;
    }
  }
  return attrs;
}

Map<String, Object?> _agentAttributes(String agentName, {Object? error}) {
  return <String, Object?>{
    'gen_ai.agent.name': agentName,
    if (error != null) 'error.type': error.runtimeType.toString(),
  };
}

Map<String, Object?> _toolAttributes(
  String toolName,
  String agentName, {
  String? toolType,
  Object? error,
  String? errorType,
}) {
  return <String, Object?>{
    'gen_ai.agent.name': agentName,
    'gen_ai.tool.name': toolName,
    if (toolType != null && toolType.isNotEmpty) 'gen_ai.tool.type': toolType,
    if (error != null)
      'error.type': _resolveMetricErrorType(error)
    else if (errorType != null && errorType.isNotEmpty)
      'error.type': errorType,
  };
}

// ===========================================================================
// Experimental `adk.experimental.*` metrics (gated by TelemetryConfig)
// ===========================================================================

/// Bucket boundaries for experimental input token histograms.
const List<int> experimentalInputTokenBucketBounds = <int>[
  0,
  128,
  256,
  512,
  1024,
  2048,
  4096,
  8192,
  16384,
  32768,
  65536,
  131072,
  262144,
  524288,
  1048576,
];

/// Bucket boundaries for experimental output token histograms.
const List<int> experimentalOutputTokenBucketBounds = <int>[
  0,
  32,
  64,
  128,
  256,
  512,
  1024,
  2048,
  4096,
  8192,
  16384,
  32768,
  65536,
  131072,
];

/// Metric name for per-invocation input tokens.
const String adkExperimentalInvokeAgentInputTokensMetric =
    'adk.experimental.invoke_agent.input_tokens';

/// Metric name for per-invocation output tokens.
const String adkExperimentalInvokeAgentOutputTokensMetric =
    'adk.experimental.invoke_agent.output_tokens';

/// Metric name for per-invocation total tokens.
const String adkExperimentalInvokeAgentTotalTokensMetric =
    'adk.experimental.invoke_agent.total_tokens';

/// Metric name for per-invocation cache-read input tokens.
const String adkExperimentalInvokeAgentCacheReadInputTokensMetric =
    'adk.experimental.invoke_agent.cache_read.input_tokens';

/// Metric name for per-invocation reasoning output tokens.
const String adkExperimentalInvokeAgentReasoningOutputTokensMetric =
    'adk.experimental.invoke_agent.reasoning.output_tokens';

/// Metric name for per-invocation tool input tokens.
const String adkExperimentalInvokeAgentToolInputTokensMetric =
    'adk.experimental.invoke_agent.tool.input_tokens';

/// Metric name for per-invocation skill loads.
const String adkExperimentalInvokeAgentSkillLoadsMetric =
    'adk.experimental.invoke_agent.skill.loads';

/// Metric name for per-workflow input tokens.
const String adkExperimentalInvokeWorkflowInputTokensMetric =
    'adk.experimental.invoke_workflow.input_tokens';

/// Metric name for per-workflow output tokens.
const String adkExperimentalInvokeWorkflowOutputTokensMetric =
    'adk.experimental.invoke_workflow.output_tokens';

/// Metric name for per-workflow total tokens.
const String adkExperimentalInvokeWorkflowTotalTokensMetric =
    'adk.experimental.invoke_workflow.total_tokens';

/// Metric name for per-workflow cache-read input tokens.
const String adkExperimentalInvokeWorkflowCacheReadInputTokensMetric =
    'adk.experimental.invoke_workflow.cache_read.input_tokens';

/// Metric name for per-workflow reasoning output tokens.
const String adkExperimentalInvokeWorkflowReasoningOutputTokensMetric =
    'adk.experimental.invoke_workflow.reasoning.output_tokens';

/// Metric name for per-workflow tool input tokens.
const String adkExperimentalInvokeWorkflowToolInputTokensMetric =
    'adk.experimental.invoke_workflow.tool.input_tokens';

/// Metric name for per-workflow inference calls.
const String adkExperimentalInvokeWorkflowInferenceCallsMetric =
    'adk.experimental.invoke_workflow.inference_calls';

/// Metric name for per-workflow tool calls.
const String adkExperimentalInvokeWorkflowToolCallsMetric =
    'adk.experimental.invoke_workflow.tool_calls';

/// Metric name for per-workflow skill loads.
const String adkExperimentalInvokeWorkflowSkillLoadsMetric =
    'adk.experimental.invoke_workflow.skill.loads';

/// Metric name for per-workflow compactions.
const String adkExperimentalInvokeWorkflowCompactionsMetric =
    'adk.experimental.invoke_workflow.compactions';

/// Metric name for skill script executions.
const String adkExperimentalSkillScriptExecutionsMetric =
    'adk.experimental.skill.script.executions';

/// Metric name for skill loads.
const String adkExperimentalSkillLoadsMetric = 'adk.experimental.skill.loads';

bool _allExperimentalGatesEnabled(
  List<String> gates, {
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
}) {
  final TelemetryConfig config = telemetryConfig ?? const TelemetryConfig();
  for (final String gate in gates) {
    if (!config.isExperimentalFeatureEnabled(gate, environment: environment)) {
      return false;
    }
  }
  return true;
}

Map<String, Object?> _invokeWorkflowAttrs(
  String rootAgentName,
  String? workflowName, {
  bool nested = false,
}) {
  return <String, Object?>{
    adkRootAgentName: rootAgentName,
    if (workflowName != null && workflowName.isNotEmpty)
      'gen_ai.workflow.name': workflowName,
    if (nested) 'gen_ai.workflow.nested': true,
  };
}

/// Records the token spend accumulated over one agent invocation (gated on `token_usage`).
void recordInvokeAgentTokenUsage(
  String agentName,
  TokenUsage totals, {
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['token_usage'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  final Map<String, Object?> attrs = <String, Object?>{
    'gen_ai.agent.name': agentName,
  };
  void rec(String name, int value, List<int> bounds) {
    _record(
      recorder,
      AdkMetricRecord(
        name: name,
        value: value,
        unit: '{token}',
        description: 'Token usage summed over one agent invocation.',
        attributes: attrs,
        explicitBucketBoundariesAdvisory: bounds,
      ),
    );
  }

  rec(
    adkExperimentalInvokeAgentInputTokensMetric,
    totals.inputTokens ?? 0,
    experimentalInputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeAgentOutputTokensMetric,
    totals.outputTokens ?? 0,
    experimentalOutputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeAgentTotalTokensMetric,
    totals.totalTokens,
    experimentalInputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeAgentCacheReadInputTokensMetric,
    totals.cacheReadInputTokens ?? 0,
    experimentalInputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeAgentReasoningOutputTokensMetric,
    totals.reasoningOutputTokens ?? 0,
    experimentalOutputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeAgentToolInputTokensMetric,
    totals.toolInputTokens ?? 0,
    experimentalInputTokenBucketBounds,
  );
}

/// Records the token spend of one workflow (gated on `workflow` and `token_usage`).
void recordInvokeWorkflowTokenUsage({
  required String rootAgentName,
  String? workflowName,
  required TokenUsage totals,
  bool nested = false,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['workflow', 'token_usage'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  final Map<String, Object?> attrs = _invokeWorkflowAttrs(
    rootAgentName,
    workflowName,
    nested: nested,
  );
  void rec(String name, int value, List<int> bounds) {
    _record(
      recorder,
      AdkMetricRecord(
        name: name,
        value: value,
        unit: '{token}',
        description: 'Token usage summed over one workflow invocation.',
        attributes: attrs,
        explicitBucketBoundariesAdvisory: bounds,
      ),
    );
  }

  rec(
    adkExperimentalInvokeWorkflowInputTokensMetric,
    totals.inputTokens ?? 0,
    experimentalInputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeWorkflowOutputTokensMetric,
    totals.outputTokens ?? 0,
    experimentalOutputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeWorkflowTotalTokensMetric,
    totals.totalTokens,
    experimentalInputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeWorkflowCacheReadInputTokensMetric,
    totals.cacheReadInputTokens ?? 0,
    experimentalInputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeWorkflowReasoningOutputTokensMetric,
    totals.reasoningOutputTokens ?? 0,
    experimentalOutputTokenBucketBounds,
  );
  rec(
    adkExperimentalInvokeWorkflowToolInputTokensMetric,
    totals.toolInputTokens ?? 0,
    experimentalInputTokenBucketBounds,
  );
}

/// Records the inference calls made across one workflow (gated on `workflow`).
void recordInvokeWorkflowInferenceCalls({
  required String rootAgentName,
  String? workflowName,
  required int count,
  bool nested = false,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['workflow'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: adkExperimentalInvokeWorkflowInferenceCallsMetric,
      value: count,
      unit: '1',
      description: 'Number of inference (model) calls over one workflow.',
      attributes: _invokeWorkflowAttrs(
        rootAgentName,
        workflowName,
        nested: nested,
      ),
      explicitBucketBoundariesAdvisory: callCountBucketBounds,
    ),
  );
}

/// Records the tool calls made across one workflow (gated on `workflow`).
void recordInvokeWorkflowToolCalls({
  required String rootAgentName,
  String? workflowName,
  required int count,
  bool nested = false,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['workflow'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: adkExperimentalInvokeWorkflowToolCallsMetric,
      value: count,
      unit: '1',
      description: 'Number of tool calls over one workflow.',
      attributes: _invokeWorkflowAttrs(
        rootAgentName,
        workflowName,
        nested: nested,
      ),
      explicitBucketBoundariesAdvisory: callCountBucketBounds,
    ),
  );
}

/// Records a skill script execution (gated on `skills`).
void recordSkillScriptExecution({
  required String agentName,
  required MaybeHallucinated<String> skillName,
  required MaybeHallucinated<String> scriptPath,
  int? scriptExitCode,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['skills'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  final Map<String, Object?> attrs = <String, Object?>{
    'gen_ai.agent.name': agentName,
    'gen_ai.skill.name': skillName.bounded(),
    'gen_ai.skill.resource.name': scriptPath.bounded(),
    if (scriptExitCode != null)
      adkExperimentalSkillScriptEndedWithError: scriptExitCode != 0,
  };
  _record(
    recorder,
    AdkMetricRecord(
      name: adkExperimentalSkillScriptExecutionsMetric,
      value: 1,
      unit: '1',
      description: 'Number of skill script executions.',
      attributes: attrs,
    ),
  );
}

/// Records one skill load (gated on `skills`).
void recordSkillLoad({
  required String agentName,
  required MaybeHallucinated<String> skillName,
  String? errorType,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['skills'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  final Map<String, Object?> attrs = <String, Object?>{
    'gen_ai.agent.name': agentName,
    'gen_ai.skill.name': skillName.bounded(),
    'error.type': ?errorType,
  };
  _record(
    recorder,
    AdkMetricRecord(
      name: adkExperimentalSkillLoadsMetric,
      value: 1,
      unit: '1',
      description: 'Number of times a skill was loaded.',
      attributes: attrs,
    ),
  );
}

/// Records the number of skill loads in an agent invocation (gated on `skills`).
void recordInvokeAgentSkillLoads(
  String agentName,
  int count, {
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['skills'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: adkExperimentalInvokeAgentSkillLoadsMetric,
      value: count,
      unit: '1',
      description: 'Number of skill loads over one agent invocation.',
      attributes: <String, Object?>{'gen_ai.agent.name': agentName},
      explicitBucketBoundariesAdvisory: callCountBucketBounds,
    ),
  );
}

/// Records the skill loads made across one workflow (gated on `skills` and `workflow`).
void recordInvokeWorkflowSkillLoads({
  required String rootAgentName,
  String? workflowName,
  required int count,
  bool nested = false,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['skills', 'workflow'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: adkExperimentalInvokeWorkflowSkillLoadsMetric,
      value: count,
      unit: '1',
      description: 'Number of skill loads over one workflow.',
      attributes: _invokeWorkflowAttrs(
        rootAgentName,
        workflowName,
        nested: nested,
      ),
      explicitBucketBoundariesAdvisory: callCountBucketBounds,
    ),
  );
}

/// Records the conversation compactions made across one workflow (gated on `compaction` and `workflow`).
void recordInvokeWorkflowCompactions({
  required String rootAgentName,
  String? workflowName,
  required int count,
  bool nested = false,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  if (!_allExperimentalGatesEnabled(
    const <String>['compaction', 'workflow'],
    telemetryConfig: telemetryConfig,
    environment: environment,
  )) {
    return;
  }
  _record(
    recorder,
    AdkMetricRecord(
      name: adkExperimentalInvokeWorkflowCompactionsMetric,
      value: count,
      unit: '1',
      description: 'Number of conversation compactions over one workflow.',
      attributes: _invokeWorkflowAttrs(
        rootAgentName,
        workflowName,
        nested: nested,
      ),
      explicitBucketBoundariesAdvisory: callCountBucketBounds,
    ),
  );
}
