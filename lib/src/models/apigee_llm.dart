/// Apigee-hosted Gemini adapter and protocol selection helpers.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../features/_feature_registry.dart';
import '../types/content.dart';
import '../utils/env_utils.dart';
import '../utils/google_client_headers.dart';
import '../utils/schema_utils.dart';
import '../utils/system_environment/system_environment.dart';
import 'google_llm.dart';
import 'llm_request.dart';
import 'llm_response.dart';
import 'malformed_function_calls.dart';

const String _apigeeProxyUrlEnv = 'APIGEE_PROXY_URL';
const String _projectEnv = 'GOOGLE_CLOUD_PROJECT';
const String _locationEnv = 'GOOGLE_CLOUD_LOCATION';
const String _refusalPrefix = '[[REFUSAL]]: ';
const num _defaultSamplingValue = 1;
const int _maxApigeeToolDescriptionLength = 1024;

final RegExp _reasoningModelRegex = RegExp(
  r'(?:^|/)(?:o\d+|gpt-[56](?!.*-chat))(?:\..*|-.*|$)',
  caseSensitive: false,
);

bool _isReasoningModel(String? model) {
  if (model == null || model.isEmpty) {
    return false;
  }
  return _reasoningModelRegex.hasMatch(model);
}

void _stripUnsupportedSamplingParams(
  Map<String, Object?> kwargs,
  String? model,
) {
  if (!_isReasoningModel(model)) {
    return;
  }
  for (final String name in const <String>['temperature', 'top_p']) {
    final Object? value = kwargs[name];
    if (value != null && value != _defaultSamplingValue) {
      kwargs.remove(name);
      developer.log(
        'Ignoring $name=$value: reasoning model $model accepts only the default '
        'value ($_defaultSamplingValue); set it to that or remove it from the request config.',
        name: 'adk_dart.models.apigee_llm',
      );
    }
  }
}

Map<String, Object?> _schemaToJsonSchemaMap(Object responseSchema) {
  if (responseSchema is Map) {
    final Object? cloned = _deepCopyJsonValue(responseSchema);
    if (cloned is Map<String, Object?>) {
      return cloned;
    }
  }
  try {
    final dynamic dyn = responseSchema;
    final Object? json = dyn.toJson();
    if (json is Map) {
      final Object? cloned = _deepCopyJsonValue(json);
      if (cloned is Map<String, Object?>) {
        return cloned;
      }
    }
  } catch (_) {}
  return <String, Object?>{};
}

Object? _deepCopyJsonValue(Object? value) {
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) => MapEntry('$key', _deepCopyJsonValue(item)),
    );
  }
  if (value is List) {
    return value
        .map((Object? item) => _deepCopyJsonValue(item))
        .toList(growable: false);
  }
  return value;
}

/// Apigee backend protocol families supported by this adapter.
enum ApiType {
  /// Unspecified or unrecognized protocol family.
  unknown('unknown'),

  /// OpenAI-compatible chat completions protocol.
  chatCompletions('chat_completions'),

  /// Google GenAI protocol.
  genai('genai');

  /// Creates an [ApiType] with its wire [value].
  const ApiType(this.value);

  /// The serialized wire string for this API type.
  final String value;

  /// Parses [raw] into an [ApiType], defaulting to [ApiType.unknown].
  static ApiType parse(Object? raw) {
    if (raw == null) {
      return ApiType.unknown;
    }
    if (raw is ApiType) {
      return raw;
    }
    final String value = '$raw'.trim().toLowerCase();
    for (final ApiType type in ApiType.values) {
      if (type.value == value || type.name.toLowerCase() == value) {
        return type;
      }
    }
    return ApiType.unknown;
  }
}

/// Client contract for Apigee chat-completions calls.
abstract class ApigeeCompletionsClient {
  /// Generates content responses using Apigee chat-completions endpoints.
  Stream<LlmResponse> generateContent({
    required LlmRequest request,
    required bool stream,
    required String baseUrl,
    required Map<String, String> headers,
  });
}

/// HTTP exception thrown by [ChatCompletionsHttpClient].
class ChatCompletionsHttpException implements Exception {
  /// Creates an HTTP exception for a chat-completions request.
  ChatCompletionsHttpException(
    this.statusCode,
    this.message, {
    this.responseBody,
  });

  /// HTTP status code returned by the endpoint.
  final int statusCode;

  /// Human-readable error message.
  final String message;

  /// Optional raw response body.
  final String? responseBody;

  @override
  String toString() {
    return 'ChatCompletionsHttpException('
        'statusCode: $statusCode, message: $message)';
  }
}

/// Production HTTP client for OpenAI-compatible chat-completions endpoints.
class ChatCompletionsHttpClient implements ApigeeCompletionsClient {
  /// Creates an HTTP chat-completions client.
  ChatCompletionsHttpClient({
    http.Client? httpClient,
    this.retryOptions,
  }) : _httpClient = httpClient ?? http.Client();

  final http.Client _httpClient;

  /// Optional HTTP retry configuration.
  final HttpRetryOptions? retryOptions;

  /// Normalizes [baseUrl] to end with `/chat/completions`.
  static Uri normalizeCompletionsUri(String baseUrl) {
    String url = baseUrl.trim();
    if (!url.endsWith('/chat/completions')) {
      url = '${url.replaceAll(RegExp(r'/+$'), '')}/chat/completions';
    }
    return Uri.parse(url);
  }

  Future<T> _withRetries<T>(Future<T> Function() fn) async {
    final int maxAttempts = math.max(1, retryOptions?.attempts ?? 1);
    final Set<int> retryCodes =
        (retryOptions == null || retryOptions!.httpStatusCodes.isEmpty)
        ? const <int>{408, 429, 500, 502, 503, 504, 529}
        : retryOptions!.httpStatusCodes.toSet();
    final double initialDelay = retryOptions?.initialDelay ?? 0.5;
    final double maxDelay = retryOptions?.maxDelay ?? 10.0;
    final double expBase = retryOptions?.expBase ?? 2.0;

    for (int attempt = 1; attempt <= maxAttempts; attempt += 1) {
      try {
        return await fn();
      } on ChatCompletionsHttpException catch (error) {
        if (attempt >= maxAttempts || !retryCodes.contains(error.statusCode)) {
          rethrow;
        }
        final double delaySeconds = math.min(
          maxDelay,
          initialDelay * math.pow(expBase, attempt - 1),
        );
        await Future<void>.delayed(
          Duration(milliseconds: (delaySeconds * 1000).round()),
        );
      }
    }
    throw StateError('Unreachable retry state');
  }

  @override
  Stream<LlmResponse> generateContent({
    required LlmRequest request,
    required bool stream,
    required String baseUrl,
    required Map<String, String> headers,
  }) async* {
    final Map<String, Object?> payload = ApigeeLlm.buildChatCompletionsPayload(
      request,
      stream: stream,
    );
    final Uri uri = normalizeCompletionsUri(baseUrl);
    if (!stream) {
      yield await _withRetries(
        () => _postJson(uri: uri, headers: headers, payload: payload),
      );
      return;
    }
    yield* _postSse(uri: uri, headers: headers, payload: payload);
  }

