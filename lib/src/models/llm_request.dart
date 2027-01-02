/// Model request payload and tool declaration schemas.
library;

import 'dart:developer' as developer;

import '../tools/base_tool.dart';
import '../types/content.dart';
import 'base_llm.dart';
import 'generate_content_body.dart' as body_converter;

/// Per-step cache of resolved [BaseLlm] instances on an [LlmRequest].
///
/// Entries are separated by `live` mode and guarded by agent identity so
/// reusing a request object with a different agent misses cleanly.
class StepModelCache {
  /// Creates an empty per-step model cache.
  StepModelCache();

  final Map<bool, (Object, BaseLlm)> _entries = <bool, (Object, BaseLlm)>{};

  /// Returns the cached model for [agent] and [live] mode, or `null`.
  BaseLlm? get(Object agent, {required bool live}) {
    final (Object, BaseLlm)? entry = _entries[live];
    if (entry != null && identical(entry.$1, agent)) {
      return entry.$2;
    }
    return null;
  }

  /// Stores [model] for [agent] and [live] mode.
  void put(Object agent, {required bool live, required BaseLlm model}) {
    _entries[live] = (agent, model);
  }
}

ToolDeclaration? _findToolWithFunctionDeclarations(LlmRequest request) {
  final List<ToolDeclaration>? tools = request.config.tools;
  if (tools == null) {
    return null;
  }
  for (final ToolDeclaration tool in tools) {
    if (tool.functionDeclarations.isNotEmpty) {
      return tool;
    }
  }
  return null;
}

/// Returns whether ADK inserted [content] as transient user context on
/// [llmRequest] rather than the user.
bool isTransientUserContent(LlmRequest llmRequest, Content content) =>
    llmRequest.isTransientUserContent(content);

/// Returns the last content in [llmRequest] not inserted as transient ADK
/// context, or `null` if none exists.
Content? lastNonTransientContent(LlmRequest llmRequest) =>
    llmRequest.lastNonTransientContent;

/// Returns whether a loader tool appended [content] to [llmRequest] for its
/// own response.
bool isToolAppendedContent(LlmRequest llmRequest, Content content) =>
    llmRequest.isToolAppendedContent(content);

/// Appends [content] to [llmRequest] and marks it as tool-appended so loader
/// tools can look past it when locating their own function responses.
void appendToolContent(LlmRequest llmRequest, Content content) =>
    llmRequest.appendToolContent(content);

/// Copies request-scoped mutable containers on [config] so per-request
/// assembly or callbacks do not mutate the source configuration.
GenerateContentConfig copyRequestScopedFields(GenerateContentConfig config) {
  return config.copyWith();
}

const Object _declarationUnset = Object();

/// Function-calling declaration exposed to the model.
class FunctionDeclaration {
  /// Creates a function declaration.
  FunctionDeclaration({
    required this.name,
    this.description = '',
    JsonMap? parameters,
    this.response,
    this.responseJsonSchema,
    this.behavior,
  }) : parameters = parameters ?? <String, dynamic>{};

  /// The function name.
  String name;

  /// The function description shown to the model.
  String description;

  /// JSON schema parameters for the function.
  JsonMap parameters;

  /// Optional JSON schema for the function's return value.
  JsonMap? response;

  /// Optional raw JSON schema for the function's return value.
  Object? responseJsonSchema;

  /// Optional Live API tool behavior (`BLOCKING` or `NON_BLOCKING`).
  ToolBehavior? behavior;

  /// Returns a copy of this declaration with optional overrides.
  FunctionDeclaration copyWith({
    String? name,
    String? description,
    JsonMap? parameters,
    Object? response = _declarationUnset,
    Object? responseJsonSchema = _declarationUnset,
    Object? behavior = _declarationUnset,
  }) {
    return FunctionDeclaration(
      name: name ?? this.name,
      description: description ?? this.description,
      parameters: parameters ?? _deepCopyJsonMap(this.parameters),
      response: identical(response, _declarationUnset)
          ? (this.response == null ? null : _deepCopyJsonMap(this.response!))
          : response as JsonMap?,
      responseJsonSchema: identical(responseJsonSchema, _declarationUnset)
          ? _deepCopyJsonValue(this.responseJsonSchema)
          : responseJsonSchema,
      behavior: identical(behavior, _declarationUnset)
          ? this.behavior
          : behavior as ToolBehavior?,
    );
  }
}

JsonMap _deepCopyJsonMap(Map<Object?, Object?> source) {
  return source.map(
    (Object? key, Object? value) => MapEntry('$key', _deepCopyJsonValue(value)),
  );
}

Object? _deepCopyJsonValue(Object? value) {
  if (value is Map) {
    return _deepCopyJsonMap(value);
  }
  if (value is List) {
    return value.map(_deepCopyJsonValue).toList();
  }
  return value;
}

/// Retry policy for HTTP model requests.
class HttpRetryOptions {
  /// Creates HTTP retry options.
  HttpRetryOptions({
    this.attempts,
    this.initialDelay,
    this.maxDelay,
    this.expBase,
    this.jitter,
    List<int>? httpStatusCodes,
  }) : httpStatusCodes = httpStatusCodes ?? <int>[];

  /// Maximum number of retry attempts.
  int? attempts;

  /// Initial retry delay in seconds.
  double? initialDelay;

  /// Maximum retry delay in seconds.
  double? maxDelay;

  /// Exponential backoff multiplier.
  double? expBase;

