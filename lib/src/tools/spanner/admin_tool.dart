/// Experimental Spanner admin helpers and runtime client abstractions.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../_google_access_token.dart';
import '../_google_auth_token.dart';
import '../../version.dart';
import 'spanner_credentials.dart';

/// Default ADK user-agent string for Spanner admin requests.
const String spannerAdminUserAgent =
    'adk-spanner-admin-tool google-adk/$adkVersion';

/// REST-style client for Spanner admin APIs.
abstract class SpannerAdminClient {
  /// Lists instance ids within the configured project.
  FutureOr<Iterable<String>> listInstances();

  /// Returns instance details for [instanceId].
  FutureOr<Map<String, Object?>> getInstance(String instanceId);

  /// Lists instance config ids within the configured project.
  FutureOr<Iterable<String>> listInstanceConfigs();

  /// Returns instance config details for [configId].
  FutureOr<Map<String, Object?>> getInstanceConfig(String configId);

  /// Creates a new instance and waits for completion.
  FutureOr<void> createInstance({
    required String instanceId,
    required String configId,
    required String displayName,
    int nodes = 1,
  });

  /// Lists database ids within [instanceId].
  FutureOr<Iterable<String>> listDatabases(String instanceId);

  /// Creates a database and waits for completion.
  FutureOr<void> createDatabase({
    required String instanceId,
    required String databaseId,
  });

  /// User-agent header value.
  String get userAgent;

  /// Updates the user-agent header value.
  set userAgent(String value);
}

/// Factory for [SpannerAdminClient] instances.
typedef SpannerAdminClientFactory =
    SpannerAdminClient Function({
      required String project,
      required Object credentials,
    });

SpannerAdminClientFactory _spannerAdminClientFactory =
    _defaultSpannerAdminClientFactory;

/// Returns a configured Spanner admin client for [project].
SpannerAdminClient getSpannerAdminClient({
  required String project,
  required Object credentials,
}) {
  final SpannerAdminClient client = _spannerAdminClientFactory(
    project: project,
    credentials: credentials,
  );
  client.userAgent = spannerAdminUserAgent;
  return client;
}

/// Overrides the Spanner admin client factory.
void setSpannerAdminClientFactory(SpannerAdminClientFactory factory) {
  _spannerAdminClientFactory = factory;
}

/// Restores the default Spanner admin client factory.
void resetSpannerAdminClientFactory() {
  _spannerAdminClientFactory = _defaultSpannerAdminClientFactory;
}

