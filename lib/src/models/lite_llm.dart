/// OpenAI-compatible and LiteLLM model adapter implementations.
library;

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../platform/uuid.dart';
import '../types/content.dart';
import '../utils/model_name_utils.dart';
import '../utils/schema_utils.dart';
import '../utils/streaming_utils.dart';
import '../utils/system_environment/system_environment.dart';
import 'base_llm.dart';
import 'capabilities.dart';
import 'llm_request.dart';
import 'llm_response.dart';


part 'lite_llm_message_converter.dart';
part 'lite_llm_tool_call_parser.dart';
/// Exception thrown when a LiteLLM/Ollama HTTP request fails.
/// Exception thrown when a LiteLLM/Ollama HTTP request fails.
class LiteLlmException implements Exception {
  /// Creates a [LiteLlmException].
  const LiteLlmException(this.message, {this.uri, this.statusCode});

  /// Error description.
  final String message;

  /// Target URI.
  final Uri? uri;

  /// Optional HTTP status code returned by the endpoint.
  final int? statusCode;

  @override
  String toString() =>
      'LiteLlmException: $message${uri != null ? ' (uri: $uri)' : ''}${statusCode != null ? ' (statusCode: $statusCode)' : ''}';
}

/// Hook for overriding LiteLLM generation behavior.
typedef LiteLlmGenerateHook =
    Stream<LlmResponse> Function(LlmRequest request, bool stream);

/// Callback that invokes a LiteLLM-compatible completions endpoint.
typedef LiteLlmCompletionsInvoker =
    Future<List<Map<String, Object?>>> Function({
      required Map<String, Object?> payload,
      required bool stream,
    });

const String _thoughtSignatureSeparator = '__thought__';
const String _systemInstructionFallbackText =
    'Handle the requests as specified in the System Instruction.';
const String _streamEndedWithoutFinishReason =
    'stream_ended_without_finish_reason';
const String _truncatedStreamErrorMessage =
    'The stream ended without a finish reason; the response may be truncated.';
const int _maxJsonDepth = 500;
final RegExp _hugeIntLiteralPattern = RegExp(r'\d{4301,}');
const String _proxyProvider = 'litellm_proxy';
const Set<String> _dynamicInstructionRoutingProviders = <String>{
  'anthropic',
  'azure',
  'openai',
};
const Set<String> _routingBedrockProviders = <String>{
  'bedrock',
  'bedrock_converse',
};
const Set<String> _routingVertexProviders = <String>{
  'vertex_ai',
  'vertex_ai_beta',
};

String _stripProxyPrefix(String model) {
  final String lower = model.toLowerCase();
  if (lower.startsWith('$_proxyProvider/')) {
    return model.substring(_proxyProvider.length + 1);
  }
  return model;
}

/// OpenAI-compatible adapter that targets LiteLLM providers.
///
/// ```dart
/// final model = LiteLlm(
///   model: 'openai/gpt-4o-mini',
///   baseUrl: 'https://api.openai.com/v1',
/// );
/// final agent = LlmAgent(
///   name: 'litellm_agent',
///   model: model,
///   instruction: 'Provide concise answers.',
/// );
/// ```
class LiteLlm extends BaseLlm {
  /// Creates a LiteLLM adapter for [model].
  LiteLlm({
    required super.model,
    this.customProvider = '',
    this.completionsInvoker,
    this._generateHook,
    this.apiKey,
    this.baseUrl,
    Map<String, String>? extraHeaders,
    Map<String, Object?>? extraBody,
    this.useLiteLlmProxy,
    Map<String, String>? environment,
  }) : extraHeaders = extraHeaders == null
           ? null
           : Map<String, String>.from(extraHeaders),
       extraBody = extraBody == null
           ? null
           : Map<String, Object?>.from(extraBody),
       _environment = environment == null
           ? null
           : Map<String, String>.from(environment);

  /// Optional explicit provider name override.
  final String customProvider;
  final LiteLlmGenerateHook? _generateHook;

  /// Optional invoker for completions responses.
  final LiteLlmCompletionsInvoker? completionsInvoker;

  /// Optional API key for remote completions request when using default invoker.
  final String? apiKey;

  /// Optional base URL of the completions API when using default invoker.
  final String? baseUrl;

  /// Optional extra HTTP headers applied to completions requests.
  final Map<String, String>? extraHeaders;

  /// Optional extra JSON body fields merged into completions payloads.
  final Map<String, Object?>? extraBody;

  /// Optional override enabling `x-litellm-session-id` proxy header injection.
  final bool? useLiteLlmProxy;

  final Map<String, String>? _environment;

  /// Regex patterns supported by this adapter.
  static List<RegExp> supportedModels() {
    return <RegExp>[
      RegExp(r'openai/.*'),
      RegExp(r'azure/.*'),
      RegExp(r'azure_ai/.*'),
      RegExp(r'groq/.*'),
      RegExp(r'anthropic/.*'),
      RegExp(r'bedrock/.*'),
      RegExp(r'ollama/(?!gemma3).*'),
      RegExp(r'ollama_chat/.*'),
      RegExp(r'together_ai/.*'),
      RegExp(r'vertex_ai/.*'),
      RegExp(r'mistral/.*'),
      RegExp(r'deepseek/.*'),
      RegExp(r'fireworks_ai/.*'),
      RegExp(r'cohere/.*'),
      RegExp(r'databricks/.*'),
      RegExp(r'ai21/.*'),
    ];
  }

  /// Maps provider-specific finish reasons to ADK finish reason values.
  static String mapFinishReason(Object? finishReason) {
    final String value = '$finishReason'.toLowerCase();
    if (value == 'length') {
      return 'MAX_TOKENS';
    }
    if (value == 'stop' || value == 'tool_calls' || value == 'function_call') {
      return 'STOP';
    }
    if (value == 'content_filter') {
      return 'SAFETY';
    }
    return 'OTHER';
  }

  /// Infers the LiteLLM provider from [model].
  static String getProviderFromModel(String model) {
    final String normalized = _stripProxyPrefix(model);
    if (normalized.contains('/')) {
      return normalized.split('/').first.toLowerCase();
    }
    final String lower = normalized.toLowerCase();
    if (lower.contains('azure')) {
      return 'azure';
    }
    if (lower.startsWith('gpt-') || lower.startsWith('o1')) {
      return 'openai';
    }
    return '';
  }

