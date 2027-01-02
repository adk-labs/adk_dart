/// Gemini context-cache lifecycle management helpers.
library;

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import '../agents/context_cache_config.dart';
import '../types/content.dart';
import '../utils/genai_api_version.dart';
import 'cache_metadata.dart';
import 'llm_request.dart';
import 'llm_response.dart';

const int _gemini25MinCacheTokens = 2048;
const int _gemini3MinCacheTokens = 4096;
const List<String> _explicitCachingUnsupportedSubstrings = <String>[
  'does not support explicit context caching',
  'explicit caching is not supported for ',
  'is not supported for context caching',
];
final Set<String> _modelsWithoutExplicitCaching = <String>{};

/// Clears the in-memory set of `(scope, model)` entries that reported explicit
/// context caching as unsupported.
///
/// Intended for test isolation.
void clearExplicitCachingRefusalCacheForTest() {
  _modelsWithoutExplicitCaching.clear();
}

int? _minimumCacheTokens(String? model) {
  final String raw = model ?? '';
  final String modelName = raw.contains('/') ? raw.split('/').last : raw;
  if (modelName.startsWith('gemini-2.5-')) {
    return _gemini25MinCacheTokens;
  }
  if (modelName.startsWith('gemini-3')) {
    return _gemini3MinCacheTokens;
  }
  return null;
}

bool _isExplicitCachingUnsupported(Object error) {
  final String message = '$error'.toLowerCase();
  return _explicitCachingUnsupportedSubstrings.any(
    (String phrase) => message.contains(phrase),
  );
}

/// Result returned by cache creation calls.
class GeminiCreatedCache {
  /// Creates a cache creation result for [name].
  GeminiCreatedCache({required this.name});

  /// Created cache resource name.
  final String name;
}

/// Client contract for Gemini context cache operations.
abstract class GeminiCacheClient {
  /// Creates a context cache from [contents] and related request metadata.
  Future<GeminiCreatedCache> createCache({
    required String model,
    required List<Content> contents,
    required String ttl,
    required String displayName,
    String? systemInstruction,
    List<ToolDeclaration>? tools,
    LlmToolConfig? toolConfig,
  });

  /// Deletes a cache by [cacheName].
  Future<void> deleteCache({required String cacheName});
}

/// Optional extension of [GeminiCacheClient] supporting per-request [HttpOptions].
abstract class GeminiVersionedCacheClient implements GeminiCacheClient {
  /// Creates a context cache with optional [httpOptions] (including `apiVersion`).
  Future<GeminiCreatedCache> createCacheWithHttpOptions({
    required String model,
    required List<Content> contents,
    required String ttl,
    required String displayName,
    String? systemInstruction,
    List<ToolDeclaration>? tools,
    LlmToolConfig? toolConfig,
    HttpOptions? httpOptions,
  });

  /// Deletes a cache by [cacheName] with optional [httpOptions].
  Future<void> deleteCacheWithHttpOptions({
    required String cacheName,
    HttpOptions? httpOptions,
  });
}

/// Concrete REST-backed [GeminiCacheClient] supporting both Gemini API and
/// Vertex AI `cachedContents` endpoints.
class RestGeminiCacheClient implements GeminiVersionedCacheClient {
  /// Creates a REST-backed Gemini cache client.
  RestGeminiCacheClient({
    this.apiKey,
    this.project,
    this.location,
    this.baseUrl,
    this.apiVersion = 'v1beta',
    this._httpClient,
    this.headers = const <String, String>{},
  });

  /// Optional Gemini API key (uses `x-goog-api-key` when set).
  final String? apiKey;

  /// Optional GCP project for Vertex AI `cachedContents`.
  final String? project;

  /// Optional GCP location for Vertex AI `cachedContents`.
  final String? location;

  /// Optional base URL override.
  final String? baseUrl;

  /// Default API version (`'v1beta'` for Gemini API, `'v1'` for Vertex AI).
  final String apiVersion;

  /// Extra HTTP headers (e.g. `Authorization: Bearer <token>`).
  final Map<String, String> headers;

