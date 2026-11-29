/// Google Cloud Skill Registry integration.
library;

import 'dart:convert';
import 'dart:io';

import '../../skills/skill_runtime.dart';
import '../../tools/_google_access_token.dart';

const String _gcpSkillRegistryBaseUrl =
    'https://agentregistry.googleapis.com/v1alpha';
const List<String> _cloudPlatformScopes = <String>[
  'https://www.googleapis.com/auth/cloud-platform',
];
final RegExp _safeRegistryIdPattern = RegExp(
  r'^[a-z0-9]+(?:[._-][a-z0-9]+)*$',
);

bool _isValidRegistryId(String name) {
  return name.length <= 256 && _safeRegistryIdPattern.hasMatch(name);
}

/// HTTP response payload used by [GcpSkillRegistry].
class GcpSkillRegistryHttpResponse {
  /// Creates an HTTP response wrapper.
  GcpSkillRegistryHttpResponse({
    required this.statusCode,
    required this.body,
    Map<String, String>? headers,
  }) : headers = headers ?? <String, String>{};

  /// HTTP status code.
  final int statusCode;

  /// Decoded response body.
  final Map<String, Object?> body;

  /// Response headers.
  final Map<String, String> headers;
}

/// Function that executes one Skill Registry GET request.
typedef GcpSkillRegistryHttpGetProvider =
    Future<GcpSkillRegistryHttpResponse> Function(
      Uri uri, {
      required Map<String, String> headers,
    });

/// Function that executes one Skill Registry POST request.
typedef GcpSkillRegistryHttpPostProvider =
    Future<GcpSkillRegistryHttpResponse> Function(
      Uri uri, {
      required Map<String, String> headers,
      required Map<String, Object?> body,
    });

/// Function that resolves auth headers for Skill Registry requests.
typedef GcpSkillRegistryAuthHeadersProvider =
    Future<Map<String, String>> Function();

/// Google Cloud implementation of [SkillRegistry].
class GcpSkillRegistry extends SkillRegistry {
  /// Creates a Google Cloud Skill Registry client.
  GcpSkillRegistry({
    String? projectId,
    String? location,
    Uri? apiBaseUri,
    String? quotaProjectId,
    GcpSkillRegistryHttpGetProvider? httpGetProvider,
    GcpSkillRegistryHttpPostProvider? httpPostProvider,
    GcpSkillRegistryAuthHeadersProvider? authHeadersProvider,
  }) : projectId =
           (projectId ?? Platform.environment['GOOGLE_CLOUD_PROJECT'] ?? '')
               .trim(),
       location =
           (location ?? Platform.environment['GOOGLE_CLOUD_LOCATION'] ?? '')
               .trim(),
       _quotaProjectId =
           (quotaProjectId ??
                   Platform.environment['GOOGLE_CLOUD_QUOTA_PROJECT'] ??
                   '')
               .trim(),
       _apiBaseUri =
           apiBaseUri ??
           Uri.parse(
             (Platform.environment['AGENT_REGISTRY_ENDPOINT'] ?? '').trim().isNotEmpty
                 ? Platform.environment['AGENT_REGISTRY_ENDPOINT']!.trim()
                 : _gcpSkillRegistryBaseUrl,
           ),
       _httpGetProvider =
           httpGetProvider ?? _defaultGcpSkillRegistryHttpGetProvider,
       _httpPostProvider =
           httpPostProvider ?? _defaultGcpSkillRegistryHttpPostProvider,
       _authHeadersProvider =
           authHeadersProvider ?? _defaultGcpSkillRegistryAuthHeadersProvider {
    if (this.projectId.isEmpty || this.location.isEmpty) {
      throw ArgumentError('projectId and location must be provided');
    }
  }

  /// Google Cloud project id.
  final String projectId;

  /// Google Cloud location.
  final String location;

  final String _quotaProjectId;
  final Uri _apiBaseUri;
  final GcpSkillRegistryHttpGetProvider _httpGetProvider;
  final GcpSkillRegistryHttpPostProvider _httpPostProvider;
  final GcpSkillRegistryAuthHeadersProvider _authHeadersProvider;

  String get _basePath =>
      'projects/${Uri.encodeComponent(projectId)}/locations/${Uri.encodeComponent(location)}';

