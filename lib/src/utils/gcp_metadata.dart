/// GCP instance metadata helpers for runtime environment defaults.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String _projectEnv = 'GOOGLE_CLOUD_PROJECT';
const String _enterpriseEnv = 'GOOGLE_GENAI_USE_ENTERPRISE';
const String _vertexAiEnv = 'GOOGLE_GENAI_USE_VERTEXAI';
const List<String> _apiKeyEnvs = <String>['GOOGLE_API_KEY', 'GEMINI_API_KEY'];
const String _credentialsEnv = 'GOOGLE_APPLICATION_CREDENTIALS';
const Duration _metadataTimeout = Duration(seconds: 1);

final Uri _metadataFlavorUri = Uri.parse(
  'http://metadata.google.internal/computeMetadata/v1/',
);
final Uri _metadataProjectIdUri = Uri.parse(
  'http://metadata.google.internal/computeMetadata/v1/project/project-id',
);

String? _cachedProjectId;

/// Clears the cached GCP metadata project ID for testing.
void resetGcpMetadataCacheForTesting() {
  _cachedProjectId = null;
}

/// Returns the GCP project ID from the instance metadata server, if available.
Future<String?> getProjectIdFromMetadata({
  HttpClient? httpClient,
  Duration timeout = _metadataTimeout,
}) async {
  if (_cachedProjectId != null) {
    return _cachedProjectId!.isEmpty ? null : _cachedProjectId;
  }

  final HttpClient client = httpClient ?? HttpClient();
  final bool ownsClient = httpClient == null;
  client.connectionTimeout = timeout;
  try {
    final HttpClientRequest pingRequest = await client
        .getUrl(_metadataFlavorUri)
        .timeout(timeout);
    pingRequest.headers.set('Metadata-Flavor', 'Google');
    final HttpClientResponse pingResponse = await pingRequest.close().timeout(
      timeout,
    );
    await pingResponse.drain<void>();
    if (pingResponse.statusCode != 200 ||
        pingResponse.headers.value('metadata-flavor') != 'Google') {
      return null;
    }

    final HttpClientRequest projectRequest = await client
        .getUrl(_metadataProjectIdUri)
        .timeout(timeout);
    projectRequest.headers.set('Metadata-Flavor', 'Google');
    final HttpClientResponse projectResponse = await projectRequest
        .close()
        .timeout(timeout);
    final String body = await utf8.decoder
        .bind(projectResponse)
        .join()
        .timeout(timeout);
    if (projectResponse.statusCode != 200) {
      return null;
    }
    final String project = body.trim();
    _cachedProjectId = project;
    return project.isEmpty ? null : project;
  } on Object {
    return null;
  } finally {
    if (ownsClient) {
      client.close(force: true);
    }
  }
}

bool _hasApiKey({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? environment,
}) {
  if (clientKwargs != null &&
      '${clientKwargs['api_key'] ?? clientKwargs['apiKey'] ?? ''}'
          .trim()
          .isNotEmpty) {
    return true;
  }
  final Map<String, String> env = environment ?? Platform.environment;
  for (final String name in _apiKeyEnvs) {
    if ((env[name] ?? '').trim().isNotEmpty) {
      return true;
    }
  }
  return false;
}

bool _hasCredentials({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? environment,
}) {
  if (clientKwargs != null && clientKwargs['credentials'] != null) {
    return true;
  }
  final Map<String, String> env = environment ?? Platform.environment;
  if ((env[_credentialsEnv] ?? '').trim().isNotEmpty) {
    return true;
  }
  return false;
}

/// Returns whether enterprise (Vertex AI) mode is explicitly enabled (`true`),
/// explicitly disabled (`false`), or unset (`null`).
bool? getEnterpriseSetting({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? environment,
}) {
  if (clientKwargs != null) {
    if (clientKwargs['enterprise'] == false ||
        clientKwargs['vertexai'] == false) {
      return false;
    }
    if (clientKwargs['enterprise'] == true ||
        clientKwargs['vertexai'] == true) {
      return true;
    }
  }
  final Map<String, String> env = environment ?? Platform.environment;
  if (env.containsKey(_enterpriseEnv)) {
    final String val = (env[_enterpriseEnv] ?? '').toLowerCase();
    return val == '1' || val == 'true';
  }
  if (env.containsKey(_vertexAiEnv)) {
    final String val = (env[_vertexAiEnv] ?? '').toLowerCase();
    return val == '1' || val == 'true';
  }
  return null;
}

/// Returns GCP runtime defaults (currently `{'project': project}`) to pass to
/// Vertex AI clients when running on GCP with enterprise mode enabled.
Future<Map<String, Object?>> getGcpClientDefaults({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? environment,
  HttpClient? httpClient,
}) async {
  if (_hasApiKey(clientKwargs: clientKwargs, environment: environment)) {
    return <String, Object?>{};
  }
  if (_hasCredentials(clientKwargs: clientKwargs, environment: environment)) {
    return <String, Object?>{};
  }
  if (getEnterpriseSetting(
        clientKwargs: clientKwargs,
        environment: environment,
      ) !=
      true) {
    return <String, Object?>{};
  }

  final Map<String, String> env = environment ?? Platform.environment;
  final bool hasProject =
      (clientKwargs != null && clientKwargs.containsKey('project')) ||
      (env[_projectEnv] ?? '').trim().isNotEmpty;
  if (hasProject) {
    return <String, Object?>{};
  }

  final String? project = await getProjectIdFromMetadata(
    httpClient: httpClient,
  );
  if (project == null || project.isEmpty) {
    return <String, Object?>{};
  }
  return <String, Object?>{'project': project};
}