  final http.Client? _httpClient;

  Uri _resolveCollectionUri({HttpOptions? httpOptions}) {
    final String version = httpOptions?.apiVersion ?? apiVersion;
    if (baseUrl != null && baseUrl!.isNotEmpty) {
      final String root = baseUrl!.endsWith('/') ? baseUrl! : '$baseUrl/';
      return Uri.parse(root).resolve('$version/cachedContents');
    }
    if (project != null &&
        project!.isNotEmpty &&
        location != null &&
        location!.isNotEmpty) {
      final String host = location == 'global'
          ? 'aiplatform.googleapis.com'
          : '$location-aiplatform.googleapis.com';
      return Uri.parse(
        'https://$host/v1/projects/$project/locations/$location/cachedContents',
      );
    }
    return Uri.parse(
      'https://generativelanguage.googleapis.com/$version/cachedContents',
    );
  }

  Map<String, String> _buildHeaders({HttpOptions? httpOptions}) {
    final Map<String, String> merged = <String, String>{
      'content-type': 'application/json',
      ...headers,
      ...?httpOptions?.headers,
    };
    final bool hasAuth = merged.keys.any(
      (String k) => k.toLowerCase() == 'authorization',
    );
    if (!hasAuth && apiKey != null && apiKey!.isNotEmpty) {
      merged.putIfAbsent('x-goog-api-key', () => apiKey!);
    }
    return merged;
  }

  @override
  Future<GeminiCreatedCache> createCache({
    required String model,
    required List<Content> contents,
    required String ttl,
    required String displayName,
    String? systemInstruction,
    List<ToolDeclaration>? tools,
    LlmToolConfig? toolConfig,
  }) {
    return createCacheWithHttpOptions(
      model: model,
      contents: contents,
      ttl: ttl,
      displayName: displayName,
      systemInstruction: systemInstruction,
      tools: tools,
      toolConfig: toolConfig,
    );
  }