  Future<LlmResponse> _postJson({
    required Uri uri,
    required Map<String, String> headers,
    required Map<String, Object?> payload,
  }) async {
    final http.Response response = await _httpClient.post(
      uri,
      headers: _buildHeaders(headers),
      body: jsonEncode(payload),
    );
    if (response.statusCode >= 400) {
      throw ChatCompletionsHttpException(
        response.statusCode,
        _extractChatCompletionsError(response.body),
        responseBody: response.body,
      );
    }
    return ApigeeLlm.parseChatCompletionsResponse(
      _decodeChatCompletionsObject(response.body),
    );
  }

  Stream<LlmResponse> _postSse({
    required Uri uri,
    required Map<String, String> headers,
    required Map<String, Object?> payload,
  }) async* {
    final http.Request request = http.Request('POST', uri)
      ..headers.addAll(_buildHeaders(headers, acceptEventStream: true))
      ..body = jsonEncode(payload);

    final http.StreamedResponse response = await _httpClient.send(request);
    if (response.statusCode >= 400) {
      final String body = await _readStreamedBody(response);
      throw ChatCompletionsHttpException(
        response.statusCode,
        _extractChatCompletionsError(body),
        responseBody: body,
      );
    }

    final _ChatCompletionsChunkCollection collection =
        _ChatCompletionsChunkCollection();
    final StringBuffer dataBuffer = StringBuffer();
    bool firstLine = true;
    final Stream<String> lines = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter());

    await for (final String rawLine in lines) {
      String line = rawLine;
      if (firstLine) {
        line = _stripUtf8Bom(line);
        firstLine = false;
      }
      if (line.isEmpty) {
        final Map<String, Object?>? chunk = _decodeSseChunk(
          dataBuffer.toString(),
        );
        dataBuffer.clear();
        if (chunk != null) {
          for (final LlmResponse item in collection.processChunk(chunk)) {
            yield item;
          }
        }
        continue;
      }
      if (line.startsWith(':')) {
        continue;
      }
      final _SseField? field = _parseSseField(line);
      if (field == null || field.name != 'data') {
        continue;
      }
      dataBuffer.writeln(field.value);
    }

    final Map<String, Object?>? trailing = _decodeSseChunk(
      dataBuffer.toString(),
    );
    if (trailing != null) {
      for (final LlmResponse item in collection.processChunk(trailing)) {
        yield item;
      }
    }
  }

  Map<String, String> _buildHeaders(
    Map<String, String> headers, {
    bool acceptEventStream = false,
  }) {
    final Map<String, String> merged = <String, String>{};
    bool hasAccept = false;
    headers.forEach((String key, String value) {
      final String normalized = key.toLowerCase();
      if (normalized == 'content-type') {
        return;
      }
      if (normalized == 'accept') {
        hasAccept = true;
      }
      merged[key] = value;
    });
    merged['Content-Type'] = 'application/json';
    if (acceptEventStream && !hasAccept) {
      merged['Accept'] = 'text/event-stream';
    }
    return merged;
  }

  Future<String> _readStreamedBody(http.StreamedResponse response) async {
    final List<int> bytes = await response.stream.toBytes();
    return utf8.decode(bytes, allowMalformed: true);
  }
}

class _ChatCompletionsChunkCollection {
  final StringBuffer _content = StringBuffer();
  final Map<int, _StreamingToolCall> _toolCalls = <int, _StreamingToolCall>{};
  int? _lastToolCallIndex;
  String _role = 'model';
  String? _model;
  Map<String, Object?>? _usage;
  final Map<String, Object?> _metadata = <String, Object?>{};
  bool _refusalStarted = false;
  Map<String, Object?>? _logprobs;

  List<LlmResponse> processChunk(Map<String, Object?> chunk) {
    _updateState(chunk);
    final List<Object?> choices =
        (chunk['choices'] as List<Object?>?) ?? const <Object?>[];
    if (choices.isEmpty) {
      if (_usage != null || _metadata.isNotEmpty) {
        return <LlmResponse>[_buildPartialResponse(const <Part>[])];
      }
      return const <LlmResponse>[];
    }

    final Map<String, Object?> choice = _asMap(choices.first);
    final Map<String, Object?> choiceLogprobs = _asMap(choice['logprobs']);
    if (choiceLogprobs.isNotEmpty) {
      _accumulateLogprobs(choiceLogprobs);
    }
    final Map<String, Object?> delta = _asMap(choice['delta']);
    final List<Part> chunkParts = _mapDeltaToParts(delta);
    final Object? chunkLogprobsResult = _parseLogprobs(choiceLogprobs);
    final LlmResponse partialResponse = _buildPartialResponse(chunkParts);
    if (chunkLogprobsResult != null) {
      partialResponse.logprobsResult = chunkLogprobsResult;
    }
    final List<LlmResponse> responses = <LlmResponse>[partialResponse];

    final String finishReason = '${choice['finish_reason'] ?? ''}';
    if (finishReason.isNotEmpty && finishReason != 'null') {
      final Object? finalLogprobsResult = _parseLogprobs(_logprobs);
      if (finishReason == 'length' && _hasIncompleteToolCallArgs()) {
        if (_content.isNotEmpty) {
          responses.add(
            LlmResponse(
              content: Content(
                role: _role,
                parts: <Part>[Part.text(_content.toString())],
              ),
              finishReason: 'MAX_TOKENS',
              errorCode: 'MAX_TOKENS',
              errorMessage: 'Maximum tokens reached',
              modelVersion: _model,
              usageMetadata: _mapUsage(_usage),
              logprobsResult: finalLogprobsResult,
              customMetadata: _customMetadata(),
              turnComplete: true,
            ),
          );
        }
        responses.add(
          LlmResponse(
            finishReason: 'MAX_TOKENS',
            errorCode: 'MAX_TOKENS',
            errorMessage:
                'Tool call arguments were truncated while streaming and could '
                'not be parsed as valid JSON. Increase `max_output_tokens` and '
                'retry.',
            modelVersion: _model,
            usageMetadata: _content.isNotEmpty ? null : _mapUsage(_usage),
            logprobsResult: finalLogprobsResult,
            customMetadata: _customMetadata(),
            turnComplete: true,
          ),
        );
      } else {
        final List<Object?> malformedCalls = _popMalformedToolCalls();
        final LlmResponse finalResponse = LlmResponse(
          content: Content(role: _role, parts: _finalParts()),
          finishReason: ApigeeLlm._mapFinishReason(finishReason),
          modelVersion: _model,
          usageMetadata: _mapUsage(_usage),
          logprobsResult: finalLogprobsResult,
          customMetadata: _customMetadata(),
          turnComplete: true,
        );
        responses.add(
          reportMalformedFunctionCalls(finalResponse, malformedCalls),
        );
      }
      _lastToolCallIndex = null;
    }
    return responses;
  }