  /// Whether [model] (with optional [customLlmProvider]) accepts tool->user
  /// and user->user turns required for dynamic instruction routing.
  static bool supportsDynamicInstructionRoutingForModel(
    String model, {
    String? customLlmProvider,
  }) {
    final String custom = (customLlmProvider ?? '').trim().toLowerCase();
    final String provider = (custom.isNotEmpty && custom != _proxyProvider)
        ? custom
        : getProviderFromModel(model);
    if (_dynamicInstructionRoutingProviders.contains(provider)) {
      return true;
    }
    String modelPart = model.trim().toLowerCase();
    if (modelPart.startsWith('$_proxyProvider/')) {
      modelPart = modelPart.substring(_proxyProvider.length + 1);
    }
    if (provider.isNotEmpty && modelPart.startsWith('$provider/')) {
      modelPart = modelPart.substring(provider.length + 1);
    }
    if (_routingBedrockProviders.contains(provider)) {
      return modelPart.contains('anthropic') || modelPart.contains('claude');
    }
    if (_routingVertexProviders.contains(provider)) {
      return modelPart.contains('anthropic') ||
          modelPart.contains('claude') ||
          isGeminiModel(modelPart);
    }
    if (provider == 'gemini') {
      return isGeminiModel(modelPart);
    }
    return false;
  }

  @override
  LlmCapabilities get capabilities {
    if (model.isEmpty) {
      return const LlmCapabilities(outputSchemaAndTools: false);
    }
    final String custom = customProvider.trim().toLowerCase();
    final String provider = (custom.isNotEmpty && custom != _proxyProvider)
        ? custom
        : getProviderFromModel(model);
    if (isGeminiModel(model) && provider != 'vertex_ai') {
      return const LlmCapabilities(outputSchemaAndTools: false);
    }
    final bool isNativeProvider = provider == 'openai' || provider == 'azure';
    if (!isNativeProvider &&
        (_isAnthropicModel(model) ||
            _stripProxyPrefix(model).toLowerCase().contains('claude'))) {
      return const LlmCapabilities(outputSchemaAndTools: false);
    }
    if (isNativeProvider ||
        (provider == 'vertex_ai' && isGeminiModel(model)) ||
        provider == 'groq' ||
        provider == 'mistral' ||
        provider == 'deepseek' ||
        provider == 'together_ai' ||
        provider == 'fireworks_ai') {
      return const LlmCapabilities(outputSchemaAndTools: true);
    }
    return const LlmCapabilities(outputSchemaAndTools: false);
  }

  @override
  bool get supportsDynamicInstructionRouting =>
      supportsDynamicInstructionRoutingForModel(
        model,
        customLlmProvider: customProvider,
      );

  /// Builds a LiteLLM/OpenAI-style request payload from [request].
  static Map<String, Object?> buildPayload(
    LlmRequest request, {
    required bool stream,
    String? baseUrl,
    String customProvider = '',
  }) {
    final String effectiveModel = request.model ?? '';
    final List<Map<String, Object?>> messages = <Map<String, Object?>>[];
    final String? systemInstruction = request.config.systemInstruction;
    if (systemInstruction != null && systemInstruction.isNotEmpty) {
      messages.add(<String, Object?>{
        'role': 'system',
        'content': systemInstruction,
      });
    }
    for (final Content content in request.contents) {
      messages.addAll(
        _contentToMessages(
          content,
          model: effectiveModel,
          baseUrl: baseUrl,
          customLlmProvider: customProvider,
        ),
      );
    }
    final List<Map<String, Object?>> ensuredMessages = _ensureToolResults(
      messages,
      model: effectiveModel,
      baseUrl: baseUrl,
    );
    final List<Map<String, Object?>> normalizedMessages =
        _normalizeOllamaChatMessages(
      ensuredMessages,
      model: effectiveModel,
      customProvider: customProvider,
    );

    final Map<String, Object?> payload = <String, Object?>{
      'model': effectiveModel,
      'messages': normalizedMessages,
      'stream': stream,
    };
    if (request.config.temperature != null) {
      payload['temperature'] = request.config.temperature;
    }
    if (request.config.topP != null) {
      payload['top_p'] = request.config.topP;
    }
    if (request.config.maxOutputTokens != null) {
      payload['max_completion_tokens'] = request.config.maxOutputTokens;
    }
    if (request.config.seed != null) {
      payload['seed'] = request.config.seed;
    }
    if (request.config.presencePenalty != null) {
      payload['presence_penalty'] = request.config.presencePenalty;
    }
    if (request.config.frequencyPenalty != null) {
      payload['frequency_penalty'] = request.config.frequencyPenalty;
    }
    if (request.config.stopSequences.isNotEmpty) {
      payload['stop'] = request.config.stopSequences;
    }
    if (request.config.topK != null) {
      payload['top_k'] = request.config.topK;
    }
    _applyThinkingConfigToPayload(
      payload,
      request.config.thinkingConfig,
      model: effectiveModel,
    );
    final bool convertNullable = !_usesLiteLlmGeminiSchema(
      effectiveModel,
      customLlmProvider: customProvider,
    );
    final Map<String, Object?>? responseSchemaMap = _extractSchemaMap(
      request.config.responseJsonSchema ?? request.config.responseSchema,
    );
    if (responseSchemaMap != null) {
      payload['response_format'] = _toLiteLlmResponseFormat(
        _deepCopyJsonMap(responseSchemaMap),
        effectiveModel,
        convertNullable: convertNullable,
      );
    } else if (request.config.responseMimeType == 'application/json') {
      payload['response_format'] = const <String, Object?>{
        'type': 'json_object',
      };
    }

    final List<ToolDeclaration>? requestTools = request.config.tools;
    final Set<String> fencedNames = fencedToolNames(request);
    if (requestTools != null && requestTools.isNotEmpty) {
      final List<Map<String, Object?>> tools = <Map<String, Object?>>[];
      for (final ToolDeclaration tool in requestTools) {
        if (tool.functionDeclarations.isNotEmpty) {
          for (final FunctionDeclaration declaration
              in tool.functionDeclarations) {
            final String description = appendResponseSchemaToDescription(
              declaration.description,
              declaration,
              maxLength: 1024,
              fenced: fencedNames.contains(declaration.name),
            );
            Map<String, Object?>? convertedParams;
            if (declaration.parameters.isNotEmpty) {
              convertedParams = _deepCopyJsonMap(
                declaration.parameters.map(
                  (String k, dynamic v) => MapEntry<String, Object?>(k, v),
                ),
              );
              lowercaseSchemaTypes(
                convertedParams,
                convertNullable: convertNullable,
              );
            }
            tools.add(<String, Object?>{
              'type': 'function',
              'function': <String, Object?>{
                'name': declaration.name,
                if (description.isNotEmpty) 'description': description,
                'parameters': ?convertedParams,
              },
            });
          }
        } else {
          final Map<String, Object?> nativeDump = <String, Object?>{
            if (tool.googleSearch != null)
              'google_search': _deepCopyJsonValue(tool.googleSearch),
            if (tool.googleSearchRetrieval != null)
              'google_search_retrieval': _deepCopyJsonValue(
                tool.googleSearchRetrieval,
              ),
            if (tool.urlContext != null)
              'url_context': _deepCopyJsonValue(tool.urlContext),
            if (tool.codeExecution != null)
              'code_execution': _deepCopyJsonValue(tool.codeExecution),
            if (tool.googleMaps != null)
              'google_maps': _deepCopyJsonValue(tool.googleMaps),
            if (tool.enterpriseWebSearch != null)
              'enterprise_web_search': _deepCopyJsonValue(
                tool.enterpriseWebSearch,
              ),
            if (tool.retrieval != null)
              'retrieval': _deepCopyJsonValue(tool.retrieval),
            if (tool.computerUse != null)
              'computer_use': _deepCopyJsonValue(tool.computerUse),
          };
          if (nativeDump.isNotEmpty) {
            tools.add(nativeDump);
          }
        }
      }
      if (tools.isNotEmpty) {
        payload['tools'] = tools;
      }
    }

    final FunctionCallingConfig? fcc =
        request.config.toolConfig?.functionCallingConfig;
    if (fcc != null && payload.containsKey('tools')) {
      switch (fcc.mode) {
        case FunctionCallingConfigMode.any:
          payload['tool_choice'] = 'required';
        case FunctionCallingConfigMode.none:
          payload['tool_choice'] = 'none';
        case FunctionCallingConfigMode.auto:
        case FunctionCallingConfigMode.validated:
        case FunctionCallingConfigMode.modeUnspecified:
          break;
      }
    }

    if (request.cacheConfig != null) {
      final Map<String, Object?>? cacheMap = _extractSchemaMap(
        request.cacheConfig,
      );
      final int minTokens =
          (cacheMap?['min_tokens'] ?? cacheMap?['minTokens']) is num
          ? ((cacheMap?['min_tokens'] ?? cacheMap?['minTokens'])! as num)
                .toInt()
          : 0;
      final int? tokenCount = request.cacheableContentsTokenCount;
      final bool meetsMinTokens = tokenCount == null || tokenCount >= minTokens;
      if (meetsMinTokens) {
        final int ttlSeconds =
            (cacheMap?['ttl_seconds'] ?? cacheMap?['ttlSeconds']) is num
            ? ((cacheMap?['ttl_seconds'] ?? cacheMap?['ttlSeconds'])! as num)
                  .toInt()
            : 300;
        final String ttl = ttlSeconds > 300 ? '1h' : '5m';
        payload['cache_control_injection_points'] = <Map<String, Object?>>[
          <String, Object?>{
            'location': 'message',
            'role': 'system',
            'control': <String, Object?>{'type': 'ephemeral', 'ttl': ttl},
          },
        ];
      }
    }

    return payload;
  }

