/// Secret Manager helpers for API Hub authentication flows.
library;

import 'dart:convert';
import 'dart:io';

import 'package:googleapis_auth/auth_io.dart' as auth;
import 'package:http/http.dart' as http;

import '../../_google_access_token.dart';

/// Fetches a secret payload from Secret Manager.
typedef SecretManagerSecretFetcher =
    Future<String> Function({
      required String resourceName,
      String? serviceAccountJson,
      String? authToken,
    });

SecretManagerSecretFetcher _secretManagerSecretFetcher =
    _defaultSecretManagerSecretFetcher;

/// Overrides the secret fetcher used by [SecretManagerClient].
void setSecretManagerSecretFetcher(SecretManagerSecretFetcher fetcher) {
  _secretManagerSecretFetcher = fetcher;
}

/// Restores the default Secret Manager fetcher implementation.
void resetSecretManagerSecretFetcher() {
  _secretManagerSecretFetcher = _defaultSecretManagerSecretFetcher;
}

/// Small client for resolving Secret Manager secret values.
class SecretManagerClient {
  /// Creates a secret manager client.
  SecretManagerClient({
    this.serviceAccountJson,
    this.authToken,
    this.httpClient,
  }) {
    if (serviceAccountJson != null && serviceAccountJson!.isNotEmpty) {
      try {
        jsonDecode(serviceAccountJson!);
      } on FormatException catch (error) {
        throw ArgumentError('Invalid service account JSON: $error');
      }
    }
  }

  /// Optional service-account JSON used to exchange access tokens.
  final String? serviceAccountJson;

  /// Optional pre-resolved auth token.
  final String? authToken;

  /// Optional injected HTTP client used for Secret Manager REST requests.
  final http.Client? httpClient;

  /// Resolves the secret text stored at [resourceName].
  Future<String> getSecret(String resourceName, {String? apiEndpoint}) async {
    final String resolvedAuthToken = await _resolveAuthToken(
      serviceAccountJson: serviceAccountJson,
      authToken: authToken,
    );
    if ((apiEndpoint == null ||
            apiEndpoint == 'https://secretmanager.googleapis.com') &&
        httpClient == null &&
        _secretManagerSecretFetcher != _defaultSecretManagerSecretFetcher) {
      return _secretManagerSecretFetcher(
        resourceName: resourceName,
        serviceAccountJson: serviceAccountJson,
        authToken: resolvedAuthToken,
      );
    }
    if (apiEndpoint == null &&
        httpClient == null &&
        _secretManagerSecretFetcher == _defaultSecretManagerSecretFetcher) {
      return _secretManagerSecretFetcher(
        resourceName: resourceName,
        serviceAccountJson: serviceAccountJson,
        authToken: resolvedAuthToken,
      );
    }
    return _defaultSecretManagerSecretFetcher(
      resourceName: resourceName,
      serviceAccountJson: serviceAccountJson,
      authToken: resolvedAuthToken,
      apiEndpoint: apiEndpoint ?? 'https://secretmanager.googleapis.com',
      httpClient: httpClient,
    );
  }
}