  /// Maximum random jitter in seconds added to exponential backoff.
  double? jitter;

  /// HTTP status codes that should be retried.
  List<int> httpStatusCodes;

  /// Returns a copy of these retry options with optional overrides.
  HttpRetryOptions copyWith({
    Object? attempts = _sentinel,
    Object? initialDelay = _sentinel,
    Object? maxDelay = _sentinel,
    Object? expBase = _sentinel,
    Object? jitter = _sentinel,
    List<int>? httpStatusCodes,
  }) {
    return HttpRetryOptions(
      attempts: identical(attempts, _sentinel)
          ? this.attempts
          : attempts as int?,
      initialDelay: identical(initialDelay, _sentinel)
          ? this.initialDelay
          : initialDelay as double?,
      maxDelay: identical(maxDelay, _sentinel)
          ? this.maxDelay
          : maxDelay as double?,
      expBase: identical(expBase, _sentinel)
          ? this.expBase
          : expBase as double?,
      jitter: identical(jitter, _sentinel) ? this.jitter : jitter as double?,
      httpStatusCodes: httpStatusCodes ?? List<int>.from(this.httpStatusCodes),
    );
  }
}

/// HTTP configuration for model API requests.
class HttpOptions {
  /// Creates HTTP options.
  HttpOptions({
    this.retryOptions,
    Map<String, String>? headers,
    this.apiVersion,
    this.timeout,
    Map<String, Object?>? extraBody,
  }) : headers = headers ?? <String, String>{},
       extraBody = extraBody == null ? null : Map<String, Object?>.from(extraBody);

  /// Retry policy for outbound requests.
  HttpRetryOptions? retryOptions;

  /// Additional HTTP headers.
  Map<String, String> headers;

  /// Optional API version override.
  String? apiVersion;

  /// Optional request timeout in milliseconds.
  int? timeout;

  /// Optional extra JSON body fields for provider requests.
  Map<String, Object?>? extraBody;

  /// Returns a copy of these HTTP options with optional overrides.
  HttpOptions copyWith({
    Object? retryOptions = _sentinel,
    Map<String, String>? headers,
    Object? apiVersion = _sentinel,
    Object? timeout = _sentinel,
    Object? extraBody = _sentinel,
  }) {
    return HttpOptions(
      retryOptions: identical(retryOptions, _sentinel)
          ? this.retryOptions?.copyWith()
          : retryOptions as HttpRetryOptions?,
      headers: headers ?? Map<String, String>.from(this.headers),
      apiVersion: identical(apiVersion, _sentinel)
          ? this.apiVersion
          : apiVersion as String?,
      timeout: identical(timeout, _sentinel) ? this.timeout : timeout as int?,
      extraBody: identical(extraBody, _sentinel)
          ? (this.extraBody == null
                ? null
                : Map<String, Object?>.from(this.extraBody!))
          : extraBody as Map<String, Object?>?,
    );
  }
}

/// Tool declaration payload sent to model backends.
class ToolDeclaration {
  /// Creates a tool declaration.
  ToolDeclaration({
    List<FunctionDeclaration>? functionDeclarations,
    this.googleSearch,
    this.googleSearchRetrieval,
    this.urlContext,
    this.codeExecution,
    this.googleMaps,
    this.enterpriseWebSearch,
    this.retrieval,
    this.computerUse,
    this.fileSearch,
  }) : functionDeclarations = functionDeclarations ?? <FunctionDeclaration>[];

  /// Function-calling declarations exposed under this tool entry.
  List<FunctionDeclaration> functionDeclarations;

  /// Backend-specific Google Search tool config.
  Object? googleSearch;

  /// Backend-specific Google Search Retrieval tool config.
  Object? googleSearchRetrieval;

  /// Backend-specific URL Context tool config.
  Object? urlContext;

  /// Backend-specific code execution tool config.
  Object? codeExecution;

  /// Backend-specific Google Maps tool config.
  Object? googleMaps;

  /// Backend-specific enterprise web search tool config.
  Object? enterpriseWebSearch;

  /// Backend-specific retrieval tool config.
  Object? retrieval;

  /// Backend-specific computer use tool config.
  Object? computerUse;

  /// Backend-specific file search tool config.
  Object? fileSearch;

  /// Returns a copy of this tool declaration with optional overrides.
  ToolDeclaration copyWith({
    List<FunctionDeclaration>? functionDeclarations,
    Object? googleSearch = _sentinel,
    Object? googleSearchRetrieval = _sentinel,
    Object? urlContext = _sentinel,
    Object? codeExecution = _sentinel,
    Object? googleMaps = _sentinel,
    Object? enterpriseWebSearch = _sentinel,
    Object? retrieval = _sentinel,
    Object? computerUse = _sentinel,
    Object? fileSearch = _sentinel,
  }) {
    return ToolDeclaration(
      functionDeclarations:
          functionDeclarations ??
          this.functionDeclarations
              .map((declaration) => declaration.copyWith())
              .toList(),
      googleSearch: identical(googleSearch, _sentinel)
          ? this.googleSearch
          : googleSearch,
      googleSearchRetrieval: identical(googleSearchRetrieval, _sentinel)
          ? this.googleSearchRetrieval
          : googleSearchRetrieval,
      urlContext: identical(urlContext, _sentinel)
          ? this.urlContext
          : urlContext,
      codeExecution: identical(codeExecution, _sentinel)
          ? this.codeExecution
          : codeExecution,
      googleMaps: identical(googleMaps, _sentinel)
          ? this.googleMaps
          : googleMaps,
      enterpriseWebSearch: identical(enterpriseWebSearch, _sentinel)
          ? this.enterpriseWebSearch
          : enterpriseWebSearch,
      retrieval: identical(retrieval, _sentinel) ? this.retrieval : retrieval,
      computerUse: identical(computerUse, _sentinel)
          ? this.computerUse
          : computerUse,
      fileSearch: identical(fileSearch, _sentinel)
          ? this.fileSearch
          : fileSearch,
    );
  }
}

