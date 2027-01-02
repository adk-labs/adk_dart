/// Anthropic Claude model adapter integration.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:http/http.dart' as http;

import '../agents/context_cache_config.dart';
import '../features/_feature_registry.dart';
import '../tools/base_tool.dart';
import '../types/content.dart';
import '../utils/google_client_headers.dart';
import '../utils/schema_utils.dart';
import '../utils/streaming_utils.dart';
import '../utils/system_environment/system_environment.dart';
import '../version.dart';
import 'base_llm.dart';
import 'llm_request.dart';
import 'llm_response.dart';

const String _anthropicApiKeyEnv = 'ANTHROPIC_API_KEY';
const String _anthropicBaseUrlEnv = 'ANTHROPIC_BASE_URL';
const String _anthropicVersionEnv = 'ANTHROPIC_VERSION';
const String _defaultAnthropicBaseUrl = 'https://api.anthropic.com/v1';
const String _defaultAnthropicVersion = '2023-06-01';
const String _samplingRemovedApiVersion = '2026-10-21';
final RegExp _apiVersionDateRe = RegExp(r'^\d{4}-\d{2}-\d{2}$');
const String _outputSchemaToolName = 'structured_output';
const String _outputSchemaToolDescription =
    'Provide your final answer. Call this tool exactly once, with your whole '
    'answer in the structure its input describes.';
const String _outputSchemaValueKey = 'response';
const int _maxFileDataSize = 21 * 1024 * 1024;
const Set<String> _supportedImageMimeTypes = <String>{
  'image/jpeg',
  'image/png',
  'image/gif',
  'image/webp',
};
const String _pdfMimeType = 'application/pdf';
const String _continueOutputMessage =
    'Continue processing previous requests as instructed. Exit or provide a '
    'summary if no more outputs are needed.';
const String _emptyMessagesFallback =
    'Handle the requests as specified in the System Instruction.';
const Set<String> _validAnthropicEfforts = <String>{
  'low',
  'medium',
  'high',
  'xhigh',
  'max',
};
const Set<String> _truncatingStopReasons = <String>{
  'max_tokens',
  'model_context_window_exceeded',
};

/// Metadata and raw bytes downloaded from a `gs://` object for Claude.
class AnthropicGcsObject {
  /// Creates a downloaded GCS object record.
  const AnthropicGcsObject({
    required this.bytes,
    this.contentType,
    int? size,
  }) : size = size ?? bytes.length;

  /// Raw object bytes.
  final List<int> bytes;

  /// Optional MIME type from object metadata.
  final String? contentType;

  /// Object size in bytes.
  final int size;
}

/// Callback that downloads a GCS object for `gs://bucket/blob` URIs.
typedef AnthropicGcsDownloader =
    AnthropicGcsObject Function(String bucketName, String blobName);

/// Optional process-wide GCS downloader override used by static helpers/tests.
AnthropicGcsDownloader? anthropicGcsDownloaderForTest;

/// Callback to intercept warnings emitted by [AnthropicLlm] (for testing).
typedef AnthropicWarningHandler = void Function(String message);

/// Optional process-wide warning handler override used by tests.
AnthropicWarningHandler? anthropicWarningHandlerForTest;

/// Optional Anthropic SDK major version override used by tests.
int? anthropicSdkMajorVersionForTest;

void _emitAnthropicWarning(String message) {
  anthropicWarningHandlerForTest?.call(message);
  developer.log(
    message,
    name: 'adk_dart.models.anthropic_llm',
    level: 900,
  );
}

String? _extractAnthropicVersionHeader(Map<String, String>? headers) {
  if (headers == null || headers.isEmpty) {
    return null;
  }
  bool found = false;
  String? apiVersion;
  for (final MapEntry<String, String> entry in headers.entries) {
    if (entry.key.toLowerCase() == 'anthropic-version') {
      found = true;
      apiVersion = entry.value.trim();
    }
  }
  return found ? apiVersion : null;
}

(String, String) _parseGcsUri(String fileUri) {
  final Uri? parsed = Uri.tryParse(fileUri);
  if (parsed == null || parsed.scheme.toLowerCase() != 'gs') {
    throw ArgumentError(
      'Unsupported file URI for Claude: $fileUri. Only gs:// URIs are supported.',
    );
  }
  final String bucket = parsed.host;
  final String rawPath = parsed.path.startsWith('/')
      ? parsed.path.substring(1)
      : parsed.path;
  final String blobName = Uri.decodeComponent(rawPath);
  if (bucket.isEmpty || blobName.isEmpty) {
    throw ArgumentError(
      'Invalid GCS URI (missing bucket or object path): $fileUri',
    );
  }
  return (bucket, blobName);
}

String? _guessMimeTypeFromPath(String path) {
  final int dot = path.lastIndexOf('.');
  if (dot < 0 || dot == path.length - 1) {
    return null;
  }
  switch (path.substring(dot + 1).toLowerCase()) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'pdf':
      return 'application/pdf';
    case 'txt':
      return 'text/plain';
    case 'csv':
      return 'text/csv';
    case 'html':
    case 'htm':
      return 'text/html';
    case 'json':
      return 'application/json';
    case 'mp3':
      return 'audio/mpeg';
    case 'wav':
      return 'audio/wav';
    case 'mp4':
      return 'video/mp4';
    default:
      return null;
  }
}

String _baseMediaType(String mimeType) {
  return mimeType.split(';').first.trim().toLowerCase();
}

String _normalizeImageMediaType(String mimeType) {
  final String normalized = _baseMediaType(mimeType);
  if (!_supportedImageMimeTypes.contains(normalized)) {
    throw ArgumentError('Unsupported Anthropic image MIME type: $mimeType');
  }
  return normalized;
}

String _resolveFileDataMimeType(
  String? partMimeType,
  String? blobContentType,
  String blobName,
) {
  for (final String? candidate in <String?>[partMimeType, blobContentType]) {
    if (candidate != null && candidate.trim().isNotEmpty) {
      final String normalized = _baseMediaType(candidate);
      if (normalized.isNotEmpty) {
        return normalized;
      }
    }
  }
  final String? guessed = _guessMimeTypeFromPath(blobName);
  if (guessed != null && guessed.isNotEmpty) {
    return guessed.toLowerCase();
  }
  throw ArgumentError(
    'Cannot determine MIME type for $blobName; set FileData.mime_type or the '
    'GCS object content_type.',
  );
}

(String, String) _fileDataToSource(
  FileData fileData, {
  Map<String, (String, String)>? downloads,
  AnthropicGcsDownloader? gcsDownloader,
}) {
  final String fileUri = fileData.fileUri;
  if (fileUri.isEmpty) {
    throw ArgumentError('FileData.file_uri is required.');
  }
  final (String bucketName, String blobName) = _parseGcsUri(fileUri);
  final String normalizedPartMime = _baseMediaType(fileData.mimeType ?? '');
  final String cacheKey = '$fileUri|$normalizedPartMime';
  if (downloads != null && downloads.containsKey(cacheKey)) {
    return downloads[cacheKey]!;
  }

  final AnthropicGcsDownloader? downloader =
      gcsDownloader ?? anthropicGcsDownloaderForTest;
  if (downloader == null) {
    throw StateError(
      'No GCS downloader configured for AnthropicLlm to fetch $fileUri.',
    );
  }
  final AnthropicGcsObject blob = downloader(bucketName, blobName);
  if (blob.size > _maxFileDataSize) {
    throw ArgumentError(
      'GCS object $fileUri is ${blob.size} bytes, which exceeds the '
      '$_maxFileDataSize-byte inline limit for Claude.',
    );
  }

  final String mimeType = _resolveFileDataMimeType(
    fileData.mimeType,
    blob.contentType,
    blobName,
  );
  if (!_supportedImageMimeTypes.contains(mimeType) &&
      mimeType != _pdfMimeType) {
    throw ArgumentError(
      "Unsupported MIME type '$mimeType' for $fileUri; Claude only supports "
      'PDFs and JPEG, PNG, GIF, or WebP images.',
    );
  }

  final List<int> rawBytes = blob.bytes;
  if (rawBytes.length > _maxFileDataSize) {
    throw ArgumentError(
      'GCS object $fileUri is ${rawBytes.length} bytes, which exceeds the '
      '$_maxFileDataSize-byte inline limit for Claude.',
    );
  }

  final (String, String) result = (mimeType, base64Encode(rawBytes));
  if (downloads != null) {
    downloads[cacheKey] = result;
  }
  return result;
}

Map<String, Object?> _fileDataToBlock(
  FileData fileData, {
  Map<String, (String, String)>? downloads,
  AnthropicGcsDownloader? gcsDownloader,
}) {
  final (String mimeType, String data) = _fileDataToSource(
    fileData,
    downloads: downloads,
    gcsDownloader: gcsDownloader,
  );
  if (mimeType == _pdfMimeType) {
    return <String, Object?>{
      'type': 'document',
      'source': <String, Object?>{
        'type': 'base64',
        'media_type': _pdfMimeType,
        'data': data,
      },
    };
  }
  return <String, Object?>{
    'type': 'image',
    'source': <String, Object?>{
      'type': 'base64',
      'media_type': mimeType,
      'data': data,
    },
  };
}

void _ensureMessagesEndWithUser(
  List<Map<String, Object?>> messages, {
  Set<int> transientIndices = const <int>{},
}) {
  Map<String, Object?>? lastNonTransient;
  for (int index = messages.length - 1; index >= 0; index -= 1) {
    if (!transientIndices.contains(index)) {
      lastNonTransient = messages[index];
      break;
    }
  }
  if (lastNonTransient != null &&
      lastNonTransient['role'] == 'user' &&
      messages.last['role'] == 'user') {
    return;
  }
  final String text = lastNonTransient != null
      ? _continueOutputMessage
      : _emptyMessagesFallback;
  messages.add(<String, Object?>{
    'role': 'user',
    'content': <Map<String, Object?>>[
      <String, Object?>{'type': 'text', 'text': text},
    ],
  });
}

LlmResponse _truncatedToolUseResponse({
  required String stopReason,
  required String toolName,
  required Map<String, Object?> usageMetadata,
  required int? cacheCreationTokenCount,
  required String? modelVersion,
}) {
  return LlmResponse(
    content: null,
    errorCode: 'MAX_TOKENS',
    errorMessage:
        "Anthropic stopped with $stopReason while generating arguments for tool "
        "'$toolName'; the truncated tool call was not executed. Increase "
        'max_tokens on AnthropicLlm or GenerateContentConfig.max_output_tokens.',
    finishReason: 'MAX_TOKENS',
    usageMetadata: usageMetadata,
    cacheCreationTokenCount: cacheCreationTokenCount,
    modelVersion: modelVersion,
  );
}

