/// Vertex AI-backed example provider and result models.
library;

import 'dart:convert';
import 'dart:io';

import '../tools/_google_access_token.dart';
import '../types/content.dart';
import 'base_example_provider.dart';
import 'example.dart';

/// Result row returned by Vertex AI example search.
class VertexAiExampleSearchResult {
  /// Creates an example search result.
  VertexAiExampleSearchResult({
    required this.similarityScore,
    required this.searchKey,
    required List<Content> expectedOutput,
  }) : expectedOutput = expectedOutput
           .map((Content content) => content.copyWith())
           .toList(growable: false);

  /// Similarity score for the matched example.
  final double similarityScore;

  /// Search key or query text from the stored example.
  final String searchKey;

  /// Expected output sequence for the matched example.
  final List<Content> expectedOutput;
}

/// Searcher signature for querying a Vertex AI example store.
typedef VertexAiExampleSearcher =
    List<VertexAiExampleSearchResult> Function({
      required String exampleStoreName,
      required String query,
      int topK,
    });

/// Asynchronous searcher signature for querying a Vertex AI example store.
typedef VertexAiExampleAsyncSearcher =
    Future<List<VertexAiExampleSearchResult>> Function({
      required String exampleStoreName,
      required String query,
      int topK,
    });

/// Provides examples from a Vertex AI example store.
class VertexAiExampleStore extends BaseExampleProvider {
  /// Creates a Vertex AI example store provider.
  VertexAiExampleStore(
    this.examplesStoreName, {
    this._searcher,
    this._asyncSearcher,
  });

  /// Example store resource name.
  final String examplesStoreName;
  final VertexAiExampleSearcher? _searcher;
  final VertexAiExampleAsyncSearcher? _asyncSearcher;

  /// Returns relevant examples for [query] synchronously when a synchronous
  /// searcher is configured.
  @override
  List<Example> getExamples(String query) {
    final VertexAiExampleSearcher? searcher = _searcher;
    if (searcher == null) {
      return const <Example>[];
    }

    final List<VertexAiExampleSearchResult> response = searcher(
      exampleStoreName: examplesStoreName,
      query: query,
      topK: 10,
    );

    return _convertSearchResults(response);
  }

  /// Asynchronously retrieves relevant examples for [query] using
  /// `asyncSearcher`, `searcher`, or the default Vertex AI REST client.
  Future<List<Example>> getExamplesAsync(String query) async {
    if (_asyncSearcher != null) {
      final List<VertexAiExampleSearchResult> response = await _asyncSearcher(
        exampleStoreName: examplesStoreName,
        query: query,
        topK: 10,
      );
      return _convertSearchResults(response);
    }
    if (_searcher != null) {
      return getExamples(query);
    }
    final List<VertexAiExampleSearchResult> response =
        await _defaultSearchExamplesRest(
          exampleStoreName: examplesStoreName,
          query: query,
          topK: 10,
        );
    return _convertSearchResults(response);
  }

  List<Example> _convertSearchResults(
    List<VertexAiExampleSearchResult> response,
  ) {
    final List<Example> returnedExamples = <Example>[];
    for (final VertexAiExampleSearchResult result in response) {
      if (result.similarityScore < 0.5) {
        continue;
      }

      returnedExamples.add(
        Example(
          input: Content(
            role: 'user',
            parts: <Part>[Part.text(result.searchKey)],
          ),
          output: result.expectedOutput,
        ),
      );
    }
    return returnedExamples;
  }
}

Future<List<VertexAiExampleSearchResult>> _defaultSearchExamplesRest({
  required String exampleStoreName,
  required String query,
  int topK = 10,
}) async {
  final List<String> parts = exampleStoreName.split('/');
  final String location =
      parts.length >= 4 && parts[2] == 'locations' ? parts[3] : 'us-central1';
  final String token = await resolveDefaultGoogleAccessToken(
    scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
  );
  final Uri uri = Uri.parse(
    'https://$location-aiplatform.googleapis.com/v1beta1/'
    '$exampleStoreName:searchExamples',
  );
  final HttpClient client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 30);
  try {
    final HttpClientRequest request = await client
        .postUrl(uri)
        .timeout(const Duration(seconds: 30));
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode(<String, Object?>{
        'storedContentsExampleParameters': <String, Object?>{
          'contentSearchKey': <String, Object?>{
            'contents': <Map<String, Object?>>[
              <String, Object?>{
                'role': 'user',
                'parts': <Map<String, Object?>>[
                  <String, Object?>{'text': query},
                ],
              },
            ],
            'searchKeyGenerationMethod': <String, Object?>{
              'lastEntry': <String, Object?>{},
            },
          },
        },
        'topK': topK,
      }),
    );
    final HttpClientResponse response = await request.close().timeout(
      const Duration(seconds: 30),
    );
    final String body = await utf8.decodeStream(response);
    if (response.statusCode >= 400) {
      throw HttpException(
        'Vertex AI ExampleStore search failed (${response.statusCode}): $body',
      );
    }
    final Object? decoded = jsonDecode(body);
    return parseVertexAiExampleSearchResponse(decoded);
  } finally {
    client.close(force: true);
  }
}