/// Function-calling modes recognized by model providers.
enum FunctionCallingConfigMode {
  /// Unspecified function-calling mode, deferring to the provider default.
  modeUnspecified,

  /// Allows the model to decide between generating text or calling functions.
  auto,

  /// Forces the model to predict at least one function call.
  any,

  /// Disables function calling for the request.
  none,

  /// Validates tool calls strictly against declared schemas and allowed functions.
  validated,
}

/// Function-calling configuration attached to tool settings.
class FunctionCallingConfig {
  /// Creates a function-calling configuration.
  FunctionCallingConfig({
    this.mode = FunctionCallingConfigMode.modeUnspecified,
    List<String>? allowedFunctionNames,
  }) : allowedFunctionNames = allowedFunctionNames ?? <String>[];

  /// Provider mode controlling function-calling behavior.
  FunctionCallingConfigMode mode;

  /// Allowed function names when mode constrains the callable set.
  List<String> allowedFunctionNames;

  /// Returns a copy of this function-calling configuration.
  FunctionCallingConfig copyWith({
    FunctionCallingConfigMode? mode,
    List<String>? allowedFunctionNames,
  }) {
    return FunctionCallingConfig(
      mode: mode ?? this.mode,
      allowedFunctionNames:
          allowedFunctionNames ?? List<String>.from(this.allowedFunctionNames),
    );
  }
}

/// Tool-level configuration wrapper for model requests.
class LlmToolConfig {
  /// Creates an LLM tool configuration.
  LlmToolConfig({
    this.functionCallingConfig,
    this.includeServerSideToolInvocations,
  });

  /// Function-calling behavior for tool execution.
  FunctionCallingConfig? functionCallingConfig;

  /// Whether to include server-side tool invocations in model responses.
  bool? includeServerSideToolInvocations;

  /// Returns a copy of this tool configuration with optional overrides.
  LlmToolConfig copyWith({
    Object? functionCallingConfig = _sentinel,
    Object? includeServerSideToolInvocations = _sentinel,
  }) {
    return LlmToolConfig(
      functionCallingConfig: identical(functionCallingConfig, _sentinel)
          ? this.functionCallingConfig?.copyWith()
          : functionCallingConfig as FunctionCallingConfig?,
      includeServerSideToolInvocations:
          identical(includeServerSideToolInvocations, _sentinel)
          ? this.includeServerSideToolInvocations
          : includeServerSideToolInvocations as bool?,
    );
  }
}

/// Configuration for SDK-managed automatic function calling.
class AutomaticFunctionCallingConfig {
  /// Creates an automatic function-calling configuration.
  AutomaticFunctionCallingConfig({
    this.disable = false,
    this.maximumRemoteCalls,
  });

  /// Whether automatic function calling is disabled.
  bool disable;

  /// Maximum number of remote function calls allowed when enabled.
  int? maximumRemoteCalls;

  /// Returns a copy of this configuration with optional overrides.
  AutomaticFunctionCallingConfig copyWith({
    bool? disable,
    Object? maximumRemoteCalls = _sentinel,
  }) {
    return AutomaticFunctionCallingConfig(
      disable: disable ?? this.disable,
      maximumRemoteCalls: identical(maximumRemoteCalls, _sentinel)
          ? this.maximumRemoteCalls
          : maximumRemoteCalls as int?,
    );
  }
}

/// Generation configuration for text/content model calls.
class GenerateContentConfig {
  /// Creates generation settings for content requests.
  GenerateContentConfig({
    this.tools,
    this.systemInstruction,
    this.temperature,
    this.topP,
    this.topK,
    this.maxOutputTokens,
    List<String>? stopSequences,
    this.frequencyPenalty,
    this.presencePenalty,
    this.seed,
    this.candidateCount,
    this.responseLogprobs,
    this.logprobs,
    this.thinkingConfig,
    this.responseSchema,
    this.responseJsonSchema,
    this.responseMimeType,
    this.responseModalities,
    this.speechConfig,
    this.toolConfig,
    this.automaticFunctionCalling,
    this.cachedContent,
    this.httpOptions,
    Map<String, String>? labels,
    this.safetySettings,
    this.shouldReturnHttpResponse,
    this.routingConfig,
    this.modelSelectionConfig,
    this.mediaResolution,
    this.audioTimestamp,
    this.imageConfig,
    this.modelArmorConfig,
    this.serviceTier,
    this.audioTranscriptionConfig,
    this.continuationToken,
    this.automaticContinuation,
    this.generationOutputConfig,
    this.enableEnhancedCivicAnswers,
    this.store,
    this.enableAffectiveDialog,
  }) : stopSequences = stopSequences ?? <String>[],
       labels = labels ?? <String, String>{};

  /// Tool declarations available to the model.
  List<ToolDeclaration>? tools;

  /// System instruction text sent with the request.
  String? systemInstruction;