(String?, String?) _emptyResponseError({
  required String? stopReason,
  required String? finishReason,
  required List<Part> parts,
}) {
  final bool hasContent = parts.any(
    (Part part) =>
        !part.thought &&
        ((part.text != null && part.text!.isNotEmpty) ||
            part.functionCall != null),
  );
  if (hasContent || finishReason == null || finishReason == 'STOP') {
    return (null, null);
  }
  final String stopReasonRepr = stopReason == null ? 'None' : "'$stopReason'";
  return (
    finishReason,
    'Claude stopped with $finishReason ($stopReasonRepr) and no content.',
  );
}

Map<String, Object?> _buildToolChoice(
  GenerateContentConfig? config, {
  bool forcedToolUseBlocked = false,
}) {
  final FunctionCallingConfig? functionCallingConfig =
      config?.toolConfig?.functionCallingConfig;
  if (functionCallingConfig == null) {
    return <String, Object?>{'type': 'auto'};
  }
  final FunctionCallingConfigMode mode = functionCallingConfig.mode;
  final List<String> allowed = functionCallingConfig.allowedFunctionNames;
  switch (mode) {
    case FunctionCallingConfigMode.none:
      return <String, Object?>{'type': 'none'};
    case FunctionCallingConfigMode.any:
      if (forcedToolUseBlocked) {
        developer.log(
          'Anthropic does not support forced tool use when thinking is enabled; falling back to tool_choice auto.',
          name: 'adk_dart.models.anthropic_llm',
        );
        return <String, Object?>{'type': 'auto'};
      }
      if (allowed.length == 1) {
        return <String, Object?>{'type': 'tool', 'name': allowed.first};
      }
      return <String, Object?>{'type': 'any'};
    case FunctionCallingConfigMode.auto:
    case FunctionCallingConfigMode.validated:
    case FunctionCallingConfigMode.modeUnspecified:
      if (allowed.isNotEmpty) {
        throw ArgumentError(
          'allowed_function_names is only supported when function_calling_config.mode is ANY.',
        );
      }
      return <String, Object?>{'type': 'auto'};
  }
}

/// Specialized generation configuration for Anthropic Claude models.
class AnthropicGenerateContentConfig extends GenerateContentConfig {
  /// Creates an Anthropic generation configuration.
  AnthropicGenerateContentConfig({
    this.effort,
    super.tools,
    super.systemInstruction,
    super.temperature,
    super.topP,
    super.topK,
    super.maxOutputTokens,
    super.stopSequences,
    super.frequencyPenalty,
    super.presencePenalty,
    super.seed,
    super.candidateCount,
    super.responseLogprobs,
    super.logprobs,
    super.thinkingConfig,
    super.responseSchema,
    super.responseJsonSchema,
    super.responseMimeType,
    super.toolConfig,
    super.automaticFunctionCalling,
    super.cachedContent,
    super.httpOptions,
    super.labels,
  }) {
    if (effort != null && !_validAnthropicEfforts.contains(effort)) {
      throw ArgumentError.value(
        effort,
        'effort',
        'Must be one of ${_validAnthropicEfforts.join(", ")}.',
      );
    }
    if (_thinkingLevelValue(thinkingConfig) != null) {
      throw ArgumentError(
        'thinking_level is not supported in AnthropicGenerateContentConfig. '
        'Use the `effort` field directly to configure reasoning effort.',
      );
    }
  }

  /// Reasoning effort level for adaptive extended thinking (`low`, `medium`,
  /// `high`, `xhigh`, `max`).
  String? effort;

  @override
  AnthropicGenerateContentConfig copyWith({
    Object? effort = _configSentinel,
    Object? tools = _configSentinel,
    Object? systemInstruction = _configSentinel,
    Object? temperature = _configSentinel,
    Object? topP = _configSentinel,
    Object? topK = _configSentinel,
    Object? maxOutputTokens = _configSentinel,
    List<String>? stopSequences,
    Object? frequencyPenalty = _configSentinel,
    Object? presencePenalty = _configSentinel,
    Object? seed = _configSentinel,
    Object? candidateCount = _configSentinel,
    Object? responseLogprobs = _configSentinel,
    Object? logprobs = _configSentinel,
    Object? thinkingConfig = _configSentinel,
    Object? responseSchema = _configSentinel,
    Object? responseJsonSchema = _configSentinel,
    Object? responseMimeType = _configSentinel,
    Object? responseModalities = _configSentinel,
    Object? speechConfig = _configSentinel,
    Object? toolConfig = _configSentinel,
    Object? automaticFunctionCalling = _configSentinel,
    Object? cachedContent = _configSentinel,
    Object? httpOptions = _configSentinel,
    Map<String, String>? labels,
  }) {
    final GenerateContentConfig base = super.copyWith(
      tools: identical(tools, _configSentinel) ? this.tools : tools,
      systemInstruction: identical(systemInstruction, _configSentinel)
          ? this.systemInstruction
          : systemInstruction,
      temperature: identical(temperature, _configSentinel)
          ? this.temperature
          : temperature,
      topP: identical(topP, _configSentinel) ? this.topP : topP,
      topK: identical(topK, _configSentinel) ? this.topK : topK,
      maxOutputTokens: identical(maxOutputTokens, _configSentinel)
          ? this.maxOutputTokens
          : maxOutputTokens,
      stopSequences: stopSequences,
      frequencyPenalty: identical(frequencyPenalty, _configSentinel)
          ? this.frequencyPenalty
          : frequencyPenalty,
      presencePenalty: identical(presencePenalty, _configSentinel)
          ? this.presencePenalty
          : presencePenalty,
      seed: identical(seed, _configSentinel) ? this.seed : seed,
      candidateCount: identical(candidateCount, _configSentinel)
          ? this.candidateCount
          : candidateCount,
      responseLogprobs: identical(responseLogprobs, _configSentinel)
          ? this.responseLogprobs
          : responseLogprobs,
      logprobs: identical(logprobs, _configSentinel) ? this.logprobs : logprobs,
      thinkingConfig: identical(thinkingConfig, _configSentinel)
          ? this.thinkingConfig
          : thinkingConfig,
      responseSchema: identical(responseSchema, _configSentinel)
          ? this.responseSchema
          : responseSchema,
      responseJsonSchema: identical(responseJsonSchema, _configSentinel)
          ? this.responseJsonSchema
          : responseJsonSchema,
      responseMimeType: identical(responseMimeType, _configSentinel)
          ? this.responseMimeType
          : responseMimeType,
      responseModalities: identical(responseModalities, _configSentinel)
          ? this.responseModalities
          : responseModalities,
      speechConfig: identical(speechConfig, _configSentinel)
          ? this.speechConfig
          : speechConfig,
      toolConfig: identical(toolConfig, _configSentinel)
          ? this.toolConfig
          : toolConfig,
      automaticFunctionCalling:
          identical(automaticFunctionCalling, _configSentinel)
          ? this.automaticFunctionCalling
          : automaticFunctionCalling,
      cachedContent: identical(cachedContent, _configSentinel)
          ? this.cachedContent
          : cachedContent,
      httpOptions: identical(httpOptions, _configSentinel)
          ? this.httpOptions
          : httpOptions,
      labels: labels,
    );
    return AnthropicGenerateContentConfig(
      effort: identical(effort, _configSentinel)
          ? this.effort
          : effort as String?,
      tools: base.tools,
      systemInstruction: base.systemInstruction,
      temperature: base.temperature,
      topP: base.topP,
      topK: base.topK,
      maxOutputTokens: base.maxOutputTokens,
      stopSequences: base.stopSequences,
      frequencyPenalty: base.frequencyPenalty,
      presencePenalty: base.presencePenalty,
      seed: base.seed,
      candidateCount: base.candidateCount,
      responseLogprobs: base.responseLogprobs,
      logprobs: base.logprobs,
      thinkingConfig: base.thinkingConfig,
      responseSchema: base.responseSchema,
      responseJsonSchema: base.responseJsonSchema,
      responseMimeType: base.responseMimeType,
      toolConfig: base.toolConfig,
      automaticFunctionCalling: base.automaticFunctionCalling,
      cachedContent: base.cachedContent,
      httpOptions: base.httpOptions,
      labels: base.labels,
    );
  }
}

const Object _configSentinel = Object();

class _OutputSchemaTool {
  const _OutputSchemaTool({required this.param, required this.nestsValue});

  final Map<String, Object?> param;
  final bool nestsValue;

  factory _OutputSchemaTool.forSchema(Object responseSchema) {
    Map<String, Object?> inputSchema = _schemaToMap(responseSchema);
    _updateTypeStrings(inputSchema);

    final bool nestsValue = inputSchema['type'] != 'object';
    if (nestsValue) {
      final Object? defs = inputSchema.remove(r'$defs');
      inputSchema = <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{_outputSchemaValueKey: inputSchema},
        'required': <String>[_outputSchemaValueKey],
        r'$defs': ?defs,
      };
    }

    return _OutputSchemaTool(
      param: <String, Object?>{
        'name': _outputSchemaToolName,
        'description': _outputSchemaToolDescription,
        'input_schema': inputSchema,
      },
      nestsValue: nestsValue,
    );
  }

  Map<String, Object?> choice({required bool thinkingEnabled}) {
    if (thinkingEnabled) {
      return <String, Object?>{
        'type': 'auto',
        'disable_parallel_tool_use': true,
      };
    }
    return <String, Object?>{
      'type': 'tool',
      'name': _outputSchemaToolName,
      'disable_parallel_tool_use': true,
    };
  }

  String toText(Map<String, dynamic> args) {
    final Object? value = nestsValue ? args[_outputSchemaValueKey] : args;
    return jsonEncode(value);
  }

  LlmResponse unwrap(LlmResponse response) {
    final Content? content = response.content;
    if (content == null || content.parts.isEmpty) {
      return response;
    }
    FunctionCall? call;
    for (final Part part in content.parts) {
      if (part.functionCall != null &&
          part.functionCall!.name == _outputSchemaToolName) {
        call = part.functionCall;
        break;
      }
    }
    if (call == null) {
      return response;
    }
    final List<Part> parts = <Part>[
      for (final Part part in content.parts)
        if (part.thought) part,
      Part.text(toText(call.args)),
    ];
    content.parts = parts;
    return response;
  }
}

Map<String, Object?> _schemaToMap(Object schema) {
  if (schema is Map) {
    return _deepCopyJsonMap(schema.cast<String, Object?>());
  }
  try {
    final dynamic dynamicSchema = schema;
    final Object? json = dynamicSchema.toJson();
    if (json is Map) {
      return _deepCopyJsonMap(json.cast<String, Object?>());
    }
  } catch (_) {
    // Fall through.
  }
  return <String, Object?>{'type': 'object', 'properties': <String, Object?>{}};
}

/// Callback that invokes Anthropic message APIs and returns raw responses.
typedef AnthropicApiInvoker =
    Future<List<Map<String, Object?>>> Function({
      required Map<String, Object?> request,
      required bool stream,
    });

/// Callback that streams raw Anthropic SSE event payloads.
typedef AnthropicStreamInvoker =
    Stream<Map<String, Object?>> Function({
      required Map<String, Object?> request,
    });