/// Lists Spanner instances in [projectId].
Future<Map<String, Object?>> listInstances({
  required String projectId,
  required Object credentials,
}) async {
  try {
    final SpannerAdminClient client = getSpannerAdminClient(
      project: projectId,
      credentials: credentials,
    );
    final Iterable<String> instances = await client.listInstances();
    return <String, Object?>{
      'status': 'SUCCESS',
      'results': instances.toList(growable: false),
    };
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Returns Spanner instance details for [instanceId].
Future<Map<String, Object?>> getInstance({
  required String projectId,
  required String instanceId,
  required Object credentials,
}) async {
  try {
    final SpannerAdminClient client = getSpannerAdminClient(
      project: projectId,
      credentials: credentials,
    );
    return <String, Object?>{
      'status': 'SUCCESS',
      'results': await client.getInstance(instanceId),
    };
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Lists instance config ids in [projectId].
Future<Map<String, Object?>> listInstanceConfigs({
  required String projectId,
  required Object credentials,
}) async {
  try {
    final SpannerAdminClient client = getSpannerAdminClient(
      project: projectId,
      credentials: credentials,
    );
    final Iterable<String> configs = await client.listInstanceConfigs();
    return <String, Object?>{
      'status': 'SUCCESS',
      'results': configs.toList(growable: false),
    };
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Returns instance config details for [configId].
Future<Map<String, Object?>> getInstanceConfig({
  required String projectId,
  required String configId,
  required Object credentials,
}) async {
  try {
    final SpannerAdminClient client = getSpannerAdminClient(
      project: projectId,
      credentials: credentials,
    );
    return <String, Object?>{
      'status': 'SUCCESS',
      'results': await client.getInstanceConfig(configId),
    };
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Creates a Spanner instance and waits for completion.
Future<Map<String, Object?>> createInstance({
  required String projectId,
  required String instanceId,
  required String configId,
  required String displayName,
  required Object credentials,
  int nodes = 1,
}) async {
  try {
    final SpannerAdminClient client = getSpannerAdminClient(
      project: projectId,
      credentials: credentials,
    );
    await client.createInstance(
      instanceId: instanceId,
      configId: configId,
      displayName: displayName,
      nodes: nodes,
    );
    return <String, Object?>{
      'status': 'SUCCESS',
      'results': 'Instance $instanceId created successfully.',
    };
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Lists database ids within [instanceId].
Future<Map<String, Object?>> listDatabases({
  required String projectId,
  required String instanceId,
  required Object credentials,
}) async {
  try {
    final SpannerAdminClient client = getSpannerAdminClient(
      project: projectId,
      credentials: credentials,
    );
    final Iterable<String> databases = await client.listDatabases(instanceId);
    return <String, Object?>{
      'status': 'SUCCESS',
      'results': databases.toList(growable: false),
    };
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Creates a database in [instanceId].
Future<Map<String, Object?>> createDatabase({
  required String projectId,
  required String instanceId,
  required String databaseId,
  required Object credentials,
}) async {
  try {
    final SpannerAdminClient client = getSpannerAdminClient(
      project: projectId,
      credentials: credentials,
    );
    await client.createDatabase(instanceId: instanceId, databaseId: databaseId);
    return <String, Object?>{'status': 'SUCCESS'};
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

SpannerAdminClient _defaultSpannerAdminClientFactory({
  required String project,
  required Object credentials,
}) {
  return _RestSpannerAdminClient(
    project: project,
    credentials: credentials,
    userAgent: spannerAdminUserAgent,
  );
}

class _RestSpannerAdminClient implements SpannerAdminClient {
  _RestSpannerAdminClient({
    required this.project,
    required this.credentials,
    required String userAgent,
  }) : _userAgent = userAgent;

  final String project;
  final Object credentials;
  String _userAgent;

  static const String _baseApiUrl = 'https://spanner.googleapis.com';

  @override
  String get userAgent => _userAgent;

  @override
  set userAgent(String value) {
    _userAgent = value.trim().isEmpty ? spannerAdminUserAgent : value;
  }

  @override
  Future<Iterable<String>> listInstances() async {
    final Map<String, Object?> response = await requestJson(
      method: 'GET',
      path: '/v1/projects/$project/instances',
    );
    final Object? instances = response['instances'];
    if (instances is! List) {
      return const <String>[];
    }
    final List<String> results = <String>[];
    for (final Object? item in instances) {
      if (item is! Map) {
        continue;
      }
      final Object? name = item['name'];
      if (name == null) {
        continue;
      }
      results.add('$name'.split('/').last);
    }
    return results;
  }

  @override
  Future<Map<String, Object?>> getInstance(String instanceId) async {
    final Map<String, Object?> instance = await requestJson(
      method: 'GET',
      path: '/v1/projects/$project/instances/$instanceId',
    );
    return <String, Object?>{
      'instance_id': instanceId,
      'display_name': '${instance['displayName'] ?? ''}',
      'config': instance['config'],
      'node_count': _asInt(instance['nodeCount']),
      'processing_units': _asInt(instance['processingUnits']),
      'labels': _asStringObjectMap(instance['labels']),
    };
  }

  @override
  Future<Iterable<String>> listInstanceConfigs() async {
    final Map<String, Object?> response = await requestJson(
      method: 'GET',
      path: '/v1/projects/$project/instanceConfigs',
    );
    final Object? configs = response['instanceConfigs'];
    if (configs is! List) {
      return const <String>[];
    }
    final List<String> results = <String>[];
    for (final Object? item in configs) {
      if (item is! Map) {
        continue;
      }
      final Object? name = item['name'];
      if (name == null) {
        continue;
      }
      results.add('$name'.split('/').last);
    }
    return results;
  }

  @override
  Future<Map<String, Object?>> getInstanceConfig(String configId) async {
    final Map<String, Object?> config = await requestJson(
      method: 'GET',
      path: '/v1/projects/$project/instanceConfigs/$configId',
    );
    final List<Object?> replicas = <Object?>[];
    final Object? rawReplicas = config['replicas'];
    if (rawReplicas is List) {
      for (final Object? replica in rawReplicas) {
        if (replica is! Map) {
          continue;
        }
        replicas.add(<String, Object?>{
          'location': replica['location'],
          'type': replica['type'],
          'default_leader_location': replica['defaultLeaderLocation'],
        });
      }
    }
    return <String, Object?>{
      'name': config['name'],
      'display_name': config['displayName'],
      'replicas': replicas,
      'labels': _asStringObjectMap(config['labels']),
    };
  }

  @override
  Future<void> createInstance({
    required String instanceId,
    required String configId,
    required String displayName,
    int nodes = 1,
  }) async {
    final Map<String, Object?> operation = await requestJson(
      method: 'POST',
      path: '/v1/projects/$project/instances',
      queryParameters: <String, String>{'instanceId': instanceId},
      body: <String, Object?>{
        'displayName': displayName,
        'config': 'projects/$project/instanceConfigs/$configId',
        'nodeCount': nodes,
      },
    );
    await _waitForOperation(operation);
  }

  @override
  Future<Iterable<String>> listDatabases(String instanceId) async {
    final Map<String, Object?> response = await requestJson(
      method: 'GET',
      path: '/v1/projects/$project/instances/$instanceId/databases',
    );
    final Object? databases = response['databases'];
    if (databases is! List) {
      return const <String>[];
    }
    final List<String> results = <String>[];
    for (final Object? item in databases) {
      if (item is! Map) {
        continue;
      }
      final Object? name = item['name'];
      if (name == null) {
        continue;
      }
      results.add('$name'.split('/').last);
    }
    return results;
  }

  @override
  Future<void> createDatabase({
    required String instanceId,
    required String databaseId,
  }) async {
    final Map<String, Object?> operation = await requestJson(
      method: 'POST',
      path: '/v1/projects/$project/instances/$instanceId/databases',
      body: <String, Object?>{
        'createStatement': 'CREATE DATABASE `$databaseId`',
      },
    );
    await _waitForOperation(operation);
  }

  Future<void> _waitForOperation(Map<String, Object?> operation) async {
    final Object? name = operation['name'];
    if (name == null) {
      return;
    }

    final DateTime deadline = DateTime.now().add(const Duration(minutes: 5));
    Map<String, Object?> current = operation;
    while (!_isOperationDone(current)) {
      if (DateTime.now().isAfter(deadline)) {
        throw TimeoutException(
          'Timed out waiting for Spanner admin operation.',
        );
      }
      await Future<void>.delayed(const Duration(seconds: 1));
      current = await requestJson(method: 'GET', path: '/v1/$name');
    }

    final Object? error = current['error'];
    if (error != null) {
      throw StateError('Spanner admin operation failed: $error');
    }
  }

  bool _isOperationDone(Map<String, Object?> operation) {
    final Object? done = operation['done'];
    if (done is bool) {
      return done;
    }
    return '$done'.toLowerCase() == 'true';
  }

  Future<_ApiResponse> request({
    required String method,
    required String path,
    Map<String, String>? queryParameters,
    Map<String, Object?>? body,
  }) async {
    final Uri uri = Uri.parse(_baseApiUrl).replace(
      path: path,
      queryParameters: queryParameters == null || queryParameters.isEmpty
          ? null
          : queryParameters,
    );
    final String accessToken = await _resolveAccessToken();

    final HttpClient httpClient = HttpClient();
    try {
      final HttpClientRequest httpRequest = await httpClient.openUrl(
        method.toUpperCase(),
        uri,
      );
      httpRequest.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer $accessToken',
      );
      httpRequest.headers.set(HttpHeaders.acceptHeader, 'application/json');
      httpRequest.headers.set(HttpHeaders.userAgentHeader, _userAgent);
      if (body != null) {
        httpRequest.headers.contentType = ContentType.json;
        httpRequest.write(jsonEncode(body));
      }
      final HttpClientResponse response = await httpRequest.close();
      final String bodyText = await utf8.decoder.bind(response).join();
      return _ApiResponse(
        statusCode: response.statusCode,
        bodyText: bodyText,
        uri: uri,
      );
    } finally {
      httpClient.close(force: true);
    }
  }

  Future<Map<String, Object?>> requestJson({
    required String method,
    required String path,
    Map<String, String>? queryParameters,
    Map<String, Object?>? body,
    Set<int> acceptedStatusCodes = const <int>{200},
  }) async {
    final _ApiResponse response = await request(
      method: method,
      path: path,
      queryParameters: queryParameters,
      body: body,
    );
    if (!acceptedStatusCodes.contains(response.statusCode)) {
      throw HttpException(
        'Spanner admin API request failed (${response.statusCode}): '
        '${response.bodyText}',
        uri: response.uri,
      );
    }
    if (response.bodyText.trim().isEmpty) {
      return <String, Object?>{};
    }
    final Object? decoded = jsonDecode(response.bodyText);
    if (decoded is! Map) {
      throw StateError('Spanner admin API response is not a JSON object.');
    }
    return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
  }

  Future<String> _resolveAccessToken() async {
    final String? explicit = tryExtractGoogleAccessToken(credentials);
    if (explicit != null && explicit.isNotEmpty) {
      return explicit;
    }

    try {
      return await resolveDefaultGoogleAccessToken(scopes: spannerDefaultScope);
    } on StateError {
      throw StateError(
        'Unable to resolve Cloud Spanner admin access token. '
        'Provide oauth2 credentials, set GOOGLE_OAUTH_ACCESS_TOKEN, '
        'or login with `gcloud auth application-default login`.',
      );
    }
  }
}

class _ApiResponse {
  _ApiResponse({
    required this.statusCode,
    required this.bodyText,
    required this.uri,
  });

  final int statusCode;
  final String bodyText;
  final Uri uri;
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  return int.tryParse('$value');
}

Map<String, Object?> _asStringObjectMap(Object? value) {
  if (value is! Map) {
    return <String, Object?>{};
  }
  return value.map((Object? key, Object? value) => MapEntry('$key', value));
}