  /// Sampling temperature.
  double? temperature;

  /// Nucleus sampling parameter.
  double? topP;

  /// Top-k sampling parameter.
  int? topK;

  /// Maximum output token count.
  int? maxOutputTokens;

  /// Stop sequences that terminate generation.
  List<String> stopSequences;

  /// Frequency penalty parameter.
  double? frequencyPenalty;

  /// Presence penalty parameter.
  double? presencePenalty;

  /// Seed used for deterministic sampling.
  int? seed;

  /// Number of response candidates to request.
  int? candidateCount;

  /// Whether to include response log probabilities.
  bool? responseLogprobs;

  /// Number of top log probabilities to return.
  int? logprobs;

  /// Provider-specific thinking configuration.
  Object? thinkingConfig;

  /// Provider-specific structured response schema.
  Object? responseSchema;

  /// Raw JSON schema payload for structured outputs.
  Object? responseJsonSchema;

  /// Preferred response MIME type.
  String? responseMimeType;

  /// Requested response modalities, such as text or audio.
  List<String>? responseModalities;

  /// Provider-specific speech configuration for synthesized audio.
  Object? speechConfig;

  /// Tool execution configuration.
  LlmToolConfig? toolConfig;

  /// Automatic function-calling configuration.
  AutomaticFunctionCallingConfig? automaticFunctionCalling;

  /// Cached content resource identifier.
  String? cachedContent;

  /// HTTP options for outbound model calls.
  HttpOptions? httpOptions;

  /// Provider labels attached to this request.
  Map<String, String> labels;

  /// Safety filter settings for model generation.
  List<Object?>? safetySettings;

  /// Whether raw HTTP responses are returned by the client.
  bool? shouldReturnHttpResponse;

  /// Vertex AI model routing configuration.
  Object? routingConfig;

  /// Vertex AI model selection configuration.
  Object? modelSelectionConfig;

  /// Media resolution preference for multimodal inputs.
  Object? mediaResolution;

  /// Whether audio timestamps should be included in the response (Vertex AI).
  bool? audioTimestamp;

  /// Image generation/output configuration.
  Object? imageConfig;

  /// Vertex AI Model Armor configuration.
  Object? modelArmorConfig;

  /// Serving tier for this request.
  Object? serviceTier;

  /// Vertex AI audio transcription configuration.
  Object? audioTranscriptionConfig;

  /// Vertex AI continuation token for multi-part generation.
  Object? continuationToken;

  /// Whether automatic continuation is enabled on the client.
  bool? automaticContinuation;

  /// Vertex AI generation output configuration (`outputConfig` on the wire).
  Object? generationOutputConfig;

  /// Whether enhanced civic answers are enabled (Gemini Developer API only).
  bool? enableEnhancedCivicAnswers;

  /// Whether to store the request/response (Gemini Developer API only).
  bool? store;

  /// Whether affective dialog behavior is enabled.
  bool? enableAffectiveDialog;

  /// Returns a copy of this generation configuration.
  GenerateContentConfig copyWith({
    Object? tools = _sentinel,
    Object? systemInstruction = _sentinel,
    Object? temperature = _sentinel,
    Object? topP = _sentinel,
    Object? topK = _sentinel,
    Object? maxOutputTokens = _sentinel,
    List<String>? stopSequences,
    Object? frequencyPenalty = _sentinel,
    Object? presencePenalty = _sentinel,
    Object? seed = _sentinel,
    Object? candidateCount = _sentinel,
    Object? responseLogprobs = _sentinel,
    Object? logprobs = _sentinel,
    Object? thinkingConfig = _sentinel,
    Object? responseSchema = _sentinel,
    Object? responseJsonSchema = _sentinel,
    Object? responseMimeType = _sentinel,
    Object? responseModalities = _sentinel,
    Object? speechConfig = _sentinel,
    Object? toolConfig = _sentinel,
    Object? automaticFunctionCalling = _sentinel,
    Object? cachedContent = _sentinel,
    Object? httpOptions = _sentinel,
    Map<String, String>? labels,
  }) {
    return GenerateContentConfig(
      tools: identical(tools, _sentinel)
          ? this.tools?.map((declaration) => declaration.copyWith()).toList()
          : tools as List<ToolDeclaration>?,
      systemInstruction: identical(systemInstruction, _sentinel)
          ? this.systemInstruction
          : systemInstruction as String?,
      temperature: identical(temperature, _sentinel)
          ? this.temperature
          : temperature as double?,
      topP: identical(topP, _sentinel) ? this.topP : topP as double?,
      topK: identical(topK, _sentinel) ? this.topK : topK as int?,
      maxOutputTokens: identical(maxOutputTokens, _sentinel)
          ? this.maxOutputTokens
          : maxOutputTokens as int?,
      stopSequences: stopSequences ?? List<String>.from(this.stopSequences),
      frequencyPenalty: identical(frequencyPenalty, _sentinel)
          ? this.frequencyPenalty
          : frequencyPenalty as double?,
      presencePenalty: identical(presencePenalty, _sentinel)
          ? this.presencePenalty
          : presencePenalty as double?,
      seed: identical(seed, _sentinel) ? this.seed : seed as int?,
      candidateCount: identical(candidateCount, _sentinel)
          ? this.candidateCount
          : candidateCount as int?,
      responseLogprobs: identical(responseLogprobs, _sentinel)
          ? this.responseLogprobs
          : responseLogprobs as bool?,
      logprobs: identical(logprobs, _sentinel)
          ? this.logprobs
          : logprobs as int?,
      thinkingConfig: identical(thinkingConfig, _sentinel)
          ? this.thinkingConfig
          : thinkingConfig,
      responseSchema: identical(responseSchema, _sentinel)
          ? this.responseSchema
          : responseSchema,
      responseJsonSchema: identical(responseJsonSchema, _sentinel)
          ? this.responseJsonSchema
          : responseJsonSchema,
      responseMimeType: identical(responseMimeType, _sentinel)
          ? this.responseMimeType
          : responseMimeType as String?,
      responseModalities: identical(responseModalities, _sentinel)
          ? (this.responseModalities == null
              ? null
              : List<String>.from(this.responseModalities!))
          : responseModalities as List<String>?,
      speechConfig: identical(speechConfig, _sentinel)
          ? this.speechConfig
          : speechConfig,
      toolConfig: identical(toolConfig, _sentinel)
          ? this.toolConfig?.copyWith()
          : toolConfig as LlmToolConfig?,
      automaticFunctionCalling: identical(automaticFunctionCalling, _sentinel)
          ? this.automaticFunctionCalling?.copyWith()
          : automaticFunctionCalling as AutomaticFunctionCallingConfig?,
      cachedContent: identical(cachedContent, _sentinel)
          ? this.cachedContent
          : cachedContent as String?,
      httpOptions: identical(httpOptions, _sentinel)
          ? this.httpOptions?.copyWith()
          : httpOptions as HttpOptions?,
      labels: labels ?? Map<String, String>.from(this.labels),
      safetySettings: safetySettings == null
          ? null
          : List<Object?>.from(safetySettings!),
      shouldReturnHttpResponse: shouldReturnHttpResponse,
      routingConfig: routingConfig,
      modelSelectionConfig: modelSelectionConfig,
      mediaResolution: mediaResolution,
      audioTimestamp: audioTimestamp,
      imageConfig: imageConfig,
      modelArmorConfig: modelArmorConfig,
      serviceTier: serviceTier,
      audioTranscriptionConfig: audioTranscriptionConfig,
      continuationToken: continuationToken,
      automaticContinuation: automaticContinuation,
      generationOutputConfig: generationOutputConfig,
      enableEnhancedCivicAnswers: enableEnhancedCivicAnswers,
      store: store,
      enableAffectiveDialog: enableAffectiveDialog,
    );
  }
}

