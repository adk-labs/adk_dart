/// Gemini and Google-hosted model adapter implementations.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../tools/computer_use/computer_use_toolset.dart';
import '../tools/load_artifacts_tool.dart';
import '../types/content.dart';
import '../utils/gcp_metadata.dart';
import '../utils/genai_api_version.dart';
import '../utils/google_client_headers.dart';
import '../utils/system_environment/system_environment.dart';
import '../utils/streaming_utils.dart';
import '../utils/model_name_utils.dart';
import '../utils/variant_utils.dart';
import 'base_llm.dart';
import 'base_llm_connection.dart';
import 'capabilities.dart';
import 'cache_metadata.dart';
import 'gemini_context_cache_manager.dart';
import 'gemini_llm_connection.dart';
import 'gemini_rest_api_client.dart';
import 'generate_content_body.dart';
import 'interactions_utils.dart';
import 'llm_request.dart';
import 'llm_response.dart';

/// Default API version used for the Gemini Developer API when none is
/// explicitly configured.
const String geminiDefaultApiVersion = geminiApiVersion;

/// Hook for overriding Gemini generation behavior.
typedef GeminiGenerateHook =
    Stream<LlmResponse> Function(LlmRequest request, bool stream);

/// Invoker hook for Gemini interactions API generation.
typedef GeminiInteractionsInvoker =
    Stream<LlmResponse> Function(LlmRequest request, {required bool stream});

/// Factory that creates live Gemini session transports.
typedef GeminiLiveSessionFactory =
    GeminiLiveSession Function(LlmRequest request);

/// Exception thrown when model capacity is exhausted.
class ResourceExhaustedModelException implements Exception {
  /// Creates a resource-exhausted exception with [message] and [statusCode].
  ResourceExhaustedModelException(this.message, {this.statusCode = 429});

  /// Error message describing the exhaustion condition.
  final String message;

  /// HTTP status code associated with this error (defaults to 429).
  final int? statusCode;

  @override
  String toString() {
    return 'ResourceExhaustedModelException: $message';
  }
}

/// Exception thrown when the model returned a malformed function call.
class MalformedFunctionCallException implements Exception {
  /// Creates a malformed function call exception with [message].
  MalformedFunctionCallException(this.message);

  /// Error message describing the malformed call.
  final String message;

  @override
  String toString() {
    return 'MalformedFunctionCallException: $message';
  }
}

void _normalizeMalformedFunctionCall(LlmResponse response) {
  if (response.finishReason == 'MALFORMED_FUNCTION_CALL' &&
      (response.content == null || response.content!.parts.isEmpty)) {
    response.errorCode ??= 'MALFORMED_FUNCTION_CALL';
    response.errorMessage ??= 'Model returned a malformed function call.';
  }
}

/// Google Gemini model adapter with REST, interactions, and live support.
///
/// ```dart
/// final model = Gemini(model: 'gemini-2.5-flash');
/// final agent = LlmAgent(
///   name: 'gemini_agent',
///   model: model,
///   instruction: 'Summarize the user request.',
/// );
/// ```
class Gemini extends BaseLlm {
  /// Creates a Gemini adapter for [model].
  Gemini({
    super.model = 'gemini-2.5-flash',
    this.useInteractionsApi = false,
    this.retryOptions,
    this.baseUrl,
    this.apiVersion,
    this.speechConfig,
    this.client,
    this.clientKwargs,
    this.cacheManager = const GeminiContextCacheManager(),
    this.environment,
    this.apiBackendOverride,
    this.interactionsInvoker,
    this.liveSessionFactory,
    this.liveWebSocketConnector,
    this.enableLiveWebSocket = true,
    this.restTransport,
    this.requestTimeout,
    this.streamIdleTimeout,
    this._generateHook,
  });

  /// Whether to route requests through the interactions API.
  final bool useInteractionsApi;

  /// Optional default retry options object or JSON-like map.
  final Object? retryOptions;

  /// Optional base URL override for Gemini REST endpoints.
  final String? baseUrl;

  /// Optional API version override (e.g. `'v1'`, `'v1beta'`).
  ///
  /// When unset, `GOOGLE_GENAI_API_VERSION` is consulted (treating `'beta'` as
  /// unset), and finally the Gemini Developer API defaults to `'v1beta'` while
  /// Vertex AI uses the SDK default.
  final String? apiVersion;

  /// Optional speech config used for live connections.
  final Object? speechConfig;

  /// Optional caller-supplied client instance.
  final Object? client;

  /// Optional client keyword arguments forwarded to the underlying Gemini client.
  final Map<String, Object?>? clientKwargs;

  /// Context cache manager used for cache-aware requests.
  final GeminiContextCacheManager cacheManager;

  /// Optional environment override for API keys and flags.
  final Map<String, String>? environment;

  /// Optional API backend override.
  final GoogleLLMVariant? apiBackendOverride;

  /// Optional interactions invoker override.
  final GeminiInteractionsInvoker? interactionsInvoker;

  /// Optional live session factory override.
  final GeminiLiveSessionFactory? liveSessionFactory;

  /// Optional WebSocket connector override for Gemini Live API connections.
  final GeminiWebSocketConnector? liveWebSocketConnector;

  /// Whether [connect] should open a [GeminiWebSocketLiveSession] when
  /// credentials or [liveWebSocketConnector] are available and no
  /// [liveSessionFactory] is provided.
  final bool enableLiveWebSocket;

  /// Optional REST transport override.
  final GeminiRestTransport? restTransport;

  /// Optional timeout for non-streaming REST requests and stream response headers.
  final Duration? requestTimeout;

  /// Optional idle timeout between SSE stream chunks.
  final Duration? streamIdleTimeout;

  final GeminiGenerateHook? _generateHook;

  late final GeminiRestTransport _defaultRestTransport =
      GeminiRestHttpTransport(
        requestTimeout:
            requestTimeout ?? GeminiRestHttpTransport.defaultRequestTimeout,
        streamIdleTimeout:
            streamIdleTimeout ??
            requestTimeout ??
            GeminiRestHttpTransport.defaultRequestTimeout,
      );

  GeminiRestTransport get _resolvedRestTransport =>
      restTransport ?? _defaultRestTransport;

