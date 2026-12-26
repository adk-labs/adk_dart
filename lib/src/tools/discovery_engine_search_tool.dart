/// Discovery Engine search tool and request/response models.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../models/llm_request.dart';
import '_google_access_token.dart';
import 'function_tool.dart';
import 'tool_context.dart';
import 'vertex_ai_search_tool.dart';

Object? _discoveryEngineSearchPlaceholder({required String query}) {
  return null;
}

final RegExp _structuredStoreErrorPattern = RegExp(
  r'search_result_mode.*DOCUMENTS',
  caseSensitive: false,
);
const String _defaultDiscoveryEngineApiHost = 'discoveryengine.googleapis.com';
const String _globalDiscoveryEngineLocation = 'global';
final RegExp _resourceLocationPattern = RegExp(
  r'/locations/([a-z0-9-]+)(?:/|$)',
  caseSensitive: false,
);
final RegExp _validLocationPattern = RegExp(r'^[a-z0-9-]+$');

String _normalizeLocation(String location, {required String locationType}) {
  final String normalized = location.trim().toLowerCase();
  if (normalized.isEmpty) {
    throw ArgumentError('$locationType must not be empty if specified.');
  }
  if (!_validLocationPattern.hasMatch(normalized)) {
    throw ArgumentError(
      '$locationType must contain only letters, digits, and hyphens.',
    );
  }
  return normalized;
}

String? _extractResourceLocation(String resourceId) {
  if (!resourceId.toLowerCase().contains('/locations/')) {
    return null;
  }
  final Match? match = _resourceLocationPattern.firstMatch(resourceId);
  if (match == null || match.groupCount < 1 || match.group(1) == null) {
    throw ArgumentError(
      'Invalid location in data_store_id or search_engine_id.',
    );
  }
  return _normalizeLocation(match.group(1)!, locationType: 'resource location');
}

String _resolveLocation({
  required String resourceId,
  required String? location,
}) {
  final String? inferredLocation = _extractResourceLocation(resourceId);
  if (location != null) {
    final String normalized = _normalizeLocation(
      location,
      locationType: 'location',
    );
    if (inferredLocation != null && inferredLocation != normalized) {
      throw ArgumentError(
        'location must match the location in data_store_id or '
        'search_engine_id.',
      );
    }
    return normalized;
  }
  return inferredLocation ?? _globalDiscoveryEngineLocation;
}

String _resolveApiBaseUrl({
  required String resourceId,
  required String apiBaseUrl,
  required String? location,
}) {
  final String resolvedLocation = _resolveLocation(
    resourceId: resourceId,
    location: location,
  );
  if (resolvedLocation == _globalDiscoveryEngineLocation) {
    return apiBaseUrl;
  }

  final Uri baseUri = Uri.parse(apiBaseUrl);
  if (baseUri.host != _defaultDiscoveryEngineApiHost) {
    return apiBaseUrl;
  }

  return baseUri
      .replace(host: '$resolvedLocation-$_defaultDiscoveryEngineApiHost')
      .toString();
}

/// Search result mode for Discovery Engine content search.
enum SearchResultMode {
  /// Results as chunks.
  chunks('CHUNKS'),

  /// Results as documents.
  documents('DOCUMENTS');

  /// Creates a [SearchResultMode] with its wire [value].
  const SearchResultMode(this.value);

  /// The serialized wire string for this search result mode.
  final String value;
}

/// Request payload for Discovery Engine search.
class DiscoveryEngineSearchRequest {
  /// Creates a search request.
  DiscoveryEngineSearchRequest({
    required this.servingConfig,
    required this.query,
    this.dataStoreSpecs,
    this.filter,
    this.maxResults,
  });

  /// Serving config resource path.
  final String servingConfig;

  /// Search query text.
  final String query;

  /// Optional per-datastore configuration.
  final List<VertexAiSearchDataStoreSpec>? dataStoreSpecs;

  /// Optional filter expression.
  final String? filter;

  /// Optional maximum number of results.
  final int? maxResults;
}