  @override
  Future<GeminiCreatedCache> createCacheWithHttpOptions({
    required String model,
    required List<Content> contents,
    required String ttl,
    required String displayName,
    String? systemInstruction,
    List<ToolDeclaration>? tools,
    LlmToolConfig? toolConfig,
    HttpOptions? httpOptions,
  }) async {
    final Uri uri = _resolveCollectionUri(httpOptions: httpOptions);
    final bool ownsClient = _httpClient == null;
    final http.Client client = _httpClient ?? http.Client();
    final Map<String, Object?> payload = <String, Object?>{
      'model': model.startsWith('models/') || model.startsWith('projects/')
          ? model
          : 'models/$model',
      'displayName': displayName,
      'ttl': ttl,
      'contents': contents
          .map(
            (Content c) => <String, Object?>{
              if (c.role != null) 'role': c.role,
              'parts': c.parts
                  .map(
                    (Part p) => <String, Object?>{
                      if (p.text != null) 'text': p.text,
                    },
                  )
                  .toList(growable: false),
            },
          )
          .toList(growable: false),
      if (systemInstruction != null && systemInstruction.isNotEmpty)
        'systemInstruction': <String, Object?>{
          'parts': <Map<String, Object?>>[
            <String, Object?>{'text': systemInstruction},
          ],
        },
    };
    try {
      Future<http.Response> requestFuture = client.post(
        uri,
        headers: _buildHeaders(httpOptions: httpOptions),
        body: jsonEncode(payload),
      );
      if (httpOptions?.timeout != null && httpOptions!.timeout! > 0) {
        requestFuture = requestFuture.timeout(
          Duration(milliseconds: httpOptions.timeout!),
        );
      }
      final http.Response response = await requestFuture;
      if (response.statusCode >= 400) {
        throw http.ClientException(
          'Gemini cache create failed (${response.statusCode}): ${response.body}',
          uri,
        );
      }
      final Map<String, Object?> decoded =
          (jsonDecode(response.body) as Map).map(
            (Object? k, Object? v) => MapEntry('$k', v),
          );
      return GeminiCreatedCache(name: '${decoded['name'] ?? ''}');
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }

  @override
  Future<void> deleteCache({required String cacheName}) {
    return deleteCacheWithHttpOptions(cacheName: cacheName);
  }

  @override
  Future<void> deleteCacheWithHttpOptions({
    required String cacheName,
    HttpOptions? httpOptions,
  }) async {
    final String normalized = cacheName.startsWith('/')
        ? cacheName.substring(1)
        : cacheName;
    final String version = httpOptions?.apiVersion ?? apiVersion;
    final Uri uri = baseUrl != null && baseUrl!.isNotEmpty
        ? Uri.parse(
            baseUrl!.endsWith('/') ? baseUrl! : '$baseUrl/',
          ).resolve('$version/$normalized')
        : (normalized.startsWith('projects/') &&
                  location != null &&
                  location!.isNotEmpty
              ? Uri.parse(
                  'https://${location == 'global' ? 'aiplatform.googleapis.com' : '$location-aiplatform.googleapis.com'}/v1/$normalized',
                )
              : Uri.parse(
                  'https://generativelanguage.googleapis.com/$version/$normalized',
                ));
    final bool ownsClient = _httpClient == null;
    final http.Client client = _httpClient ?? http.Client();
    try {
      Future<http.Response> requestFuture = client.delete(
        uri,
        headers: _buildHeaders(httpOptions: httpOptions),
      );
      if (httpOptions?.timeout != null && httpOptions!.timeout! > 0) {
        requestFuture = requestFuture.timeout(
          Duration(milliseconds: httpOptions.timeout!),
        );
      }
      final http.Response response = await requestFuture;
      if (response.statusCode >= 400 && response.statusCode != 404) {
        throw http.ClientException(
          'Gemini cache delete failed (${response.statusCode}): ${response.body}',
          uri,
        );
      }
    } finally {
      if (ownsClient) {
        client.close();
      }
    }
  }
}

/// Manages cache metadata and cache lifecycle for Gemini requests.
class GeminiContextCacheManager {
  /// Creates a context cache manager.
  const GeminiContextCacheManager({
    this.cacheClient,
    this.backend,
    this.project,
    this.location,
    this.baseUrl,
    this.apiVersion,
  });

  /// Optional cache client used for create/delete operations.
  final GeminiCacheClient? cacheClient;

  /// Optional backend scope (`'vertex'` or `'gemini'`).
  final String? backend;

  /// Optional Vertex project ID.
  final String? project;

  /// Optional Vertex location.
  final String? location;

  /// Optional base URL override.
  final String? baseUrl;

  /// Optional per-request API version for cache operations.
  final String? apiVersion;

  Map<String, dynamic> _cacheScope() {
    final Map<String, dynamic> scope = <String, dynamic>{
      'backend': backend ?? 'gemini',
    };
    if (project != null) {
      scope['project'] = project;
    }
    if (location != null) {
      scope['location'] = location;
    }
    if (baseUrl != null) {
      scope['base_url'] = baseUrl;
    }
    if (apiVersion != null && apiVersion!.isNotEmpty) {
      scope['api_version'] = apiVersion;
    }
    return scope;
  }

  static const int _mediaPartCharacterCount = 258 * 4;

  static int _jsonCharacterCount(Object? value) {
    if (value == null) {
      return 0;
    }
    try {
      return jsonEncode(value, toEncodable: (Object? obj) => '$obj').length;
    } catch (_) {
      return '$value'.length;
    }
  }

  static String? _extractExecutableCodeText(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is String) {
      return value;
    }
    if (value is Map) {
      final Object? code = value['code'];
      return code is String ? code : null;
    }
    try {
      final Object? code = (value as dynamic).code;
      return code is String ? code : null;
    } catch (_) {
      return null;
    }
  }