  /// Returns a shallow clone of this [Gemini] adapter.
  Gemini clone() {
    return Gemini(
      model: model,
      useInteractionsApi: useInteractionsApi,
      retryOptions: retryOptions,
      baseUrl: baseUrl,
      apiVersion: apiVersion,
      speechConfig: speechConfig,
      client: client,
      clientKwargs: clientKwargs == null
          ? null
          : Map<String, Object?>.from(clientKwargs!),
      cacheManager: cacheManager,
      environment: environment == null
          ? null
          : Map<String, String>.from(environment!),
      apiBackendOverride: apiBackendOverride,
      interactionsInvoker: interactionsInvoker,
      liveSessionFactory: liveSessionFactory,
      liveWebSocketConnector: liveWebSocketConnector,
      enableLiveWebSocket: enableLiveWebSocket,
      restTransport: restTransport,
      requestTimeout: requestTimeout,
      streamIdleTimeout: streamIdleTimeout,
      generateHook: _generateHook,
    );
  }

  /// Resolved backend variant used for requests.
  GoogleLLMVariant get apiBackend =>
      apiBackendOverride ?? getGoogleLlmVariant(environment: environment);

  /// Resolves GCP metadata client defaults (such as `project`) when running on
  /// GCP with enterprise/Vertex AI mode enabled.
  Future<Map<String, Object?>> resolveGcpClientDefaults() {
    return getGcpClientDefaults(
      clientKwargs: clientKwargs,
      environment: environment,
    );
  }

  @override
  bool get supportsDynamicInstructionRouting => !useInteractionsApi;

  _NormalizedGeminiEndpoint get _normalizedEndpoint =>
      _normalizeGeminiEndpoint(baseUrl);

  String get _liveApiVersion =>
      _normalizedEndpoint.apiVersion ??
      (apiBackend == GoogleLLMVariant.vertexAi ? 'v1beta1' : 'v1alpha');

  /// Returns the explicitly configured API version, if any.
  ///
  /// Resolution order:
  ///   1. The [apiVersion] field set on this instance.
  ///   2. The `GOOGLE_GENAI_API_VERSION` environment variable. Its `'beta'`
  ///      value asks for each backend's beta version, which is what an unset
  ///      version gets, so it counts as unset.
  String? configuredApiVersion() {
    if (apiVersion != null && apiVersion!.isNotEmpty) {
      return apiVersion;
    }
    final Map<String, String> env = environment ?? readSystemEnvironment();
    final String? version = env['GOOGLE_GENAI_API_VERSION']?.trim();
    if (version == null || version.isEmpty || version == 'beta') {
      return null;
    }
    return version;
  }

  String? _rawConfiguredBaseUrl() {
    final Object? rawHttpOptions =
        clientKwargs?['http_options'] ?? clientKwargs?['httpOptions'];
    if (rawHttpOptions is HttpOptions &&
        rawHttpOptions.baseUrl != null &&
        rawHttpOptions.baseUrl!.isNotEmpty) {
      return rawHttpOptions.baseUrl;
    }
    if (rawHttpOptions is Map) {
      final String? configured = _stringValue(
        rawHttpOptions['base_url'] ?? rawHttpOptions['baseUrl'],
      );
      if (configured != null && configured.isNotEmpty) {
        return configured;
      }
    }
    return _normalizedEndpoint.baseUrl ?? baseUrl;
  }

  /// Returns whether tracking headers must leave out the hosting runtime tag.
  ///
  /// Subclasses or configurations whose requests go to a non-Google endpoint
  /// return `true`.
  bool excludeRuntimeTag() {
    final String? configuredBaseUrl = _rawConfiguredBaseUrl();
    if (configuredBaseUrl != null && configuredBaseUrl.isNotEmpty) {
      return !isGoogleApisUrl(configuredBaseUrl);
    }
    return false;
  }

  bool get _isVertexClient =>
      apiBackend == GoogleLLMVariant.vertexAi ||
      clientKwargs?['vertexai'] == true;

  /// Resolved client-level [HttpOptions] for standard Gemini requests.
  HttpOptions get clientHttpOptions {
    String? resolvedApiVersion =
        _normalizedEndpoint.apiVersion ?? configuredApiVersion();
    if (resolvedApiVersion == null && !_isVertexClient) {
      resolvedApiVersion = geminiDefaultApiVersion;
    }
    return buildAdkHttpOptions(
      clientKwargs: clientKwargs,
      retryOptions: _resolveRetryOptions(requestRetryOptions: null),
      apiVersion: resolvedApiVersion,
      baseUrl: _normalizedEndpoint.baseUrl,
      excludeRuntimeTag: excludeRuntimeTag(),
      environment: environment,
    );
  }

  /// Resolved client-level [HttpOptions] for Live API connections.
  HttpOptions get liveClientHttpOptions => buildAdkHttpOptions(
    clientKwargs: clientKwargs,
    apiVersion: _liveApiVersion,
    baseUrl: _normalizedEndpoint.baseUrl,
    excludeRuntimeTag: excludeRuntimeTag(),
    environment: environment,
  );

  @override
  LlmCapabilities get capabilities => LlmCapabilities(
    outputSchemaAndTools:
        apiBackend == GoogleLLMVariant.vertexAi && isGeminiModel(model),
    supportsAudioInput: true,
    supportsSystemInstruction: true,
  );

  /// Regex patterns supported by this adapter.
  static List<RegExp> supportedModels() {
    return <RegExp>[
      RegExp(r'gemini-.*'),
      RegExp(r'gemma-4.*'),
      RegExp(r'model-optimizer-.*'),
      RegExp(r'projects\/.+\/locations\/.+\/endpoints\/.+'),
      RegExp(
        r'projects\/.+\/locations\/.+\/publishers\/google\/models\/gemini.+',
      ),
    ];
  }

  /// Generates model responses for [request].
  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final LlmRequest prepared = request.sanitizedForModelCall();
    prepared.model = prepared.model ?? model;
    if (prepared.serviceTier == 'deferred' && stream) {
      throw ArgumentError(
        "serviceTier='deferred' cannot be used with streaming. A deferred request is queued to run on off-peak capacity and returns an interaction id rather than a result stream.",
      );
    }
    await _preprocessRequest(prepared);
    maybeAppendUserContent(prepared);
    final HttpOptions resolvedClientOptions = clientHttpOptions;
    final String? explicitApiVersion = explicitGeminiApiVersion(
      _rawConfiguredBaseUrl(),
      configuredApiVersion(),
    );
    final bool hasDefaultApiVersion =
        !_isVertexClient &&
        explicitApiVersion == null &&
        (resolvedClientOptions.apiVersion == null ||
            resolvedClientOptions.apiVersion == geminiDefaultApiVersion);
    final String? perRequestDefaultVersion = defaultGeminiApiVersion(
      isVertexAi: _isVertexClient,
      isDefaultApiVersion: hasDefaultApiVersion,
      explicitApiVersion: explicitApiVersion,
    );
    final String? resolvedApiVersion =
        explicitApiVersion ?? perRequestDefaultVersion;
    prepared.config.httpOptions ??= HttpOptions();
    if (resolvedApiVersion != null &&
        (prepared.config.httpOptions!.apiVersion == null ||
            prepared.config.httpOptions!.apiVersion!.isEmpty)) {
      prepared.config.httpOptions!.apiVersion = resolvedApiVersion;
    }
    prepared.config.httpOptions!.headers = _mergeTrackingHeaders(
      <String, String>{
        ...resolvedClientOptions.headers,
        ...prepared.config.httpOptions!.headers,
      },
    );