Future<String> _defaultSecretManagerSecretFetcher({
  required String resourceName,
  String? serviceAccountJson,
  String? authToken,
  String apiEndpoint = 'https://secretmanager.googleapis.com',
  http.Client? httpClient,
}) async {
  final String token = await _resolveAuthToken(
    serviceAccountJson: serviceAccountJson,
    authToken: authToken,
  );
  final String normalizedResourceName = resourceName.startsWith('/')
      ? resourceName.substring(1)
      : resourceName;
  final String base = apiEndpoint.endsWith('/')
      ? apiEndpoint.substring(0, apiEndpoint.length - 1)
      : apiEndpoint;
  final Uri uri = Uri.parse(
    '$base/v1/$normalizedResourceName:access',
  );

  final int statusCode;
  final String body;
  if (httpClient != null) {
    final http.Response response = await httpClient.get(
      uri,
      headers: <String, String>{
        HttpHeaders.authorizationHeader: 'Bearer $token',
        HttpHeaders.acceptHeader: 'application/json',
      },
    );
    statusCode = response.statusCode;
    body = response.body;
  } else {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.getUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');

      final HttpClientResponse response = await request.close();
      statusCode = response.statusCode;
      body = await utf8.decodeStream(response);
    } finally {
      client.close(force: true);
    }
  }

  if (statusCode < 200 || statusCode >= 300) {
    throw HttpException(
      'Secret Manager access failed ($statusCode): $body',
      uri: uri,
    );
  }

  final Object? decoded = body.isEmpty ? null : jsonDecode(body);
  if (decoded is! Map) {
    throw StateError('Secret Manager response is malformed.');
  }
  final Map<String, Object?> payload = _readMap(decoded['payload']);
  final String encoded = _readString(payload['data']) ?? '';
  if (encoded.isEmpty) {
    return '';
  }
  try {
    return utf8.decode(base64Decode(encoded));
  } on FormatException catch (error) {
    throw StateError('Secret Manager payload is not valid base64: $error');
  }
}

Future<String> _resolveAuthToken({
  String? serviceAccountJson,
  String? authToken,
}) async {
  final String explicitToken = (authToken ?? '').trim();
  if (explicitToken.isNotEmpty) {
    return explicitToken;
  }

  final String? serviceAccountToken = await _resolveServiceAccountToken(
    serviceAccountJson,
  );
  if (serviceAccountToken != null && serviceAccountToken.isNotEmpty) {
    return serviceAccountToken;
  }

  try {
    return await resolveDefaultGoogleAccessToken(
      scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
    );
  } catch (error) {
    throw ArgumentError(
      "'service_account_json' or 'auth_token' are both missing, and error "
      'occurred while trying to use default credentials: $error',
    );
  }
}

Future<String?> _resolveServiceAccountToken(String? serviceAccountJson) async {
  final String normalized = (serviceAccountJson ?? '').trim();
  if (normalized.isEmpty) {
    return null;
  }

  final Object? decoded;
  try {
    decoded = jsonDecode(normalized);
  } on FormatException catch (error) {
    throw ArgumentError('Invalid service account JSON: $error');
  }
  if (decoded is! Map) {
    throw ArgumentError('Invalid service account JSON: expected object.');
  }

  final Map<String, Object?> json = decoded.map(
    (Object? key, Object? value) => MapEntry('$key', value),
  );
  final String? embeddedToken = _readString(
    json['access_token'] ??
        json['token'] ??
        _readMap(json['oauth2'])['access_token'],
  );
  if (embeddedToken != null && embeddedToken.trim().isNotEmpty) {
    return embeddedToken.trim();
  }

  final Map<String, dynamic> serviceAccountJsonMap = json.map(
    (String key, Object? value) => MapEntry<String, dynamic>(key, value),
  );

  final auth.ServiceAccountCredentials serviceAccountCredentials;
  try {
    serviceAccountCredentials = auth.ServiceAccountCredentials.fromJson(
      serviceAccountJsonMap,
    );
  } catch (error) {
    throw ArgumentError(
      'Unable to build service account credentials from service_account_json: '
      '$error',
    );
  }

  final http.Client client = http.Client();
  try {
    final auth.AccessCredentials credentials = await auth
        .obtainAccessCredentialsViaServiceAccount(
          serviceAccountCredentials,
          const <String>['https://www.googleapis.com/auth/cloud-platform'],
          client,
        );
    final String token = credentials.accessToken.data.trim();
    if (token.isEmpty) {
      throw StateError('Service account token exchange returned empty token.');
    }
    return token;
  } catch (error) {
    throw ArgumentError(
      'Failed to resolve access token from service_account_json: $error',
    );
  } finally {
    client.close();
  }
}

Map<String, Object?> _readMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

String? _readString(Object? value) {
  if (value == null) {
    return null;
  }
  final String text = '$value';
  if (text.isEmpty) {
    return null;
  }
  return text;
}