  static Map<String, Object?>? _extractSchemaMap(Object? raw) {
    if (raw == null) {
      return null;
    }
    final Map<String, Object?>? direct = _asObjectMap(raw);
    if (direct != null) {
      return direct;
    }
    try {
      final dynamic dyn = raw;
      final Object? jsonVal = dyn.toJson();
      return _asObjectMap(jsonVal);
    } catch (_) {
      return null;
    }
  }

  static String? _extractRefusal(Map<String, Object?> message) {
    final Object? refusal = message['refusal'];
    if (refusal is String && refusal.isNotEmpty) {
      return refusal;
    }
    final Map<String, Object?> providerFields = _asMap(
      message['provider_specific_fields'],
    );
    final Object? providerRefusal = providerFields['refusal'];
    if (providerRefusal is String && providerRefusal.isNotEmpty) {
      return providerRefusal;
    }
    return null;
  }

  /// Parses one LiteLLM completion response into [LlmResponse].
  static LlmResponse parseCompletionResponse(
    Map<String, Object?> response, {
    bool parseInlineToolCalls = true,
    bool allowBareJson = true,
    bool isPartial = false,
  }) {
    final List<Object?> choices =
        (response['choices'] as List<Object?>?) ?? <Object?>[];
    final Map<String, Object?> usage = _asMap(response['usage']);
    final int? cachedTokenCount = _extractCachedTokens(usage);
    final int? cacheCreationTokenCount = _extractCacheCreationTokens(usage);
    if (choices.isEmpty) {
      if (usage.isNotEmpty) {
        return LlmResponse(
          modelVersion: response['model'] as String?,
          usageMetadata: _buildUsageMetadata(
            usage,
            cachedTokenCount: cachedTokenCount,
            cacheCreationTokenCount: cacheCreationTokenCount,
          ),
          cacheCreationTokenCount: cacheCreationTokenCount,
        );
      }
      return LlmResponse();
    }
    if (choices.length > 1) {
      developer.log(
        'Multiple choices found in response but only the first one will be used.',
        name: 'adk_dart.models.lite_llm',
        level: 1000,
      );
    }
    final Map<String, Object?> first = _asMap(choices.first);
    final Map<String, Object?> message = _asMap(first['message']);
    final Map<String, Object?> delta = _asMap(first['delta']);
    final Map<String, Object?> effectiveMessage = message.isNotEmpty
        ? message
        : delta;
    final String role = effectiveMessage['role'] == 'assistant'
        ? 'model'
        : '${effectiveMessage['role'] ?? 'model'}';
    final List<Part> parts = <Part>[];
    final Set<String> reasoningTexts = <String>{};
    for (final String field in const <String>[
      'thinking_blocks',
      'reasoning_content',
      'reasoning',
    ]) {
      parts.addAll(
        _extractReasoningParts(
          effectiveMessage[field],
          reasoningTexts: reasoningTexts,
        ),
      );
    }
    final (Object? contentRaw, List<Object?> toolCalls) =
        _splitMessageContentAndToolCalls(
          effectiveMessage,
          parseInlineToolCalls: parseInlineToolCalls,
          allowBareJson: allowBareJson,
        );
    if (contentRaw is String && contentRaw.isNotEmpty) {
      parts.add(Part.text(contentRaw));
    }
    final String? refusalText = _extractRefusal(effectiveMessage);
    if (refusalText != null) {
      parts.add(Part.text(refusalText));
    }

    final List<(String, int)> malformedToolCalls = <(String, int)>[];
    for (final Object? call in toolCalls) {
      final Map<String, Object?> callMap = _asMap(call);
      final Object? callType = callMap['type'];
      if (callType != null && callType != '' && callType != 'function') {
        continue;
      }
      final Part? parsedPart = _tryParseFunctionCall(callMap);
      if (parsedPart == null) {
        final Map<String, Object?> fn = _asMap(callMap['function']);
        final Object? rawName = fn['name'];
        final Object? rawArguments = fn['arguments'];
        final String reportedName =
            rawName is String && rawName.isNotEmpty ? rawName : '<unnamed>';
        final int reportedLen =
            rawArguments is String ? rawArguments.length : 0;
        malformedToolCalls.add((reportedName, reportedLen));
        continue;
      }
      parts.add(parsedPart);
    }

    final LlmResponse llmResponse = LlmResponse(
      modelVersion: response['model'] as String?,
      content: Content(role: role, parts: parts),
      partial: isPartial ? true : null,
      usageMetadata: _buildUsageMetadata(
        usage,
        cachedTokenCount: cachedTokenCount,
        cacheCreationTokenCount: cacheCreationTokenCount,
      ),
      cacheCreationTokenCount: cacheCreationTokenCount,
      customMetadata: <String, dynamic>{
        'id': response['id'],
        'created': response['created'],
        'provider': getProviderFromModel('${response['model'] ?? ''}'),
      }..removeWhere((Object? key, Object? value) => value == null),
    );

    if (malformedToolCalls.isNotEmpty && !isPartial) {
      for (final (String name, int argLength) in malformedToolCalls) {
        developer.log(
          "Discarding tool call '$name' with unparseable arguments ($argLength chars).",
          name: 'adk_dart.models.lite_llm',
          level: 900,
        );
      }
      llmResponse.finishReason = 'MALFORMED_FUNCTION_CALL';
      llmResponse.errorCode = 'MALFORMED_FUNCTION_CALL';
      llmResponse.errorMessage =
          'Arguments for the following function calls were not a valid JSON object: '
          '${malformedToolCalls.map(((String, int) e) => e.$1).join(', ')}';
    }

    final Object? rawFinishReason = first['finish_reason'];
    if (!isPartial || rawFinishReason != null) {
      _stampFinishReason(
        llmResponse,
        rawFinishReason == null ? null : '$rawFinishReason',
        defaultToOtherWhenNull: !isPartial,
      );
    }
    return llmResponse;
  }