    CacheMetadata? cacheMetadata;
    if (!useInteractionsApi && prepared.cacheConfig != null) {
      final GeminiContextCacheManager activeCacheManager =
          resolvedApiVersion != null && cacheManager.apiVersion == null
          ? GeminiContextCacheManager(
              cacheClient: cacheManager.cacheClient,
              backend: cacheManager.backend,
              project: cacheManager.project,
              location: cacheManager.location,
              baseUrl: cacheManager.baseUrl,
              apiVersion: prepared.config.httpOptions?.apiVersion,
            )
          : cacheManager;
      cacheMetadata = await activeCacheManager.handleContextCaching(prepared);
    }

    if (_generateHook != null) {
      await for (final LlmResponse response in _generateHook(
        prepared,
        stream,
      )) {
        if (cacheMetadata != null) {
          cacheManager.populateCacheMetadataInResponse(response, cacheMetadata);
        }
        _normalizeMalformedFunctionCall(response);
        yield response;
      }
      return;
    }

    try {
      final String? apiKey = _resolveApiKey();
      final bool hasAuthHeader =
          prepared.config.httpOptions?.headers.keys.any(
            (String k) => k.toLowerCase() == 'authorization',
          ) ??
          false;
      final bool requiresApiKey =
          (!useInteractionsApi || interactionsInvoker == null) &&
          !hasAuthHeader;
      if (requiresApiKey && (apiKey == null || apiKey.isEmpty)) {
        throw StateError(
          'Gemini.generateContent requires GEMINI_API_KEY or GOOGLE_API_KEY to be set.',
        );
      }
      final HttpRetryOptions? resolvedRetryOptions =
          prepared.config.httpOptions?.retryOptions ??
          resolvedClientOptions.retryOptions ??
          _resolveRetryOptions(
            requestRetryOptions: prepared.config.httpOptions?.retryOptions,
          );
      final _NormalizedGeminiEndpoint endpoint = _normalizedEndpoint;
      final String? resolvedBaseUrl =
          resolvedClientOptions.baseUrl ?? endpoint.baseUrl;

      if (useInteractionsApi) {
        await for (final LlmResponse response in generateContentViaInteractions(
          llmRequest: prepared,
          stream: stream,
          invoker: interactionsInvoker,
          restTransport: interactionsInvoker == null
              ? _resolvedRestTransport
              : null,
          apiKey: apiKey,
          baseUrl: resolvedBaseUrl,
          apiVersion:
              endpoint.apiVersion ??
              prepared.config.httpOptions?.apiVersion ??
              resolvedClientOptions.apiVersion ??
              'v1beta',
          headers: prepared.config.httpOptions?.headers,
          retryOptions: resolvedRetryOptions,
          excludeRuntimeTag: excludeRuntimeTag(),
          environment: environment,
        )) {
          _normalizeMalformedFunctionCall(response);
          yield response;
        }
        return;
      }

      final String computedModel = prepared.model ?? model;
      final String apiVersion =
          endpoint.apiVersion ??
          prepared.config.httpOptions?.apiVersion ??
          resolvedClientOptions.apiVersion ??
          'v1beta';
      final Map<String, Object?> payload = _buildGenerateContentPayload(
        prepared,
      );

      if (stream) {
        final StreamingResponseAggregator aggregator =
            StreamingResponseAggregator();
        bool multipleCandidatesLogged = false;
        Object? lastUsageMetadata;
        await for (final Map<String, Object?> chunk
            in _resolvedRestTransport.streamGenerateContent(
              model: computedModel,
              apiKey: apiKey!,
              payload: payload,
              baseUrl: resolvedBaseUrl,
              apiVersion: apiVersion,
              headers: prepared.config.httpOptions?.headers,
              retryOptions: resolvedRetryOptions,
            )) {
          if (chunk['usageMetadata'] != null) {
            lastUsageMetadata = chunk['usageMetadata'];
          }
          final List<Object?> rawCandidates = _asList(chunk['candidates']);
          if (!multipleCandidatesLogged &&
              rawCandidates.isNotEmpty &&
              (rawCandidates.length > 1 ||
                  rawCandidates.any((Object? c) {
                    final Object? idx = _asMap(c)['index'];
                    return idx != null && idx != 0;
                  }))) {
            multipleCandidatesLogged = true;
            developer.log(
              'Multiple candidates found in streaming response but only the first one will be used.',
              name: 'adk_dart.models.gemini',
              level: 1000,
            );
          }
          final List<Object?> filteredCandidates = rawCandidates
              .where((Object? c) {
                final Object? idx = _asMap(c)['index'];
                return idx == null || idx == 0;
              })
              .toList(growable: false);
          if (rawCandidates.isNotEmpty && filteredCandidates.isEmpty) {
            continue;
          }
          final Map<String, Object?> modifiedChunk = rawCandidates.isEmpty
              ? chunk
              : <String, Object?>{...chunk, 'candidates': filteredCandidates};
          final LlmResponse response = _responseFromGeminiApi(
            modifiedChunk,
            fallbackModelVersion: computedModel,
          );
          await for (final LlmResponse aggregated in aggregator.processResponse(
            response,
          )) {
            final LlmResponse emitted = aggregated.copyWith();
            emitted.partial ??= true;
            if (cacheMetadata != null) {
              cacheManager.populateCacheMetadataInResponse(
                emitted,
                cacheMetadata,
              );
            }
            _normalizeMalformedFunctionCall(emitted);
            yield emitted;
          }
        }

        final LlmResponse? finalResponse = aggregator.close();
        if (finalResponse != null) {
          if (lastUsageMetadata != null) {
            finalResponse.usageMetadata = lastUsageMetadata;
          }
          finalResponse.partial ??= false;
          if (cacheMetadata != null) {
            cacheManager.populateCacheMetadataInResponse(
              finalResponse,
              cacheMetadata,
            );
          }
          _normalizeMalformedFunctionCall(finalResponse);
          yield finalResponse;
        }
      } else {
        final Map<String, Object?> rawResponse = await _resolvedRestTransport
            .generateContent(
              model: computedModel,
              apiKey: apiKey ?? '',
              payload: payload,
              baseUrl: resolvedBaseUrl,
              apiVersion: apiVersion,
              headers: prepared.config.httpOptions?.headers,
              retryOptions: resolvedRetryOptions,
            );
        final List<Object?> candidates = _asList(rawResponse['candidates']);
        if (candidates.length > 1) {
          developer.log(
            'Multiple candidates found in response but only the first one will be used.',
            name: 'adk_dart.models.gemini',
            level: 1000,
          );
        }
        final LlmResponse response = _responseFromGeminiApi(
          rawResponse,
          fallbackModelVersion: computedModel,
        );
        response.partial ??= false;
        if (cacheMetadata != null) {
          cacheManager.populateCacheMetadataInResponse(response, cacheMetadata);
        }
        _normalizeMalformedFunctionCall(response);
        yield response;
      }
    } catch (error) {
      if (error is GeminiRestApiException && error.statusCode == 429) {
        throw ResourceExhaustedModelException(error.message);
      }
      final String message = '$error';
      if (message.contains('429') ||
          message.toLowerCase().contains('resource_exhausted')) {
        throw ResourceExhaustedModelException(message);
      }
      rethrow;
    }
  }

  /// Creates a live-capable connection for [request].
  @override
  BaseLlmConnection connect(LlmRequest request) {
    final LlmRequest prepared = request.sanitizedForModelCall();
    prepared.model = prepared.model ?? model;
    if (speechConfig != null) {
      prepared.liveConnectConfig.speechConfig = speechConfig;
    }
    if (prepared.config.systemInstruction != null &&
        prepared.config.systemInstruction!.isNotEmpty) {
      prepared.liveConnectConfig.systemInstruction = Content(
        role: 'system',
        parts: <Part>[Part.text(prepared.config.systemInstruction!)],
      );
    }
    if (_isTransparentSessionResumption(
          prepared.liveConnectConfig.sessionResumption,
        ) &&
        apiBackend == GoogleLLMVariant.geminiApi) {
      throw ArgumentError(
        'Transparent session resumption is only supported for Vertex AI '
        'backend. Please use Vertex AI backend.',
      );
    }
    prepared.liveConnectConfig.tools = prepared.config.tools
        ?.map((ToolDeclaration tool) => tool.copyWith())
        .toList();
    if (prepared.config.thinkingConfig != null) {
      prepared.liveConnectConfig.thinkingConfig =
          prepared.config.thinkingConfig;
    }
    if (prepared.config.safetySettings?.isNotEmpty == true &&
        prepared.liveConnectConfig.safetySettings == null) {
      prepared.liveConnectConfig.safetySettings =
          prepared.config.safetySettings;
    }

    // ADK adds its tracking headers only to clients it builds, so a
    // caller-supplied client lacks them. Caller http_options headers replace
    // the client's headers of the same name, which would drop ADK's tags, so
    // those need them merged in too.
    if (client != null || prepared.liveConnectConfig.httpOptions != null) {
      final HttpOptions? originalOptions = request.liveConnectConfig.httpOptions;
      final HttpOptions? existingOptions =
          prepared.liveConnectConfig.httpOptions;
      final HttpOptions? copiedOptions = existingOptions?.copyWith();
      final String? preservedBaseUrl =
          originalOptions?.baseUrl ?? existingOptions?.baseUrl;
      if (copiedOptions != null && preservedBaseUrl != null) {
        copiedOptions.baseUrl = preservedBaseUrl;
      }
      final Object merged = mergeTrackingHttpOptions(
        httpOptions: copiedOptions,
        excludeRuntimeTag: excludeRuntimeTag(),
        environment: environment,
      );
      if (merged is HttpOptions) {
        if (preservedBaseUrl != null && merged.baseUrl == null) {
          merged.baseUrl = preservedBaseUrl;
        }
        final String? explicitApiVersion = explicitGeminiApiVersion(
          _rawConfiguredBaseUrl(),
          configuredApiVersion(),
        );
        final String? requestApiVersion = defaultGeminiApiVersion(
          isVertexAi: _isVertexClient,
          isDefaultApiVersion: explicitApiVersion == null,
          explicitApiVersion: explicitApiVersion,
        );
        final HttpOptions? versioned = withDefaultApiVersion(
          merged,
          requestApiVersion,
        );
        if (versioned != null && preservedBaseUrl != null && versioned.baseUrl == null) {
          versioned.baseUrl = preservedBaseUrl;
        }
        prepared.liveConnectConfig.httpOptions = versioned ?? merged;
      }
    }

    GeminiLiveSession? resolvedLiveSession = liveSessionFactory?.call(
      prepared,
    );
    if (resolvedLiveSession == null &&
        enableLiveWebSocket &&
        _generateHook == null &&
        restTransport == null) {
      resolvedLiveSession = _buildDefaultLiveWebSocketSession(prepared);
    }

    return GeminiLlmConnection(
      model: this,
      initialRequest: prepared,
      liveSession: resolvedLiveSession,
      apiBackend: apiBackend,
      modelVersion: prepared.model,
    );
  }

  GeminiLiveSession? _buildDefaultLiveWebSocketSession(LlmRequest prepared) {
    final Map<String, String> env = environment ?? readSystemEnvironment();
    final GoogleLLMVariant variant = apiBackend;
    final String? effectiveBaseUrl =
        prepared.liveConnectConfig.httpOptions?.baseUrl ??
        _normalizedEndpoint.baseUrl;
    final String? effectiveApiVersion =
        prepared.liveConnectConfig.httpOptions?.apiVersion ??
        apiVersion ??
        _normalizedEndpoint.apiVersion ??
        ((variant == GoogleLLMVariant.geminiApi &&
                (prepared.liveConnectConfig.enableAffectiveDialog == true ||
                    prepared.liveConnectConfig.proactivity != null))
            ? 'v1alpha'
            : null);

    if (variant == GoogleLLMVariant.geminiApi) {
      final String? apiKey = _resolveApiKey();
      if ((apiKey == null || apiKey.isEmpty) &&
          liveWebSocketConnector == null) {
        return null;
      }
      final Uri endpoint = GeminiWebSocketLiveSession.buildEndpoint(
        apiBackend: variant,
        apiKey: apiKey,
        apiVersion: effectiveApiVersion,
        baseUrl: effectiveBaseUrl,
      );
      return GeminiWebSocketLiveSession(
        endpoint: endpoint,
        initialRequest: prepared,
        apiBackend: variant,
        headers: prepared.liveConnectConfig.httpOptions?.headers,
        webSocketConnector: liveWebSocketConnector,
      );
    }

    final String? token =
        env['GOOGLE_OAUTH_ACCESS_TOKEN'] ??
        env['GOOGLE_ACCESS_TOKEN'] ??
        env['ACCESS_TOKEN'];
    if ((token == null || token.isEmpty) && liveWebSocketConnector == null) {
      return null;
    }
    final String? project = env['GOOGLE_CLOUD_PROJECT'];
    final String location = env['GOOGLE_CLOUD_LOCATION'] ?? 'us-central1';
    final Uri endpoint = GeminiWebSocketLiveSession.buildEndpoint(
      apiBackend: variant,
      apiVersion: effectiveApiVersion,
      baseUrl: effectiveBaseUrl,
      project: project,
      location: location,
    );
    final Map<String, String> headers = <String, String>{
      ...?prepared.liveConnectConfig.httpOptions?.headers,
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
    return GeminiWebSocketLiveSession(
      endpoint: endpoint,
      initialRequest: prepared,
      apiBackend: variant,
      project: project,
      location: location,
      headers: headers.isEmpty ? null : headers,
      webSocketConnector: liveWebSocketConnector,
    );
  }

  String? _resolveApiKey() {
    final Map<String, String> env = environment ?? readSystemEnvironment();
    final String? key = env['GEMINI_API_KEY'] ?? env['GOOGLE_API_KEY'];
    if (key == null || key.isEmpty) {
      return null;
    }
    return key;
  }

  HttpRetryOptions? _resolveRetryOptions({
    required HttpRetryOptions? requestRetryOptions,
  }) {
    if (requestRetryOptions != null) {
      return requestRetryOptions;
    }
    final Object? configured = retryOptions;
    if (configured is HttpRetryOptions) {
      return configured.copyWith();
    }
    if (configured is Map) {
      final Map<String, Object?> map = configured.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
      return HttpRetryOptions(
        attempts: _intValue(map['attempts']),
        initialDelay: _doubleValue(map['initialDelay'] ?? map['initial_delay']),
        maxDelay: _doubleValue(map['maxDelay'] ?? map['max_delay']),
        expBase: _doubleValue(map['expBase'] ?? map['exp_base']),
        httpStatusCodes: _coerceIntList(
          map['httpStatusCodes'] ?? map['http_status_codes'],
        ),
      );
    }
    return null;
  }

  Future<void> _adaptComputerUseTool(LlmRequest request) async {
    Future<Object> Function(Function original) convertWaitToWait5Seconds() {
      return (Function waitFunc) async {
        return (dynamic toolContext) async {
          return await Function.apply(waitFunc, <Object?>[5], <Symbol, Object?>{
            #toolContext: toolContext,
          });
        };
      };
    }

    final Object? waitTool = request.toolsDict['wait'];
    await ComputerUseToolset.adaptComputerUseTool(
      methodName: 'wait',
      adapterFunc: convertWaitToWait5Seconds(),
      llmRequest: request,
    );
    if (waitTool != null && request.toolsDict.containsKey('wait_5_seconds')) {
      request.toolsDict['wait'] = waitTool as dynamic;
    }
  }

  Future<void> _preprocessRequest(LlmRequest request) async {
    if (apiBackend == GoogleLLMVariant.geminiApi) {
      request.config.labels = <String, String>{};
      for (final Content content in request.contents) {
        for (final Part part in content.parts) {
          if (part.inlineData != null && part.inlineData!.displayName != null) {
            part.inlineData = part.inlineData!.copyWith(displayName: null);
          }
          if (part.fileData != null && part.fileData!.displayName != null) {
            part.fileData = part.fileData!.copyWith(displayName: null);
          }
        }
      }
    }

    final List<ToolDeclaration>? tools = request.config.tools;
    if (tools != null && tools.isNotEmpty) {
      if (!useInteractionsApi) {
        warnIfAnyModeWithGroundingOnlyTools(request.config);
      }
      if (apiBackend == GoogleLLMVariant.geminiApi &&
          !useInteractionsApi &&
          _mixesServerSideAndFunctionTools(request.config) &&
          !_isGemini1Or2Model(request.model ?? model)) {
        _enableServerSideToolInvocations(request.config);
      }
      if (tools.any((ToolDeclaration tool) => tool.computerUse != null)) {
        request.config.systemInstruction = null;
        await _adaptComputerUseTool(request);
      }
    }
    if (tools != null &&
        tools.any(
          (ToolDeclaration tool) => tool.functionDeclarations.isNotEmpty,
        ) &&
        isGemini1Model(request.model ?? model)) {
      request.config.responseSchema = null;
      request.config.responseJsonSchema = null;
      if (request.config.responseMimeType == 'application/json') {
        request.config.responseMimeType = null;
      }
    }

    for (final Content content in request.contents) {
      if (content.parts.isEmpty) {
        continue;
      }
      final List<Part> newParts = <Part>[];
      for (final Part part in content.parts) {
        if (part.inlineData != null) {
          newParts.add(asSafePartForLlm(part, 'file'));
        } else {
          newParts.add(part);
        }
      }
      content.parts = newParts;
    }
  }

  static bool _isTransparentSessionResumption(Object? sessionResumption) {
    if (sessionResumption == null) {
      return false;
    }
    if (sessionResumption is Map) {
      return sessionResumption['transparent'] == true;
    }
    try {
      final dynamic dyn = sessionResumption;
      return dyn.transparent == true;
    } catch (_) {
      return false;
    }
  }

  Map<String, String> _mergeTrackingHeaders(Map<String, String>? headers) {
    return mergeTrackingHeaders(
      headers,
      excludeRuntimeTag: excludeRuntimeTag(),
      environment: environment,
    );
  }

  Map<String, Object?> _buildGenerateContentPayload(LlmRequest request) {
    return toGenerateContentBody(
      request,
      vertexai: _isVertexClient,
      environment: environment,
    ).cast<String, Object?>();
  }

  LlmResponse _responseFromGeminiApi(
    Map<String, Object?> responseMap, {
    required String fallbackModelVersion,
  }) {
    final String modelVersion =
        _stringValue(responseMap['modelVersion']) ?? fallbackModelVersion;
    final Object? usageMetadata = _nullableMap(responseMap['usageMetadata']);
    final Object? responseGroundingMetadata =
        _nullableMap(responseMap['groundingMetadata']) ??
        responseMap['groundingMetadata'];
    final String? interactionId =
        _stringValue(responseMap['interactionId']) ??
        _stringValue(responseMap['interaction_id']);
    final List<Object?> candidates = _asList(responseMap['candidates']);

    if (candidates.isNotEmpty) {
      final Map<String, Object?> candidate = _asMap(candidates.first);
      final Content? content = _parseContent(_asMap(candidate['content']));
      final String? finishReason = _stringValue(candidate['finishReason']);
      final Object? groundingMetadata =
          _nullableMap(candidate['groundingMetadata']) ??
          candidate['groundingMetadata'] ??
          responseGroundingMetadata;
      final Object? urlContextMetadata =
          _nullableMap(candidate['urlContextMetadata']) ??
          candidate['urlContextMetadata'] ??
          _nullableMap(candidate['url_context_metadata']) ??
          candidate['url_context_metadata'];
      final bool hasContent = content != null && content.parts.isNotEmpty;
      if (hasContent || finishReason == 'STOP') {
        return LlmResponse(
          modelVersion: modelVersion,
          content: content,
          finishReason: finishReason,
          usageMetadata: usageMetadata,
          citationMetadata: _nullableMap(candidate['citationMetadata']),
          groundingMetadata: groundingMetadata,
          urlContextMetadata: urlContextMetadata,
          avgLogprobs: _doubleValue(candidate['avgLogprobs']),
          logprobsResult:
              _nullableMap(candidate['logprobsResult']) ??
              candidate['logprobsResult'],
          interactionId: interactionId,
        );
      }

      return LlmResponse(
        modelVersion: modelVersion,
        errorCode: finishReason,
        errorMessage: _stringValue(candidate['finishMessage']),
        usageMetadata: usageMetadata,
        finishReason: finishReason,
        citationMetadata: _nullableMap(candidate['citationMetadata']),
        groundingMetadata: groundingMetadata,
        urlContextMetadata: urlContextMetadata,
        avgLogprobs: _doubleValue(candidate['avgLogprobs']),
        logprobsResult:
            _nullableMap(candidate['logprobsResult']) ??
            candidate['logprobsResult'],
        interactionId: interactionId,
      );
    }

    final Map<String, Object?> promptFeedback = _asMap(
      responseMap['promptFeedback'],
    );
    if (promptFeedback.isNotEmpty) {
      return LlmResponse(
        modelVersion: modelVersion,
        errorCode: _stringValue(promptFeedback['blockReason']),
        errorMessage: _stringValue(promptFeedback['blockReasonMessage']),
        usageMetadata: usageMetadata,
        groundingMetadata: responseGroundingMetadata,
        interactionId: interactionId,
      );
    }

    return LlmResponse(
      modelVersion: modelVersion,
      content: Content(role: 'model', parts: <Part>[]),
      usageMetadata: usageMetadata,
      groundingMetadata: responseGroundingMetadata,
      interactionId: interactionId,
    );
  }

  Content? _parseContent(Map<String, Object?> contentMap) {
    if (contentMap.isEmpty) {
      return null;
    }
    final List<Object?> partsRaw = _asList(contentMap['parts']);
    final List<Part> parts = partsRaw
        .map(_parsePart)
        .whereType<Part>()
        .toList(growable: false);
    if (parts.isEmpty) {
      return null;
    }
    return Content(
      role: _stringValue(contentMap['role']) ?? 'model',
      parts: parts,
    );
  }

  Part? _parsePart(Object? rawPart) {
    final Map<String, Object?> partMap = _asMap(rawPart);
    if (partMap.isEmpty) {
      return null;
    }
    final List<int>? thoughtSignature = _decodeThoughtSignature(
      partMap['thoughtSignature'] ?? partMap['thought_signature'],
    );

    if (partMap.containsKey('text')) {
      final Object? rawText = partMap['text'];
      final String text = rawText == null ? '' : '$rawText';
      if (text.isEmpty &&
          thoughtSignature == null &&
          partMap['thought'] != true) {
        return null;
      }
      return Part.text(
        text,
        thought: partMap['thought'] == true,
        thoughtSignature: thoughtSignature,
      );
    }

    final Map<String, Object?> functionCall = _asMap(partMap['functionCall']);
    if (functionCall.isNotEmpty) {
      final String name = _stringValue(functionCall['name']) ?? '';
      final JsonMap args = _coerceJsonMap(functionCall['args']);
      final List<Map<String, Object?>>? partialArgs = _coercePartialArgs(
        functionCall['partialArgs'] ??
            functionCall['partial_args'] ??
            args['partialArgs'] ??
            args['partial_args'],
      );
      final bool? willContinue = _coerceBool(
        functionCall['willContinue'] ??
            functionCall['will_continue'] ??
            args['willContinue'] ??
            args['will_continue'],
      );
      if (name.isNotEmpty || partialArgs != null || willContinue != null) {
        return Part.fromFunctionCall(
          name: name,
          args: args,
          id:
              _stringValue(functionCall['id']) ??
              _stringValue(functionCall['callId']) ??
              _stringValue(functionCall['call_id']),
          partialArgs: partialArgs,
          willContinue: willContinue,
          thoughtSignature: thoughtSignature,
        );
      }
    }

    final Map<String, Object?> functionResponse = _asMap(
      partMap['functionResponse'],
    );
    if (functionResponse.isNotEmpty) {
      final String? name = _stringValue(functionResponse['name']);
      if (name != null && name.isNotEmpty) {
        final Part parsed = Part.fromFunctionResponse(
          name: name,
          response: _coerceFunctionResponse(functionResponse['response']),
          id:
              _stringValue(functionResponse['id']) ??
              _stringValue(functionResponse['callId']) ??
              _stringValue(functionResponse['call_id']),
        );
        if (thoughtSignature == null) {
          return parsed;
        }
        return parsed.copyWith(thoughtSignature: thoughtSignature);
      }
    }

    final Map<String, Object?> inlineData = _asMap(partMap['inlineData']);
    if (inlineData.isNotEmpty) {
      final String? mimeType = _stringValue(inlineData['mimeType']);
      final String? encodedData = _stringValue(inlineData['data']);
      if (mimeType != null && encodedData != null) {
        final Part parsed = Part.fromInlineData(
          mimeType: mimeType,
          data: _decodeBase64(encodedData),
          displayName: _stringValue(inlineData['displayName']),
        );
        if (thoughtSignature == null) {
          return parsed;
        }
        return parsed.copyWith(thoughtSignature: thoughtSignature);
      }
    }

    final Map<String, Object?> fileData = _asMap(partMap['fileData']);
    if (fileData.isNotEmpty) {
      final String? fileUri = _stringValue(fileData['fileUri']);
      if (fileUri != null && fileUri.isNotEmpty) {
        final Part parsed = Part.fromFileData(
          fileUri: fileUri,
          mimeType: _stringValue(fileData['mimeType']),
          displayName: _stringValue(fileData['displayName']),
        );
        if (thoughtSignature == null) {
          return parsed;
        }
        return parsed.copyWith(thoughtSignature: thoughtSignature);
      }
    }

    final Object? executableCode =
        partMap['executableCode'] ?? partMap['executable_code'];
    if (executableCode != null) {
      return Part(
        executableCode: executableCode,
        thoughtSignature: thoughtSignature,
      );
    }

    final Object? codeExecutionResult =
        partMap['codeExecutionResult'] ?? partMap['code_execution_result'];
    if (codeExecutionResult != null) {
      return Part(
        codeExecutionResult: codeExecutionResult,
        thoughtSignature: thoughtSignature,
      );
    }

    return null;
  }

  JsonMap _coerceJsonMap(Object? value) {
    if (value is Map) {
      return value.map((Object? key, Object? item) => MapEntry('$key', item));
    }
    if (value is String && value.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(value);
        if (decoded is Map) {
          return decoded.map(
            (Object? key, Object? item) => MapEntry('$key', item),
          );
        }
      } catch (_) {
        return const <String, dynamic>{};
      }
    }
    return const <String, dynamic>{};
  }

  JsonMap _coerceFunctionResponse(Object? value) {
    if (value is Map) {
      return value.map((Object? key, Object? item) => MapEntry('$key', item));
    }
    if (value is String && value.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(value);
        if (decoded is Map) {
          return decoded.map(
            (Object? key, Object? item) => MapEntry('$key', item),
          );
        }
      } catch (_) {
        return <String, dynamic>{'result': value};
      }
      return <String, dynamic>{'result': value};
    }
    if (value == null) {
      return const <String, dynamic>{};
    }
    return <String, dynamic>{'result': value};
  }

  List<Map<String, Object?>>? _coercePartialArgs(Object? value) {
    if (value is! List) {
      return null;
    }
    final List<Map<String, Object?>> output = <Map<String, Object?>>[];
    for (final Object? item in value) {
      if (item is Map<String, Object?>) {
        output.add(Map<String, Object?>.from(item));
        continue;
      }
      if (item is Map) {
        output.add(
          item.map((Object? key, Object? entry) => MapEntry('$key', entry)),
        );
      }
    }
    if (output.isEmpty) {
      return null;
    }
    return output;
  }

  bool? _coerceBool(Object? value) {
    if (value is bool) {
      return value;
    }
    if (value is String) {
      final String normalized = value.trim().toLowerCase();
      if (normalized == 'true' || normalized == '1') {
        return true;
      }
      if (normalized == 'false' || normalized == '0') {
        return false;
      }
    }
    if (value is num) {
      if (value == 1) {
        return true;
      }
      if (value == 0) {
        return false;
      }
    }
    return null;
  }

  List<int>? _decodeThoughtSignature(Object? value) {
    if (value is List) {
      final List<int> bytes = <int>[];
      for (final Object? item in value) {
        if (item is num) {
          bytes.add(item.toInt());
        }
      }
      if (bytes.isEmpty) {
        return null;
      }
      return bytes;
    }
    final String? encoded = _stringValue(value);
    if (encoded == null || encoded.isEmpty) {
      return null;
    }
    try {
      return base64Decode(encoded);
    } catch (_) {
      try {
        return base64Url.decode(base64Url.normalize(encoded));
      } catch (_) {
        return null;
      }
    }
  }

  List<int> _decodeBase64(String encoded) {
    try {
      return base64Decode(encoded);
    } catch (_) {
      return const <int>[];
    }
  }
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return const <String, Object?>{};
}