/// Hook for overriding Anthropic generation behavior.
typedef AnthropicGenerateHook =
    Stream<LlmResponse> Function(LlmRequest request, bool stream);

/// Transport abstraction for Anthropic Messages API calls.
abstract class AnthropicRestTransport {
  /// Executes a non-streaming messages request.
  Future<Map<String, Object?>> createMessage({
    required Map<String, Object?> request,
    required String apiKey,
    required String baseUrl,
    required String apiVersion,
    required Map<String, String> headers,
    Duration? timeout,
  });

  /// Executes a streaming messages request.
  Stream<Map<String, Object?>> streamMessage({
    required Map<String, Object?> request,
    required String apiKey,
    required String baseUrl,
    required String apiVersion,
    required Map<String, String> headers,
    Duration? timeout,
  });
}

/// Anthropic API exception with HTTP and body context.
class AnthropicApiException implements Exception {
  /// Creates an Anthropic API exception.
  AnthropicApiException(this.statusCode, this.message, {this.responseBody});

  /// HTTP status code.
  final int statusCode;

  /// Human-readable error message.
  final String message;

  /// Raw response body if available.
  final String? responseBody;

  @override
  String toString() {
    return 'AnthropicApiException($statusCode): $message';
  }
}

/// Default HTTP-backed transport for the Anthropic Messages API.
class AnthropicRestHttpTransport implements AnthropicRestTransport {
  /// Creates an HTTP transport.
  AnthropicRestHttpTransport({http.Client? httpClient})
    : _httpClient = httpClient ?? http.Client(),
      _ownsHttpClient = httpClient == null;

  final http.Client _httpClient;
  final bool _ownsHttpClient;

  @override
  Future<Map<String, Object?>> createMessage({
    required Map<String, Object?> request,
    required String apiKey,
    required String baseUrl,
    required String apiVersion,
    required Map<String, String> headers,
    Duration? timeout,
  }) async {
    final Uri uri = Uri.parse(_messagesEndpoint(baseUrl));
    Future<http.Response> sendFuture = _httpClient.post(
      uri,
      headers: _buildHeaders(
        apiKey: apiKey,
        apiVersion: apiVersion,
        headers: headers,
      ),
      body: jsonEncode(request),
    );
    if (timeout != null) {
      sendFuture = sendFuture.timeout(timeout);
    }
    final http.Response response = await sendFuture;
    if (response.statusCode >= 400) {
      throw AnthropicApiException(
        response.statusCode,
        _extractErrorMessage(response.body),
        responseBody: response.body,
      );
    }
    return _decodeJsonObject(response.body);
  }

  @override
  Stream<Map<String, Object?>> streamMessage({
    required Map<String, Object?> request,
    required String apiKey,
    required String baseUrl,
    required String apiVersion,
    required Map<String, String> headers,
    Duration? timeout,
  }) async* {
    final http.Request httpRequest =
        http.Request('POST', Uri.parse(_messagesEndpoint(baseUrl)))
          ..headers.addAll(
            _buildHeaders(
              apiKey: apiKey,
              apiVersion: apiVersion,
              headers: headers,
            ),
          )
          ..body = jsonEncode(request);

    Future<http.StreamedResponse> sendFuture = _httpClient.send(httpRequest);
    if (timeout != null) {
      sendFuture = sendFuture.timeout(timeout);
    }
    final http.StreamedResponse response = await sendFuture;
    if (response.statusCode >= 400) {
      Future<String> bodyFuture = _readStreamedBody(response);
      if (timeout != null) {
        bodyFuture = bodyFuture.timeout(timeout);
      }
      final String body = await bodyFuture;
      throw AnthropicApiException(
        response.statusCode,
        _extractErrorMessage(body),
        responseBody: body,
      );
    }

    final StringBuffer dataBuffer = StringBuffer();
    bool sawRecognizedSseField = false;
    bool sawUnexpectedContent = false;
    bool emittedChunks = false;
    bool isFirstLine = true;
    final StringBuffer unexpectedPreview = StringBuffer();
    Stream<String> lines = response.stream
        .transform(utf8.decoder)
        .transform(const LineSplitter());
    if (timeout != null) {
      lines = lines.timeout(timeout);
    }

    await for (final String rawLine in lines) {
      String line = rawLine;
      if (isFirstLine) {
        line = _stripUtf8Bom(line);
        isFirstLine = false;
      }

      if (line.isEmpty) {
        final Map<String, Object?>? parsed = _decodeSseData(
          dataBuffer.toString(),
        );
        dataBuffer.clear();
        if (parsed != null) {
          emittedChunks = true;
          yield parsed;
        }
        continue;
      }

      if (line.startsWith(':')) {
        continue;
      }

      final _SseField? field = _parseSseField(line);
      if (field == null) {
        sawUnexpectedContent = true;
        _appendSseUnexpectedLine(unexpectedPreview, line);
        continue;
      }

      switch (field.name) {
        case 'event':
        case 'id':
        case 'retry':
          sawRecognizedSseField = true;
          break;
        case 'data':
          sawRecognizedSseField = true;
          dataBuffer.writeln(field.value);
          break;
        default:
          sawUnexpectedContent = true;
          _appendSseUnexpectedLine(unexpectedPreview, line);
          break;
      }
    }

    final Map<String, Object?>? parsed = _decodeSseData(dataBuffer.toString());
    if (parsed != null) {
      emittedChunks = true;
      yield parsed;
    }

    if (!emittedChunks && sawUnexpectedContent && !sawRecognizedSseField) {
      throw AnthropicApiException(
        500,
        'Anthropic SSE response is not a valid event stream.',
        responseBody: unexpectedPreview.toString().trimRight(),
      );
    }
  }

  Future<String> _readStreamedBody(http.StreamedResponse response) async {
    final List<int> bytes = await response.stream.toBytes();
    return utf8.decode(bytes, allowMalformed: true);
  }

  Map<String, String> _buildHeaders({
    required String apiKey,
    required String apiVersion,
    required Map<String, String> headers,
  }) {
    final Map<String, String> merged = <String, String>{
      'content-type': 'application/json',
      'accept': 'application/json, text/event-stream',
      'anthropic-version': apiVersion,
      'x-api-key': apiKey,
      'user-agent': 'adk-dart/$adkVersion',
    };
    for (final MapEntry<String, String> entry in headers.entries) {
      final String lowerKey = entry.key.toLowerCase();
      merged.removeWhere(
        (String existingKey, String _) =>
            existingKey.toLowerCase() == lowerKey,
      );
      merged[entry.key] = entry.value;
    }
    return merged;
  }

  String _messagesEndpoint(String baseUrl) {
    final String normalized = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    return '$normalized/messages';
  }

  /// Closes the owned HTTP client.
  void close() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }
}

class _AnthropicToolUseAccumulator {
  _AnthropicToolUseAccumulator({required this.id, required this.name});

  final String id;
  final String name;
  String argsJson = '';
  JsonPathTracker? tracker;
}

class _AnthropicThinkingAccumulator {
  _AnthropicThinkingAccumulator({String? text, String? signature})
    : text = StringBuffer(text ?? ''),
      signature = StringBuffer(signature ?? '');

  final StringBuffer text;
  final StringBuffer signature;
}

class _AnthropicRedactedThinkingAccumulator {
  _AnthropicRedactedThinkingAccumulator({this.data});

  String? data;
}

class _ToolUseIdSanitizer {
  final Map<String, String> _mapping = <String, String>{};
  final Map<String, List<String>> _unpairedCallsByName =
      <String, List<String>>{};
  final List<String> _unpairedCallsList = <String>[];
  int _nextFallback = 0;

  static final RegExp _validToolUseId = RegExp(r'^[a-zA-Z0-9_-]+$');

  String _newFallbackId() {
    final String assignedId = 'toolu_fallback_$_nextFallback';
    _nextFallback += 1;
    return assignedId;
  }

  void _withdraw(String assignedId) {
    _unpairedCallsList.remove(assignedId);
    for (final List<String> ids in _unpairedCallsByName.values) {
      ids.remove(assignedId);
    }
  }

  String sanitize(
    String? toolId, {
    String? toolName,
    bool isCall = false,
  }) {
    if (toolId != null &&
        toolId.isNotEmpty &&
        _validToolUseId.hasMatch(toolId)) {
      return toolId;
    }
    if (toolId != null && toolId.isNotEmpty && _mapping.containsKey(toolId)) {
      final String assignedId = _mapping[toolId]!;
      if (!isCall) {
        _withdraw(assignedId);
      }
      return assignedId;
    }

    if (isCall) {
      final String assignedId = _newFallbackId();
      if (toolId != null && toolId.isNotEmpty) {
        _mapping[toolId] = assignedId;
      }
      // Keep invalid-ID calls pending so an ID-less tool result can pair with
      // them if no ID-less call is waiting.
      if (toolName != null && toolName.isNotEmpty) {
        _unpairedCallsByName
            .putIfAbsent(toolName, () => <String>[])
            .add(assignedId);
      }
      _unpairedCallsList.add(assignedId);
      return assignedId;
    }

    if (toolId != null && toolId.isNotEmpty) {
      final String assignedId = _newFallbackId();
      _mapping[toolId] = assignedId;
      return assignedId;
    }

    final List<String>? namedPending =
        toolName != null && toolName.isNotEmpty
        ? _unpairedCallsByName[toolName]
        : null;
    final List<String> pending =
        namedPending != null && namedPending.isNotEmpty
        ? namedPending
        : _unpairedCallsList;
    if (pending.isNotEmpty) {
      final Set<String> mappedIds = _mapping.values.toSet();
      final String assignedId = pending.firstWhere(
        (String id) => !mappedIds.contains(id),
        orElse: () => pending.first,
      );
      _withdraw(assignedId);
      return assignedId;
    }
    return _newFallbackId();
  }
}

/// Anthropic Claude adapter for ADK model requests.
///
/// ```dart
/// final model = AnthropicLlm(
///   model: 'claude-3-5-sonnet-20241022',
///   maxTokens: 4096,
/// );
/// final agent = LlmAgent(
///   name: 'claude_assistant',
///   model: model,
///   instruction: 'Answer concisely.',
/// );
/// ```
class AnthropicLlm extends BaseLlm {
  /// Creates an Anthropic adapter for [model].
  AnthropicLlm({
    super.model = 'claude-sonnet-4-20250514',
    this.maxTokens = 8192,
    this.apiInvoker,
    this.streamInvoker,
    this.environment,
    this.baseUrl,
    this.apiVersion,
    this.defaultHeaders,
    this.isVertex = false,
    this.sdkMajorVersion,
    this.gcsDownloader,
    this._restTransport,
    this._generateHook,
  });

  /// Max tokens requested for each Anthropic completion.
  final int maxTokens;

  /// Optional API invoker used for integration tests and custom transports.
  final AnthropicApiInvoker? apiInvoker;

  /// Optional stream invoker for custom SSE event streams.
  final AnthropicStreamInvoker? streamInvoker;

