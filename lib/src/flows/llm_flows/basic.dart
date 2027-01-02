/// LLM flow pipeline components and processors.
library;

import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../agents/run_config.dart';
import '../../events/event.dart';
import '../../models/base_llm.dart';
import '../../models/llm_request.dart';
import '../../utils/model_name_utils.dart';
import '../../utils/output_schema_utils.dart';
import '_model_resolution.dart';
import 'base_llm_flow.dart';

Object? _stripProactiveAudio(Object? proactivity) {
  if (proactivity == null) {
    return null;
  }
  if (proactivity is Map) {
    final Map<String, Object?> copy = <String, Object?>{};
    proactivity.forEach((Object? key, Object? value) {
      final String k = '$key';
      if (k == 'proactive_audio' || k == 'proactiveAudio') {
        return;
      }
      if (value != null) {
        copy[k] = _copyOrNone(value);
      }
    });
    return copy.isEmpty ? null : copy;
  }
  try {
    final Object? updated = (proactivity as dynamic).copyWith(
      proactiveAudio: null,
    );
    try {
      final Object? dumped = (updated as dynamic).toJson();
      if (dumped is Map) {
        final bool hasNonNull = dumped.entries.any(
          (MapEntry<Object?, Object?> e) =>
              e.key != 'proactive_audio' &&
              e.key != 'proactiveAudio' &&
              e.value != null,
        );
        return hasNonNull ? updated : null;
      }
    } on NoSuchMethodError {
      // Fall through to return updated object.
    }
    return updated;
  } on NoSuchMethodError {
    try {
      final Object? dumped = (proactivity as dynamic).toJson();
      if (dumped is Map) {
        return _stripProactiveAudio(dumped);
      }
    } on NoSuchMethodError {
      // Unknown proactivity type.
    }
    return null;
  }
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
  return runConfig?.httpOptions;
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
    final BaseLlm resolvedModel = await resolveModelAsync(
      agent,
      invocationContext,
      llmRequest: llmRequest,
    );
    llmRequest.model = resolvedModel.model;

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
    if (agent.mode != 'task' &&
        canSetNativeOutputSchema(agent, model: resolvedModel)) {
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
      llmRequest.liveConnectConfig.avatarConfig = runConfig.avatarConfig == null
          ? null
          : Map<String, Object?>.from(runConfig.avatarConfig!);
      llmRequest.liveConnectConfig.translationConfig =
          _copyOrNone(runConfig.translationConfig);

      String? activeModelName = llmRequest.model;
      if (suppliesModel(agent, live: true)) {
        final BaseLlm liveModel = await resolveModelAsync(
          agent,
          invocationContext,
          live: true,
          llmRequest: llmRequest,
        );
        if (liveModel.model.isNotEmpty) {
          activeModelName = liveModel.model;
        }
      }
      final bool isGemini3x = isGemini3OrNewerLive(activeModelName);
      llmRequest.liveConnectConfig.enableAffectiveDialog = isGemini3x
          ? null
          : runConfig.enableAffectiveDialog;
      final Object? proactivity;
      if (!isGemini3x) {
        proactivity = runConfig.proactivity;
      } else if (runConfig.proactivity != null &&
          isGemini4OrNewerLive(activeModelName)) {
        proactivity = _stripProactiveAudio(runConfig.proactivity);
      } else {
        proactivity = null;
      }
      llmRequest.liveConnectConfig.proactivity = proactivity;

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