/// Search result item returned by Discovery Engine.
class DiscoveryEngineSearchResult {
  /// Creates a search result item.
  DiscoveryEngineSearchResult({
    required this.title,
    required this.url,
    required this.content,
  });

  /// Result title.
  final String title;

  /// Result URL.
  final String url;

  /// Result content snippet.
  final String content;

  /// Converts this result to JSON.
  Map<String, Object?> toJson() {
    return <String, Object?>{'title': title, 'url': url, 'content': content};
  }
}

/// HTTP request model for Discovery Engine API invocations.
class DiscoveryEngineSearchHttpRequest {
  /// Creates a Discovery Engine HTTP request.
  DiscoveryEngineSearchHttpRequest({
    required this.method,
    required this.uri,
    Map<String, String>? headers,
    List<int>? bodyBytes,
  }) : headers = headers == null
           ? <String, String>{}
           : Map<String, String>.from(headers),
       bodyBytes = bodyBytes == null
           ? const <int>[]
           : List<int>.from(bodyBytes);

  /// HTTP method.
  final String method;

  /// Request URI.
  final Uri uri;

  /// Request headers.
  final Map<String, String> headers;

  /// Request body bytes.
  final List<int> bodyBytes;
}

/// HTTP response model for Discovery Engine API invocations.
class DiscoveryEngineSearchHttpResponse {
  /// Creates a Discovery Engine HTTP response.
  DiscoveryEngineSearchHttpResponse({
    required this.statusCode,
    Map<String, String>? headers,
    List<int>? bodyBytes,
  }) : headers = headers == null
           ? <String, String>{}
           : Map<String, String>.from(headers),
       bodyBytes = bodyBytes == null
           ? const <int>[]
           : List<int>.from(bodyBytes);

  /// HTTP status code.
  final int statusCode;

  /// Response headers.
  final Map<String, String> headers;

  /// Response body bytes.
  final List<int> bodyBytes;
}

/// Exception thrown when Discovery Engine API interaction fails.
class DiscoveryEngineSearchApiException implements Exception {
  /// Creates an API exception with [message].
  DiscoveryEngineSearchApiException(this.message);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => message;
}

/// Pluggable handler for custom Discovery Engine search execution.
typedef DiscoveryEngineSearchHandler =
    FutureOr<List<DiscoveryEngineSearchResult>> Function(
      DiscoveryEngineSearchRequest request,
    );

/// HTTP transport callback for Discovery Engine API requests.
typedef DiscoveryEngineSearchHttpRequestProvider =
    Future<DiscoveryEngineSearchHttpResponse> Function(
      DiscoveryEngineSearchHttpRequest request,
    );

/// Access-token provider for Discovery Engine requests.
typedef DiscoveryEngineSearchAccessTokenProvider = Future<String> Function();

/// Tool that queries Google Discovery Engine search.
class DiscoveryEngineSearchTool extends FunctionTool {
  /// Creates a Discovery Engine search tool.
  DiscoveryEngineSearchTool({
    this.dataStoreId,
    this.dataStoreSpecs,
    this.searchEngineId,
    this.filter,
    this.maxResults,
    this.location,
    SearchResultMode? searchResultMode,
    String? name,
    String? description,
    this.searchHandler,
    DiscoveryEngineSearchHttpRequestProvider? httpRequestProvider,
    DiscoveryEngineSearchAccessTokenProvider? accessTokenProvider,
    String apiBaseUrl = _defaultDiscoveryEngineApiBaseUrl,
  }) : _servingConfig =
           '${dataStoreId ?? searchEngineId}/servingConfigs/default_config',
       _httpRequestProvider =
           httpRequestProvider ?? _defaultDiscoveryEngineHttpRequestProvider,
       _accessTokenProvider =
           accessTokenProvider ?? _defaultDiscoveryEngineAccessTokenProvider,
       _searchResultMode = searchResultMode,
       super(
         func: _discoveryEngineSearchPlaceholder,
         name: (name != null && name.isNotEmpty)
             ? name
             : 'discovery_engine_search',
         description: (description != null && description.isNotEmpty)
             ? description
             : 'discovery_engine_search',
       ) {
    if ((dataStoreId == null && searchEngineId == null) ||
        (dataStoreId != null && searchEngineId != null)) {
      throw ArgumentError(
        'Either data_store_id or search_engine_id must be specified.',
      );
    }
    if (dataStoreSpecs != null && searchEngineId == null) {
      throw ArgumentError(
        'search_engine_id must be specified if data_store_specs is specified.',
      );
    }
    _apiBaseUrl = _resolveApiBaseUrl(
      resourceId: dataStoreId ?? searchEngineId ?? '',
      apiBaseUrl: apiBaseUrl,
      location: location,
    );
  }