  /// Optional environment variable map used to resolve API keys and endpoints.
  final Map<String, String>? environment;

  /// Optional base URL override for the Anthropic Messages API.
  final String? baseUrl;

  /// Optional `anthropic-version` header override.
  final String? apiVersion;

  /// Optional default HTTP headers applied to outbound Anthropic requests.
  final Map<String, String>? defaultHeaders;

  /// Whether this adapter targets Vertex AI (which ignores HTTP version headers).
  final bool isVertex;

  /// Optional Anthropic SDK major version override.
  final int? sdkMajorVersion;

  /// Optional downloader for `gs://` file URIs.
  final AnthropicGcsDownloader? gcsDownloader;
  final AnthropicGenerateHook? _generateHook;
  final AnthropicRestTransport? _restTransport;

  late final AnthropicRestTransport _defaultRestTransport =
      AnthropicRestHttpTransport();

  AnthropicRestTransport get _resolvedRestTransport =>
      _restTransport ?? _defaultRestTransport;

  /// Regex patterns supported by this adapter.
  static List<RegExp> supportedModels() {
    return <RegExp>[RegExp(r'claude-.*')];
  }

  /// Maps ADK roles to Anthropic message roles.
  static String toClaudeRole(String? role) {
    if (role == 'model' || role == 'assistant') {
      return 'assistant';
    }
    return 'user';
  }

  /// Maps Anthropic stop reasons to ADK finish reason strings.
  static String? toGoogleFinishReason(String? anthropicStopReason) {
    if (anthropicStopReason == null) {
      return null;
    }
    if (anthropicStopReason == 'end_turn' ||
        anthropicStopReason == 'stop_sequence' ||
        anthropicStopReason == 'tool_use' ||
        anthropicStopReason == 'pause_turn') {
      return 'STOP';
    }
    if (anthropicStopReason == 'max_tokens' ||
        anthropicStopReason == 'model_context_window_exceeded') {
      return 'MAX_TOKENS';
    }
    if (anthropicStopReason == 'refusal') {
      return 'SAFETY';
    }
    return 'FINISH_REASON_UNSPECIFIED';
  }

  /// Whether [part] represents an image payload.
  static bool isImagePart(Part part) {
    final InlineData? inlineData = part.inlineData;
    return inlineData != null &&
        _baseMediaType(inlineData.mimeType).startsWith('image/');
  }

  /// Whether [part] represents a PDF payload.
  static bool isPdfPart(Part part) {
    final InlineData? inlineData = part.inlineData;
    if (inlineData == null) {
      return false;
    }
    return _baseMediaType(inlineData.mimeType) == _pdfMimeType;
  }

  /// Converts a [Part] into an Anthropic content block.
  static Map<String, Object?> partToMessageBlock(
    Part part, {
    Map<String, (String, String)>? downloads,
    AnthropicGcsDownloader? gcsDownloader,
  }) {
    return _partToMessageBlock(
          part,
          _ToolUseIdSanitizer(),
          downloads: downloads,
          gcsDownloader: gcsDownloader,
        ) ??
        const <String, Object?>{};
  }

  static Object _toolResultContent(
    FunctionResponse functionResponse, {
    Map<String, (String, String)>? downloads,
    AnthropicGcsDownloader? gcsDownloader,
  }) {
    final Object response = functionResponse.response;
    String text = '';
    if (response is Map && response['content'] is List) {
      final List<String> lines = <String>[];
      for (final Object? item in response['content'] as List<Object?>) {
        if (item is Map && item['type'] == 'text' && item['text'] is String) {
          lines.add(item['text'] as String);
        } else if (item is Map || item is List) {
          try {
            lines.add(jsonEncode(item));
          } catch (_) {
            lines.add('$item');
          }
        } else if (item != null) {
          lines.add('$item');
        }
      }
      text = lines.join('\n');
    } else if (response is Map &&
        response['content'] is String &&
        (response['content'] as String).isNotEmpty) {
      text = response['content'] as String;
    } else if (response is Map &&
        response.length == 1 &&
        response.containsKey('result') &&
        response['result'] != null) {
      final Object result = response['result'] as Object;
      if (result is Map || result is List) {
        text = jsonEncode(result);
      } else {
        text = '$result';
      }
    } else if (response is Map || response is List) {
      try {
        text = jsonEncode(response);
      } catch (_) {
        text = '$response';
      }
    } else {
      text = '$response';
    }

    final List<Part>? responseParts = functionResponse.parts;
    if (responseParts == null || responseParts.isEmpty) {
      return text;
    }

    final List<Map<String, Object?>> partBlocks = <Map<String, Object?>>[];
    for (final Part funcRespPart in responseParts) {
      if (isImagePart(funcRespPart)) {
        final String mediaType = _baseMediaType(
          funcRespPart.inlineData!.mimeType,
        );
        if (!_supportedImageMimeTypes.contains(mediaType)) {
          developer.log(
            'Skipping unsupported Anthropic image MIME type in tool result: '
            '${funcRespPart.inlineData!.mimeType}',
            name: 'adk_dart.models.anthropic_llm',
          );
          continue;
        }
        partBlocks.add(<String, Object?>{
          'type': 'image',
          'source': <String, Object?>{
            'type': 'base64',
            'media_type': mediaType,
            'data': base64Encode(funcRespPart.inlineData!.data),
          },
        });
      } else if (isPdfPart(funcRespPart)) {
        partBlocks.add(<String, Object?>{
          'type': 'document',
          'source': <String, Object?>{
            'type': 'base64',
            'media_type': _pdfMimeType,
            'data': base64Encode(funcRespPart.inlineData!.data),
          },
        });
      } else if (funcRespPart.fileData != null) {
        try {
          partBlocks.add(
            _fileDataToBlock(
              funcRespPart.fileData!,
              downloads: downloads,
              gcsDownloader: gcsDownloader,
            ),
          );
        } on Object catch (e) {
          developer.log(
            'Skipping file_data part in function response for Claude: $e',
            name: 'adk_dart.models.anthropic_llm',
          );
        }
      } else {
        developer.log(
          'Skipping unsupported part in function response for Claude.',
          name: 'adk_dart.models.anthropic_llm',
        );
      }
    }

    if (partBlocks.isEmpty) {
      return text;
    }

    final List<Map<String, Object?>> blocks = <Map<String, Object?>>[];
    if (text.isNotEmpty) {
      blocks.add(<String, Object?>{'type': 'text', 'text': text});
    }
    blocks.addAll(partBlocks);
    return blocks;
  }

  static Map<String, Object?>? _partToMessageBlock(
    Part part,
    _ToolUseIdSanitizer sanitizer, {
    Map<String, (String, String)>? downloads,
    AnthropicGcsDownloader? gcsDownloader,
  }) {
    if (part.thought) {
      if (part.text != null) {
        return <String, Object?>{
          'type': 'thinking',
          'thinking': part.text,
          if (part.thoughtSignature != null)
            'signature': utf8.decode(
              part.thoughtSignature!,
              allowMalformed: true,
            ),
        };
      }
      if (part.thoughtSignature != null) {
        return <String, Object?>{
          'type': 'redacted_thinking',
          'data': utf8.decode(part.thoughtSignature!, allowMalformed: true),
        };
      }
      return null;
    }
    if (part.text != null) {
      if (part.text!.isEmpty) {
        return null;
      }
      return <String, Object?>{'type': 'text', 'text': part.text};
    }
    if (part.functionCall != null) {
      return <String, Object?>{
        'type': 'tool_use',
        'id': sanitizer.sanitize(
          part.functionCall!.id,
          toolName: part.functionCall!.name,
          isCall: true,
        ),
        'name': part.functionCall!.name,
        'input': Map<String, dynamic>.from(part.functionCall!.args),
      };
    }
    if (part.functionResponse != null) {
      final Object response = part.functionResponse!.response;
      final bool isError =
          response is Map &&
          (_isTruthy(response['isError']) || _isTruthy(response['is_error']));
      return <String, Object?>{
        'type': 'tool_result',
        'tool_use_id': sanitizer.sanitize(
          part.functionResponse!.id,
          toolName: part.functionResponse!.name,
        ),
        'is_error': isError,
        'content': _toolResultContent(
          part.functionResponse!,
          downloads: downloads,
          gcsDownloader: gcsDownloader,
        ),
      };
    }
    if (isImagePart(part)) {
      return <String, Object?>{
        'type': 'image',
        'source': <String, Object?>{
          'type': 'base64',
          'media_type': _normalizeImageMediaType(part.inlineData!.mimeType),
          'data': base64Encode(part.inlineData!.data),
        },
      };
    }
    if (isPdfPart(part)) {
      return <String, Object?>{
        'type': 'document',
        'source': <String, Object?>{
          'type': 'base64',
          'media_type': _pdfMimeType,
          'data': base64Encode(part.inlineData!.data),
        },
      };
    }
    if (part.fileData != null) {
      return _fileDataToBlock(
        part.fileData!,
        downloads: downloads,
        gcsDownloader: gcsDownloader,
      );
    }
    if (part.executableCode != null) {
      return <String, Object?>{
        'type': 'text',
        'text': 'Code:```python\n${part.executableCode}\n```',
      };
    }
    if (part.codeExecutionResult != null) {
      return <String, Object?>{
        'type': 'text',
        'text':
            'Execution Result:```code_output\n${part.codeExecutionResult}\n```',
      };
    }
    if (part.thoughtSignature != null) {
      return null;
    }
    return <String, Object?>{'type': 'text', 'text': _fallbackPartText(part)};
  }

  /// Converts one [Content] into an Anthropic message payload.
  static Map<String, Object?> contentToMessageParam(
    Content content, {
    Map<String, (String, String)>? downloads,
    AnthropicGcsDownloader? gcsDownloader,
  }) {
    return _contentToMessageParam(
      content,
      _ToolUseIdSanitizer(),
      downloads: downloads,
      gcsDownloader: gcsDownloader,
    );
  }

  static Map<String, Object?> _contentToMessageParam(
    Content content,
    _ToolUseIdSanitizer sanitizer, {
    Map<String, (String, String)>? downloads,
    AnthropicGcsDownloader? gcsDownloader,
  }) {
    final List<Map<String, Object?>> blocks = <Map<String, Object?>>[];
    for (final Part part in content.parts) {
      if (content.role != 'user') {
        if (isImagePart(part) || isPdfPart(part)) {
          continue;
        }
        if (part.fileData != null) {
          developer.log(
            'File data is not supported for assistant turns in Claude; skipping part.',
            name: 'adk_dart.models.anthropic_llm',
          );
          continue;
        }
      }
      final Map<String, Object?>? block = _partToMessageBlock(
        part,
        sanitizer,
        downloads: downloads,
        gcsDownloader: gcsDownloader,
      );
      if (block != null) {
        blocks.add(block);
      }
    }
    if (content.role == 'user' && blocks.isEmpty && content.parts.isNotEmpty) {
      blocks.add(<String, Object?>{'type': 'text', 'text': '.'});
    }
    return <String, Object?>{
      'role': toClaudeRole(content.role),
      'content': blocks,
    };
  }