  static String? _extractCodeExecutionOutput(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is String) {
      return value;
    }
    if (value is Map) {
      final Object? output = value['output'];
      return output is String ? output : null;
    }
    try {
      final Object? output = (value as dynamic).output;
      return output is String ? output : null;
    } catch (_) {
      return null;
    }
  }

  static int _partCharacterCount(Part part) {
    int count = part.text?.length ?? 0;
    if (part.inlineData != null || part.fileData != null) {
      count += _mediaPartCharacterCount;
    }
    final FunctionCall? functionCall = part.functionCall;
    if (functionCall != null) {
      count += functionCall.name.length;
      count += _jsonCharacterCount(functionCall.args);
    }
    final FunctionResponse? functionResponse = part.functionResponse;
    if (functionResponse != null) {
      count += functionResponse.name.length;
      count += _jsonCharacterCount(functionResponse.response);
      for (final Part responsePart in functionResponse.parts ?? const <Part>[]) {
        if (responsePart.inlineData != null || responsePart.fileData != null) {
          count += _mediaPartCharacterCount;
        }
      }
    }
    final String? codeText = _extractExecutableCodeText(part.executableCode);
    if (codeText != null && codeText.isNotEmpty) {
      count += codeText.length;
    }
    final String? codeOutput = _extractCodeExecutionOutput(
      part.codeExecutionResult,
    );
    if (codeOutput != null && codeOutput.isNotEmpty) {
      count += codeOutput.length;
    }
    return count;
  }

  int _estimateRequestTokens(LlmRequest request, [int? cacheContentsCount]) {
    int totalChars = 0;

    final String? systemInstruction = request.config.systemInstruction;
    if (systemInstruction != null) {
      totalChars += systemInstruction.length;
    }

    final List<ToolDeclaration>? tools = request.config.tools;
    if (tools != null) {
      for (final ToolDeclaration tool in tools) {
        for (final FunctionDeclaration declaration
            in tool.functionDeclarations) {
          totalChars += declaration.name.length;
          totalChars += declaration.description.length;
          totalChars += jsonEncode(declaration.parameters).length;
        }
      }
    }

    final List<Content> contents = request.contents;
    final List<Content> targetContents = cacheContentsCount != null
        ? contents.take(cacheContentsCount).toList()
        : contents;
    for (final Content content in targetContents) {
      for (final Part part in content.parts) {
        totalChars += _partCharacterCount(part);
      }
    }

    return totalChars ~/ 4;
  }

  int _estimateCacheablePrefixTokens(
    LlmRequest request,
    int cacheContentsCount,
  ) {
    final int? fullTokens = request.cacheableContentsTokenCount;
    if (fullTokens == null || fullTokens <= 0) {
      return 0;
    }

    final int fullEstimate = _estimateRequestTokens(request);
    if (fullEstimate <= 0) {
      return fullTokens;
    }

    final int prefixEstimate = _estimateRequestTokens(
      request,
      cacheContentsCount,
    );
    final double ratio = (prefixEstimate / fullEstimate).clamp(0.0, 1.0);
    return (fullTokens * ratio).toInt();
  }

  /// Updates [request] cache metadata and applies reusable cached content.
  Future<CacheMetadata?> handleContextCaching(LlmRequest request) async {
    final ContextCacheConfig? cacheConfig = _coerceContextCacheConfig(
      request.cacheConfig,
    );
    if (cacheConfig == null) {
      return null;
    }

    final CacheMetadata? existing = _coerceCacheMetadata(request.cacheMetadata);
    if (existing != null) {
      if (_isCacheValid(request, cacheConfig, existing)) {
        if (existing.cacheName != null) {
          _applyCacheToRequest(
            request,
            cacheName: existing.cacheName!,
            cacheContentsCount: existing.contentsCount,
          );
        }
        final CacheMetadata reused = existing.copyWith();
        request.cacheMetadata = reused;
        return reused;
      }

      // Only cleanup an active cache that this manager created.
      if (existing.cacheName != null && existing.createdAt != null) {
        await cleanupCache(existing.cacheName!);
      }

      final String currentFingerprint = _generateCacheFingerprint(
        request,
        existing.contentsCount,
      );
      if (currentFingerprint == existing.fingerprint) {
        final int cacheContentsCount = math.max(
          existing.contentsCount,
          _findCountOfContentsToCache(request.contents),
        );
        final CacheMetadata? recreated = await _createNewCacheWithContents(
          request: request,
          cacheConfig: cacheConfig,
          cacheContentsCount: cacheContentsCount,
        );
        if (recreated != null && recreated.cacheName != null) {
          _applyCacheToRequest(
            request,
            cacheName: recreated.cacheName!,
            cacheContentsCount: recreated.contentsCount,
          );
          request.cacheMetadata = recreated;
          return recreated;
        }
        request.config.cachedContent = null;
        final CacheMetadata fingerprintOnly = CacheMetadata(
          fingerprint: _generateCacheFingerprint(request, cacheContentsCount),
          contentsCount: cacheContentsCount,
        );
        request.cacheMetadata = fingerprintOnly;
        return fingerprintOnly;
      }

      final int cacheableContentsCount = _findCountOfContentsToCache(
        request.contents,
      );
      request.config.cachedContent = null;
      final CacheMetadata fingerprintOnly = CacheMetadata(
        fingerprint: _generateCacheFingerprint(request, cacheableContentsCount),
        contentsCount: cacheableContentsCount,
      );
      request.cacheMetadata = fingerprintOnly;
      return fingerprintOnly;
    }

    // No existing cache metadata - check for a pre-created cached_content seed.
    final String? seedCacheName = request.config.cachedContent;
    if (seedCacheName != null && seedCacheName.isNotEmpty) {
      // Seed cache covers static instructions/tools (0 dynamic contents).
      final String fingerprint = _generateCacheFingerprint(request, 0);
      _applyCacheToRequest(
        request,
        cacheName: seedCacheName,
        cacheContentsCount: 0,
      );
      final double now = DateTime.now().millisecondsSinceEpoch / 1000.0;
      final CacheMetadata seeded = CacheMetadata(
        cacheName: seedCacheName,
        expireTime: now + cacheConfig.ttlSeconds,
        fingerprint: fingerprint,
        invocationsUsed: 1,
        contentsCount: 0,
        // This manager did not create the cache, so it never deletes it.
        createdAt: null,
      );
      request.cacheMetadata = seeded;
      return seeded;
    }

    final int cacheableContentsCount = _findCountOfContentsToCache(
      request.contents,
    );
    final CacheMetadata fingerprintOnly = CacheMetadata(
      fingerprint: _generateCacheFingerprint(request, cacheableContentsCount),
      contentsCount: cacheableContentsCount,
    );
    request.cacheMetadata = fingerprintOnly;
    return fingerprintOnly;
  }

  /// Copies [cacheMetadata] onto an outgoing model [response].
  void populateCacheMetadataInResponse(
    LlmResponse response,
    CacheMetadata cacheMetadata,
  ) {
    response.cacheMetadata = cacheMetadata.copyWith();
  }

  /// Activates a fingerprint-only metadata entry with a concrete [cacheName].
  CacheMetadata activateCache({
    required CacheMetadata fingerprintMetadata,
    required String cacheName,
    int ttlSeconds = 3600,
  }) {
    final double now = DateTime.now().millisecondsSinceEpoch / 1000.0;
    return fingerprintMetadata.copyWith(
      cacheName: cacheName,
      expireTime: now + ttlSeconds,
      invocationsUsed: 0,
      createdAt: now,
    );
  }

  /// Returns a fingerprint for all cacheable request contents.
  String fingerprintCacheableContents(LlmRequest request) {
    return _generateCacheFingerprint(request, request.contents.length);
  }

  /// Best-effort cache deletion for [cacheName].
  Future<void> cleanupCache(String cacheName) async {
    if (cacheClient == null || cacheName.isEmpty) {
      return;
    }
    try {
      final GeminiCacheClient client = cacheClient!;
      if (client is GeminiVersionedCacheClient &&
          apiVersion != null &&
          apiVersion!.isNotEmpty) {
        await client.deleteCacheWithHttpOptions(
          cacheName: cacheName,
          httpOptions: HttpOptions(apiVersion: apiVersion),
        );
      } else {
        await client.deleteCache(cacheName: cacheName);
      }
    } catch (_) {
      // No-op by design: cache cleanup is best-effort.
    }
  }

  bool _isCacheValid(
    LlmRequest request,
    ContextCacheConfig cacheConfig,
    CacheMetadata cacheMetadata,
  ) {
    if (cacheMetadata.cacheName == null) {
      return false;
    }
    // Check if an externally created seed cache was changed or unset.
    final String? currentSeed = request.config.cachedContent;
    if (cacheMetadata.createdAt == null &&
        currentSeed != cacheMetadata.cacheName) {
      return false;
    }
    final double? expiresAt = cacheMetadata.expireTime;
    if (expiresAt != null &&
        DateTime.now().millisecondsSinceEpoch / 1000.0 >= expiresAt) {
      return false;
    }
    final int used = cacheMetadata.invocationsUsed ?? 0;
    if (used > cacheConfig.cacheIntervals) {
      return false;
    }

    final String currentFingerprint = _generateCacheFingerprint(
      request,
      cacheMetadata.contentsCount,
    );
    return currentFingerprint == cacheMetadata.fingerprint;
  }

  Future<CacheMetadata?> _createNewCacheWithContents({
    required LlmRequest request,
    required ContextCacheConfig cacheConfig,
    required int cacheContentsCount,
  }) async {
    if (cacheClient == null) {
      return null;
    }
    final String model = request.model ?? '';
    if (model.isEmpty) {
      return null;
    }
    final Map<String, dynamic> scope = _cacheScope();
    final List<String> sortedKeys = scope.keys.toList()..sort();
    final Map<String, dynamic> sortedScope = <String, dynamic>{
      for (final String key in sortedKeys) key: scope[key],
    };
    final String refusalKey = '${jsonEncode(sortedScope)}::$model';
    if (_modelsWithoutExplicitCaching.contains(refusalKey)) {
      return null;
    }

    final int? previousTokenCount = request.cacheableContentsTokenCount;
    if (previousTokenCount == null) {
      return null;
    }
    if (previousTokenCount < cacheConfig.minTokens) {
      return null;
    }

    final int cacheablePrefixTokens = _estimateCacheablePrefixTokens(
      request,
      cacheContentsCount,
    );
    final int? minimumCacheTokens = _minimumCacheTokens(model);
    if (minimumCacheTokens != null &&
        cacheablePrefixTokens < minimumCacheTokens) {
      return null;
    }
    try {
      final List<Content> cacheContents = request.contents
          .take(cacheContentsCount)
          .map((Content content) => content.copyWith())
          .toList();
      final GeminiCacheClient client = cacheClient!;
      final List<ToolDeclaration>? copiedTools = request.config.tools
          ?.map((ToolDeclaration tool) => tool.copyWith())
          .toList();
      final LlmToolConfig? copiedToolConfig =
          request.config.toolConfig?.copyWith();
      final String displayName =
          'adk-cache-${DateTime.now().millisecondsSinceEpoch}-$cacheContentsCount';
      final HttpOptions? cacheHttpOptions = withDefaultApiVersion(
        null,
        apiVersion,
      );
      final GeminiCreatedCache created =
          client is GeminiVersionedCacheClient && cacheHttpOptions != null
          ? await client.createCacheWithHttpOptions(
              model: model,
              contents: cacheContents,
              ttl: cacheConfig.ttlString,
              displayName: displayName,
              systemInstruction: request.config.systemInstruction,
              tools: copiedTools,
              toolConfig: copiedToolConfig,
              httpOptions: cacheHttpOptions,
            )
          : await client.createCache(
              model: model,
              contents: cacheContents,
              ttl: cacheConfig.ttlString,
              displayName: displayName,
              systemInstruction: request.config.systemInstruction,
              tools: copiedTools,
              toolConfig: copiedToolConfig,
            );

      final double now = DateTime.now().millisecondsSinceEpoch / 1000.0;
      return CacheMetadata(
        cacheName: created.name,
        expireTime: now + cacheConfig.ttlSeconds,
        fingerprint: _generateCacheFingerprint(request, cacheContentsCount),
        invocationsUsed: 1,
        contentsCount: cacheContentsCount,
        createdAt: now,
      );
    } catch (error) {
      if (_isExplicitCachingUnsupported(error)) {
        if (_modelsWithoutExplicitCaching.add(refusalKey)) {
          developer.log(
            'Model $model does not support explicit context caching; '
            'ContextCacheConfig has no effect for this model and requests '
            'will be sent without an explicit cache.',
            name: 'adk_dart.models.gemini_context_cache_manager',
            level: 900,
          );
        }
        return null;
      }
      return null;
    }
  }

  int _findCountOfContentsToCache(List<Content> contents) {
    if (contents.isEmpty) {
      return 0;
    }
    int lastUserBatchStart = contents.length;
    for (int i = contents.length - 1; i >= 0; i -= 1) {
      if (contents[i].role == 'user') {
        lastUserBatchStart = i;
      } else {
        break;
      }
    }
    return lastUserBatchStart;
  }

  void _applyCacheToRequest(
    LlmRequest request, {
    required String cacheName,
    required int cacheContentsCount,
  }) {
    request.config.systemInstruction = null;
    request.config.tools = null;
    request.config.toolConfig = null;
    request.config.cachedContent = cacheName;
    final int removableCount = math.min(
      cacheContentsCount,
      math.max(request.contents.length - 1, 0),
    );
    request.contents = request.contents.skip(removableCount).toList();
  }

  String _generateCacheFingerprint(LlmRequest request, int cacheContentsCount) {
    final int boundedCount = cacheContentsCount < 0
        ? 0
        : cacheContentsCount > request.contents.length
        ? request.contents.length
        : cacheContentsCount;

    final Map<String, Object?> payload = <String, Object?>{
      'model': request.model,
      'cache_scope': _cacheScope(),
      'systemInstruction': request.config.systemInstruction,
      'tools': _serializeTools(request.config.tools),
      'toolConfig': _serializeToolConfig(request.config.toolConfig),
      'contents': _serializeContents(request.contents),
    };
    if (boundedCount < request.contents.length) {
      payload['contents'] = _serializeContents(
        request.contents.take(boundedCount).toList(),
      );
    }
    final String serialized = jsonEncode(payload);
    return _fnv1a64Hex(serialized);
  }
}