/// Realtime connection configuration for live model sessions.
class LiveConnectConfig {
  /// Creates live connection settings.
  LiveConnectConfig({
    this.responseModalities,
    this.speechConfig,
    this.outputAudioTranscription,
    this.inputAudioTranscription,
    this.systemInstruction,
    this.tools,
    this.httpOptions,
    this.realtimeInputConfig,
    this.enableAffectiveDialog,
    this.proactivity,
    this.sessionResumption,
    this.historyConfig,
    this.contextWindowCompression,
    this.explicitVadSignal,
    this.thinkingConfig,
    this.safetySettings,
    this.avatarConfig,
    this.translationConfig,
  });

  /// Requested response modalities, such as text or audio.
  List<String>? responseModalities;

  /// Provider-specific speech configuration.
  Object? speechConfig;

  /// Provider output transcription configuration.
  Object? outputAudioTranscription;

  /// Provider input transcription configuration.
  Object? inputAudioTranscription;

  /// System instruction payload for the live session.
  Object? systemInstruction;

  /// Tool declarations available during live sessions.
  List<ToolDeclaration>? tools;

  /// HTTP options for the live session.
  HttpOptions? httpOptions;

  /// Provider realtime input configuration.
  Object? realtimeInputConfig;

  /// Optional avatar configuration for live video sessions.
  Object? avatarConfig;

  /// Optional translation configuration for live sessions.
  Object? translationConfig;

  /// Whether affective dialog behavior is enabled.
  bool? enableAffectiveDialog;

  /// Provider proactivity configuration.
  Object? proactivity;

  /// Provider session resumption configuration.
  Object? sessionResumption;

  /// Provider live history exchange configuration.
  Object? historyConfig;

  /// Provider context window compression configuration.
  Object? contextWindowCompression;

  /// Whether explicit Voice Activity Detection (VAD) signals should be returned.
  bool? explicitVadSignal;

  /// Provider thinking configuration for the live session.
  Object? thinkingConfig;

  /// Provider safety settings for the live session.
  Object? safetySettings;