List<Object?> _asList(Object? value) {
  if (value is List) {
    return value.cast<Object?>();
  }
  return const <Object?>[];
}

Map<String, Object?>? _nullableMap(Object? value) {
  final Map<String, Object?> map = _asMap(value);
  if (map.isEmpty) {
    return null;
  }
  return map;
}

String? _stringValue(Object? value) {
  if (value == null) {
    return null;
  }
  final String text = '$value';
  if (text.isEmpty) {
    return null;
  }
  return text;
}

int? _intValue(Object? value) {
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

double? _doubleValue(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

List<int> _coerceIntList(Object? value) {
  if (value is! List) {
    return const <int>[];
  }
  final List<int> output = <int>[];
  for (final Object? item in value) {
    if (item is int) {
      output.add(item);
    } else if (item is num) {
      output.add(item.toInt());
    } else if (item is String) {
      final int? parsed = int.tryParse(item);
      if (parsed != null) {
        output.add(parsed);
      }
    }
  }
  return output;
}

class _NormalizedGeminiEndpoint {
  const _NormalizedGeminiEndpoint({this.baseUrl, this.apiVersion});

  final String? baseUrl;
  final String? apiVersion;
}

_NormalizedGeminiEndpoint _normalizeGeminiEndpoint(String? baseUrl) {
  final (String? normalized, String? version) =
      normalizeBaseUrlAndApiVersion(baseUrl);
  return _NormalizedGeminiEndpoint(baseUrl: normalized, apiVersion: version);
}

/// Returns whether every configured tool in [tools] is a built-in grounding
/// tool (with no function declarations, code execution, or computer use).
bool isInternalGroundingOnlyTools(List<ToolDeclaration> tools) {
  bool hasGroundingTool = false;
  for (final ToolDeclaration tool in tools) {
    final bool hasNonGrounding =
        tool.functionDeclarations.isNotEmpty ||
        tool.codeExecution != null ||
        tool.computerUse != null;
    if (hasNonGrounding) {
      return false;
    }
    final bool hasGrounding =
        tool.retrieval != null ||
        tool.googleSearch != null ||
        tool.googleSearchRetrieval != null ||
        tool.enterpriseWebSearch != null ||
        tool.googleMaps != null ||
        tool.urlContext != null ||
        tool.fileSearch != null;
    if (hasGrounding) {
      hasGroundingTool = true;
    }
  }
  return hasGroundingTool;
}

/// Logs a warning when [FunctionCallingConfigMode.any] is paired exclusively
/// with built-in grounding tools in [config].
///
/// Returns `true` if a warning was emitted.
bool warnIfAnyModeWithGroundingOnlyTools(GenerateContentConfig config) {
  final FunctionCallingConfigMode? mode =
      config.toolConfig?.functionCallingConfig?.mode;
  final List<ToolDeclaration>? tools = config.tools;
  if (mode != FunctionCallingConfigMode.any ||
      tools == null ||
      tools.isEmpty ||
      !isInternalGroundingOnlyTools(tools)) {
    return false;
  }
  developer.log(
    'FunctionCallingConfigMode.any is configured, but the request only '
    'contains built-in grounding tools and no function declarations. ANY mode '
    'forces function calls and can cause built-in grounding loops '
    '(e.g., TOO_MANY_TOOL_CALLS), empty responses, or missing grounding '
    'metadata. Use FunctionCallingConfigMode.auto (the default) or omit '
    'functionCallingConfig (and clear allowedFunctionNames if set), and guide '
    'grounding behavior via agent instructions.',
    name: 'google_adk.models.google_llm',
    level: 900,
  );
  return true;
}

final Expando<String> _httpOptionsBaseUrl = Expando<String>(
  '_adk_http_options_base_url',
);

/// Extension providing client-level base URL metadata on [HttpOptions].
extension GeminiHttpOptionsBaseUrl on HttpOptions {
  /// Optional base URL override for Gemini client HTTP options.
  String? get baseUrl => _httpOptionsBaseUrl[this];

  set baseUrl(String? value) {
    _httpOptionsBaseUrl[this] = value;
  }
}

HttpRetryOptions? _coerceHttpRetryOptions(Object? raw) {
  if (raw == null) {
    return null;
  }
  if (raw is HttpRetryOptions) {
    return raw.copyWith();
  }
  if (raw is Map) {
    final Map<String, Object?> map = raw.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
    return HttpRetryOptions(
      attempts: _intValue(map['attempts']),
      initialDelay: _doubleValue(map['initialDelay'] ?? map['initial_delay']),
      maxDelay: _doubleValue(map['maxDelay'] ?? map['max_delay']),
      expBase: _doubleValue(map['expBase'] ?? map['exp_base']),
      httpStatusCodes: _coerceIntList(
        map['httpStatusCodes'] ?? map['http_status_codes'],
      ),
    );
  }
  return null;
}

Map<String, String> _coerceStringHeaders(Object? raw) {
  if (raw is Map) {
    final Map<String, String> headers = <String, String>{};
    raw.forEach((Object? key, Object? value) {
      if (key != null && value != null) {
        headers['$key'] = '$value';
      }
    });
    return headers;
  }
  return <String, String>{};
}

/// Builds [HttpOptions] by merging caller [clientKwargs] `http_options` with
/// ADK defaults and tracking headers.
HttpOptions buildAdkHttpOptions({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? defaultHeaders,
  HttpRetryOptions? retryOptions,
  String? apiVersion,
  String? baseUrl,
  bool excludeRuntimeTag = false,
  Map<String, String>? environment,
}) {
  final Object? rawHttpOptions =
      clientKwargs?['http_options'] ?? clientKwargs?['httpOptions'];
  final Map<String, String> mergedHeaders = <String, String>{
    ...?defaultHeaders,
  };
  HttpRetryOptions? resolvedRetryOptions;
  String? resolvedApiVersion;
  String? resolvedBaseUrl;

  if (rawHttpOptions is HttpOptions) {
    mergedHeaders.addAll(rawHttpOptions.headers);
    resolvedRetryOptions = rawHttpOptions.retryOptions?.copyWith();
    resolvedApiVersion = rawHttpOptions.apiVersion;
    resolvedBaseUrl = rawHttpOptions.baseUrl;
  } else if (rawHttpOptions is Map) {
    final Map<String, Object?> map = rawHttpOptions.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
    mergedHeaders.addAll(_coerceStringHeaders(map['headers']));
    resolvedRetryOptions = _coerceHttpRetryOptions(
      map['retry_options'] ?? map['retryOptions'],
    );
    resolvedApiVersion = _stringValue(map['api_version'] ?? map['apiVersion']);
    resolvedBaseUrl = _stringValue(map['base_url'] ?? map['baseUrl']);
  }

  resolvedRetryOptions ??= retryOptions?.copyWith();
  resolvedApiVersion ??= apiVersion;
  resolvedBaseUrl ??= baseUrl;

  final HttpOptions built = HttpOptions(
    retryOptions: resolvedRetryOptions,
    headers: mergeTrackingHeaders(
      mergedHeaders,
      excludeRuntimeTag: excludeRuntimeTag,
      environment: environment,
    ),
    apiVersion: resolvedApiVersion,
  );
  built.baseUrl = resolvedBaseUrl;
  return built;
}

/// Returns a copy of [clientKwargs] with ADK HTTP options and tracking headers
/// merged into `http_options`.
Map<String, Object?> withAdkHttpOptions({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? defaultHeaders,
  HttpRetryOptions? retryOptions,
  String? apiVersion,
  String? baseUrl,
  bool excludeRuntimeTag = false,
  Map<String, String>? environment,
}) {
  final HttpOptions resolved = buildAdkHttpOptions(
    clientKwargs: clientKwargs,
    defaultHeaders: defaultHeaders,
    retryOptions: retryOptions,
    apiVersion: apiVersion,
    baseUrl: baseUrl,
    excludeRuntimeTag: excludeRuntimeTag,
    environment: environment,
  );
  final Map<String, Object?> mergedKwargs = <String, Object?>{...?clientKwargs};
  mergedKwargs.remove('httpOptions');
  mergedKwargs['http_options'] = resolved;
  return mergedKwargs;
}

bool _mixesServerSideAndFunctionTools(GenerateContentConfig config) {
  final List<ToolDeclaration>? tools = config.tools;
  if (tools == null || tools.isEmpty) {
    return false;
  }
  final bool hasFunctionDecl = tools.any(
    (ToolDeclaration tool) => tool.functionDeclarations.isNotEmpty,
  );
  if (!hasFunctionDecl) {
    return false;
  }
  return tools.any(
    (ToolDeclaration tool) =>
        tool.googleSearch != null ||
        tool.googleMaps != null ||
        tool.urlContext != null ||
        tool.fileSearch != null ||
        tool.codeExecution != null,
  );
}

void _enableServerSideToolInvocations(GenerateContentConfig config) {
  if (config.toolConfig?.includeServerSideToolInvocations != null) {
    return;
  }
  config.toolConfig = (config.toolConfig ?? LlmToolConfig()).copyWith(
    includeServerSideToolInvocations: true,
  );
}

bool _isGemini1Or2Model(String? modelName) {
  if (modelName == null || modelName.isEmpty) {
    return false;
  }
  final String extracted = extractModelName(modelName);
  return extracted.startsWith('gemini-') && !isGeminiMajorOrNewer(extracted, 3);
}

/// Backward-compatible alias for [Gemini].
typedef GoogleLlm = Gemini;