/// Parses a Vertex AI `searchExamples` JSON response into typed results.
///
/// Supports both the canonical `example.storedContentsExample` schema and
/// legacy flat `example.{searchKey,expectedOutput}` payloads.
List<VertexAiExampleSearchResult> parseVertexAiExampleSearchResponse(
  Object? decoded,
) {
  final List<VertexAiExampleSearchResult> results =
      <VertexAiExampleSearchResult>[];
  if (decoded is! Map || decoded['results'] is! List) {
    return results;
  }
  for (final Object? item in decoded['results'] as List) {
    if (item is! Map) {
      continue;
    }
    final double score = item['similarityScore'] is num
        ? (item['similarityScore'] as num).toDouble()
        : (item['similarity_score'] is num
              ? (item['similarity_score'] as num).toDouble()
              : 0.0);
    final Map<Object?, Object?>? example = item['example'] is Map
        ? item['example'] as Map<Object?, Object?>
        : null;
    if (example == null) {
      continue;
    }
    final Map<Object?, Object?>? stored =
        (example['storedContentsExample'] ?? example['stored_contents_example'])
            is Map
        ? (example['storedContentsExample'] ??
                  example['stored_contents_example'])
              as Map<Object?, Object?>
        : null;
    final String searchKey = stored != null
        ? '${stored['searchKey'] ?? stored['search_key'] ?? ''}'
        : '${example['searchKey'] ?? example['search_key'] ?? ''}';
    final List<Content> expectedOutput = <Content>[];
    final Object? rawExpected = stored != null
        ? _extractNestedExpectedContents(stored)
        : (example['expectedOutput'] ?? example['expected_output']);
    if (rawExpected is List) {
      for (final Object? out in rawExpected) {
        if (out is Map && out['content'] is Map) {
          expectedOutput.add(
            _parseExampleContent(out['content'] as Map<Object?, Object?>),
          );
        }
      }
    }
    results.add(
      VertexAiExampleSearchResult(
        similarityScore: score,
        searchKey: searchKey,
        expectedOutput: expectedOutput,
      ),
    );
  }
  return results;
}

Object? _extractNestedExpectedContents(Map<Object?, Object?> stored) {
  final Object? contentsExample =
      stored['contentsExample'] ?? stored['contents_example'];
  if (contentsExample is Map) {
    return contentsExample['expectedContents'] ??
        contentsExample['expected_contents'];
  }
  return null;
}

Content _parseExampleContent(Map<Object?, Object?> rawContent) {
  final List<Part> contentParts = <Part>[];
  if (rawContent['parts'] is List) {
    for (final Object? p in rawContent['parts'] as List) {
      if (p is! Map) {
        continue;
      }
      if (p['text'] != null) {
        contentParts.add(Part.text('${p['text']}'));
      } else if (p['functionCall'] is Map || p['function_call'] is Map) {
        final Map fc = (p['functionCall'] ?? p['function_call']) as Map;
        final Map<String, dynamic> args = fc['args'] is Map
            ? (fc['args'] as Map).map(
                (Object? k, Object? v) => MapEntry('$k', v),
              )
            : <String, dynamic>{};
        contentParts.add(
          Part.fromFunctionCall(
            name: '${fc['name'] ?? ''}',
            args: args,
            id: fc['id'] as String?,
          ),
        );
      } else if (p['functionResponse'] is Map ||
          p['function_response'] is Map) {
        final Map fr = (p['functionResponse'] ?? p['function_response']) as Map;
        final Map<String, dynamic> resp = fr['response'] is Map
            ? (fr['response'] as Map).map(
                (Object? k, Object? v) => MapEntry('$k', v),
              )
            : <String, dynamic>{};
        contentParts.add(
          Part.fromFunctionResponse(
            name: '${fr['name'] ?? ''}',
            response: resp,
            id: fr['id'] as String?,
          ),
        );
      } else if (p['inlineData'] is Map || p['inline_data'] is Map) {
        final Map id = (p['inlineData'] ?? p['inline_data']) as Map;
        final String mimeType =
            '${id['mimeType'] ?? id['mime_type'] ?? 'application/octet-stream'}';
        final Object? rawData = id['data'];
        final List<int> bytes = rawData is String
            ? base64Decode(rawData)
            : (rawData is List
                  ? rawData.map((Object? b) => (b as num).toInt()).toList()
                  : const <int>[]);
        contentParts.add(Part.fromInlineData(mimeType: mimeType, data: bytes));
      }
    }
  }
  return Content(
    role: '${rawContent['role'] ?? 'model'}',
    parts: contentParts,
  );
}