  /// Returns a copy of this live configuration.
  LiveConnectConfig copyWith({
    List<String>? responseModalities,
    Object? speechConfig = _sentinel,
    Object? outputAudioTranscription = _sentinel,
    Object? inputAudioTranscription = _sentinel,
    Object? systemInstruction = _sentinel,
    Object? tools = _sentinel,
    Object? httpOptions = _sentinel,
    Object? realtimeInputConfig = _sentinel,
    Object? enableAffectiveDialog = _sentinel,
    Object? proactivity = _sentinel,
    Object? sessionResumption = _sentinel,
    Object? historyConfig = _sentinel,
    Object? contextWindowCompression = _sentinel,
    Object? explicitVadSignal = _sentinel,
    Object? thinkingConfig = _sentinel,
    Object? safetySettings = _sentinel,
  }) {
    return LiveConnectConfig(
      responseModalities:
          responseModalities ??
          (this.responseModalities == null
              ? null
              : List<String>.from(this.responseModalities!)),
      speechConfig: identical(speechConfig, _sentinel)
          ? this.speechConfig
          : speechConfig,
      outputAudioTranscription: identical(outputAudioTranscription, _sentinel)
          ? this.outputAudioTranscription
          : outputAudioTranscription,
      inputAudioTranscription: identical(inputAudioTranscription, _sentinel)
          ? this.inputAudioTranscription
          : inputAudioTranscription,
      systemInstruction: identical(systemInstruction, _sentinel)
          ? this.systemInstruction
          : systemInstruction,
      tools: identical(tools, _sentinel)
          ? (this.tools?.map((t) => t.copyWith()).toList())
          : tools as List<ToolDeclaration>?,
      httpOptions: identical(httpOptions, _sentinel)
          ? this.httpOptions?.copyWith()
          : httpOptions as HttpOptions?,
      realtimeInputConfig: identical(realtimeInputConfig, _sentinel)
          ? this.realtimeInputConfig
          : realtimeInputConfig,
      enableAffectiveDialog: identical(enableAffectiveDialog, _sentinel)
          ? this.enableAffectiveDialog
          : enableAffectiveDialog as bool?,
      proactivity: identical(proactivity, _sentinel)
          ? this.proactivity
          : proactivity,
      sessionResumption: identical(sessionResumption, _sentinel)
          ? this.sessionResumption
          : sessionResumption,
      historyConfig: identical(historyConfig, _sentinel)
          ? this.historyConfig
          : historyConfig,
      contextWindowCompression: identical(contextWindowCompression, _sentinel)
          ? this.contextWindowCompression
          : contextWindowCompression,
      explicitVadSignal: identical(explicitVadSignal, _sentinel)
          ? this.explicitVadSignal
          : explicitVadSignal as bool?,
      thinkingConfig: identical(thinkingConfig, _sentinel)
          ? this.thinkingConfig
          : thinkingConfig,
      safetySettings: identical(safetySettings, _sentinel)
          ? this.safetySettings
          : safetySettings,
    );
  }
}

/// Full model request payload used by LLM adapters.
class LlmRequest {
  /// Creates an LLM request.
  LlmRequest({
    this.model,
    List<Content>? contents,
    GenerateContentConfig? config,
    LiveConnectConfig? liveConnectConfig,
    Map<String, BaseTool>? toolsDict,
    this.cacheConfig,
    this.cacheMetadata,
    this.cacheableContentsTokenCount,
    this.previousInteractionId,
    this.sessionId,
    this.isManagedAgent = false,
    this.serviceTier,
    List<String>? dynamicInstructions,
    this.hasStaticInstruction = false,
    this.staticInstructionPrefixEndIndex,
    List<Content>? transientUserContents,
    List<Content>? toolAppendedContents,
    Iterable<String>? fencedToolNames,
  }) : contents = contents ?? <Content>[],
       config = config ?? GenerateContentConfig(),
       liveConnectConfig = liveConnectConfig ?? LiveConnectConfig(),
       toolsDict = toolsDict ?? <String, BaseTool>{},
       _dynamicInstructions = dynamicInstructions == null
           ? <String>[]
           : List<String>.from(dynamicInstructions),
       _transientUserContents = transientUserContents == null
           ? <Content>[]
           : List<Content>.from(transientUserContents),
       _toolAppendedContents = toolAppendedContents == null
           ? <Content>[]
           : List<Content>.from(toolAppendedContents),
       _fencedToolNames = fencedToolNames == null
           ? <String>{}
           : Set<String>.from(fencedToolNames);

  final List<String> _dynamicInstructions;
  final List<Content> _transientUserContents;
  final List<Content> _toolAppendedContents;
  final Set<String> _fencedToolNames;
  final StepModelCache _resolvedModels = StepModelCache();

  /// Returns the internal per-step model cache attached to [llmRequest].
  static StepModelCache? getModelCache(LlmRequest? llmRequest) =>
      llmRequest?._resolvedModels;

  /// Tool names whose descriptions were fenced (e.g. MCP tools).
  Set<String> get fencedToolNames => Set<String>.unmodifiable(_fencedToolNames);

  /// Records [name] as a tool whose description is fenced.
  void markToolFenced(String name) {
    if (name.isNotEmpty) {
      _fencedToolNames.add(name);
    }
  }

  /// Dynamic instructions contributed by tools during preprocessing.
  List<String> get dynamicInstructions =>
      List<String>.unmodifiable(_dynamicInstructions);

  /// Non-static transient user contents inserted by [insertTransientUserContent].
  List<Content> get transientUserContents =>
      List<Content>.unmodifiable(_transientUserContents);

  /// Returns whether [content] was inserted by ADK as transient user context.
  bool isTransientUserContent(Content content) {
    for (final Content added in _transientUserContents) {
      if (identical(added, content)) {
        return true;
      }
    }
    return false;
  }

  /// The last entry in [contents] not inserted as transient ADK context.
  Content? get lastNonTransientContent {
    for (int i = contents.length - 1; i >= 0; i -= 1) {
      final Content content = contents[i];
      if (!isTransientUserContent(content)) {
        return content;
      }
    }
    return null;
  }

  /// Replaces the tracked transient user content references.
  void setTransientUserContents(Iterable<Content> transientContents) {
    _transientUserContents
      ..clear()
      ..addAll(transientContents);
  }