  void _accumulateLogprobs(Map<String, Object?> logprobsChunk) {
    _logprobs ??= <String, Object?>{
      'content': <Object?>[],
      'refusal': <Object?>[],
    };
    final Object? contentList = logprobsChunk['content'];
    if (contentList is List && contentList.isNotEmpty) {
      (_logprobs!['content'] as List<Object?>).addAll(contentList);
    }
    final Object? refusalList = logprobsChunk['refusal'];
    if (refusalList is List && refusalList.isNotEmpty) {
      (_logprobs!['refusal'] as List<Object?>).addAll(refusalList);
    }
  }

  void _updateState(Map<String, Object?> chunk) {
    final String model = '${chunk['model'] ?? ''}';
    if (model.isNotEmpty) {
      _model = model;
    }
    final Map<String, Object?> usage = _asMap(chunk['usage']);
    if (usage.isNotEmpty) {
      _usage = usage;
    }
    for (final String key in const <String>[
      'id',
      'created',
      'object',
      'system_fingerprint',
      'service_tier',
    ]) {
      final Object? value = chunk[key];
      if (value != null) {
        _metadata[key] = value;
      }
    }
  }

  List<Part> _mapDeltaToParts(Map<String, Object?> delta) {
    final String role = '${delta['role'] ?? ''}';
    if (role.isNotEmpty && role != 'null') {
      _role = role == 'assistant' ? 'model' : role;
    }

    final List<Part> parts = <Part>[];
    final String content = '${delta['content'] ?? ''}';
    if (content.isNotEmpty && content != 'null') {
      if (_refusalStarted) {
        developer.log(
          'Received content after refusal has started. Dropping content.',
          name: 'adk_dart.models.apigee_llm',
        );
      } else {
        _content.write(content);
        parts.add(Part.text(content));
      }
    }
    final String refusal = '${delta['refusal'] ?? ''}'.trim();
    if (refusal.isNotEmpty && refusal != 'null') {
      if (!_refusalStarted) {
        _refusalStarted = true;
        final String prefix = _content.isNotEmpty
            ? '\n$_refusalPrefix'
            : _refusalPrefix;
        final String markedRefusal = '$prefix$refusal';
        _content.write(markedRefusal);
        parts.add(Part.text(markedRefusal));
      } else {
        _content.write(refusal);
        parts.add(Part.text(refusal));
      }
    }

    final List<Object?> toolCalls =
        (delta['tool_calls'] as List<Object?>?) ?? const <Object?>[];
    for (final Object? item in toolCalls) {
      final Part? part = _upsertToolCall(_asMap(item));
      if (part != null) {
        parts.add(part);
      }
    }
    return parts;
  }

  int _inferToolCallIndex(
    Map<String, Object?> toolCall, {
    required bool isStreaming,
  }) {
    final int nextIndex = _toolCalls.length;
    if (!isStreaming) {
      return nextIndex;
    }
    final String id = '${toolCall['id'] ?? ''}';
    if (id.isNotEmpty && id != 'null') {
      for (final MapEntry<int, _StreamingToolCall> entry
          in _toolCalls.entries) {
        if (entry.value.id == id) {
          return entry.key;
        }
      }
      return nextIndex;
    }
    final Map<String, Object?> function = _asMap(toolCall['function']);
    final String name = '${function['name'] ?? ''}';
    if (name.isNotEmpty && name != 'null') {
      return nextIndex;
    }
    if (_lastToolCallIndex != null) {
      return _lastToolCallIndex!;
    }
    if (_toolCalls.isEmpty) {
      return 0;
    }
    return _toolCalls.keys.reduce((int a, int b) => a > b ? a : b);
  }

  Part? _upsertToolCall(
    Map<String, Object?> toolCall, {
    bool isStreaming = true,
  }) {
    final int index =
        _readIndex(toolCall['index']) ??
        _inferToolCallIndex(toolCall, isStreaming: isStreaming);
    _lastToolCallIndex = index;
    final _StreamingToolCall state = _toolCalls.putIfAbsent(
      index,
      _StreamingToolCall.new,
    );
    final String id = '${toolCall['id'] ?? ''}';
    if (id.isNotEmpty && id != 'null') {
      state.id = id;
    }
    final Map<String, Object?> function = _asMap(toolCall['function']);
    final Object? rawName = function['name'];
    if (rawName != null) {
      if (rawName is String && rawName.isNotEmpty) {
        state.name = rawName;
      } else if (rawName is! String) {
        state.rawName = rawName;
      }
    }
    final Object? rawArguments = function['arguments'];
    final String arguments = rawArguments is String ? rawArguments : '';
    if (arguments.isNotEmpty) {
      state.arguments.write(arguments);
      state.argumentDeltas.add(arguments);
    }
    final List<int>? thoughtSig = _extractExtraThoughtSignature(toolCall);
    if (thoughtSig != null) {
      state.thoughtSignature = thoughtSig;
    }
    if ((state.name ?? '').isEmpty &&
        state.rawName == null &&
        (state.id ?? '').isEmpty &&
        thoughtSig == null) {
      return null;
    }
    final Part part = Part.fromFunctionCall(
      name: state.name ?? '',
      id: state.id,
      partialArgs: arguments.isEmpty
          ? null
          : <Map<String, Object?>>[
              <String, Object?>{'arguments': arguments},
            ],
      willContinue: true,
    );
    return thoughtSig == null
        ? part
        : part.copyWith(thoughtSignature: thoughtSig);
  }

  bool _hasIncompleteToolCallArgs() {
    if (_toolCalls.isEmpty) {
      return false;
    }
    for (final _StreamingToolCall state in _toolCalls.values) {
      if (state.argumentDeltas.isEmpty ||
          !_hasValidJsonObjectArgs(state.argumentDeltas.join())) {
        return true;
      }
    }
    return false;
  }

  List<Object?> _popMalformedToolCalls() {
    final List<Object?> names = <Object?>[];
    final List<int> sortedIndexes = _toolCalls.keys.toList()..sort();
    for (final int index in sortedIndexes) {
      final _StreamingToolCall state = _toolCalls[index]!;
      if (_hasMalformedArguments(state)) {
        names.add(state.name ?? state.rawName);
        _toolCalls.remove(index);
      }
    }
    return names;
  }

  bool _hasMalformedArguments(_StreamingToolCall state) {
    final String arguments = state.argumentDeltas.join();
    if (arguments.isEmpty) {
      return false;
    }
    try {
      return jsonDecode(arguments) is! Map;
    } catch (_) {
      final (Map<String, dynamic> mergedArgs, bool allValid) =
          _mergeToolCallDeltas(state);
      return !allValid || mergedArgs.isEmpty;
    }
  }

  (Map<String, dynamic>, bool) _mergeToolCallDeltas(_StreamingToolCall state) {
    final Map<String, dynamic> merged = <String, dynamic>{};
    bool allValid = state.argumentDeltas.isNotEmpty;
    for (final String delta in state.argumentDeltas) {
      try {
        final Object? decoded = jsonDecode(delta);
        if (decoded is Map) {
          merged.addAll(decoded.cast<String, dynamic>());
        } else {
          allValid = false;
        }
      } catch (_) {
        allValid = false;
      }
    }
    return (merged, allValid);
  }