  /// Optional legacy datastore id.
  final String? dataStoreId;

  /// Optional datastore specs for multi-store search.
  final List<VertexAiSearchDataStoreSpec>? dataStoreSpecs;

  /// Optional search engine id.
  final String? searchEngineId;

  /// Optional filter expression.
  final String? filter;

  /// Optional maximum number of results.
  final int? maxResults;

  /// Optional endpoint location override.
  final String? location;

  /// Optional custom search handler override.
  final DiscoveryEngineSearchHandler? searchHandler;
  final String _servingConfig;
  final DiscoveryEngineSearchHttpRequestProvider _httpRequestProvider;
  final DiscoveryEngineSearchAccessTokenProvider _accessTokenProvider;
  late final String _apiBaseUrl;
  SearchResultMode? _searchResultMode;

  static const String _defaultDiscoveryEngineApiBaseUrl =
      'https://discoveryengine.googleapis.com/v1beta';

  @override
  FunctionDeclaration? getDeclaration() {
    final FunctionDeclaration? declaration = super.getDeclaration();
    if (declaration == null) {
      return null;
    }
    return declaration.copyWith(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'query': <String, Object?>{'type': 'string'},
        },
        'required': <String>['query'],
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? rawQuery = args['query'];
    if (rawQuery is! String) {
      throw ArgumentError('query is required for discovery_engine_search.');
    }
    return discoveryEngineSearch(query: rawQuery);
  }

  /// Executes search and returns normalized result payload.
  Future<Map<String, Object?>> discoveryEngineSearch({
    required String query,
  }) async {
    final DiscoveryEngineSearchRequest request = DiscoveryEngineSearchRequest(
      servingConfig: _servingConfig,
      query: query,
      dataStoreSpecs: dataStoreSpecs,
      filter: filter,
      maxResults: maxResults,
    );

    final DiscoveryEngineSearchHandler? handler = searchHandler;
    if (handler != null) {
      try {
        final List<DiscoveryEngineSearchResult> results = await handler(
          request,
        );
        return <String, Object?>{
          'status': 'success',
          'results': results.map((e) => e.toJson()).toList(),
        };
      } catch (error) {
        return <String, Object?>{'status': 'error', 'error_message': '$error'};
      }
    }

    try {
      late List<DiscoveryEngineSearchResult> results;
      if (_searchResultMode != null) {
        results = await _searchWithApi(
          request,
          searchResultMode: _searchResultMode!,
        );
      } else {
        try {
          results = await _searchWithApi(
            request,
            searchResultMode: SearchResultMode.chunks,
          );
        } on DiscoveryEngineSearchApiException catch (error) {
          if (!_structuredStoreErrorPattern.hasMatch(error.message)) {
            rethrow;
          }
          _searchResultMode = SearchResultMode.documents;
          results = await _searchWithApi(
            request,
            searchResultMode: SearchResultMode.documents,
          );
        }
      }
      return <String, Object?>{
        'status': 'success',
        'results': results
            .map((DiscoveryEngineSearchResult e) => e.toJson())
            .toList(growable: false),
      };
    } on DiscoveryEngineSearchApiException catch (error) {
      return <String, Object?>{'status': 'error', 'error_message': '$error'};
    }
  }