  /// Generates model responses using LiteLLM payload/response conventions.
  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final LlmRequest prepared = request.sanitizedForModelCall();
    prepared.model ??= model;
    maybeAppendUserContent(prepared);
    _appendFallbackUserContentIfMissing(prepared);

    if (_generateHook != null) {
      yield* _generateHook(prepared, stream);
      return;
    }

    final Map<String, Object?> payload = buildPayload(
      prepared,
      stream: stream,
      baseUrl: baseUrl,
      customProvider: customProvider,
    );
    final Map<String, Object?>? mergedExtraBody = _mergeExtraBody(
      prepared.config.httpOptions?.extraBody,
    );
    final Map<String, Object?> invokerPayload = mergedExtraBody == null
        ? payload
        : <String, Object?>{...payload, ...mergedExtraBody};

    final Stream<Map<String, Object?>> responseStream =
        completionsInvoker != null
        ? _invokeCompletionsList(
            completionsInvoker!,
            payload: invokerPayload,
            stream: stream,
          )
        : _defaultHttpCompletionsStream(
            payload: payload,
            stream: stream,
            httpOptions: prepared.config.httpOptions,
            requestSessionId: prepared.sessionId,
            effectiveModel: prepared.model ?? model,
          );

    final bool filterThoughts = _shouldFilterThoughts(
      prepared.config.thinkingConfig,
    );

    if (!stream) {
      await for (final Map<String, Object?> response in responseStream) {
        final LlmResponse parsed = parseCompletionResponse(response);
        if (filterThoughts) {
          _filterThoughtParts(parsed);
        }
        yield parsed;
      }
      return;
    }

    bool multipleChoicesLogged = false;
    final List<String> textParts = <String>[];
    final List<String> refusalParts = <String>[];
    final List<String> rawTextParts = <String>[];
    final List<Part> reasoningParts = <Part>[];
    final Map<int, _StreamFunctionCallState> functionCalls =
        <int, _StreamFunctionCallState>{};
    final Map<int, List<int>> pendingSignatures = <int, List<int>>{};
    final Map<int, _BraceDepthTracker> toolCallTrackers =
        <int, _BraceDepthTracker>{};
    int fallbackIndex = 0;
    bool sawStructuredToolCalls = false;
    final _StreamTextTracker textTracker = _StreamTextTracker();
    String? lastModelVersion;
    String? lastFinishReason;
    Map<String, Object?>? usageMetadata;
    int? cacheCreationTokenCount;
    Object? groundingMetadata;
    LlmResponse? aggregatedText;
    LlmResponse? aggregatedWithToolCall;

    void resetStreamBuffers() {
      textParts.clear();
      refusalParts.clear();
      rawTextParts.clear();
      textTracker.reset();
      sawStructuredToolCalls = false;
      reasoningParts.clear();
      functionCalls.clear();
      pendingSignatures.clear();
      toolCallTrackers.clear();
      fallbackIndex = 0;
      lastFinishReason = null;
    }

    bool hasHeldBackToolCalls() {
      if (functionCalls.isNotEmpty || sawStructuredToolCalls) {
        return false;
      }
      final (List<Map<String, Object?>> held, _) = parseToolCallsFromText(
        rawTextParts.join(),
      );
      return held.isNotEmpty;
    }

    List<Part> finalizedThoughtParts({required bool hasToolCalls}) {
      if (filterThoughts || reasoningParts.isEmpty) {
        return const <Part>[];
      }
      if (hasToolCalls) {
        return _aggregateStreamingThoughtParts(reasoningParts);
      }
      final String merged = _mergeReasoningTexts(reasoningParts);
      if (merged.isEmpty) {
        return const <Part>[];
      }
      return <Part>[Part.text(merged, thought: true)];
    }

    LlmResponse finalizeTextResponse({
      required String modelVersion,
      required String finishReason,
    }) {
      final String combinedText = textParts.join();
      final String combinedRefusal = refusalParts.join();
      final List<Part> parts = <Part>[
        ...finalizedThoughtParts(hasToolCalls: false),
        if (combinedText.isNotEmpty) Part.text(combinedText),
        if (combinedRefusal.isNotEmpty) Part.text(combinedRefusal),
      ];
      final LlmResponse response = LlmResponse(
        modelVersion: modelVersion,
        content: Content(role: 'model', parts: parts),
        partial: false,
      );
      _stampFinishReason(response, finishReason);
      return response;
    }

