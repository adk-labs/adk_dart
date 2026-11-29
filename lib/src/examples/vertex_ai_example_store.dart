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
    VertexAiExampleSearcher? searcher,
    VertexAiExampleAsyncSearcher? asyncSearcher,
  }) : _searcher = searcher,
       _asyncSearcher = asyncSearcher;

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
        'storedContentsExampleParameters': <String, Object?>{'query': query},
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
    final List<VertexAiExampleSearchResult> results =
        <VertexAiExampleSearchResult>[];
    if (decoded is Map && decoded['results'] is List) {
      for (final Object? item in decoded['results'] as List) {
        if (item is! Map) {
          continue;
        }
        final double score = item['similarityScore'] is num
            ? (item['similarityScore'] as num).toDouble()
            : 0.0;
        final Map<Object?, Object?>? example = item['example'] is Map
            ? item['example'] as Map<Object?, Object?>
            : null;
        final String searchKey = '${example?['searchKey'] ?? ''}';
        final List<Content> expectedOutput = <Content>[];
        if (example?['expectedOutput'] is List) {
          for (final Object? out in example!['expectedOutput'] as List) {
            if (out is Map && out['content'] is Map) {
              final Map<Object?, Object?> c = out['content'] as Map<Object?, Object?>;
              final List<Part> contentParts = <Part>[];
              if (c['parts'] is List) {
                for (final Object? p in c['parts'] as List) {
                  if (p is Map && p['text'] != null) {
                    contentParts.add(Part.text('${p['text']}'));
                  }
                }
              }
              expectedOutput.add(
                Content(
                  role: '${c['role'] ?? 'model'}',
                  parts: contentParts,
                ),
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
    }
    return results;
  } finally {
    client.close(force: true);
  }
}