  /// Converts one Anthropic content [block] into a [Part].
  static Part contentBlockToPart(Map<String, Object?> block) {
    final String type = '${block['type'] ?? ''}';
    if (type == 'text') {
      return Part.text('${block['text'] ?? ''}');
    }
    if (type == 'thinking') {
      final String? signature = block['signature'] as String?;
      return Part.text(
        '${block['thinking'] ?? ''}',
        thought: true,
        thoughtSignature: signature == null ? null : utf8.encode(signature),
      );
    }
    if (type == 'redacted_thinking' || type == 'redacted') {
      final String data = '${block['data'] ?? block['signature'] ?? ''}';
      return Part(thought: true, thoughtSignature: utf8.encode(data));
    }
    if (type == 'tool_use') {
      final Object? input = block['input'];
      return Part.fromFunctionCall(
        name: '${block['name'] ?? ''}',
        args: input is Map
            ? input.cast<String, dynamic>()
            : <String, dynamic>{},
        id: block['id'] as String?,
      );
    }
    return Part.text(_fallbackContentBlockText(block));
  }

  /// Converts a function [declaration] to Anthropic tool schema format.
  static Map<String, Object?> functionDeclarationToToolParam(
    FunctionDeclaration declaration, {
    bool? includeOutputSchema,
    Set<String> fencedNames = const <String>{},
  }) {
    final bool resolvedIncludeOutputSchema =
        includeOutputSchema ??
        isFeatureEnabled(FeatureName.toolOutputSchemaInDescription);
    final Map<String, Object?> inputSchema = declaration.parameters.isEmpty
        ? <String, Object?>{'type': 'object', 'properties': <String, Object?>{}}
        : _deepCopyJsonMap(declaration.parameters);
    _updateTypeStrings(inputSchema);
    final String description = resolvedIncludeOutputSchema
        ? appendResponseSchemaToDescription(
            declaration.description,
            declaration,
            fenced: fencedNames.contains(declaration.name),
          )
        : declaration.description;
    return <String, Object?>{
      'name': declaration.name,
      'description': description,
      'input_schema': inputSchema,
    };
  }

  /// Converts an Anthropic message object into [LlmResponse].
  static LlmResponse messageToLlmResponse(Map<String, Object?> message) {
    final List<Object?> contentBlocks =
        (message['content'] as List<Object?>?) ?? <Object?>[];
    final Map<String, Object?> usage =
        (message['usage'] as Map?)?.cast<String, Object?>() ??
        <String, Object?>{};
    final int uncachedInputTokens =
        _toInt(usage['input_tokens'] ?? usage['inputTokens']) ?? 0;
    final int outputTokens =
        _toInt(usage['output_tokens'] ?? usage['outputTokens']) ?? 0;
    final int? cachedInputTokens = _toInt(
      usage['cache_read_input_tokens'] ?? usage['cacheReadInputTokens'],
    );
    final int? cacheCreationInputTokens = _toInt(
      usage['cache_creation_input_tokens'] ?? usage['cacheCreationInputTokens'],
    );
    final int? thinkingTokens = _toInt(
      usage['thinking_tokens'] ?? usage['thinkingTokens'],
    );
    final int promptTokenCount =
        uncachedInputTokens +
        (cachedInputTokens ?? 0) +
        (cacheCreationInputTokens ?? 0);
    final int candidatesTokenCount = thinkingTokens != null
        ? (outputTokens - thinkingTokens).clamp(0, outputTokens)
        : outputTokens;
    final Map<String, Object?> usageMetadata = <String, Object?>{
      'prompt_token_count': promptTokenCount,
      'candidates_token_count': candidatesTokenCount,
      'total_token_count': promptTokenCount + outputTokens,
      'thoughts_token_count': ?thinkingTokens,
      'cached_content_token_count': ?cachedInputTokens,
      'cache_creation_input_tokens': ?cacheCreationInputTokens,
    };
    final String? model = message['model'] as String?;
    final String? stopReason = message['stop_reason'] as String?;

    if (stopReason != null &&
        _truncatingStopReasons.contains(stopReason) &&
        contentBlocks.isNotEmpty) {
      final Object? lastBlock = contentBlocks.last;
      if (lastBlock is Map && '${lastBlock['type'] ?? ''}' == 'tool_use') {
        return _truncatedToolUseResponse(
          stopReason: stopReason,
          toolName: '${lastBlock['name'] ?? ''}',
          usageMetadata: usageMetadata,
          cacheCreationTokenCount: cacheCreationInputTokens,
          modelVersion: model,
        );
      }
    }

    final List<Part> parts = <Part>[];
    for (final Object? block in contentBlocks) {
      if (block is Map) {
        parts.add(contentBlockToPart(block.cast<String, Object?>()));
        continue;
      }
      if (block != null) {
        parts.add(Part.text('$block'));
      }
    }

    final String? finishReason = toGoogleFinishReason(stopReason);
    final (String? errorCode, String? errorMessage) = _emptyResponseError(
      stopReason: stopReason,
      finishReason: finishReason,
      parts: parts,
    );

    return LlmResponse(
      content: Content(role: 'model', parts: parts),
      usageMetadata: usageMetadata,
      cacheCreationTokenCount: cacheCreationInputTokens,
      finishReason: finishReason,
      errorCode: errorCode,
      errorMessage: errorMessage,
      modelVersion: model,
    );
  }

  /// Generates model responses using Anthropic-compatible request/response flow.
  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final LlmRequest prepared = _cloneRequestPreservingFunctionCallIds(request);
    prepared.model ??= model;
    prepared.config.httpOptions ??= HttpOptions();
    final _OutputSchemaTool? outputSchemaTool = _resolveOutputSchemaTool(
      prepared,
    );
    final Map<String, Object?> anthropicRequest = _buildAnthropicRequest(
      prepared,
      stream: stream,
      outputSchemaTool: outputSchemaTool,
    );

    if (!stream && apiInvoker != null) {
      final List<Map<String, Object?>> messages = await apiInvoker!(
        request: anthropicRequest,
        stream: stream,
      );
      for (final Map<String, Object?> message in messages) {
        LlmResponse resp = messageToLlmResponse(message);
        if (outputSchemaTool != null) {
          resp = outputSchemaTool.unwrap(resp);
        }
        yield resp.copyWith(
          modelVersion: resp.modelVersion ?? prepared.model,
          turnComplete: true,
        );
      }
      return;
    }

    if (_generateHook != null) {
      yield* _generateHook(prepared, stream);
      return;
    }

    final Duration? timeout = _resolveTimeout(prepared);
    if (stream) {
      final Stream<Map<String, Object?>> rawStream = streamInvoker != null
          ? streamInvoker!(request: anthropicRequest)
          : _resolvedRestTransport.streamMessage(
              request: anthropicRequest,
              apiKey: _resolveApiKey(),
              baseUrl: _resolveBaseUrl(),
              apiVersion: _resolveApiVersion(prepared),
              headers: _resolveHeaders(prepared),
              timeout: timeout,
            );
      yield* _streamAnthropicResponses(
        rawStream,
        prepared,
        outputSchemaTool: outputSchemaTool,
      );
      return;
    }