    LlmResponse finalizeToolCallResponse({
      required String modelVersion,
      required String finishReason,
    }) {
      final List<Part> callParts = <Part>[];
      if (!sawStructuredToolCalls && rawTextParts.isNotEmpty) {
        final (List<Map<String, Object?>> parsedCalls, String? remainder) =
            parseToolCallsFromText(rawTextParts.join());
        final List<(String, String, String?)> streamed =
            <(String, String, String?)>[
              for (final _StreamFunctionCallState fd in functionCalls.values)
                (fd.name, fd.argsParts.join(), fd.id),
            ];
        final List<Part> thoughtParts = finalizedThoughtParts(
          hasToolCalls: parsedCalls.isNotEmpty,
        );
        callParts.addAll(thoughtParts);
        if (remainder != null && remainder.isNotEmpty) {
          callParts.add(Part.text(remainder));
        }
        final String combinedRefusal = refusalParts.join();
        if (combinedRefusal.isNotEmpty) {
          callParts.add(Part.text(combinedRefusal));
        }
        for (final Map<String, Object?> callMap in parsedCalls) {
          final Part? parsedPart = _tryParseFunctionCall(callMap);
          if (parsedPart == null) {
            continue;
          }
          final FunctionCall fc = parsedPart.functionCall!;
          final String encodedArgs = jsonEncode(fc.args);
          final int matchIndex = streamed.indexWhere(
            ((String, String, String?) s) =>
                s.$1 == fc.name && s.$2 == encodedArgs,
          );
          if (matchIndex >= 0) {
            final String? matchedId = streamed.removeAt(matchIndex).$3;
            callParts.add(
              parsedPart.copyWith(
                functionCall: fc.copyWith(id: matchedId ?? fc.id),
              ),
            );
          } else {
            callParts.add(parsedPart);
          }
        }
        final LlmResponse response = LlmResponse(
          modelVersion: modelVersion,
          content: Content(role: 'model', parts: callParts),
          partial: false,
        );
        _stampFinishReason(response, finishReason);
        return response;
      }

      bool hasIncompleteArgs = false;
      final List<int> sortedIndices = functionCalls.keys.toList()..sort();
      for (final int idx in sortedIndices) {
        final _StreamFunctionCallState fd = functionCalls[idx]!;
        final String argsRaw = fd.argsParts.join();
        final Map<String, dynamic>? parsedArgs = _tryParseToolCallArguments(
          argsRaw,
          fd.name,
        );
        if (parsedArgs == null || fd.name.isEmpty) {
          hasIncompleteArgs = true;
          break;
        }
        Part part = Part.fromFunctionCall(
          name: fd.name,
          args: parsedArgs,
          id: fd.id,
        );
        if (fd.thoughtSignature != null) {
          part = part.copyWith(thoughtSignature: fd.thoughtSignature);
        }
        callParts.add(part);
      }

      if (hasIncompleteArgs) {
        if (finishReason == 'length') {
          return LlmResponse(
            errorCode: 'MAX_TOKENS',
            errorMessage:
                'Tool call arguments were truncated while streaming and '
                'could not be parsed as valid JSON. Increase '
                '`max_output_tokens` and retry.',
            finishReason: 'MAX_TOKENS',
            modelVersion: modelVersion,
            partial: false,
          );
        }
        return LlmResponse(
          errorCode: 'MALFORMED_FUNCTION_CALL',
          errorMessage:
              "A tool call's arguments could not be parsed as valid JSON. "
              'The stream carrying them most likely ended early.',
          finishReason: 'MALFORMED_FUNCTION_CALL',
          modelVersion: modelVersion,
          partial: false,
        );
      }

      final String combinedText = textParts.join();
      final String combinedRefusal = refusalParts.join();
      final List<Part> allParts = <Part>[
        ...finalizedThoughtParts(hasToolCalls: callParts.isNotEmpty),
        if (combinedText.isNotEmpty) Part.text(combinedText),
        if (combinedRefusal.isNotEmpty) Part.text(combinedRefusal),
        ...callParts,
      ];
      final LlmResponse response = LlmResponse(
        modelVersion: modelVersion,
        content: Content(role: 'model', parts: allParts),
        partial: false,
      );
      _stampFinishReason(response, finishReason);
      return response;
    }