  List<Part> _finalParts() {
    final List<Part> parts = <Part>[];
    if (_content.isNotEmpty) {
      parts.add(Part.text(_content.toString()));
    }
    final List<int> sortedIndexes = _toolCalls.keys.toList()..sort();
    for (final int index in sortedIndexes) {
      final _StreamingToolCall state = _toolCalls[index]!;
      final String joined = state.argumentDeltas.join();
      Map<String, dynamic> args;
      if (joined.isEmpty) {
        args = <String, dynamic>{};
      } else {
        try {
          final Object? decoded = jsonDecode(joined);
          if (decoded is! Map) {
            throw const FormatException(
              'Tool call arguments must decode to a JSON object.',
            );
          }
          args = decoded.cast<String, dynamic>();
        } catch (_) {
          final (Map<String, dynamic> mergedArgs, bool allValid) =
              _mergeToolCallDeltas(state);
          if (!allValid || mergedArgs.isEmpty) {
            rethrow;
          }
          args = mergedArgs;
        }
      }
      final Part part = Part.fromFunctionCall(
        name: state.name ?? '',
        id: state.id,
        args: args,
      );
      parts.add(
        state.thoughtSignature == null
            ? part
            : part.copyWith(thoughtSignature: state.thoughtSignature),
      );
    }
    return parts;
  }

  LlmResponse _buildPartialResponse(List<Part> parts) {
    return LlmResponse(
      content: Content(role: _role, parts: parts),
      partial: true,
      modelVersion: _model,
      usageMetadata: _mapUsage(_usage),
      customMetadata: _customMetadata(),
    );
  }

  Map<String, dynamic>? _customMetadata() {
    if (_metadata.isEmpty) {
      return null;
    }
    return Map<String, dynamic>.from(_metadata);
  }
}

class _StreamingToolCall {
  String? id;
  String? name;
  Object? rawName;
  final StringBuffer arguments = StringBuffer();
  final List<String> argumentDeltas = <String>[];
  List<int>? thoughtSignature;
}

/// Apigee model adapter that supports both GenAI and chat-completions flows.
class ApigeeLlm extends Gemini {
  /// Creates an Apigee adapter for [model].
  ApigeeLlm({
    required String model,
    this.proxyUrl,
    Map<String, String>? customHeaders,
    Object? apiType = ApiType.unknown,
    Map<String, String>? environment,
    this.completionsClient,
    super.retryOptions,
    super.generateHook,
  }) : customHeaders = customHeaders ?? <String, String>{},
       _apiType = ApiType.parse(apiType),
       super(model: model, environment: environment) {
    if (!validateModelString(model)) {
      throw ArgumentError('Invalid model string: $model');
    }
    _resolvedApiType = _resolveApiType(model: model, configured: _apiType);
    _isVertexAi = identifyVertexAi(
      model: model,
      apiType: _resolvedApiType,
      environment: environment,
    );
    _apiVersion = identifyApiVersion(model);

    final Map<String, String> env = this.environment ?? _safeEnvironment;
    if (_isVertexAi) {
      _project = env[_projectEnv];
      _location = env[_locationEnv];
      if ((_project ?? '').isEmpty) {
        throw ArgumentError(
          'The $_projectEnv environment variable must be set.',
        );
      }
      if ((_location ?? '').isEmpty) {
        throw ArgumentError(
          'The $_locationEnv environment variable must be set.',
        );
      }
    }
  }

  /// Optional explicit Apigee proxy URL.
  final String? proxyUrl;

  /// Custom headers forwarded to Apigee chat-completions calls.
  final Map<String, String> customHeaders;

  /// Optional custom completions client override.
  final ApigeeCompletionsClient? completionsClient;
  final ApiType _apiType;

  late final ApiType _resolvedApiType;
  late final bool _isVertexAi;
  late final String _apiVersion;
  String? _project;
  String? _location;

  /// Resolved API type used for this adapter instance.
  ApiType get resolvedApiType => _resolvedApiType;

  /// Whether this adapter targets Vertex AI routing.
  bool get isVertexAi => _isVertexAi;

  /// Resolved API version segment extracted from the model path.
  @override
  String get apiVersion => _apiVersion;

  /// Vertex project resolved from environment when using Vertex AI mode.
  String? get project => _project;

  /// Vertex location resolved from environment when using Vertex AI mode.
  String? get location => _location;

  @override
  bool excludeRuntimeTag() {
    // The proxy URL is the customer's, not a Google API endpoint.
    return true;
  }

  @override
  HttpOptions get clientHttpOptions {
    final String? effectiveApiVersion = _apiVersion.isNotEmpty
        ? _apiVersion
        : (configuredApiVersion() ??
              (_isVertexAi ? null : geminiDefaultApiVersion));
    final String? configuredBaseUrl =
        proxyUrl ?? (environment ?? _safeEnvironment)[_apigeeProxyUrlEnv];
    return buildAdkHttpOptions(
      clientKwargs: clientKwargs,
      defaultHeaders: customHeaders,
      apiVersion: effectiveApiVersion,
      baseUrl: configuredBaseUrl,
      excludeRuntimeTag: excludeRuntimeTag(),
      environment: environment,
    );
  }

  /// Regex patterns supported by this adapter.
  static List<RegExp> supportedModels() {
    return <RegExp>[RegExp(r'apigee\/.*')];
  }

  /// Generates responses using Apigee routing and selected API mode.
  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final LlmRequest prepared = request.sanitizedForModelCall();
    prepared.model = getModelId(prepared.model ?? model);

    if (resolvedApiType == ApiType.chatCompletions) {
      final List<ToolDeclaration>? tools = prepared.config.tools;
      if (tools != null &&
          tools.any((ToolDeclaration tool) => tool.computerUse != null)) {
        throw ArgumentError(
          'Computer use tools are not supported with Apigee chatCompletions.',
        );
      }
      maybeAppendUserContent(prepared);
      final String? configuredBaseUrl =
          proxyUrl ?? (environment ?? _safeEnvironment)[_apigeeProxyUrlEnv];
      if (configuredBaseUrl == null || configuredBaseUrl.isEmpty) {
        throw ArgumentError('Apigee proxy URL is not configured.');
      }

      final HttpRetryOptions? resolvedRetryOptions =
          prepared.config.httpOptions?.retryOptions ??
          (retryOptions is HttpRetryOptions
              ? retryOptions as HttpRetryOptions
              : null);
      yield* (completionsClient ??
              ChatCompletionsHttpClient(retryOptions: resolvedRetryOptions))
          .generateContent(
            request: prepared,
            stream: stream,
            baseUrl: configuredBaseUrl,
            headers: mergeTrackingHeaders(
              customHeaders,
              excludeRuntimeTag: excludeRuntimeTag(),
              environment: environment,
            ),
          );
      return;
    }