    final Map<String, Object?> message = await _resolvedRestTransport
        .createMessage(
          request: anthropicRequest,
          apiKey: _resolveApiKey(),
          baseUrl: _resolveBaseUrl(),
          apiVersion: _resolveApiVersion(prepared),
          headers: _resolveHeaders(prepared),
          timeout: timeout,
        );
    LlmResponse resp = messageToLlmResponse(message);
    if (outputSchemaTool != null) {
      resp = outputSchemaTool.unwrap(resp);
    }
    yield resp.copyWith(
      modelVersion: resp.modelVersion ?? prepared.model,
      turnComplete: true,
    );
  }

  _OutputSchemaTool? _resolveOutputSchemaTool(LlmRequest request) {
    final Object? schema =
        request.config.responseSchema ?? request.config.responseJsonSchema;
    if (schema == null) {
      return null;
    }
    final List<ToolDeclaration>? declarations = request.config.tools;
    final bool hasFunctionDeclarations =
        declarations != null &&
        declarations.any(
          (ToolDeclaration tool) => tool.functionDeclarations.isNotEmpty,
        );
    if (hasFunctionDeclarations) {
      return null;
    }
    return _OutputSchemaTool.forSchema(schema);
  }

  Map<String, Object?> _buildAnthropicRequest(
    LlmRequest request, {
    required bool stream,
    _OutputSchemaTool? outputSchemaTool,
  }) {
    final _ToolUseIdSanitizer sanitizer = _ToolUseIdSanitizer();
    final Map<String, (String, String)> downloads =
        <String, (String, String)>{};
    final List<Map<String, Object?>> messages = <Map<String, Object?>>[];
    final Set<int> transientIndices = <int>{};
    for (final Content content in request.contents) {
      final Map<String, Object?> message = _contentToMessageParam(
        content,
        sanitizer,
        downloads: downloads,
        gcsDownloader: gcsDownloader,
      );
      final Object? messageContent = message['content'];
      final bool hasContent = messageContent is List
          ? messageContent.isNotEmpty
          : (messageContent is String && messageContent.isNotEmpty);
      if (hasContent) {
        if (isTransientUserContent(request, content)) {
          transientIndices.add(messages.length);
        }
        messages.add(message);
      }
    }
    List<Map<String, Object?>> tools = <Map<String, Object?>>[];
    final List<ToolDeclaration>? declarations = request.config.tools;
    final bool includeOutputSchema = isFeatureEnabled(
      FeatureName.toolOutputSchemaInDescription,
    );
    final Set<String> fencedNames = fencedToolNames(request);
    if (declarations != null) {
      for (final ToolDeclaration tool in declarations) {
        for (final FunctionDeclaration declaration
            in tool.functionDeclarations) {
          tools.add(
            functionDeclarationToToolParam(
              declaration,
              includeOutputSchema: includeOutputSchema,
              fencedNames: fencedNames,
            ),
          );
        }
      }
    }
    final Map<String, Object?>? thinking = _anthropicThinkingConfig(
      request.config.thinkingConfig,
    );
    final bool thinkingEnabled = _thinkingIsEnabled(thinking);
    final String? effort = _extractEffort(request.config);
    final bool excludeSampling = thinkingEnabled || effort != null;
    final bool hasSampling =
        request.config.temperature != null ||
        request.config.topP != null ||
        request.config.topK != null;
    bool includeSampling = false;
    if (hasSampling) {
      if (excludeSampling) {
        _emitAnthropicWarning(
          'Sampling parameters (temperature, top_p, top_k) are ignored '
          'because thinking/effort is enabled.',
        );
      } else if (_clientRejectsSampling(request)) {
        _emitAnthropicWarning(
          'Sampling parameters (temperature, top_p, top_k) are ignored '
          'because Claude API version 2026-10-21 removed them.',
        );
      } else {
        includeSampling = true;
      }
    }

    Map<String, Object?>? toolChoice;
    if (outputSchemaTool != null) {
      tools = <Map<String, Object?>>[outputSchemaTool.param];
      toolChoice = outputSchemaTool.choice(thinkingEnabled: thinkingEnabled);
    } else if (tools.isNotEmpty || request.toolsDict.isNotEmpty) {
      toolChoice = _buildToolChoice(
        request.config,
        forcedToolUseBlocked: thinking != null && thinking['type'] == 'enabled',
      );
    }

    Object? systemPayload = (request.config.systemInstruction ?? '').isNotEmpty
        ? request.config.systemInstruction
        : null;
    if (request.cacheConfig is ContextCacheConfig) {
      final ContextCacheConfig cacheConfig =
          request.cacheConfig as ContextCacheConfig;
      final int? tokenCount = request.cacheableContentsTokenCount;
      final bool meetsMinTokens =
          tokenCount == null || tokenCount >= cacheConfig.minTokens;
      if (meetsMinTokens) {
        final Map<String, Object?> cacheControl = _toCacheControl(cacheConfig);
        if (tools.isNotEmpty) {
          tools.last['cache_control'] = cacheControl;
        }
        _markLastCacheableMessageBlock(messages, cacheControl);
        if (systemPayload is String && systemPayload.isNotEmpty) {
          systemPayload = <Map<String, Object?>>[
            <String, Object?>{
              'type': 'text',
              'text': systemPayload,
              'cache_control': cacheControl,
            },
          ];
        }
      }
    }

    _ensureMessagesEndWithUser(messages, transientIndices: transientIndices);

    final Map<String, Object?> payload = <String, Object?>{
      'model': _resolveModelName(request.model),
      'max_tokens': request.config.maxOutputTokens ?? maxTokens,
      'thinking': ?thinking,
      if (effort != null)
        'output_config': <String, Object?>{'effort': effort},
      if (includeSampling && request.config.temperature != null)
        'temperature': request.config.temperature,
      if (includeSampling && request.config.topP != null)
        'top_p': request.config.topP,
      if (includeSampling && request.config.topK != null)
        'top_k': request.config.topK,
      if (request.config.stopSequences.isNotEmpty)
        'stop_sequences': List<String>.from(request.config.stopSequences),
      if (stream) 'stream': true,
      'system': ?systemPayload,
      'messages': messages,
      if (tools.isNotEmpty) 'tools': tools,
      'tool_choice': ?toolChoice,
    };
    final Map<String, Object?>? extraBody = request.config.httpOptions?.extraBody;
    if (extraBody != null && extraBody.isNotEmpty) {
      payload.addAll(_deepCopyAnthropicJsonMap(extraBody));
    }
    return payload;
  }

  Map<String, Object?> _deepCopyAnthropicJsonMap(Map<Object?, Object?> map) {
    return map.map(
      (Object? key, Object? value) =>
          MapEntry('$key', _deepCopyAnthropicJsonValue(value)),
    );
  }

  Object? _deepCopyAnthropicJsonValue(Object? value) {
    if (value is Map) {
      return _deepCopyAnthropicJsonMap(value);
    }
    if (value is List) {
      return value.map(_deepCopyAnthropicJsonValue).toList();
    }
    return value;
  }

  LlmRequest _cloneRequestPreservingFunctionCallIds(LlmRequest request) {
    final List<Content> clonedContents = <Content>[];
    final List<Content> clonedTransient = <Content>[];
    final List<Content> clonedToolAppended = <Content>[];
    for (final Content content in request.contents) {
      final Content copy = content.copyWith();
      clonedContents.add(copy);
      if (isTransientUserContent(request, content)) {
        clonedTransient.add(copy);
      }
      if (isToolAppendedContent(request, content)) {
        clonedToolAppended.add(copy);
      }
    }
    return LlmRequest(
      model: request.model,
      contents: clonedContents,
      config: request.config.copyWith(),
      liveConnectConfig: request.liveConnectConfig.copyWith(),
      toolsDict: Map<String, BaseTool>.from(request.toolsDict),
      cacheConfig: request.cacheConfig,
      cacheMetadata: request.cacheMetadata,
      cacheableContentsTokenCount: request.cacheableContentsTokenCount,
      previousInteractionId: request.previousInteractionId,
      isManagedAgent: request.isManagedAgent,
      serviceTier: request.serviceTier,
      dynamicInstructions: request.dynamicInstructions,
      hasStaticInstruction: request.hasStaticInstruction,
      staticInstructionPrefixEndIndex: request.staticInstructionPrefixEndIndex,
      transientUserContents: clonedTransient,
      toolAppendedContents: clonedToolAppended,
      fencedToolNames: request.fencedToolNames,
    );
  }

  Map<String, Object?>? _anthropicThinkingConfig(Object? thinkingConfig) {
    if (thinkingConfig == null) {
      return null;
    }
    if (thinkingConfig is Map) {
      final Object? explicitType = thinkingConfig['type'];
      if (explicitType == 'adaptive') {
        return <String, Object?>{
          'type': 'adaptive',
          if (thinkingConfig['display'] != null)
            'display': thinkingConfig['display'],
        };
      }
      if (explicitType == 'disabled') {
        return <String, Object?>{'type': 'disabled'};
      }
      if (explicitType == 'enabled' &&
          thinkingConfig['budget_tokens'] != null) {
        final int? explicitBudget = _intValueOrNull(
          thinkingConfig['budget_tokens'],
        );
        if (explicitBudget == null) {
          throw ArgumentError('Anthropic thinking budget must be numeric.');
        }
        return <String, Object?>{
          'type': 'enabled',
          'budget_tokens': explicitBudget,
        };
      }
    }
    final Object? rawBudget = _thinkingBudgetValue(thinkingConfig);
    if (rawBudget == null) {
      if (thinkingConfig is Map && thinkingConfig.containsKey('effort')) {
        return null;
      }
      throw ArgumentError(
        'Anthropic thinkingConfig requires a thinking_budget, thinkingBudget, or budget value.',
      );
    }
    final int? budget = _intValueOrNull(rawBudget);
    if (budget == null) {
      throw ArgumentError('Anthropic thinking budget must be numeric.');
    }
    if (budget < 0) {
      return <String, Object?>{
        'type': 'adaptive',
        'display': (thinkingConfig is Map && thinkingConfig['display'] != null)
            ? thinkingConfig['display']
            : 'summarized',
      };
    }
    if (budget == 0) {
      return <String, Object?>{'type': 'disabled'};
    }
    return <String, Object?>{'type': 'enabled', 'budget_tokens': budget};
  }

  Stream<LlmResponse> _streamAnthropicResponses(
    Stream<Map<String, Object?>> rawStream,
    LlmRequest request, {
    _OutputSchemaTool? outputSchemaTool,
  }) async* {
    final Map<int, StringBuffer> textBlocks = <int, StringBuffer>{};
    final Map<int, _AnthropicToolUseAccumulator> toolUseBlocks =
        <int, _AnthropicToolUseAccumulator>{};
    final Map<int, _AnthropicThinkingAccumulator> thinkingBlocks =
        <int, _AnthropicThinkingAccumulator>{};
    final Map<int, _AnthropicRedactedThinkingAccumulator>
    redactedThinkingBlocks = <int, _AnthropicRedactedThinkingAccumulator>{};
    int uncachedInputTokens = 0;
    int outputTokens = 0;
    int? cachedInputTokens;
    int? cacheCreationTokens;
    int? thinkingTokens;
    String? finishReason;
    String? stopReasonRaw;
    String? modelVersion;

    await for (final Map<String, Object?> event in rawStream) {
      final String type = '${event['type'] ?? ''}';
      switch (type) {
        case 'message_start':
          final Map<String, Object?> message = _mapOf(event['message']);
          final Map<String, Object?> usage = _mapOf(message['usage']);
          uncachedInputTokens = _intValue(
            usage['input_tokens'] ?? usage['inputTokens'],
          );
          outputTokens = _intValue(
            usage['output_tokens'] ?? usage['outputTokens'],
          );
          cachedInputTokens = _toInt(
            usage['cache_read_input_tokens'] ?? usage['cacheReadInputTokens'],
          );
          cacheCreationTokens = _toInt(
            usage['cache_creation_input_tokens'] ??
                usage['cacheCreationInputTokens'],
          );
          thinkingTokens = _toInt(
            usage['thinking_tokens'] ?? usage['thinkingTokens'],
          );
          modelVersion = message['model'] as String?;
          break;
        case 'content_block_start':
          final int index = _intValue(event['index']);
          final Map<String, Object?> block = _mapOf(event['content_block']);
          final String blockType = '${block['type'] ?? ''}';
          if (blockType == 'text') {
            textBlocks[index] = StringBuffer('${block['text'] ?? ''}');
          } else if (blockType == 'thinking') {
            thinkingBlocks[index] = _AnthropicThinkingAccumulator(
              text: '${block['thinking'] ?? ''}',
              signature: block['signature'] as String?,
            );
          } else if (blockType == 'redacted_thinking') {
            redactedThinkingBlocks[index] =
                _AnthropicRedactedThinkingAccumulator(
                  data: block['data'] as String?,
                );
          } else if (blockType == 'tool_use') {
            final String toolId = '${block['id'] ?? ''}';
            final String toolName = '${block['name'] ?? ''}';
            toolUseBlocks[index] = _AnthropicToolUseAccumulator(
              id: toolId,
              name: toolName,
            );
            if (outputSchemaTool != null && toolName == _outputSchemaToolName) {
              break;
            }
            yield LlmResponse(
              partial: true,
              turnComplete: false,
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part(
                    functionCall: FunctionCall(
                      id: toolId,
                      name: toolName,
                      willContinue: true,
                    ),
                  ),
                ],
              ),
              modelVersion: modelVersion ?? request.model,
            );
          }
          break;
        case 'content_block_delta':
          final int index = _intValue(event['index']);
          final Map<String, Object?> delta = _mapOf(event['delta']);
          final String deltaType = '${delta['type'] ?? ''}';
          if (deltaType == 'text_delta') {
            final String text = '${delta['text'] ?? ''}';
            if (text.isEmpty) {
              continue;
            }
            final StringBuffer buffer = textBlocks.putIfAbsent(
              index,
              StringBuffer.new,
            );
            buffer.write(text);
            yield LlmResponse(
              modelVersion: modelVersion ?? request.model,
              content: Content(role: 'model', parts: <Part>[Part.text(text)]),
              partial: true,
              turnComplete: false,
            );
          } else if (deltaType == 'thinking_delta') {
            final String thinking = '${delta['thinking'] ?? ''}';
            if (thinking.isEmpty) {
              continue;
            }
            final _AnthropicThinkingAccumulator accumulator = thinkingBlocks
                .putIfAbsent(index, _AnthropicThinkingAccumulator.new);
            accumulator.text.write(thinking);
            yield LlmResponse(
              modelVersion: modelVersion ?? request.model,
              content: Content(
                role: 'model',
                parts: <Part>[Part.text(thinking, thought: true)],
              ),
              partial: true,
              turnComplete: false,
            );
          } else if (deltaType == 'signature_delta') {
            final _AnthropicThinkingAccumulator accumulator = thinkingBlocks
                .putIfAbsent(index, _AnthropicThinkingAccumulator.new);
            final Object? sigDelta = delta['signature'];
            if (sigDelta is String && sigDelta.isNotEmpty) {
              accumulator.signature.write(sigDelta);
            }
          } else if (deltaType == 'input_json_delta') {
            final _AnthropicToolUseAccumulator? tool = toolUseBlocks[index];
            if (tool == null) {
              continue;
            }
            final String partialJson = '${delta['partial_json'] ?? ''}';
            tool.argsJson += partialJson;
            if (outputSchemaTool != null &&
                tool.name == _outputSchemaToolName) {
              if (partialJson.isNotEmpty && !outputSchemaTool.nestsValue) {
                yield LlmResponse(
                  modelVersion: modelVersion ?? request.model,
                  content: Content(
                    role: 'model',
                    parts: <Part>[Part.text(partialJson)],
                  ),
                  partial: true,
                  turnComplete: false,
                );
              }
              continue;
            }
            if (partialJson.isNotEmpty) {
              tool.tracker ??= JsonPathTracker();
              final List<PartialArg> deltas = tool.tracker!.handleChunk(
                partialJson,
              );
              yield LlmResponse(
                partial: true,
                turnComplete: false,
                content: Content(
                  role: 'model',
                  parts: <Part>[
                    Part(
                      functionCall: FunctionCall(
                        id: tool.id,
                        name: tool.name,
                        partialArgs: deltas.isEmpty
                            ? null
                            : deltas
                                  .map((PartialArg p) => p.toJson())
                                  .toList(growable: false),
                        willContinue: true,
                      ),
                    ),
                  ],
                ),
                modelVersion: modelVersion ?? request.model,
              );
            }
          }
          break;
        case 'content_block_stop':
          break;
        case 'message_delta':
          final Map<String, Object?> delta = _mapOf(event['delta']);
          final String? reason = delta['stop_reason'] as String?;
          if (reason != null) {
            stopReasonRaw = reason;
            finishReason = toGoogleFinishReason(reason);
          }
          final Map<String, Object?> usage = _mapOf(event['usage']);
          final int? deltaInput = _toInt(
            usage['input_tokens'] ?? usage['inputTokens'],
          );
          if (deltaInput != null) {
            uncachedInputTokens = deltaInput;
          }
          final int? deltaOutput = _toInt(
            usage['output_tokens'] ?? usage['outputTokens'],
          );
          if (deltaOutput != null) {
            outputTokens = deltaOutput;
          }
          final int? deltaCached = _toInt(
            usage['cache_read_input_tokens'] ?? usage['cacheReadInputTokens'],
          );
          if (deltaCached != null) {
            cachedInputTokens = deltaCached;
          }
          final int? deltaCacheCreation = _toInt(
            usage['cache_creation_input_tokens'] ??
                usage['cacheCreationInputTokens'],
          );
          if (deltaCacheCreation != null) {
            cacheCreationTokens = deltaCacheCreation;
          }
          final int? deltaThinking = _toInt(
            usage['thinking_tokens'] ?? usage['thinkingTokens'],
          );
          if (deltaThinking != null) {
            thinkingTokens = deltaThinking;
          }
          break;
        case 'message_stop':
          break;
        default:
          break;
      }
    }

    final int promptTokens =
        uncachedInputTokens +
        (cachedInputTokens ?? 0) +
        (cacheCreationTokens ?? 0);
    final int candidatesTokens = thinkingTokens != null
        ? (outputTokens - thinkingTokens).clamp(0, outputTokens)
        : outputTokens;
    final Map<String, Object?> usageMetadata = <String, Object?>{
      'prompt_token_count': promptTokens,
      'candidates_token_count': candidatesTokens,
      'total_token_count': promptTokens + outputTokens,
      'thoughts_token_count': ?thinkingTokens,
      'cached_content_token_count': ?cachedInputTokens,
      'cache_creation_input_tokens': ?cacheCreationTokens,
    };

    final List<int> sortedIndices = <int>{
      ...textBlocks.keys,
      ...toolUseBlocks.keys,
      ...thinkingBlocks.keys,
      ...redactedThinkingBlocks.keys,
    }.toList()..sort();

    if (stopReasonRaw != null &&
        _truncatingStopReasons.contains(stopReasonRaw) &&
        sortedIndices.isNotEmpty &&
        toolUseBlocks.containsKey(sortedIndices.last)) {
      final LlmResponse truncated = _truncatedToolUseResponse(
        stopReason: stopReasonRaw,
        toolName: toolUseBlocks[sortedIndices.last]!.name,
        usageMetadata: usageMetadata,
        cacheCreationTokenCount: cacheCreationTokens,
        modelVersion: modelVersion ?? request.model,
      );
      truncated.partial = false;
      truncated.turnComplete = true;
      yield truncated;
      return;
    }

    final List<Part> parts = <Part>[];
    for (final int index in sortedIndices) {
      final _AnthropicThinkingAccumulator? thinking = thinkingBlocks[index];
      if (thinking != null &&
          (thinking.text.isNotEmpty || thinking.signature.isNotEmpty)) {
        parts.add(
          Part.text(
            thinking.text.toString(),
            thought: true,
            thoughtSignature: thinking.signature.isEmpty
                ? null
                : utf8.encode(thinking.signature.toString()),
          ),
        );
      }
      final _AnthropicRedactedThinkingAccumulator? redacted =
          redactedThinkingBlocks[index];
      if (redacted?.data != null) {
        parts.add(
          Part(thought: true, thoughtSignature: utf8.encode(redacted!.data!)),
        );
      }
      final StringBuffer? text = textBlocks[index];
      if (text != null) {
        parts.add(Part.text(text.toString()));
      }
      final _AnthropicToolUseAccumulator? tool = toolUseBlocks[index];
      if (tool != null) {
        parts.add(
          Part.fromFunctionCall(
            name: tool.name,
            id: tool.id,
            args: _decodeToolArgs(tool.argsJson),
          ),
        );
      }
    }

    final String? resolvedFinishReason =
        finishReason ?? toGoogleFinishReason(stopReasonRaw);
    final (String? errorCode, String? errorMessage) = _emptyResponseError(
      stopReason: stopReasonRaw,
      finishReason: resolvedFinishReason,
      parts: parts,
    );

    LlmResponse finalResponse = LlmResponse(
      modelVersion: modelVersion ?? request.model,
      content: Content(role: 'model', parts: parts),
      usageMetadata: usageMetadata,
      cacheCreationTokenCount: cacheCreationTokens,
      finishReason: resolvedFinishReason,
      errorCode: errorCode,
      errorMessage: errorMessage,
      partial: false,
      turnComplete: true,
    );
    if (outputSchemaTool != null) {
      finalResponse = outputSchemaTool.unwrap(finalResponse);
    }
    yield finalResponse;
  }

  Map<String, dynamic> _decodeToolArgs(String jsonText) {
    if (jsonText.trim().isEmpty) {
      return <String, dynamic>{};
    }
    final Object? decoded = jsonDecode(jsonText);
    if (decoded is Map) {
      return decoded.cast<String, dynamic>();
    }
    return <String, dynamic>{};
  }

  String _resolveApiKey() {
    final String? value =
        (environment ?? readSystemEnvironment())[_anthropicApiKeyEnv];
    if (value == null || value.isEmpty) {
      throw StateError(
        'AnthropicLlm.generateContent requires ANTHROPIC_API_KEY to be set.',
      );
    }
    return value;
  }

  String _resolveBaseUrl() {
    return baseUrl ??
        (environment ?? readSystemEnvironment())[_anthropicBaseUrlEnv] ??
        _defaultAnthropicBaseUrl;
  }

  String? _effectiveExplicitApiVersionHeader(LlmRequest request) {
    final String? requestHeader = _extractAnthropicVersionHeader(
      request.config.httpOptions?.headers,
    );
    if (requestHeader != null) {
      return requestHeader;
    }
    final String? defaultHeader = _extractAnthropicVersionHeader(defaultHeaders);
    if (defaultHeader != null) {
      return defaultHeader;
    }
    final String? explicitVersion =
        apiVersion ??
        request.config.httpOptions?.apiVersion ??
        (environment ?? readSystemEnvironment())[_anthropicVersionEnv];
    return explicitVersion?.trim();
  }

  bool _clientRejectsSampling(LlmRequest request) {
    // Vertex sends anthropic_version in the body, not as an HTTP header.
    if (!isVertex) {
      final String? effectiveVersion = _effectiveExplicitApiVersionHeader(
        request,
      );
      if (effectiveVersion != null &&
          _apiVersionDateRe.hasMatch(effectiveVersion)) {
        return effectiveVersion.compareTo(_samplingRemovedApiVersion) >= 0;
      }
    }
    final int? major = sdkMajorVersion ?? anthropicSdkMajorVersionForTest;
    return major != null && major >= 2;
  }

  String _resolveApiVersion(LlmRequest request) {
    return apiVersion ??
        request.config.httpOptions?.apiVersion ??
        (environment ?? readSystemEnvironment())[_anthropicVersionEnv] ??
        _defaultAnthropicVersion;
  }

  Duration? _resolveTimeout(LlmRequest request) {
    final int? timeoutMs = request.config.httpOptions?.timeout;
    if (timeoutMs == null) {
      return null;
    }
    return Duration(milliseconds: timeoutMs);
  }

  Map<String, String> _resolveHeaders(LlmRequest request) {
    final Map<String, String> merged = <String, String>{...?defaultHeaders};
    final Map<String, String>? requestHeaders =
        request.config.httpOptions?.headers;
    if (requestHeaders != null && requestHeaders.isNotEmpty) {
      for (final MapEntry<String, String> entry in requestHeaders.entries) {
        final String lowerKey = entry.key.toLowerCase();
        merged.removeWhere(
          (String existingKey, String _) =>
              existingKey.toLowerCase() == lowerKey,
        );
        merged[entry.key] = entry.value;
      }
    }
    if (isVertex) {
      return mergeTrackingHeaders(merged, environment: environment);
    }
    return merged;
  }
}