ContextCacheConfig? _coerceContextCacheConfig(Object? value) {
  if (value is ContextCacheConfig) {
    return value;
  }
  if (value is Map) {
    return ContextCacheConfig.fromJson(
      value.map((Object? key, Object? item) => MapEntry('$key', item)),
    );
  }
  return null;
}

CacheMetadata? _coerceCacheMetadata(Object? value) {
  if (value is CacheMetadata) {
    return value;
  }
  if (value is! Map) {
    return null;
  }
  final Map<String, Object?> metadata = value.map(
    (Object? key, Object? item) => MapEntry('$key', item),
  );
  final Object? fingerprint = metadata['fingerprint'];
  final Object? contentsCountRaw =
      metadata['contents_count'] ?? metadata['contentsCount'];
  final int? contentsCount = _asInt(contentsCountRaw);
  if (fingerprint is! String || contentsCount == null) {
    return null;
  }
  final Object? cacheNameRaw = metadata['cache_name'] ?? metadata['cacheName'];
  try {
    return CacheMetadata(
      cacheName: cacheNameRaw is String
          ? cacheNameRaw
          : cacheNameRaw?.toString(),
      expireTime: _asDouble(metadata['expire_time'] ?? metadata['expireTime']),
      fingerprint: fingerprint,
      invocationsUsed: _asInt(
        metadata['invocations_used'] ?? metadata['invocationsUsed'],
      ),
      contentsCount: contentsCount,
      createdAt: _asDouble(metadata['created_at'] ?? metadata['createdAt']),
    );
  } on ArgumentError {
    return null;
  }
}