    await for (final Map<String, Object?> response in responseStream) {
      final String? chunkModel = response['model'] is String
          ? response['model'] as String
          : null;
      if (chunkModel != null && chunkModel.isNotEmpty) {
        lastModelVersion = chunkModel;
      }
      final String effectiveChunkModel =
          chunkModel ?? lastModelVersion ?? prepared.model ?? model;

      final Map<String, Object?> usage = _asMap(response['usage']);
      if (usage.isNotEmpty) {
        final int? cachedTokenCount = _extractCachedTokens(usage);
        final int? creationTokens = _extractCacheCreationTokens(usage);
        usageMetadata = _buildUsageMetadata(
          usage,
          cachedTokenCount: cachedTokenCount,
          cacheCreationTokenCount: creationTokens,
        );
        cacheCreationTokenCount = creationTokens;
      }

      final Object? partGrounding = response['grounding_metadata'];
      if (partGrounding != null) {
        groundingMetadata = partGrounding;
      }

      final List<Object?> choices =
          (response['choices'] as List<Object?>?) ?? const <Object?>[];
      if (!multipleChoicesLogged &&
          (choices.length > 1 ||
              choices.any((Object? c) {
                final Object? idx = _asMap(c)['index'];
                return idx != null && idx != 0;
              }))) {
        multipleChoicesLogged = true;
        developer.log(
          'Multiple choices found in streaming response but only the first one will be used.',
          name: 'adk_dart.models.lite_llm',
          level: 1000,
        );
      }

      final Map<String, Object?> firstChoice = choices
          .map(_asMap)
          .firstWhere(
            (Map<String, Object?> c) => c['index'] == null || c['index'] == 0,
            orElse: () => const <String, Object?>{},
          );
      final String? finishReason = firstChoice['finish_reason'] == null
          ? null
          : '${firstChoice['finish_reason']}';
      if (finishReason != null && finishReason.isNotEmpty) {
        lastFinishReason = finishReason;
      }

      final Map<String, Object?> msg = _asMap(firstChoice['message']);
      final Map<String, Object?> dlt = _asMap(firstChoice['delta']);
      final Map<String, Object?> eff = msg.isNotEmpty ? msg : dlt;

      final List<Object?> existingCalls =
          (eff['tool_calls'] as List<Object?>?) ?? const <Object?>[];
      if (existingCalls.isNotEmpty || eff['function_call'] != null) {
        sawStructuredToolCalls = true;
      }

      final String deltaText = eff['content'] is String
          ? eff['content'] as String
          : '';
      final bool parseInlineToolCalls = !(textTracker.inCode ||
          textTracker.inThink ||
          (deltaText.isNotEmpty &&
              (deltaText.contains('`') ||
                  deltaText.contains('~') ||
                  textTracker.inThinkFor(deltaText) ||
                  textTracker.completesLine(deltaText))));
      final bool allowBareJson = !textTracker.hasNonWhitespace;
      if (deltaText.isNotEmpty) {
        rawTextParts.add(deltaText);
        textTracker.feed(deltaText);
      }

      final List<Part> chunkReasoning = <Part>[];
      final Set<String> seenReasoning = <String>{};
      for (final String field in const <String>[
        'thinking_blocks',
        'reasoning_content',
        'reasoning',
      ]) {
        chunkReasoning.addAll(
          _extractReasoningParts(eff[field], reasoningTexts: seenReasoning),
        );
      }
      if (chunkReasoning.isNotEmpty) {
        reasoningParts.addAll(chunkReasoning);
        if (!filterThoughts) {
          yield LlmResponse(
            content: Content(role: 'model', parts: chunkReasoning),
            partial: true,
            modelVersion: effectiveChunkModel,
          );
        }
      }

      final (Object? contentRaw, List<Object?> toolCalls) =
          _splitMessageContentAndToolCalls(
            eff,
            parseInlineToolCalls: parseInlineToolCalls,
            allowBareJson: allowBareJson,
          );

      final String? refusalText = _extractRefusal(eff);
      bool hadChunkDelta = chunkReasoning.isNotEmpty;
      if (contentRaw is String && contentRaw.isNotEmpty) {
        hadChunkDelta = true;
        textParts.add(contentRaw);
        yield LlmResponse(
          content: Content(role: 'model', parts: <Part>[Part.text(contentRaw)]),
          partial: true,
          modelVersion: effectiveChunkModel,
        );
      }
      if (refusalText != null) {
        hadChunkDelta = true;
        refusalParts.add(refusalText);
        yield LlmResponse(
          content: Content(
            role: 'model',
            parts: <Part>[Part.text(refusalText)],
          ),
          partial: true,
          modelVersion: effectiveChunkModel,
        );
      }

      for (int i = 0; i < toolCalls.length; i += 1) {
        final Map<String, Object?> callMap = _asMap(toolCalls[i]);
        final Object? callType = callMap['type'];
        if (callType != null && callType != '' && callType != 'function') {
          continue;
        }
        hadChunkDelta = true;
        final Map<String, Object?> fn = _asMap(callMap['function']);
        final String chunkName = fn['name'] is String
            ? fn['name'] as String
            : '';
        final Object? rawArgsObj = fn['arguments'];
        final String chunkArgs = rawArgsObj is String
            ? rawArgsObj
            : (rawArgsObj == null ? '' : jsonEncode(rawArgsObj));
        final int? explicitIndex = callMap['index'] is num
            ? (callMap['index'] as num).toInt()
            : null;
        final List<int>? sig = _extractThoughtSignatureFromToolCall(callMap);
        final String? rawCallId = callMap['id'] == null
            ? null
            : '${callMap['id']}';
        final String? cleanedCallId = _stripVerifiedThoughtSuffix(rawCallId);

        if (chunkName.isEmpty && chunkArgs.isEmpty && sig != null) {
          final int sigIdx = explicitIndex ?? fallbackIndex;
          final _StreamFunctionCallState? existing = functionCalls[sigIdx];
          if (existing != null) {
            existing.thoughtSignature = sig;
          } else {
            pendingSignatures[sigIdx] = sig;
          }
          continue;
        }

        final int idx;
        if (!sawStructuredToolCalls) {
          idx = functionCalls.length;
        } else if (explicitIndex == 0 &&
            !(functionCalls[0]?.argsComplete ?? false)) {
          idx = 0;
        } else {
          idx = explicitIndex ?? fallbackIndex;
        }

        final _StreamFunctionCallState state = functionCalls.putIfAbsent(
          idx,
          () => _StreamFunctionCallState(
            thoughtSignature: pendingSignatures.remove(idx),
          ),
        );
        if (chunkName.isNotEmpty) {
          state.name += chunkName;
        }
        if (sig != null) {
          state.thoughtSignature = sig;
        }
        if (chunkArgs.isNotEmpty) {
          state.argsParts.add(chunkArgs);
          final _BraceDepthTracker tracker = toolCallTrackers.putIfAbsent(
            idx,
            _BraceDepthTracker.new,
          );
          if (tracker.feed(chunkArgs)) {
            try {
              final Object? decoded = jsonDecode(state.argsParts.join());
              if (decoded is Map) {
                state.argsComplete = true;
                fallbackIndex += 1;
              }
            } catch (_) {}
          }
        }
        state.id = cleanedCallId ?? state.id ?? '$idx';

        List<Map<String, Object?>>? partialArgsJson;
        if (chunkArgs.isNotEmpty) {
          final List<PartialArg> deltas = state.pathTracker.handleChunk(
            chunkArgs,
          );
          if (deltas.isNotEmpty) {
            partialArgsJson = deltas
                .map((PartialArg p) => p.toJson())
                .toList(growable: false);
          }
        }

        yield LlmResponse(
          partial: true,
          content: Content(
            role: 'model',
            parts: <Part>[
              Part(
                functionCall: FunctionCall(
                  id: state.id,
                  name: state.name,
                  partialArgs: partialArgsJson,
                  willContinue: true,
                ),
              ),
            ],
          ),
          modelVersion: effectiveChunkModel,
        );
      }

      final bool finalizeToolCalls =
          (finishReason == 'tool_calls' ||
              finishReason == 'length' ||
              (finishReason == 'stop' && !hadChunkDelta)) &&
          (functionCalls.isNotEmpty || hasHeldBackToolCalls());
      final bool finalizeText =
          (textParts.isNotEmpty ||
              refusalParts.isNotEmpty ||
              reasoningParts.isNotEmpty) &&
          (finishReason == 'length' ||
              (finishReason == 'stop' &&
                  !hadChunkDelta &&
                  functionCalls.isEmpty));

      if (finalizeToolCalls) {
        aggregatedWithToolCall = finalizeToolCallResponse(
          modelVersion: effectiveChunkModel,
          finishReason: finishReason!,
        );
        if ((textParts.isNotEmpty ||
                refusalParts.isNotEmpty ||
                reasoningParts.isNotEmpty) &&
            aggregatedWithToolCall.content == null) {
          aggregatedText = finalizeTextResponse(
            modelVersion: effectiveChunkModel,
            finishReason: finishReason,
          );
        }
        resetStreamBuffers();
      } else if (finalizeText) {
        aggregatedText = finalizeTextResponse(
          modelVersion: effectiveChunkModel,
          finishReason: finishReason!,
        );
        resetStreamBuffers();
      }
    }

    final String resolvedModelVersion =
        lastModelVersion ?? prepared.model ?? model;
    if ((functionCalls.isNotEmpty || hasHeldBackToolCalls()) &&
        aggregatedWithToolCall == null) {
      aggregatedWithToolCall = finalizeToolCallResponse(
        modelVersion: resolvedModelVersion,
        finishReason: lastFinishReason ?? 'tool_calls',
      );
      if ((textParts.isNotEmpty ||
              refusalParts.isNotEmpty ||
              reasoningParts.isNotEmpty) &&
          aggregatedText == null &&
          aggregatedWithToolCall.content == null) {
        aggregatedText = finalizeTextResponse(
          modelVersion: resolvedModelVersion,
          finishReason: lastFinishReason ?? 'stop',
        );
      }
      resetStreamBuffers();
    }

    if ((textParts.isNotEmpty ||
            refusalParts.isNotEmpty ||
            reasoningParts.isNotEmpty) &&
        aggregatedText == null) {
      aggregatedText = finalizeTextResponse(
        modelVersion: resolvedModelVersion,
        finishReason: lastFinishReason ?? _streamEndedWithoutFinishReason,
      );
      resetStreamBuffers();
    } else if (aggregatedText == null && aggregatedWithToolCall == null) {
      aggregatedText = finalizeTextResponse(
        modelVersion: resolvedModelVersion,
        finishReason: lastFinishReason ?? 'stop',
      );
    }