  /// Contents appended by loader tools (e.g. artifacts, MCP/skill resources).
  List<Content> get toolAppendedContents =>
      List<Content>.unmodifiable(_toolAppendedContents);

  /// Returns whether a loader tool appended [content] to this request.
  bool isToolAppendedContent(Content content) {
    for (final Content added in _toolAppendedContents) {
      if (identical(added, content)) {
        return true;
      }
    }
    return false;
  }

  /// Appends [content] to [contents] and records it as tool-appended.
  void appendToolContent(Content content) {
    contents.add(content);
    _toolAppendedContents.add(content);
  }

  /// Replaces the tracked tool-appended content references.
  void setToolAppendedContents(Iterable<Content> appendedContents) {
    _toolAppendedContents
      ..clear()
      ..addAll(appendedContents);
  }

  /// Appends tool-contributed dynamic [instructions] to be finalized at the end
  /// of request preprocessing.
  void appendDynamicInstructions(List<String> instructions) {
    _dynamicInstructions.addAll(instructions);
  }

  /// Clears queued dynamic instructions after finalization.
  void clearDynamicInstructions() {
    _dynamicInstructions.clear();
  }

  /// Whether this request was built by a ManagedAgent.
  bool isManagedAgent;

  /// Whether non-text `staticInstruction` content was added to [contents].
  ///
  /// Non-text static instruction content must remain a stable request prefix
  /// across turns for provider-side context caching.
  bool hasStaticInstruction;

  /// Index in [contents] immediately after the static-instruction prefix once
  /// placed at the front of the request.
  int? staticInstructionPrefixEndIndex;

  /// Target model identifier.
  String? model;

  /// Serving tier for this request, copied from `RunConfig.serviceTier`.
  String? serviceTier;

  /// Conversation contents sent to the model.
  List<Content> contents;

  /// Generation config for standard model calls.
  GenerateContentConfig config;

  /// Connection config for realtime model calls.
  LiveConnectConfig liveConnectConfig;

  /// Runtime lookup map for declared tools by name.
  Map<String, BaseTool> toolsDict;

  /// Cache creation/update configuration payload.
  Object? cacheConfig;

  /// Cache metadata returned by providers.
  Object? cacheMetadata;

  /// Number of tokens eligible for caching.
  int? cacheableContentsTokenCount;

  /// Previous interaction ID for conversational continuity.
  String? previousInteractionId;

  /// Runtime-only ADK session ID (not serialized in generateContent bodies).
  String? sessionId;

  /// Appends [instructions] to this request as system text and user content.
  ///
  /// Accepts either a [Content] payload or a `List<String>`.
  ///
  /// Throws an [ArgumentError] for unsupported instruction types.
  List<Content> appendInstructions(Object instructions) {
    if (instructions is Content) {
      final List<String> textParts = <String>[];
      final List<Content> userContents = <Content>[];
      int nonTextIndex = 0;

      for (final Part part in instructions.parts) {
        if (part.text != null && part.text!.isNotEmpty) {
          textParts.add(part.text!);
          continue;
        }

        final InlineData? inlineData = part.inlineData;
        if (inlineData != null) {
          final String referenceId = 'inline_data_$nonTextIndex';
          nonTextIndex += 1;
          final List<String> displayInfo = <String>[
            if ((inlineData.displayName ?? '').isNotEmpty)
              "'${inlineData.displayName}'",
            if (inlineData.mimeType.isNotEmpty) 'type: ${inlineData.mimeType}',
          ];
          final String displayText = displayInfo.isEmpty
              ? ''
              : ' (${displayInfo.join(', ')})';
          textParts.add(
            '[Reference to inline binary data: $referenceId$displayText]',
          );
          userContents.add(
            Content(
              role: 'user',
              parts: <Part>[
                Part.text('Referenced inline data: $referenceId'),
                part.copyWith(),
              ],
            ),
          );
          continue;
        }

        final FileData? fileData = part.fileData;
        if (fileData != null) {
          final String referenceId = 'file_data_$nonTextIndex';
          nonTextIndex += 1;
          final List<String> displayInfo = <String>[
            if ((fileData.displayName ?? '').isNotEmpty)
              "'${fileData.displayName}'",
            if (fileData.fileUri.isNotEmpty) 'URI: ${fileData.fileUri}',
            if ((fileData.mimeType ?? '').isNotEmpty)
              'type: ${fileData.mimeType}',
          ];
          final String displayText = displayInfo.isEmpty
              ? ''
              : ' (${displayInfo.join(', ')})';
          textParts.add('[Reference to file data: $referenceId$displayText]');
          userContents.add(
            Content(
              role: 'user',
              parts: <Part>[
                Part.text('Referenced file data: $referenceId'),
                part.copyWith(),
              ],
            ),
          );
        }
      }

      if (textParts.isNotEmpty) {
        final String text = textParts.join('\n\n');
        if (config.systemInstruction == null ||
            config.systemInstruction!.isEmpty) {
          config.systemInstruction = text;
        } else {
          config.systemInstruction = '${config.systemInstruction}\n\n$text';
        }
      }

      if (userContents.isNotEmpty) {
        contents.addAll(userContents);
        hasStaticInstruction = true;
      }
      return userContents;
    }

    if (instructions is List<String>) {
      if (instructions.isEmpty) {
        return const <Content>[];
      }

      final String text = instructions.join('\n\n');
      if (config.systemInstruction == null ||
          config.systemInstruction!.isEmpty) {
        config.systemInstruction = text;
      } else {
        config.systemInstruction = '${config.systemInstruction}\n\n$text';
      }
      return const <Content>[];
    }

    throw ArgumentError.value(
      instructions,
      'instructions',
      'instructions must be List<String> or Content',
    );
  }

