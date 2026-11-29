/// LLM flow pipeline components and processors.
library;

import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../agents/run_config.dart';
import '../../events/event.dart';
import '../../models/llm_request.dart';
import '../../utils/model_name_utils.dart';
import '../../utils/output_schema_utils.dart';
import 'base_llm_flow.dart';

bool _isGemini35LiveTranslate(String? modelString) {
  if (modelString == null || modelString.isEmpty) {
    return false;
  }
  final String modelName = extractModelName(modelString);
  return modelName.startsWith('gemini-3.5-live-translate');
}

bool _isGemini3xLive(String? modelString) {
  if (modelString == null || modelString.isEmpty) {
    return false;
  }
  final String modelName = extractModelName(modelString);
  return modelName.startsWith('gemini-3.') &&
      modelName.contains('-live') &&
      !_isGemini35LiveTranslate(modelString);
}

Object? _copyOrNone(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is Map) {
    return value.map(
      (Object? k, Object? v) => MapEntry<Object?, Object?>(k, _copyOrNone(v)),
    );
  }
  if (value is List) {
    return value.map<Object?>(_copyOrNone).toList();
  }
  try {
    return (value as dynamic).copyWith();
  } on NoSuchMethodError {
    return value;
  }
}

void _copyDynamicHttpOptionField(
  HttpOptions source,
  HttpOptions target,
  Object? Function(dynamic options) read,
  void Function(dynamic options, Object? value) write,
) {
  try {
    final Object? value = read(source);
    if (value != null) {
      write(target, value);
    }
  } on NoSuchMethodError {
    // Field not declared on HttpOptions.
  }
}

void _mergeRunConfigHttpOptions(
  GenerateContentConfig config,
  HttpOptions runConfigHttpOptions,
) {
  if (config.httpOptions == null) {
    config.httpOptions = runConfigHttpOptions.copyWith();
    return;
  }

  if (runConfigHttpOptions.headers.isNotEmpty) {
    config.httpOptions!.headers = <String, String>{
      ...config.httpOptions!.headers,
      ...runConfigHttpOptions.headers,
    };
  }

  if (runConfigHttpOptions.retryOptions != null) {
    config.httpOptions!.retryOptions = runConfigHttpOptions.retryOptions!
        .copyWith();
  }

  _copyDynamicHttpOptionField(
    runConfigHttpOptions,
    config.httpOptions!,
    (dynamic o) => o.timeout,
    (dynamic o, Object? v) => o.timeout = v,
  );
  _copyDynamicHttpOptionField(
    runConfigHttpOptions,
    config.httpOptions!,
    (dynamic o) => o.extraBody,
    (dynamic o, Object? v) => o.extraBody = v,
  );
}

HttpOptions? _readRunConfigHttpOptions(RunConfig? runConfig) {
  if (runConfig == null) {
    return null;
  }
  try {
    final Object? value = (runConfig as dynamic).httpOptions;
    if (value is HttpOptions) {
      return value;
    }
  } on NoSuchMethodError {
    // RunConfig does not declare httpOptions yet.
  }
  return null;
}

void _forwardLiveSamplingParam(
  LiveConnectConfig liveConfig,
  Object? value,
  Object? Function(dynamic cfg) read,
  void Function(dynamic cfg, Object? value) write,
) {
  if (value == null) {
    return;
  }
  try {
    if (read(liveConfig) == null) {
      write(liveConfig, value);
    }
  } on NoSuchMethodError {
    // LiveConnectConfig does not yet declare this sampling field.
  }
}

String? _resolveLiveModelName(LlmAgent agent) {
  try {
    final Object? liveModel = (agent as dynamic).canonicalLiveModel;
    if (liveModel != null) {
      final Object? name = (liveModel as dynamic).model;
      if (name is String && name.isNotEmpty) {
        return name;
      }
    }
  } on NoSuchMethodError {
    // canonicalLiveModel not yet declared on LlmAgent.
  }
  return null;
}