    if (aggregatedText != null) {
      if (usageMetadata != null) {
        aggregatedText.usageMetadata = usageMetadata;
        aggregatedText.cacheCreationTokenCount = cacheCreationTokenCount;
        usageMetadata = null;
      }
      if (groundingMetadata != null) {
        aggregatedText.groundingMetadata = groundingMetadata;
      }
      yield aggregatedText;
    }

    if (aggregatedWithToolCall != null) {
      if (usageMetadata != null) {
        aggregatedWithToolCall.usageMetadata = usageMetadata;
        aggregatedWithToolCall.cacheCreationTokenCount =
            cacheCreationTokenCount;
      }
      if (groundingMetadata != null) {
        aggregatedWithToolCall.groundingMetadata = groundingMetadata;
      }
      yield aggregatedWithToolCall;
    }
  }

  Stream<Map<String, Object?>> _invokeCompletionsList(
    LiteLlmCompletionsInvoker invoker, {
    required Map<String, Object?> payload,
    required bool stream,
  }) async* {
    final List<Map<String, Object?>> responses = await invoker(
      payload: payload,
      stream: stream,
    );
    for (final Map<String, Object?> response in responses) {
      yield response;
    }
  }

  Map<String, Object?>? _mergeExtraBody(
    Map<String, Object?>? requestExtraBody,
  ) {
    if (extraBody == null && requestExtraBody == null) {
      return null;
    }
    return <String, Object?>{
      ...?extraBody,
      ...?requestExtraBody,
    };
  }

  /// Builds outbound HTTP headers for completions requests, injecting
  /// `x-litellm-session-id` for proxied models when [sessionId] is valid and
  /// no caller correlation header/body field is already present.
  Map<String, String> buildRequestHeaders({
    required String effectiveModel,
    required Map<String, Object?> payload,
    String? sessionId,
    HttpOptions? httpOptions,
    Map<String, String>? baseHeaders,
  }) {
    final Map<String, String> headers = <String, String>{
      ...?baseHeaders,
      ...?extraHeaders,
      if (httpOptions != null) ...httpOptions.headers,
    };
    final Map<String, Object?>? effectiveExtraBody = _mergeExtraBody(
      httpOptions?.extraBody,
    );
    _maybeSetProxySessionIdHeader(
      headers: headers,
      payload: payload,
      extraBody: effectiveExtraBody,
      effectiveModel: effectiveModel,
      sessionId: sessionId,
      environment: _environment ?? readSystemEnvironment(),
    );
    return headers;
  }

  void _maybeSetProxySessionIdHeader({
    required Map<String, String> headers,
    required Map<String, Object?> payload,
    required Map<String, Object?>? extraBody,
    required String effectiveModel,
    required String? sessionId,
    required Map<String, String> environment,
  }) {
    if (sessionId == null || sessionId.isEmpty) {
      return;
    }
    if (!_isProxiedModel(effectiveModel, payload, environment)) {
      return;
    }
    if (!_isValidProxyHeaderValue(sessionId)) {
      developer.log(
        'Skipping $_proxySessionIdHeader header: invalid header value.',
        name: 'adk_dart.models.lite_llm',
      );
      return;
    }
    if (_hasProxyCorrelationBody(payload, extraBody) ||
        _hasProxyCorrelationHeader(headers)) {
      return;
    }
    headers[_proxySessionIdHeader] = sessionId;
  }

  bool _isProxiedModel(
    String effectiveModel,
    Map<String, Object?> payload,
    Map<String, String> environment,
  ) {
    if (effectiveModel.trim().toLowerCase().startsWith('$_proxyProvider/')) {
      return true;
    }
    if (customProvider.trim().toLowerCase() == _proxyProvider) {
      return true;
    }
    final Object? payloadProvider = payload['custom_llm_provider'];
    if (payloadProvider is String &&
        payloadProvider.trim().toLowerCase() == _proxyProvider) {
      return true;
    }
    if (useLiteLlmProxy == true) {
      return true;
    }
    final Object? envRaw = environment['USE_LITELLM_PROXY'];
    if (envRaw is String && envRaw.trim().toLowerCase() == 'true') {
      return true;
    }
    return false;
  }

  Stream<Map<String, Object?>> _defaultHttpCompletionsStream({
    required Map<String, Object?> payload,
    required bool stream,
    HttpOptions? httpOptions,
    String? requestSessionId,
    String? effectiveModel,
  }) async* {
    final Map<String, String> env = _environment ?? readSystemEnvironment();
    final String resolvedBaseUrl =
        baseUrl ??
        env['LITELLM_API_BASE'] ??
        env['OLLAMA_API_BASE'] ??
        env['OPENAI_API_BASE'] ??
        'http://localhost:4000/v1';

    final String resolvedApiKey =
        apiKey ??
        env['LITELLM_API_KEY'] ??
        env['OLLAMA_API_KEY'] ??
        env['OPENAI_API_KEY'] ??
        'no-key';

    final String normalizedBase = resolvedBaseUrl.endsWith('/')
        ? resolvedBaseUrl.substring(0, resolvedBaseUrl.length - 1)
        : resolvedBaseUrl;
    final Uri uri = Uri.parse('$normalizedBase/chat/completions');

    final Map<String, Object?> requestPayload = <String, Object?>{
      ...payload,
      ...?extraBody,
      if (httpOptions?.extraBody != null) ...httpOptions!.extraBody!,
    };
    requestPayload.remove('extra_headers');

    final Map<String, String> headers = buildRequestHeaders(
      effectiveModel: effectiveModel ?? '${payload['model'] ?? model}',
      payload: requestPayload,
      sessionId: requestSessionId,
      httpOptions: httpOptions,
      baseHeaders: <String, String>{
        'Content-Type': 'application/json',
        if (resolvedApiKey != 'no-key')
          'Authorization': 'Bearer $resolvedApiKey',
      },
    );

    if (stream) {
      final http.Request httpRequest = http.Request('POST', uri)
        ..headers.addAll(headers)
        ..body = jsonEncode(requestPayload);

      final http.Client client = http.Client();
      try {
        final http.StreamedResponse streamedResponse = await client.send(
          httpRequest,
        );

        if (streamedResponse.statusCode != 200) {
          final String errorBody =
              await streamedResponse.stream.bytesToString();
          throw LiteLlmException(
            'LiteLlm HTTP error ${streamedResponse.statusCode}: $errorBody',
            uri: uri,
            statusCode: streamedResponse.statusCode,
          );
        }

        final Stream<String> lineStream = streamedResponse.stream
            .transform(utf8.decoder)
            .transform(const LineSplitter());

        await for (final String line in lineStream) {
          final String trimmed = line.trim();
          if (trimmed.isEmpty) {
            continue;
          }
          if (trimmed.startsWith('data:')) {
            final String dataContent = trimmed.substring(5).trim();
            if (dataContent == '[DONE]') {
              break;
            }
            try {
              final Object? decoded = jsonDecode(dataContent);
              if (decoded is Map<String, Object?>) {
                yield decoded;
              } else if (decoded is Map) {
                yield decoded.map(
                  (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
                );
              }
            } catch (_) {
              // Ignore malformed chunks
            }
          }
        }
      } finally {
        client.close();
      }
    } else {
      final http.Response response = await http.post(
        uri,
        headers: headers,
        body: jsonEncode(requestPayload),
      );

      if (response.statusCode != 200) {
        throw LiteLlmException(
          'LiteLlm HTTP error ${response.statusCode}: ${response.body}',
          uri: uri,
          statusCode: response.statusCode,
        );
      }

      final Map<String, Object?> data =
          jsonDecode(response.body) as Map<String, Object?>;
      yield data;
    }
  }
}