  /// Inserts request-scoped user context at the current-turn boundary.
  ///
  /// Transient retrieval or dynamic instruction content belongs before the
  /// latest ordinary user batch, but after a function response when the model
  /// is continuing a tool-call turn. When [hasStaticInstruction] is `true`,
  /// the first call places the static-instruction prefix at index `0` and
  /// records [staticInstructionPrefixEndIndex]; subsequent calls clamp their
  /// insertion index so tool-contributed content never precedes the stable
  /// static prefix.
  void insertTransientUserContent(List<Content> transientContents) {
    if (transientContents.isEmpty) {
      return;
    }

    final List<Content> copied = transientContents
        .map((Content content) => content.copyWith())
        .toList(growable: false);

    if (hasStaticInstruction && staticInstructionPrefixEndIndex == null) {
      contents.insertAll(0, copied);
      staticInstructionPrefixEndIndex = copied.length;
      return;
    }

    _transientUserContents.addAll(copied);

    int insertIndex = contents.length;
    for (int i = contents.length - 1; i >= 0; i -= 1) {
      final Content content = contents[i];
      if (content.role != 'user') {
        insertIndex = i + 1;
        break;
      }
      if (content.parts.any((Part part) => part.functionResponse != null)) {
        insertIndex = i + 1;
        break;
      }
      insertIndex = i;
    }

    if (hasStaticInstruction && staticInstructionPrefixEndIndex != null) {
      if (insertIndex < staticInstructionPrefixEndIndex!) {
        insertIndex = staticInstructionPrefixEndIndex!;
      }
    }

    contents.insertAll(insertIndex, copied);
  }

  /// Appends tool declarations from [tools] to this request.
  void appendTools(List<BaseTool> tools) {
    if (tools.isEmpty) {
      return;
    }

    final List<FunctionDeclaration> declarations = <FunctionDeclaration>[];
    for (final BaseTool tool in tools) {
      final FunctionDeclaration? declaration = tool.getDeclaration();
      if (declaration != null) {
        declarations.add(declaration);
        toolsDict[tool.name] = tool;
      }
    }

    if (declarations.isEmpty) {
      return;
    }

    config.tools ??= <ToolDeclaration>[];
    final ToolDeclaration? toolWithDeclarations =
        _findToolWithFunctionDeclarations(this);
    if (toolWithDeclarations != null) {
      toolWithDeclarations.functionDeclarations.addAll(declarations);
      return;
    }

    config.tools!.add(ToolDeclaration(functionDeclarations: declarations));
  }

  /// Sets structured output [schema] and JSON response MIME type.
  void setOutputSchema(Object schema) {
    config.responseSchema = schema;
    config.responseMimeType = 'application/json';
  }

  /// Returns a sanitized clone safe for backend model calls.
  ///
  /// ADK-generated function IDs are stripped to match provider expectations.
  LlmRequest sanitizedForModelCall() {
    final List<Content> clonedContents = <Content>[];
    final List<Content> clonedTransient = <Content>[];
    final List<Content> clonedToolAppended = <Content>[];
    for (final Content content in contents) {
      final Content copy = content.copyWith();
      clonedContents.add(copy);
      if (isTransientUserContent(content)) {
        clonedTransient.add(copy);
      }
      if (isToolAppendedContent(content)) {
        clonedToolAppended.add(copy);
      }
    }
    final LlmRequest clone = LlmRequest(
      model: model,
      contents: clonedContents,
      config: config.copyWith(),
      liveConnectConfig: liveConnectConfig.copyWith(),
      toolsDict: Map<String, BaseTool>.from(toolsDict),
      cacheConfig: cacheConfig,
      cacheMetadata: cacheMetadata,
      cacheableContentsTokenCount: cacheableContentsTokenCount,
      previousInteractionId: previousInteractionId,
      sessionId: sessionId,
      isManagedAgent: isManagedAgent,
      serviceTier: serviceTier,
      dynamicInstructions: _dynamicInstructions,
      hasStaticInstruction: hasStaticInstruction,
      staticInstructionPrefixEndIndex: staticInstructionPrefixEndIndex,
      transientUserContents: clonedTransient,
      toolAppendedContents: clonedToolAppended,
      fencedToolNames: _fencedToolNames,
    );

    for (final Content content in clone.contents) {
      for (final Part part in content.parts) {
        final FunctionCall? call = part.functionCall;
        if (call != null && call.id != null && call.id!.startsWith('adk-')) {
          call.id = null;
        }
        final FunctionResponse? response = part.functionResponse;
        if (response != null &&
            response.id != null &&
            response.id!.startsWith('adk-')) {
          response.id = null;
        }
      }
    }

    developer.log('Sanitized request for model call.', name: 'adk_dart.models');
    return clone;
  }

  /// Converts this request into a Gemini / Vertex AI `generateContent` JSON
  /// request body.
  Map<String, dynamic> toGenerateContentBody({
    bool? vertexai,
    Object? apiClient,
    Map<String, String>? environment,
  }) {
    return body_converter.toGenerateContentBody(
      this,
      vertexai: vertexai,
      apiClient: apiClient,
      environment: environment,
    );
  }
}

const Object _sentinel = Object();