    yield* super.generateContent(prepared, stream: stream);
  }

  /// Resolves the effective API type for [model] and [configured] value.
  static ApiType _resolveApiType({
    required String model,
    required ApiType configured,
  }) {
    if (configured != ApiType.unknown) {
      return configured;
    }
    if (model.startsWith('apigee/openai/')) {
      return ApiType.chatCompletions;
    }
    if (model.startsWith('apigee/gemini/') ||
        model.startsWith('apigee/vertex_ai/')) {
      return ApiType.genai;
    }
    return ApiType.genai;
  }

  /// Whether [model] should run through Vertex AI endpoints.
  static bool identifyVertexAi({
    required String model,
    required ApiType apiType,
    Map<String, String>? environment,
  }) {
    if (apiType != ApiType.genai && apiType != ApiType.unknown) {
      return false;
    }
    if (model.startsWith('apigee/gemini/') ||
        model.startsWith('apigee/openai/')) {
      return false;
    }
    return model.startsWith('apigee/vertex_ai/') ||
        isEnvEnabled('GOOGLE_GENAI_USE_VERTEXAI', environment: environment) ||
        isEnvEnabled('GOOGLE_GENAI_USE_ENTERPRISE', environment: environment);
  }

  /// Extracts API version from [model] when present.
  static String identifyApiVersion(String model) {
    final String normalized = model.replaceFirst(RegExp(r'^apigee/'), '');
    final List<String> segments = normalized.split('/');
    if (segments.length == 3) {
      return segments[1];
    }
    if (segments.length == 2 &&
        !_isKnownProvider(segments.first) &&
        segments.first.startsWith('v')) {
      return segments.first;
    }
    return '';
  }

  /// Extracts the provider model identifier from an Apigee model path.
  static String getModelId(String model) {
    final String normalized = model.replaceFirst(RegExp(r'^apigee/'), '');
    final List<String> segments = normalized.split('/');
    return segments.isEmpty ? model : segments.last;
  }

  /// Whether [model] matches the supported Apigee model path formats.
  static bool validateModelString(String model) {
    if (!model.startsWith('apigee/')) {
      return false;
    }
    final String normalized = model.replaceFirst(RegExp(r'^apigee/'), '');
    if (normalized.isEmpty) {
      return false;
    }
    final List<String> segments = normalized.split('/');
    if (segments.length > 3) {
      return false;
    }
    if (segments.length == 1) {
      return true;
    }
    if (segments.length == 2) {
      return _isKnownProvider(segments.first) || segments.first.startsWith('v');
    }
    return _isKnownProvider(segments[0]) && segments[1].startsWith('v');
  }

  /// Builds an OpenAI-style chat-completions payload from [request].
  static Map<String, Object?> buildChatCompletionsPayload(
    LlmRequest request, {
    required bool stream,
  }) {
    final List<Map<String, Object?>> messages = <Map<String, Object?>>[];
    final String? systemInstruction = request.config.systemInstruction;
    if (systemInstruction != null && systemInstruction.isNotEmpty) {
      messages.add(<String, Object?>{
        'role': 'system',
        'content': systemInstruction,
      });
    }

    for (final Content content in request.contents) {
      messages.addAll(_contentToMessages(content));
    }

    final String modelId = getModelId(request.model ?? '');
    final Map<String, Object?> payload = <String, Object?>{
      'model': modelId,
      'messages': messages,
      'stream': stream,
    };

    if (request.config.temperature != null) {
      payload['temperature'] = request.config.temperature;
    }
    if (request.config.topP != null) {
      payload['top_p'] = request.config.topP;
    }
    if (request.config.maxOutputTokens != null) {
      final String tokenLimitKey = _isReasoningModel(modelId)
          ? 'max_completion_tokens'
          : 'max_tokens';
      payload[tokenLimitKey] = request.config.maxOutputTokens;
    }
    _stripUnsupportedSamplingParams(payload, modelId);
    if (request.config.stopSequences.isNotEmpty) {
      payload['stop'] = request.config.stopSequences;
    }
    if (request.config.frequencyPenalty != null) {
      payload['frequency_penalty'] = request.config.frequencyPenalty;
    }
    if (request.config.presencePenalty != null) {
      payload['presence_penalty'] = request.config.presencePenalty;
    }
    if (request.config.seed != null) {
      payload['seed'] = request.config.seed;
    }
    if (request.config.candidateCount != null) {
      payload['n'] = request.config.candidateCount;
    }
    if (request.config.responseLogprobs == true) {
      payload['logprobs'] = true;
      if (request.config.logprobs != null) {
        payload['top_logprobs'] = request.config.logprobs;
      }
    }
    final Object? responseSchema =
        request.config.responseJsonSchema ?? request.config.responseSchema;
    if (responseSchema != null) {
      final Object jsonSchema;
      if (responseSchema is Map &&
          responseSchema['name'] is String &&
          responseSchema['schema'] is Map) {
        jsonSchema = responseSchema;
      } else {
        final Map<String, Object?> schemaDict = _schemaToJsonSchemaMap(
          responseSchema,
        );
        lowercaseSchemaTypes(schemaDict);
        final Object? title = schemaDict['title'];
        String name = title is String && title.isNotEmpty ? title : 'response';
        name = name.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
        if (name.length > 64) {
          name = name.substring(0, 64);
        }
        jsonSchema = <String, Object?>{'name': name, 'schema': schemaDict};
      }
      payload['response_format'] = <String, Object?>{
        'type': 'json_schema',
        'json_schema': jsonSchema,
      };
    } else if (request.config.responseMimeType == 'application/json') {
      payload['response_format'] = const <String, Object?>{
        'type': 'json_object',
      };
    }

    final List<Map<String, Object?>> tools = _mapTools(
      request.config,
      includeOutputSchema: isFeatureEnabled(
        FeatureName.toolOutputSchemaInDescription,
      ),
      fencedNames: fencedToolNames(request),
    );
    final Set<String> declaredToolNames = <String>{
      for (final Map<String, Object?> tool in tools)
        if (tool['function'] is Map &&
            '${(tool['function'] as Map)['name'] ?? ''}'.isNotEmpty)
          '${(tool['function'] as Map)['name']}',
    };
    if (tools.isNotEmpty) {
      payload['tools'] = tools;
    }
    final FunctionCallingConfig? functionCallingConfig =
        request.config.toolConfig?.functionCallingConfig;
    if (functionCallingConfig != null) {
      final Object? toolChoice = _buildToolChoice(
        functionCallingConfig,
        declaredToolNames,
        hasTools: tools.isNotEmpty,
      );
      if (toolChoice != null) {
        payload['tool_choice'] = toolChoice;
      }
    }

    return payload;
  }

  static Object? _buildToolChoice(
    FunctionCallingConfig functionCallingConfig,
    Set<String> declaredToolNames, {
    bool hasTools = true,
  }) {
    final FunctionCallingConfigMode mode = functionCallingConfig.mode;
    final List<String> allowedNames = <String>[];
    final Set<String> seenNames = <String>{};
    for (final String name in functionCallingConfig.allowedFunctionNames) {
      if (seenNames.add(name)) {
        allowedNames.add(name);
      }
    }

    if (mode == FunctionCallingConfigMode.none) {
      if (allowedNames.isNotEmpty) {
        developer.log(
          'Ignoring allowed_function_names when FunctionCallingConfigMode is NONE.',
          name: 'adk_dart.models.apigee_llm',
          level: 900,
        );
      }
      return hasTools ? 'none' : null;
    }

    if (mode != FunctionCallingConfigMode.any &&
        mode != FunctionCallingConfigMode.auto &&
        mode != FunctionCallingConfigMode.validated) {
      if (allowedNames.isNotEmpty) {
        developer.log(
          'Ignoring allowed_function_names when FunctionCallingConfigMode is $mode.',
          name: 'adk_dart.models.apigee_llm',
          level: 900,
        );
      }
      return null;
    }

    if (allowedNames.isNotEmpty) {
      final List<String> unknown = allowedNames
          .where((String name) => !declaredToolNames.contains(name))
          .toList(growable: false);
      if (unknown.isNotEmpty) {
        final String unknownList = unknown
            .map((String name) => "'$name'")
            .join(', ');
        throw ArgumentError(
          'allowed_function_names contains undeclared function(s): $unknownList',
        );
      }
    }

    if (!hasTools) {
      if (mode == FunctionCallingConfigMode.any) {
        developer.log(
          'Ignoring FunctionCallingConfigMode.ANY when no function declarations are provided.',
          name: 'adk_dart.models.apigee_llm',
          level: 900,
        );
      }
      return null;
    }

    if (mode == FunctionCallingConfigMode.any) {
      if (allowedNames.isEmpty) {
        return 'required';
      }
      if (allowedNames.length == 1) {
        return <String, Object?>{
          'type': 'function',
          'function': <String, Object?>{'name': allowedNames.first},
        };
      }
      return <String, Object?>{
        'type': 'allowed_tools',
        'allowed_tools': <String, Object?>{
          'mode': 'required',
          'tools': allowedNames
              .map(
                (String name) => <String, Object?>{
                  'type': 'function',
                  'function': <String, Object?>{'name': name},
                },
              )
              .toList(growable: false),
        },
      };
    }

    // mode is AUTO or VALIDATED.
    if (allowedNames.isEmpty) {
      return 'auto';
    }
    return <String, Object?>{
      'type': 'allowed_tools',
      'allowed_tools': <String, Object?>{
        'mode': 'auto',
        'tools': allowedNames
            .map(
              (String name) => <String, Object?>{
                'type': 'function',
                'function': <String, Object?>{'name': name},
              },
            )
            .toList(growable: false),
      },
    };
  }

  /// Parses an Apigee chat-completions response into [LlmResponse].
  static LlmResponse parseChatCompletionsResponse(
    Map<String, Object?> response,
  ) {
    final List<Object?> choices =
        (response['choices'] as List<Object?>?) ?? <Object?>[];
    if (choices.isEmpty) {
      return LlmResponse();
    }
    final Map<String, Object?> first = _asMap(choices.first);
    final Map<String, Object?> message = _asMap(first['message']);
    final String role = message['role'] == 'assistant'
        ? 'model'
        : '${message['role'] ?? 'model'}';

    final List<Part> parts = <Part>[];
    final Object? contentRaw = message['content'];
    if (contentRaw is String && contentRaw.isNotEmpty) {
      parts.add(Part.text(contentRaw));
    }
    final String refusal = '${message['refusal'] ?? ''}'.trim();
    if (refusal.isNotEmpty) {
      final String merged = parts.isEmpty
          ? '$_refusalPrefix$refusal'
          : '${parts.removeLast().text}\n$_refusalPrefix$refusal';
      parts.add(Part.text(merged));
    }

    final String? rawFinishReason = first['finish_reason'] as String?;
    bool incompleteToolArgs = false;
    List<Object?> malformedCalls = <Object?>[];
    Map<String, Object?> effectiveMessage = message;
    if (rawFinishReason == 'length') {
      final List<Object?> toolCalls =
          (message['tool_calls'] as List<Object?>?) ?? <Object?>[];
      final Map<String, Object?> functionCall = _asMap(
        message['function_call'],
      );
      if (toolCalls.isNotEmpty || functionCall.isNotEmpty) {
        final bool allFunctionCalls = toolCalls.every((Object? call) {
          final Map<String, Object?> callMap = _asMap(call);
          final Object? callType = callMap['type'];
          return callType == null || callType == '' || callType == 'function';
        });
        if (allFunctionCalls) {
          final bool invalidToolCallArgs = toolCalls.any((Object? call) {
            final Map<String, Object?> callMap = _asMap(call);
            final Map<String, Object?> function = _asMap(callMap['function']);
            return !_hasValidJsonObjectArgs(function['arguments']);
          });
          final bool invalidFunctionCallArgs =
              functionCall.isNotEmpty &&
              !_hasValidJsonObjectArgs(functionCall['arguments']);
          if (invalidToolCallArgs || invalidFunctionCallArgs) {
            incompleteToolArgs = true;
          }
        }
      }
    } else {
      // Truncation above can corrupt the whole batch; other bad arguments
      // spoil only their own call.
      final (
        Map<String, Object?> filteredMessage,
        List<Object?> foundMalformed,
      ) = _withoutMalformedToolCalls(message);
      effectiveMessage = filteredMessage;
      malformedCalls = foundMalformed;
    }

    if (!incompleteToolArgs) {
      final List<Object?> effectiveToolCalls =
          (effectiveMessage['tool_calls'] as List<Object?>?) ?? <Object?>[];
      final Map<String, Object?> effectiveFunctionCall = _asMap(
        effectiveMessage['function_call'],
      );
      for (final Object? call in effectiveToolCalls) {
        final Map<String, Object?> callMap = _asMap(call);
        final Map<String, Object?> function = _asMap(callMap['function']);
        final List<int>? thoughtSig = _extractExtraThoughtSignature(callMap);
        final Part parsed = _parseFunctionCall(function, id: callMap['id']);
        parts.add(
          thoughtSig == null
              ? parsed
              : parsed.copyWith(thoughtSignature: thoughtSig),
        );
      }
      if (effectiveFunctionCall.isNotEmpty) {
        parts.add(_parseFunctionCall(effectiveFunctionCall));
      }
    }

    final Map<String, Object?> usage = _asMap(response['usage']);
    final Map<String, Object?> completionTokenDetails = _asMap(
      usage['completion_tokens_details'],
    );
    final Object? reasoningTokens = completionTokenDetails['reasoning_tokens'];
    final Map<String, Object?> usageMetadata = <String, Object?>{
      'prompt_token_count': usage['prompt_tokens'] ?? 0,
      'candidates_token_count': usage['completion_tokens'] ?? 0,
      'total_token_count': usage['total_tokens'] ?? 0,
      if (reasoningTokens != null && reasoningTokens != 0)
        'thoughts_token_count': reasoningTokens,
    };

    final LlmResponse llmResponse = LlmResponse(
      modelVersion: response['model'] as String?,
      content: (incompleteToolArgs && parts.isEmpty)
          ? null
          : Content(role: role, parts: parts),
      usageMetadata: usageMetadata,
      logprobsResult: _parseLogprobs(_asMap(first['logprobs'])),
      finishReason: _mapFinishReason(rawFinishReason),
      errorCode: incompleteToolArgs ? 'MAX_TOKENS' : null,
      errorMessage: incompleteToolArgs
          ? 'Tool call arguments were truncated and could not be parsed as '
                'valid JSON. Increase `max_output_tokens` and retry.'
          : null,
      customMetadata: <String, dynamic>{
        'id': response['id'],
        'created': response['created'],
        'system_fingerprint': response['system_fingerprint'],
        'service_tier': response['service_tier'],
      }..removeWhere((Object? key, Object? value) => value == null),
    );
    return reportMalformedFunctionCalls(llmResponse, malformedCalls);
  }

  static List<Map<String, Object?>> _contentToMessages(Content content) {
    final String role = content.role == 'model'
        ? 'assistant'
        : '${content.role}';
    final List<Map<String, Object?>> toolResponses = <Map<String, Object?>>[];
    final List<Map<String, Object?>> toolCalls = <Map<String, Object?>>[];
    final List<Map<String, Object?>> contentParts = <Map<String, Object?>>[];
    final List<String> refusals = <String>[];

    for (final Part part in content.parts) {
      if (part.functionResponse != null) {
        final FunctionResponse fr = part.functionResponse!;
        toolResponses.add(<String, Object?>{
          'role': 'tool',
          'tool_call_id': fr.id,
          'content': jsonEncode(fr.response),
        });
        for (final Part frPart in fr.parts ?? const <Part>[]) {
          if (frPart.inlineData != null) {
            final String encoded = base64Encode(frPart.inlineData!.data);
            contentParts.add(<String, Object?>{
              'type': 'image_url',
              'image_url': <String, Object?>{
                'url': 'data:${frPart.inlineData!.mimeType};base64,$encoded',
              },
            });
          } else if (frPart.fileData != null &&
              frPart.fileData!.fileUri.isNotEmpty) {
            contentParts.add(<String, Object?>{
              'type': 'image_url',
              'image_url': <String, Object?>{'url': frPart.fileData!.fileUri},
            });
          }
        }
        continue;
      }
      if (part.functionCall != null) {
        final Map<String, Object?> toolCall = <String, Object?>{
          'id': part.functionCall!.id ?? 'call_${part.functionCall!.name}',
          'type': 'function',
          'function': <String, Object?>{
            'name': part.functionCall!.name,
            'arguments': jsonEncode(part.functionCall!.args),
          },
        };
        if (part.thoughtSignature != null) {
          toolCall['extra_content'] = <String, Object?>{
            'google': <String, Object?>{
              'thought_signature': base64Encode(part.thoughtSignature!),
            },
          };
        }
        toolCalls.add(toolCall);
        continue;
      }
      if (part.text != null && part.text!.isNotEmpty) {
        final ({String? content, String? refusal}) split = _splitRefusalText(
          part.text!,
        );
        if (split.content case final String text when text.isNotEmpty) {
          contentParts.add(<String, Object?>{'type': 'text', 'text': text});
        }
        if (split.refusal case final String refusalText
            when refusalText.isNotEmpty) {
          refusals.add(refusalText);
        }
        continue;
      }
      if (role != 'assistant') {
        if (part.inlineData != null) {
          final String encoded = base64Encode(part.inlineData!.data);
          contentParts.add(<String, Object?>{
            'type': 'image_url',
            'image_url': <String, Object?>{
              'url': 'data:${part.inlineData!.mimeType};base64,$encoded',
            },
          });
        } else if (part.fileData != null &&
            part.fileData!.fileUri.isNotEmpty) {
          contentParts.add(<String, Object?>{
            'type': 'image_url',
            'image_url': <String, Object?>{'url': part.fileData!.fileUri},
          });
        }
      }
    }

    if (toolResponses.isNotEmpty) {
      if (contentParts.isNotEmpty) {
        final Object followUpContent =
            contentParts.length == 1 && contentParts.first['type'] == 'text'
            ? contentParts.first['text'] as Object
            : contentParts;
        return <Map<String, Object?>>[
          ...toolResponses,
          <String, Object?>{'role': 'user', 'content': followUpContent},
        ];
      }
      return toolResponses;
    }

    final Map<String, Object?> message = <String, Object?>{'role': role};
    if (refusals.isNotEmpty) {
      message['refusal'] = refusals.join('\n');
    }
    if (toolCalls.isNotEmpty) {
      message['tool_calls'] = toolCalls;
      if (contentParts.isEmpty) {
        message['content'] = null;
      }
    }
    if (contentParts.isNotEmpty) {
      if (contentParts.length == 1 && contentParts.first['type'] == 'text') {
        message['content'] = contentParts.first['text'];
      } else {
        message['content'] = contentParts;
      }
    }
    return <Map<String, Object?>>[message];
  }

  static List<Map<String, Object?>> _mapTools(
    GenerateContentConfig config, {
    bool includeOutputSchema = false,
    Set<String> fencedNames = const <String>{},
  }) {
    final List<Map<String, Object?>> tools = <Map<String, Object?>>[];
    final List<ToolDeclaration>? declarations = config.tools;
    if (declarations == null) {
      return tools;
    }
    for (final ToolDeclaration tool in declarations) {
      for (final FunctionDeclaration function in tool.functionDeclarations) {
        final String description = includeOutputSchema
            ? appendResponseSchemaToDescription(
                function.description,
                function,
                maxLength: _maxApigeeToolDescriptionLength,
                fenced: fencedNames.contains(function.name),
              )
            : function.description;
        tools.add(<String, Object?>{
          'type': 'function',
          'function': <String, Object?>{
            'name': function.name,
            'description': description,
            'parameters': function.parameters,
          },
        });
      }
    }
    return tools;
  }

  static Part _parseFunctionCall(Map<String, Object?> function, {Object? id}) {
    final String name = '${function['name'] ?? ''}';
    final String argumentsRaw = '${function['arguments'] ?? '{}'}';
    Map<String, dynamic> arguments = <String, dynamic>{};
    try {
      final Object? decoded = jsonDecode(argumentsRaw);
      if (decoded is Map) {
        arguments = decoded.cast<String, dynamic>();
      }
    } catch (_) {
      arguments = <String, dynamic>{};
    }
    final String? callId = id == null ? null : '$id';
    return Part.fromFunctionCall(name: name, args: arguments, id: callId);
  }

  static String _mapFinishReason(String? reason) {
    if (reason == 'stop' || reason == 'tool_calls') {
      return 'STOP';
    }
    if (reason == 'length') {
      return 'MAX_TOKENS';
    }
    if (reason == 'content_filter') {
      return 'SAFETY';
    }
    return 'FINISH_REASON_UNSPECIFIED';
  }

  static ({String? content, String? refusal}) _splitRefusalText(String text) {
    if (text.startsWith(_refusalPrefix)) {
      return (content: null, refusal: text.substring(_refusalPrefix.length));
    }

    final String separator = '\n$_refusalPrefix';
    final int index = text.indexOf(separator);
    if (index < 0) {
      return (content: text, refusal: null);
    }

    final String content = text.substring(0, index);
    final String refusal = text.substring(index + separator.length);
    return (
      content: content.isEmpty ? null : content,
      refusal: refusal.isEmpty ? null : refusal,
    );
  }
}