String? _stripVerifiedThoughtSuffix(String? callId) {
  if (callId == null || !callId.contains(_thoughtSignatureSeparator)) {
    return callId;
  }
  final int sepIdx = callId.indexOf(_thoughtSignatureSeparator);
  final String prefix = callId.substring(0, sepIdx);
  final String suffix = callId.substring(
    sepIdx + _thoughtSignatureSeparator.length,
  );
  if (_decodeThoughtSignature(suffix) != null) {
    return prefix;
  }
  return callId;
}

class _StreamFunctionCallState {
  _StreamFunctionCallState({this.thoughtSignature});

  String? id;
  String name = '';
  final List<String> argsParts = <String>[];
  List<int>? thoughtSignature;
  bool argsComplete = false;
  final JsonPathTracker pathTracker = JsonPathTracker();
}

class _BraceDepthTracker {
  int _depth = 0;
  bool _inString = false;
  bool _escaped = false;
  bool _seenOpen = false;

  bool feed(String chunk) {
    for (int i = 0; i < chunk.length; i += 1) {
      final String ch = chunk[i];
      if (_inString) {
        if (_escaped) {
          _escaped = false;
        } else if (ch == r'\') {
          _escaped = true;
        } else if (ch == '"') {
          _inString = false;
        }
        continue;
      }
      if (ch == '"') {
        _inString = true;
        continue;
      }
      if (ch == '{') {
        _seenOpen = true;
        _depth += 1;
      } else if (ch == '}') {
        _depth -= 1;
      }
    }
    return _seenOpen && _depth == 0;
  }
}

Map<String, Object?> _buildUsageMetadata(
  Map<String, Object?> usage, {
  int? cachedTokenCount,
  int? cacheCreationTokenCount,
}) {
  final int completionTokens = _asNullableInt(usage['completion_tokens']) ?? 0;
  final int reasoningTokens = _extractReasoningTokens(usage);
  return <String, Object?>{
    'prompt_token_count': usage['prompt_tokens'] ?? 0,
    'candidates_token_count': _candidateTokenCount(
      completionTokens: completionTokens,
      reasoningTokens: reasoningTokens,
    ),
    'total_token_count': usage['total_tokens'] ?? 0,
    if (reasoningTokens > 0) 'thoughts_token_count': reasoningTokens,
    'cached_content_token_count': ?cachedTokenCount,
    'cache_creation_input_tokens': ?cacheCreationTokenCount,
  };
}

const String _proxySessionIdHeader = 'x-litellm-session-id';
const int _maxProxySessionIdHeaderLen = 512;
const Set<String> _proxyCorrelationHeaders = <String>{
  'x-litellm-session-id',
  'x-litellm-trace-id',
  'x-session-id',
  'traceparent',
};
const Set<String> _proxyCorrelationBodyKeys = <String>{
  'litellm_session_id',
  'litellm_trace_id',
};
const Set<String> _proxyCorrelationMetadataKeys = <String>{
  'session_id',
  'trace_id',
};

bool _isValidProxyHeaderValue(String value) {
  if (value.isEmpty || value.length > _maxProxySessionIdHeaderLen) {
    return false;
  }
  if (value.trim() != value) {
    return false;
  }
  for (int i = 0; i < value.length; i += 1) {
    final int code = value.codeUnitAt(i);
    if (code < 0x20 || code > 0x7E) {
      return false;
    }
  }
  return true;
}

bool _isTruthyCorrelationValue(Object? value) {
  if (value == null || value == false) {
    return false;
  }
  if (value is String) {
    return value.isNotEmpty;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is Iterable) {
    return value.isNotEmpty;
  }
  if (value is Map) {
    return value.isNotEmpty;
  }
  return true;
}

bool _hasProxyCorrelationBodyInMap(Map<Object?, Object?>? container) {
  if (container == null || container.isEmpty) {
    return false;
  }
  for (final String key in _proxyCorrelationBodyKeys) {
    if (_isTruthyCorrelationValue(container[key])) {
      return true;
    }
  }
  for (final String metaKey in const <String>['metadata', 'litellm_metadata']) {
    final Object? meta = container[metaKey];
    if (meta is Map) {
      for (final String subKey in _proxyCorrelationMetadataKeys) {
        if (_isTruthyCorrelationValue(meta[subKey])) {
          return true;
        }
      }
    }
  }
  return false;
}

bool _hasProxyCorrelationBody(
  Map<String, Object?> payload,
  Map<String, Object?>? extraBody,
) {
  if (_hasProxyCorrelationBodyInMap(payload) ||
      _hasProxyCorrelationBodyInMap(extraBody)) {
    return true;
  }
  final Object? nestedExtraBody = payload['extra_body'];
  if (nestedExtraBody is Map && _hasProxyCorrelationBodyInMap(nestedExtraBody)) {
    return true;
  }
  return false;
}

bool _baggageHasSessionId(String value) {
  for (final String rawMember in value.split(',')) {
    final String member = rawMember.trim();
    if (member.isEmpty) {
      continue;
    }
    final int eq = member.indexOf('=');
    if (eq <= 0) {
      continue;
    }
    final String key = member.substring(0, eq).trim();
    if (key != 'session.id') {
      continue;
    }
    final String rest = member.substring(eq + 1);
    final int semi = rest.indexOf(';');
    final String val = (semi >= 0 ? rest.substring(0, semi) : rest).trim();
    if (val.isNotEmpty) {
      return true;
    }
  }
  return false;
}

bool _hasProxyCorrelationHeader(Map<String, String> headers) {
  for (final MapEntry<String, String> entry in headers.entries) {
    final String lowerKey = entry.key.toLowerCase();
    final String val = entry.value;
    if (_proxyCorrelationHeaders.contains(lowerKey)) {
      return true;
    }
    if (lowerKey.startsWith('x-') &&
        lowerKey.endsWith('-session-id') &&
        lowerKey.length > 'x--session-id'.length) {
      return true;
    }
    if (lowerKey == 'baggage' && _baggageHasSessionId(val)) {
      return true;
    }
  }
  return false;
}