/// Populates baseline request fields from agent configuration.
class BasicLlmRequestProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'basic';

  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final LlmAgent agent = invocationContext.agent as LlmAgent;
    llmRequest.model = agent.canonicalModel.model;

    // Preserved across the agent-config overwrite below, then merged back.
    final HttpOptions? runConfigHttpOptions =
        _readRunConfigHttpOptions(invocationContext.runConfig) ??
        llmRequest.config.httpOptions;

    final GenerateContentConfig? generateContentConfig =
        agent.generateContentConfig;
    llmRequest.config = generateContentConfig != null
        ? copyRequestScopedFields(generateContentConfig)
        : GenerateContentConfig();

    if (runConfigHttpOptions != null) {
      _mergeRunConfigHttpOptions(llmRequest.config, runConfigHttpOptions);
    }

    final RunConfig? runConfig = invocationContext.runConfig;
    if (runConfig != null &&
        runConfig.labels != null &&
        runConfig.labels!.isNotEmpty) {
      final Map<String, String> labels = Map<String, String>.from(
        llmRequest.config.labels,
      );
      labels.addAll(runConfig.labels!);
      llmRequest.config.labels = labels;
    }

    // Keep parity with Python behavior: set output schema directly when tools
    // are absent or when model supports native schema+tools together.
    if (agent.mode != 'task' && canSetNativeOutputSchema(agent)) {
      llmRequest.setOutputSchema(agent.outputSchema!);
    }

    // Forward sampling parameters into liveConnectConfig when supported.
    if (generateContentConfig != null) {
      final LiveConnectConfig liveConfig = llmRequest.liveConnectConfig;
      _forwardLiveSamplingParam(
        liveConfig,
        generateContentConfig.temperature,
        (dynamic c) => c.temperature,
        (dynamic c, Object? v) => c.temperature = v,
      );
      _forwardLiveSamplingParam(
        liveConfig,
        generateContentConfig.topP,
        (dynamic c) => c.topP,
        (dynamic c, Object? v) => c.topP = v,
      );
      _forwardLiveSamplingParam(
        liveConfig,
        generateContentConfig.topK,
        (dynamic c) => c.topK,
        (dynamic c, Object? v) => c.topK = v,
      );
      _forwardLiveSamplingParam(
        liveConfig,
        generateContentConfig.maxOutputTokens,
        (dynamic c) => c.maxOutputTokens,
        (dynamic c, Object? v) => c.maxOutputTokens = v,
      );
      _forwardLiveSamplingParam(
        liveConfig,
        generateContentConfig.seed,
        (dynamic c) => c.seed,
        (dynamic c, Object? v) => c.seed = v,
      );
      _forwardLiveSamplingParam(
        liveConfig,
        generateContentConfig.mediaResolution,
        (dynamic c) => c.mediaResolution,
        (dynamic c, Object? v) => c.mediaResolution = v,
      );
    }

    if (runConfig != null) {
      llmRequest.liveConnectConfig.responseModalities =
          runConfig.responseModalities;
      llmRequest.liveConnectConfig.speechConfig = runConfig.speechConfig;
      llmRequest.liveConnectConfig.outputAudioTranscription =
          runConfig.outputAudioTranscription;
      llmRequest.liveConnectConfig.inputAudioTranscription =
          runConfig.inputAudioTranscription;
      llmRequest.liveConnectConfig.realtimeInputConfig =
          runConfig.realtimeInputConfig;
      llmRequest.liveConnectConfig.explicitVadSignal =
          runConfig.explicitVadSignal;

      final String? activeModelName =
          _resolveLiveModelName(agent) ?? llmRequest.model;
      final bool isGemini3x = _isGemini3xLive(activeModelName);
      llmRequest.liveConnectConfig.enableAffectiveDialog = isGemini3x
          ? null
          : runConfig.enableAffectiveDialog;
      llmRequest.liveConnectConfig.proactivity = isGemini3x
          ? null
          : runConfig.proactivity;

      llmRequest.liveConnectConfig.sessionResumption = _copyOrNone(
        runConfig.sessionResumption,
      );
      llmRequest.liveConnectConfig.historyConfig = _copyOrNone(
        runConfig.historyConfig,
      );
      llmRequest.liveConnectConfig.contextWindowCompression =
          runConfig.contextWindowCompression;
    }
  }
}