bool _isKnownProvider(String value) {
  return value == 'vertex_ai' || value == 'gemini' || value == 'openai';
}

List<int>? _extractExtraThoughtSignature(Map<String, Object?> toolCall) {
  final Map<String, Object?> extra = _asMap(toolCall['extra_content']);
  final Map<String, Object?> google = _asMap(extra['google']);
  final Map<String, Object?> providerFields = _asMap(
    toolCall['provider_specific_fields'],
  );
  final Object? rawSig =
      google['thought_signature'] ?? providerFields['thought_signature'];
  if (rawSig is String && rawSig.isNotEmpty) {
    try {
      return base64Decode(rawSig);
    } catch (_) {
      return utf8.encode(rawSig);
    }
  }
  return null;
}

Map<String, Object?>? _parseLogprobs(Map<String, Object?>? logprobsData) {
  if (logprobsData == null || logprobsData.isEmpty) {
    return null;
  }
  final Object? rawContent = logprobsData['content'];
  if (rawContent is! List || rawContent.isEmpty) {
    return null;
  }
  final List<Map<String, Object?>> chosenCandidates = <Map<String, Object?>>[];
  final List<Map<String, Object?>> topCandidates = <Map<String, Object?>>[];
  for (final Object? itemObj in rawContent) {
    final Map<String, Object?> item = _asMap(itemObj);
    if (item.isEmpty) {
      continue;
    }
    chosenCandidates.add(<String, Object?>{
      if (item['token'] != null) 'token': item['token'],
      if (item['logprob'] != null) 'logProbability': item['logprob'],
    });
    final Object? rawTop = item['top_logprobs'];
    final List<Map<String, Object?>> candidates = <Map<String, Object?>>[];
    if (rawTop is List) {
      for (final Object? topObj in rawTop) {
        final Map<String, Object?> topItem = _asMap(topObj);
        if (topItem.isEmpty) {
          continue;
        }
        candidates.add(<String, Object?>{
          if (topItem['token'] != null) 'token': topItem['token'],
          if (topItem['logprob'] != null) 'logProbability': topItem['logprob'],
        });
      }
    }
    topCandidates.add(<String, Object?>{'candidates': candidates});
  }
  return <String, Object?>{
    'chosenCandidates': chosenCandidates,
    'topCandidates': topCandidates,
  };
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

Map<String, Object?> _decodeChatCompletionsObject(String body) {
  final String normalized = body.trim();
  if (normalized.isEmpty) {
    throw ChatCompletionsHttpException(
      500,
      'Chat completions response body is empty.',
      responseBody: body,
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(normalized);
  } on FormatException {
    throw ChatCompletionsHttpException(
      500,
      'Chat completions response is not valid JSON.',
      responseBody: body,
    );
  }
  if (decoded is! Map) {
    throw ChatCompletionsHttpException(
      500,
      'Chat completions response is not a JSON object.',
      responseBody: body,
    );
  }
  return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
}

String _extractChatCompletionsError(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is Map) {
      final Object? error = decoded['error'];
      if (error is Map) {
        final Object? message = error['message'];
        if (message != null && '$message'.trim().isNotEmpty) {
          return '$message';
        }
      }
      if (error != null && '$error'.trim().isNotEmpty) {
        return '$error';
      }
    }
  } catch (_) {
    // Fall back to the raw body.
  }
  final String trimmed = body.trim();
  return trimmed.isEmpty ? 'Chat completions request failed.' : trimmed;
}