List<Map<String, Object?>> _serializeTools(List<ToolDeclaration>? tools) {
  if (tools == null) {
    return const <Map<String, Object?>>[];
  }
  final List<Map<String, Object?>> serializedTools = tools
      .map((ToolDeclaration tool) {
        final List<Map<String, Object?>> decls = tool.functionDeclarations
            .map((FunctionDeclaration declaration) {
              return <String, Object?>{
                'name': declaration.name,
                'description': declaration.description,
                'parameters': declaration.parameters,
              };
            })
            .toList()
          ..sort(
            (Map<String, Object?> a, Map<String, Object?> b) =>
                '${a['name']}'.compareTo('${b['name']}'),
          );
        return <String, Object?>{'functionDeclarations': decls};
      })
      .toList();
  serializedTools.sort(
    (Map<String, Object?> a, Map<String, Object?> b) =>
        jsonEncode(a).compareTo(jsonEncode(b)),
  );
  return serializedTools;
}

Map<String, Object?>? _serializeToolConfig(LlmToolConfig? toolConfig) {
  if (toolConfig == null) {
    return null;
  }
  final FunctionCallingConfig? functionCallingConfig =
      toolConfig.functionCallingConfig;
  final Map<String, Object?> result = <String, Object?>{
    if (functionCallingConfig != null)
      'functionCallingConfig': <String, Object?>{
        'mode': functionCallingConfig.mode.name,
        'allowedFunctionNames': functionCallingConfig.allowedFunctionNames,
      },
    if (toolConfig.includeServerSideToolInvocations != null)
      'includeServerSideToolInvocations':
          toolConfig.includeServerSideToolInvocations,
  };
  return result;
}