Map<String, Object?> _deepCopyJsonMap(Map<String, Object?> source) {
  final Object? cloned = _deepCopyJsonValue(source);
  if (cloned is Map<String, Object?>) {
    return cloned;
  }
  if (cloned is Map) {
    return cloned.map((Object? key, Object? value) => MapEntry('$key', value));
  }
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

void _updateTypeStrings(Object? value) {
  lowercaseSchemaTypes(value);
}

Map<String, Object?> _decodeJsonObject(String body) {
  final String normalized = body.trim();
  if (normalized.isEmpty) {
    throw AnthropicApiException(
      500,
      'Anthropic API response body is empty.',
      responseBody: body,
    );
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(normalized);
  } on FormatException {
    throw AnthropicApiException(
      500,
      'Anthropic API response is not valid JSON.',
      responseBody: body,
    );
  }
  if (decoded is! Map) {
    throw AnthropicApiException(
      500,
      'Anthropic API response is not a JSON object.',
      responseBody: body,
    );
  }
  return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
}

Map<String, Object?> _mapOf(Object? value) {
  if (value is Map) {
    return value.map((Object? key, Object? nested) => MapEntry('$key', nested));
  }
  return const <String, Object?>{};
}

bool _thinkingIsEnabled(Map<String, Object?>? thinking) {
  if (thinking == null) {
    return false;
  }
  final Object? type = thinking['type'];
  return type == 'enabled' || type == 'adaptive';
}

Object? _thinkingLevelValue(Object? thinkingConfig) {
  if (thinkingConfig is Map) {
    return thinkingConfig['thinking_level'] ?? thinkingConfig['thinkingLevel'];
  }
  try {
    final dynamic dynamicConfig = thinkingConfig;
    return dynamicConfig.thinkingLevel;
  } catch (_) {
    return null;
  }
}

String? _extractEffort(GenerateContentConfig config) {
  if (config is AnthropicGenerateContentConfig && config.effort != null) {
    return config.effort;
  }
  final Object? thinkingConfig = config.thinkingConfig;
  if (thinkingConfig is Map && thinkingConfig['effort'] != null) {
    final String effort = '${thinkingConfig['effort']}';
    if (!_validAnthropicEfforts.contains(effort)) {
      throw ArgumentError.value(
        effort,
        'effort',
        'Must be one of ${_validAnthropicEfforts.join(", ")}.',
      );
    }
    return effort;
  }
  return null;
}

Object? _thinkingBudgetValue(Object? thinkingConfig) {
  if (thinkingConfig is Map) {
    return thinkingConfig['thinking_budget'] ??
        thinkingConfig['thinkingBudget'] ??
        thinkingConfig['budget'];
  }
  try {
    final dynamic dynamicConfig = thinkingConfig;
    return dynamicConfig.thinkingBudget;
  } catch (_) {
    return null;
  }
}

int? _intValueOrNull(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

int _intValue(Object? value, {int fallback = 0}) {
  return (value as num?)?.toInt() ?? fallback;
}

Map<String, Object?>? _decodeSseData(String rawData) {
  final String data = rawData.trim();
  if (data.isEmpty || data == '[DONE]') {
    return null;
  }
  final Object? decoded;
  try {
    decoded = jsonDecode(data);
  } on FormatException {
    throw AnthropicApiException(
      500,
      'Anthropic SSE event contains malformed JSON.',
      responseBody: data,
    );
  }
  if (decoded is! Map) {
    throw AnthropicApiException(
      500,
      'Anthropic SSE event is not a JSON object.',
      responseBody: data,
    );
  }
  return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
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

String _stripUtf8Bom(String value) {
  if (value.startsWith('\ufeff')) {
    return value.substring(1);
  }
  return value;
}

void _appendSseUnexpectedLine(StringBuffer preview, String line) {
  const int maxPreviewLength = 2048;
  if (preview.length >= maxPreviewLength) {
    return;
  }
  final String trimmedLine = line.trimRight();
  if (trimmedLine.isEmpty) {
    return;
  }
  if (preview.isNotEmpty) {
    preview.writeln();
  }
  if (preview.length + trimmedLine.length > maxPreviewLength) {
    preview.write(trimmedLine.substring(0, maxPreviewLength - preview.length));
    return;
  }
  preview.write(trimmedLine);
}

String _extractErrorMessage(String body) {
  try {
    final Map<String, Object?> decoded = _decodeJsonObject(body);
    final Map<String, Object?> error = _mapOf(decoded['error']);
    final String message = '${error['message'] ?? decoded['message'] ?? ''}'
        .trim();
    if (message.isNotEmpty) {
      return message;
    }
  } on Object {
    // Fall back to the raw body below.
  }
  final String trimmed = body.trim();
  if (trimmed.isNotEmpty) {
    return trimmed;
  }
  return 'Anthropic API request failed.';
}

class _SseField {
  _SseField({required this.name, required this.value});

  final String name;
  final String value;
}

String _fallbackPartText(Part part) {
  final Map<String, Object?> payload = <String, Object?>{};
  if (part.text != null) {
    payload['text'] = part.text;
  }
  if (part.fileData != null) {
    payload['file_data'] = <String, Object?>{
      'file_uri': part.fileData!.fileUri,
      'mime_type': part.fileData!.mimeType,
      'display_name': part.fileData!.displayName,
    };
  }
  if (part.inlineData != null) {
    payload['inline_data'] = <String, Object?>{
      'mime_type': part.inlineData!.mimeType,
      'display_name': part.inlineData!.displayName,
      'byte_count': part.inlineData!.data.length,
    };
  }
  if (part.executableCode != null) {
    payload['executable_code'] = part.executableCode;
  }
  if (part.codeExecutionResult != null) {
    payload['code_execution_result'] = part.codeExecutionResult;
  }

  if (payload.isEmpty) {
    return 'Unsupported anthropic part payload.';
  }
  try {
    return 'Unsupported anthropic part payload: ${jsonEncode(payload)}';
  } catch (_) {
    return 'Unsupported anthropic part payload: $payload';
  }
}

String _fallbackContentBlockText(Map<String, Object?> block) {
  final Object? text = block['text'];
  if (text is String && text.isNotEmpty) {
    return text;
  }

  final Object? content = block['content'];
  if (content is String && content.isNotEmpty) {
    return content;
  }
  if (content is List) {
    final String joined = content
        .where((Object? item) => item != null)
        .map((Object? item) => '$item')
        .join('\n')
        .trim();
    if (joined.isNotEmpty) {
      return joined;
    }
  }

  try {
    return 'Unsupported anthropic content block: ${jsonEncode(block)}';
  } catch (_) {
    return 'Unsupported anthropic content block: $block';
  }
}

bool _isTruthy(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    return value.isNotEmpty;
  }
  if (value is Iterable) {
    return value.isNotEmpty;
  }
  if (value is Map) {
    return value.isNotEmpty;
  }
  return value != null;
}

int? _toInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

final RegExp _vertexAnthropicModelRe = RegExp(
  r'projects/[^/]+/locations/[^/]+/(?:publishers/anthropic/models|endpoints)/([^/:]+)',
);

String? _resolveModelName(String? model) {
  if (model == null || model.isEmpty) {
    return model;
  }
  if (model.startsWith('projects/')) {
    final RegExpMatch? match = _vertexAnthropicModelRe.firstMatch(model);
    if (match != null) {
      return match.group(1);
    }
  }
  return model;
}

Map<String, Object?> _toCacheControl(ContextCacheConfig cacheConfig) {
  if (cacheConfig.ttlSeconds >= 3600) {
    return <String, Object?>{'type': 'ephemeral', 'ttl': '1h'};
  }
  return <String, Object?>{'type': 'ephemeral'};
}

const Set<String> _uncacheableBlockTypes = <String>{
  'thinking',
  'redacted_thinking',
};

void _markLastCacheableMessageBlock(
  List<Map<String, Object?>> messages,
  Map<String, Object?> cacheControl,
) {
  for (int m = messages.length - 1; m >= 0; m -= 1) {
    final Object? content = messages[m]['content'];
    if (content is! List) {
      continue;
    }
    for (int b = content.length - 1; b >= 0; b -= 1) {
      final Object? block = content[b];
      if (block is! Map) {
        continue;
      }
      final Object? blockType = block['type'];
      if (blockType is String && _uncacheableBlockTypes.contains(blockType)) {
        continue;
      }
      block['cache_control'] = cacheControl;
      return;
    }
  }
}

/// Vertex AI-backed Claude adapter extending [AnthropicLlm].
///
/// Also serves as a backward-compatible alias for [AnthropicLlm].
/// Defaults [isVertex] to `true`, resolves `project` and `location` from
/// explicit arguments, `projects/{p}/locations/{l}/...` model paths, or
/// `GOOGLE_CLOUD_PROJECT` / `GOOGLE_CLOUD_LOCATION` environment variables, and
/// derives the regional Vertex AI endpoint base URL when [baseUrl] is omitted.
class Claude extends AnthropicLlm {
  /// Creates a Vertex AI Claude adapter for [model].
  Claude({
    super.model = 'claude-sonnet-4-20250514',
    super.maxTokens = 8192,
    String? project,
    String? location,
    super.apiInvoker,
    super.streamInvoker,
    super.environment,
    String? baseUrl,
    super.apiVersion,
    super.defaultHeaders,
    super.isVertex = true,
    super.sdkMajorVersion,
    super.gcsDownloader,
    super.restTransport,
    super.generateHook,
  }) : project = _resolveVertexField(
         project,
         model: model,
         segment: 'projects',
         envKey: 'GOOGLE_CLOUD_PROJECT',
         environment: environment,
       ),
       location = _resolveVertexField(
         location,
         model: model,
         segment: 'locations',
         envKey: 'GOOGLE_CLOUD_LOCATION',
         environment: environment,
       ),
       super(
         baseUrl:
             baseUrl ??
             _deriveVertexClaudeBaseUrl(
               project: _resolveVertexField(
                 project,
                 model: model,
                 segment: 'projects',
                 envKey: 'GOOGLE_CLOUD_PROJECT',
                 environment: environment,
               ),
               location: _resolveVertexField(
                 location,
                 model: model,
                 segment: 'locations',
                 envKey: 'GOOGLE_CLOUD_LOCATION',
                 environment: environment,
               ),
             ),
       );

  /// Resolved Google Cloud project ID for Vertex AI requests.
  final String? project;

  /// Resolved Google Cloud location for Vertex AI requests.
  final String? location;

  /// Supported model regexes for Vertex AI Claude.
  static List<RegExp> supportedModels() => AnthropicLlm.supportedModels();

  static String? _resolveVertexField(
    String? explicit, {
    required String model,
    required String segment,
    required String envKey,
    Map<String, String>? environment,
  }) {
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }
    final List<String> parts = model.split('/');
    final int idx = parts.indexOf(segment);
    if (idx >= 0 && idx + 1 < parts.length && parts[idx + 1].isNotEmpty) {
      return parts[idx + 1];
    }
    final Map<String, String> env = environment ?? readSystemEnvironment();
    final String? value = env[envKey];
    return (value != null && value.isNotEmpty) ? value : null;
  }

  static String? _deriveVertexClaudeBaseUrl({
    required String? project,
    required String? location,
  }) {
    if (project == null ||
        project.isEmpty ||
        location == null ||
        location.isEmpty) {
      return null;
    }
    final String host = location == 'global'
        ? 'aiplatform.googleapis.com'
        : '$location-aiplatform.googleapis.com';
    return 'https://$host/v1/projects/$project/locations/$location/publishers/anthropic/models';
  }
}