  @override
  Future<Skill> getSkill({required String name, String? version}) async {
    final String resourceName = _skillResourceName(name);
    final Map<String, Object?> skillResource = await _makeGetRequest(
      resourceName,
    );
    final String? zippedFilesystem =
        _readString(skillResource['zippedFilesystem']) ??
        _readString(skillResource['zipped_filesystem']);
    if (zippedFilesystem != null && zippedFilesystem.trim().isNotEmpty) {
      return loadSkillFromZipBytes(base64Decode(zippedFilesystem));
    }

    final String? revisionName =
        (version != null && version.trim().isNotEmpty)
        ? '$resourceName/revisions/${Uri.encodeComponent(version.trim())}'
        : (_readString(skillResource['defaultRevision']) ??
              _readString(skillResource['default_revision']));
    if (revisionName == null || revisionName.trim().isEmpty) {
      throw ArgumentError(
        "Skill '$name' does not contain zipped filesystem or defaultRevision.",
      );
    }

    final List<int> zipBytes = await _downloadMediaBytes(revisionName.trim());
    return loadSkillFromZipBytes(zipBytes);
  }

  @override
  Future<List<Frontmatter>> searchSkills({
    required String query,
    Map<String, Object?>? filters,
  }) async {
    Map<String, Object?> response;
    try {
      response = await _makePostRequest(
        'skills:search',
        body: <String, Object?>{'search_string': query},
      );
    } catch (_) {
      response = await _makeGetRequest('skills');
    }
    final List<Object?> retrievedSkills =
        _readList(response['skills']) ??
        _readList(response['retrievedSkills']) ??
        _readList(response['retrieved_skills']) ??
        const <Object?>[];

    final List<Frontmatter> results = <Frontmatter>[];
    for (final Object? item in retrievedSkills) {
      if (item is! Map) {
        continue;
      }
      final Map<String, Object?> skill = _toStringObjectMap(item);
      final String rawName =
          _readString(skill['skillName']) ??
          _readString(skill['skill_name']) ??
          _readString(skill['name']) ??
          '';
      final String name = rawName.split('/').last;
      final String description =
          _readString(skill['description']) ??
          _readString(skill['displayDescription']) ??
          '';
      try {
        results.add(Frontmatter(name: name, description: description));
      } catch (_) {
        // Skip search results failing frontmatter validation
      }
    }
    return results;
  }

  @override
  String getSearchDescription() {
    return 'Searches for relevant skills in Google Cloud Skill Registry.';
  }

  Future<Map<String, String>> _buildHeaders() async {
    final Map<String, String> headers = <String, String>{
      ...await _authHeadersProvider(),
      'Content-Type': 'application/json',
      if (_quotaProjectId.isNotEmpty) 'x-goog-user-project': _quotaProjectId,
    };
    return headers;
  }