Map<String, Object?>? _decodeSseChunk(String rawData) {
  final String data = rawData.trim();
  if (data.isEmpty || data == '[DONE]') {
    return null;
  }
  try {
    final Object? decoded = jsonDecode(data);
    if (decoded is Map) {
      return decoded.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
    }
  } catch (_) {
    // Java parity: malformed streaming chunks are ignored.
  }
  return null;
}

_SseField? _parseSseField(String line) {
  final int separatorIndex = line.indexOf(':');
  if (separatorIndex < 0) {
    return _SseField(name: line, value: '');
  }
  final String name = line.substring(0, separatorIndex);
  if (name.isEmpty) {
    return null;
  }
  String value = line.substring(separatorIndex + 1);
  if (value.startsWith(' ')) {
    value = value.substring(1);
  }
  return _SseField(name: name, value: value);
}

class _SseField {
  _SseField({required this.name, required this.value});

  final String name;
  final String value;
}

String _stripUtf8Bom(String value) {
  if (value.startsWith('\ufeff')) {
    return value.substring(1);
  }
  return value;
}

int? _readIndex(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  return int.tryParse('${value ?? ''}');
}

bool _isMalformedArguments(Object? arguments) {
  if (arguments is! String || arguments.isEmpty) {
    return false;
  }
  try {
    return jsonDecode(arguments) is! Map;
  } catch (_) {
    return true;
  }
}