  Future<List<DiscoveryEngineSearchResult>> _searchWithApi(
    DiscoveryEngineSearchRequest request, {
    required SearchResultMode searchResultMode,
  }) async {
    final String accessToken;
    try {
      accessToken = await _accessTokenProvider();
    } catch (error) {
      throw DiscoveryEngineSearchApiException('$error');
    }
    if (accessToken.trim().isEmpty) {
      throw DiscoveryEngineSearchApiException(
        'Failed to resolve Google access token for Discovery Engine search.',
      );
    }

    final Uri uri = Uri.parse(
      _apiBaseUrl,
    ).resolve('${request.servingConfig}:search');
    final Map<String, Object?> body = <String, Object?>{
      'query': request.query,
      'contentSearchSpec': _buildContentSearchSpec(searchResultMode),
      if (request.dataStoreSpecs != null)
        'dataStoreSpecs': request.dataStoreSpecs!
            .map((VertexAiSearchDataStoreSpec item) => item.toJson())
            .toList(growable: false),
      if (request.filter != null && request.filter!.isNotEmpty)
        'filter': request.filter,
      if (request.maxResults != null && request.maxResults! > 0)
        'pageSize': request.maxResults,
    };

    final DiscoveryEngineSearchHttpResponse response;
    try {
      response = await _httpRequestProvider(
        DiscoveryEngineSearchHttpRequest(
          method: 'POST',
          uri: uri,
          headers: <String, String>{
            'Authorization': 'Bearer $accessToken',
            'Content-Type': 'application/json',
          },
          bodyBytes: utf8.encode(jsonEncode(body)),
        ),
      );
    } catch (error) {
      throw DiscoveryEngineSearchApiException(
        'Discovery Engine API request failed: $error',
      );
    }

    final String responseText = utf8.decode(response.bodyBytes);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw DiscoveryEngineSearchApiException(
        'Discovery Engine API returned ${response.statusCode}: $responseText',
      );
    }