List<Map<String, Object?>> _serializeContents(List<Content> contents) {
  return contents
      .map((Content content) {
        return <String, Object?>{
          'role': content.role,
          'parts': content.parts
              .where((Part part) => !part.thought)
              .map(
                (Part part) => <String, Object?>{
                  if (part.text != null) 'text': part.text,
                  if (part.functionCall != null)
                    'functionCall': <String, Object?>{
                      'name': part.functionCall!.name,
                      'args': part.functionCall!.args,
                    },
                  if (part.functionResponse != null)
                    'functionResponse': <String, Object?>{
                      'name': part.functionResponse!.name,
                      'response': part.functionResponse!.response,
                    },
                  if (part.inlineData != null)
                    'inlineData': <String, Object?>{
                      'mimeType': part.inlineData!.mimeType,
                      'data': base64Encode(part.inlineData!.data),
                      if (part.inlineData!.displayName != null)
                        'displayName': part.inlineData!.displayName,
                    },
                  if (part.fileData != null)
                    'fileData': <String, Object?>{
                      'fileUri': part.fileData!.fileUri,
                      'mimeType': part.fileData!.mimeType,
                    },
                  if (part.executableCode != null)
                    'executableCode': '${part.executableCode}',
                  if (part.codeExecutionResult != null)
                    'codeExecutionResult': '${part.codeExecutionResult}',
                },
              )
              .toList(growable: false),
        };
      })
      .toList(growable: false);
}

int? _asInt(Object? value) {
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

double? _asDouble(Object? value) {
  if (value is double) {
    return value;
  }
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value);
  }
  return null;
}

String _fnv1a64Hex(String input) {
  final BigInt fnvPrime = BigInt.parse('100000001b3', radix: 16);
  BigInt hash = _signedInt64FromHex('cbf29ce484222325');
  for (final int byte in utf8.encode(input)) {
    hash = _toSignedInt64(hash ^ BigInt.from(byte));
    hash = _toSignedInt64(hash * fnvPrime);
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

BigInt _signedInt64FromHex(String value) {
  return _toSignedInt64(BigInt.parse(value, radix: 16));
}

BigInt _toSignedInt64(BigInt value) {
  final BigInt masked = value & _int64Mask;
  if (masked >= _int64SignBit) {
    return masked - _int64Modulus;
  }
  return masked;
}

final BigInt _int64Mask = BigInt.parse('ffffffffffffffff', radix: 16);
final BigInt _int64SignBit = BigInt.parse('8000000000000000', radix: 16);
final BigInt _int64Modulus = BigInt.parse('10000000000000000', radix: 16);