  Future<List<int>> _downloadMediaBytes(String revisionPath) async {
    final Uri uri = _buildRequestUri(revisionPath).replace(
      queryParameters: const <String, String>{'alt': 'media'},
    );
    final Map<String, String> headers = await _buildHeaders();
    if (_httpGetProvider != _defaultGcpSkillRegistryHttpGetProvider) {
      final GcpSkillRegistryHttpResponse response = await _httpGetProvider(
        uri,
        headers: headers,
      );
      _throwIfUnsuccessful(response);
      final String? rawB64 =
          _readString(response.body['zippedFilesystem']) ??
          _readString(response.body['zipped_filesystem']) ??
          _readString(response.body['data']);
      if (rawB64 != null && rawB64.isNotEmpty) {
        return base64Decode(rawB64);
      }
      throw StateError('Media download returned empty zip payload.');
    }

    final HttpClient client = HttpClient();
    client.connectionTimeout = const Duration(seconds: 10);
    try {
      Uri currentUri = uri;
      Map<String, String> currentHeaders = Map<String, String>.from(headers);
      for (int hop = 0; hop < 5; hop += 1) {
        final HttpClientRequest request = await client.getUrl(currentUri);
        request.followRedirects = false;
        currentHeaders.forEach(request.headers.set);
        final HttpClientResponse response = await request.close();
        if (response.isRedirect &&
            response.headers.value(HttpHeaders.locationHeader) != null) {
          final Uri nextUri = currentUri.resolve(
            response.headers.value(HttpHeaders.locationHeader)!,
          );
          await response.drain<void>();
          if (nextUri.origin != currentUri.origin) {
            currentHeaders = Map<String, String>.from(currentHeaders)
              ..removeWhere(
                (String k, _) =>
                    k.toLowerCase() == 'authorization' ||
                    k.toLowerCase().startsWith('x-goog-'),
              );
          }
          currentUri = nextUri;
          continue;
        }
        final List<int> bytes = await response.fold<List<int>>(
          <int>[],
          (List<int> acc, List<int> chunk) => acc..addAll(chunk),
        );
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw StateError(
            'Media download failed with status ${response.statusCode}.',
          );
        }
        return bytes;
      }
      throw StateError('Too many redirects downloading skill media.');
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, Object?>> _makeGetRequest(String path) async {
    final Uri uri = _buildRequestUri(path);
    try {
      final GcpSkillRegistryHttpResponse response = await _httpGetProvider(
        uri,
        headers: await _buildHeaders(),
      );
      _throwIfUnsuccessful(response);
      return response.body;
    } on SocketException catch (error) {
      throw StateError('API request failed (network error): $error');
    } on HandshakeException catch (error) {
      throw StateError('API request failed (network error): $error');
    } catch (error) {
      if (error is StateError || error is ArgumentError) {
        rethrow;
      }
      throw StateError('API request failed: $error');
    }
  }

  Future<Map<String, Object?>> _makePostRequest(
    String path, {
    required Map<String, Object?> body,
  }) async {
    final Uri uri = _buildRequestUri(path);
    try {
      final GcpSkillRegistryHttpResponse response = await _httpPostProvider(
        uri,
        headers: await _buildHeaders(),
        body: body,
      );
      _throwIfUnsuccessful(response);
      return response.body;
    } on SocketException catch (error) {
      throw StateError('API request failed (network error): $error');
    } on HandshakeException catch (error) {
      throw StateError('API request failed (network error): $error');
    } catch (error) {
      if (error is StateError || error is ArgumentError) {
        rethrow;
      }
      throw StateError('API request failed: $error');
    }
  }

  String _skillResourceName(String name) {
    final String trimmed = name.trim();
    if (trimmed.startsWith('projects/')) {
      return trimmed;
    }
    if (!_isValidRegistryId(trimmed)) {
      throw ArgumentError.value(
        name,
        'name',
        'Invalid skill registry ID: must be <= 256 chars and match ^[a-z0-9]+(?:[._-][a-z0-9]+)*\$',
      );
    }
    return '$_basePath/skills/${Uri.encodeComponent(trimmed)}';
  }

  Uri _buildRequestUri(String path) {
    final String base = _apiBaseUri.toString().replaceFirst(RegExp(r'/+$'), '');
    final String resolvedPath = path.startsWith('projects/')
        ? path
        : '$_basePath/$path';
    return Uri.parse('$base/$resolvedPath');
  }
}

void _throwIfUnsuccessful(GcpSkillRegistryHttpResponse response) {
  if (response.statusCode >= 200 && response.statusCode < 300) {
    return;
  }
  throw StateError(
    'API request failed with status ${response.statusCode}: '
    '${_responseBodySummary(response.body)}',
  );
}

Future<GcpSkillRegistryHttpResponse> _defaultGcpSkillRegistryHttpGetProvider(
  Uri uri, {
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 5);
  try {
    final HttpClientRequest request = await client.getUrl(uri);
    headers.forEach(request.headers.set);
    final HttpClientResponse response = await request.close();
    return await _decodeHttpResponse(response);
  } finally {
    client.close(force: true);
  }
}

Future<GcpSkillRegistryHttpResponse> _defaultGcpSkillRegistryHttpPostProvider(
  Uri uri, {
  required Map<String, String> headers,
  required Map<String, Object?> body,
}) async {
  final HttpClient client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 5);
  try {
    final HttpClientRequest request = await client.postUrl(uri);
    headers.forEach(request.headers.set);
    request.write(jsonEncode(body));
    final HttpClientResponse response = await request.close();
    return await _decodeHttpResponse(response);
  } finally {
    client.close(force: true);
  }
}

Future<GcpSkillRegistryHttpResponse> _decodeHttpResponse(
  HttpClientResponse response,
) async {
  final String bodyText = await utf8.decoder.bind(response).join();
  final Object? decoded = bodyText.trim().isEmpty
      ? <String, Object?>{}
      : jsonDecode(bodyText);
  final Map<String, Object?> body = decoded is Map
      ? _toStringObjectMap(decoded)
      : <String, Object?>{};
  final Map<String, String> responseHeaders = <String, String>{};
  response.headers.forEach((String key, List<String> values) {
    responseHeaders[key] = values.join(',');
  });
  return GcpSkillRegistryHttpResponse(
    statusCode: response.statusCode,
    body: body,
    headers: responseHeaders,
  );
}

Future<Map<String, String>>
_defaultGcpSkillRegistryAuthHeadersProvider() async {
  final String token = await resolveDefaultGoogleAccessToken(
    scopes: _cloudPlatformScopes,
  );
  return <String, String>{'Authorization': 'Bearer $token'};
}

String? _readString(Object? value) {
  if (value is String && value.isNotEmpty) {
    return value;
  }
  return null;
}

List<Object?>? _readList(Object? value) {
  return value is List ? value : null;
}

Map<String, Object?> _toStringObjectMap(Map value) {
  return value.map(
    (Object? key, Object? innerValue) =>
        MapEntry<String, Object?>('$key', innerValue),
  );
}

String _responseBodySummary(Map<String, Object?> body) {
  final Object? error = body['error'];
  if (error != null) {
    return '$error';
  }
  final String encoded = jsonEncode(body);
  return encoded.length <= 200 ? encoded : '${encoded.substring(0, 200)}...';
}