    final Object? decoded = jsonDecode(responseText);
    if (decoded is! Map) {
      throw DiscoveryEngineSearchApiException(
        'Discovery Engine API returned malformed response.',
      );
    }
    final Map<String, Object?> map = decoded.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );

    final List<DiscoveryEngineSearchResult> results =
        <DiscoveryEngineSearchResult>[];
    final Object? rawResults = map['results'];
    if (rawResults is! List) {
      return results;
    }
    for (final Object? rawItem in rawResults) {
      if (rawItem is! Map) {
        continue;
      }
      final Map<String, Object?> item = rawItem.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
      final DiscoveryEngineSearchResult? parsed =
          searchResultMode == SearchResultMode.documents
          ? _parseDocumentResult(item)
          : _parseChunkResult(item);
      if (parsed != null) {
        results.add(parsed);
      }
    }

    return results;
  }

  Map<String, Object?> _buildContentSearchSpec(SearchResultMode mode) {
    if (mode == SearchResultMode.documents) {
      return <String, Object?>{'searchResultMode': mode.value};
    }
    return <String, Object?>{
      'searchResultMode': mode.value,
      'chunkSpec': <String, Object?>{
        'numPreviousChunks': 0,
        'numNextChunks': 0,
      },
    };
  }

  static String _asText(Object? value) => value is String ? value : '';

  static Object? _jsonEncodableDefault(Object? value) {
    if (value is Map) {
      return value.map((Object? k, Object? v) => MapEntry('$k', v));
    }
    if (value is Iterable) {
      return value.toList(growable: false);
    }
    throw JsonUnsupportedObjectError(value);
  }

  DiscoveryEngineSearchResult? _parseChunkResult(Map<String, Object?> item) {
    final Object? chunkRaw = item['chunk'];
    if (chunkRaw is! Map) {
      return null;
    }
    final Map<String, Object?> chunk = chunkRaw.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
    final Map<String, Object?> metadata = chunk['documentMetadata'] is Map
        ? (chunk['documentMetadata'] as Map).map(
            (Object? key, Object? value) => MapEntry('$key', value),
          )
        : <String, Object?>{};
    final String title = _asText(metadata['title']);
    String uriValue = _asText(metadata['uri']);
    final Object? structDataRaw = metadata['structData'];
    if (structDataRaw is Map && structDataRaw.containsKey('uri')) {
      final Object? structUri = structDataRaw['uri'];
      if (structUri is String && structUri.isNotEmpty) {
        uriValue = structUri;
      }
    }

    return DiscoveryEngineSearchResult(
      title: title,
      url: uriValue,
      content: _asText(chunk['content']),
    );
  }

  DiscoveryEngineSearchResult? _parseDocumentResult(Map<String, Object?> item) {
    final Object? documentRaw = item['document'];
    if (documentRaw is! Map) {
      return null;
    }
    final Map<String, Object?> document = documentRaw.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );

    String title = '';
    String uriValue = '';
    String content = '';

    final Object? structDataRaw =
        document['structData'] ?? document['struct_data'];
    if (structDataRaw is Map) {
      final Map<String, Object?> structData = structDataRaw.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
      final Map<String, Object?> contentData = Map<String, Object?>.from(
        structData,
      );
      title = _asText(contentData.remove('title'));
      final String link = _asText(contentData.remove('link'));
      final String rawUri = _asText(contentData.remove('uri'));
      uriValue = rawUri.isNotEmpty ? rawUri : link;
      content = jsonEncode(contentData, toEncodable: _jsonEncodableDefault);
    } else {
      final Object? derivedRaw =
          document['derivedStructData'] ?? document['derived_struct_data'];
      if (derivedRaw is Map) {
        final Map<String, Object?> derived = derivedRaw.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
        title = _asText(derived['title']);
        uriValue = _asText(derived['link']);
        final List<String> snippets = <String>[];
        final Object? snippetsRaw = derived['snippets'];
        if (snippetsRaw is List) {
          for (final Object? snippet in snippetsRaw) {
            if (snippet is Map) {
              final Object? text = snippet['snippet'];
              if (text != null && '$text'.isNotEmpty) {
                snippets.add('$text');
                continue;
              }
            }
            if (snippet != null) {
              snippets.add('$snippet');
            }
          }
        }
        if (snippets.isNotEmpty) {
          content = snippets.join('\n');
        } else {
          final Object? answersRaw =
              derived['extractiveAnswers'] ?? derived['extractive_answers'];
          if (answersRaw is List) {
            final List<String> answerTexts = <String>[];
            for (final Object? answer in answersRaw) {
              if (answer == null) {
                continue;
              }
              if (answer is Map) {
                final Object? answerContent = answer['content'];
                if (answerContent != null && '$answerContent'.isNotEmpty) {
                  answerTexts.add('$answerContent');
                }
              } else {
                answerTexts.add('$answer');
              }
            }
            content = answerTexts.join('\n');
          }
        }
      }
    }

    return DiscoveryEngineSearchResult(
      title: title,
      url: uriValue,
      content: content,
    );
  }
}

Future<DiscoveryEngineSearchHttpResponse>
_defaultDiscoveryEngineHttpRequestProvider(
  DiscoveryEngineSearchHttpRequest request,
) async {
  final http.Client client = http.Client();
  try {
    final http.Request httpRequest = http.Request(request.method, request.uri);
    httpRequest.headers.addAll(request.headers);
    if (request.bodyBytes.isNotEmpty) {
      httpRequest.bodyBytes = request.bodyBytes;
    }
    final http.StreamedResponse streamed = await client.send(httpRequest);
    final http.Response response = await http.Response.fromStream(streamed);
    return DiscoveryEngineSearchHttpResponse(
      statusCode: response.statusCode,
      headers: response.headers,
      bodyBytes: response.bodyBytes,
    );
  } finally {
    client.close();
  }
}

Future<String> _defaultDiscoveryEngineAccessTokenProvider() {
  return resolveDefaultGoogleAccessToken(
    scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
  );
}