(Map<String, Object?>, List<Object?>) _withoutMalformedToolCalls(
  Map<String, Object?> message,
) {
  final List<Object?> toolCalls = <Object?>[
    ...?((message['tool_calls'] as List<Object?>?)),
  ];
  final Object? legacyFunctionCall = message['function_call'];
  if (legacyFunctionCall is Map && legacyFunctionCall.isNotEmpty) {
    toolCalls.add(<String, Object?>{
      'type': 'function',
      'function': legacyFunctionCall,
    });
  }
  final List<Object?> kept = <Object?>[];
  final List<Object?> names = <Object?>[];
  for (final Object? toolCall in toolCalls) {
    final Map<String, Object?> callMap = _asMap(toolCall);
    final Map<String, Object?> function = _asMap(callMap['function']);
    final Object? callType = callMap['type'];
    // An unsupported call type stays on its existing error path.
    if ((callType == null || callType == 'function') &&
        _isMalformedArguments(function['arguments'])) {
      names.add(function['name']);
    } else {
      kept.add(toolCall);
    }
  }
  if (names.isEmpty) {
    return (message, names);
  }
  return (<String, Object?>{
    ...message,
    'tool_calls': kept,
    'function_call': null,
  }, names);
}

bool _hasValidJsonObjectArgs(Object? rawArgs) {
  if (rawArgs is! String || rawArgs.trim().isEmpty) {
    return false;
  }
  try {
    final Object? parsed = jsonDecode(rawArgs);
    return parsed is Map;
  } catch (_) {
    return false;
  }
}

Map<String, Object?>? _mapUsage(Map<String, Object?>? usage) {
  if (usage == null || usage.isEmpty) {
    return null;
  }
  final Map<String, Object?> completionTokenDetails = _asMap(
    usage['completion_tokens_details'],
  );
  final Object? reasoningTokens = completionTokenDetails['reasoning_tokens'];
  return <String, Object?>{
    'prompt_token_count': usage['prompt_tokens'] ?? 0,
    'candidates_token_count': usage['completion_tokens'] ?? 0,
    'total_token_count': usage['total_tokens'] ?? 0,
    if (reasoningTokens != null && reasoningTokens != 0)
      'thoughts_token_count': reasoningTokens,
  };
}

Map<String, String> get _safeEnvironment {
  try {
    return readSystemEnvironment();
  } catch (_) {
    return <String, String>{};
  }
}
