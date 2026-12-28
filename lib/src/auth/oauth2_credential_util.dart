/// OAuth2 credential utility helpers.
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'auth_credential.dart';
import 'auth_schemes.dart';

/// Default timeout for OAuth2 token endpoint requests.
const Duration oauth2TokenRequestTimeout = Duration(seconds: 10);

/// Exception thrown when an OAuth2 token endpoint returns an error response.
class OAuth2TokenEndpointException implements Exception {
  /// Creates an [OAuth2TokenEndpointException].
  OAuth2TokenEndpointException({
    required this.message,
    this.error,
    this.statusCode,
  });

  /// Human-readable error message.
  final String message;

  /// OAuth2 error code (e.g. `'invalid_grant'`), if returned by the server.
  final String? error;

  /// HTTP status code, if available.
  final int? statusCode;

  @override
  String toString() => error != null ? '$error: $message' : message;
}

/// Returns a deep copy of [credential] with `oauth2.clientSecret` cleared.
AuthCredential? credentialWithoutClientSecret(AuthCredential? credential) {
  if (credential == null) {
    return null;
  }
  final AuthCredential redacted = credential.copyWith();
  if (redacted.oauth2 != null) {
    redacted.oauth2 = redacted.oauth2!.copyWith(clientSecret: null);
  }
  return redacted;
}

/// Returns [credential] with `oauth2.clientSecret` restored from [rawCredential].
AuthCredential? withConfiguredClientSecret({
  required AuthCredential? credential,
  required AuthCredential? rawCredential,
}) {
  if (rawCredential == null ||
      rawCredential.oauth2 == null ||
      credential == null ||
      credential.oauth2 == null) {
    return credential;
  }
  final AuthCredential restored = credential.copyWith();
  restored.oauth2 = restored.oauth2!.copyWith(
    clientSecret: rawCredential.oauth2!.clientSecret,
  );
  return restored;
}

/// Returns [credential] with both `clientId` and `clientSecret` pinned from
/// [rawCredential].
AuthCredential? withConfiguredClient({
  required AuthCredential? credential,
  required AuthCredential? rawCredential,
}) {
  final AuthCredential? restored = withConfiguredClientSecret(
    credential: credential,
    rawCredential: rawCredential,
  );
  if (rawCredential == null ||
      rawCredential.oauth2 == null ||
      restored == null ||
      restored.oauth2 == null) {
    return restored;
  }
  restored.oauth2 = restored.oauth2!.copyWith(
    clientId: rawCredential.oauth2!.clientId,
  );
  return restored;
}

/// OAuth2 session input used for token endpoint requests.
class OAuth2SessionData {
  /// Creates OAuth2 session data.
  OAuth2SessionData({
    required this.clientId,
    this.clientSecret,
    this.scope,
    this.redirectUri,
    this.state,
    this.tokenEndpointAuthMethod,
    this.codeVerifier,
    this.codeChallengeMethod,
  });

  /// OAuth2 client ID.
  final String clientId;

  /// OAuth2 client secret (null for public clients).
  final String? clientSecret;

  /// Optional space-separated scope string.
  final String? scope;

  /// Optional redirect URI.
  final String? redirectUri;

  /// Optional state parameter.
  final String? state;

  /// Optional token-endpoint auth method.
  final String? tokenEndpointAuthMethod;

  /// Optional PKCE code verifier.
  final String? codeVerifier;

  /// Optional PKCE code challenge method.
  final String? codeChallengeMethod;
}

/// Result of deriving OAuth2 session config from auth metadata.
class OAuth2SessionResult {
  /// Creates an OAuth2 session result.
  OAuth2SessionResult({this.session, this.tokenEndpoint});

  /// Derived session payload, if available.
  final OAuth2SessionData? session;

  /// Token endpoint URL, if available.
  final String? tokenEndpoint;
}

/// Creates OAuth2 session parameters from [authScheme] and [authCredential].
OAuth2SessionResult createOAuth2Session({
  required Object authScheme,
  required AuthCredential authCredential,
}) {
  String? tokenEndpoint;

  if (authScheme is OpenIdConnectWithConfig) {
    tokenEndpoint = authScheme.tokenEndpoint;
  } else if (authScheme is ExtendedOAuth2) {
    final OAuthFlow? authorizationCode = authScheme.flows.authorizationCode;
    final OAuthFlow? clientCredentials = authScheme.flows.clientCredentials;
    if ((authorizationCode?.tokenUrl ?? '').isNotEmpty) {
      tokenEndpoint = authorizationCode!.tokenUrl;
    } else if ((clientCredentials?.tokenUrl ?? '').isNotEmpty) {
      tokenEndpoint = clientCredentials!.tokenUrl;
    } else {
      return OAuth2SessionResult();
    }
  } else {
    return OAuth2SessionResult();
  }

  final OAuth2Auth? oauth2 = authCredential.oauth2;
  if (oauth2 == null ||
      (oauth2.clientId ?? '').isEmpty ||
      (tokenEndpoint ?? '').isEmpty) {
    return OAuth2SessionResult();
  }

  String tokenEndpointAuthMethod =
      oauth2.tokenEndpointAuthMethod ?? 'client_secret_basic';
  final String? clientSecret = oauth2.clientSecret;
  if (clientSecret == null || clientSecret.isEmpty) {
    if (tokenEndpointAuthMethod == 'private_key_jwt') {
      return OAuth2SessionResult();
    }
    if (tokenEndpointAuthMethod == 'client_secret_basic' ||
        tokenEndpointAuthMethod == 'client_secret_post' ||
        tokenEndpointAuthMethod == 'client_secret_jwt') {
      tokenEndpointAuthMethod = 'none';
    }
  }

  return OAuth2SessionResult(
    session: OAuth2SessionData(
      clientId: oauth2.clientId!,
      clientSecret: (clientSecret == null || clientSecret.isEmpty)
          ? null
          : clientSecret,
      redirectUri: oauth2.redirectUri,
      state: oauth2.state,
      tokenEndpointAuthMethod: tokenEndpointAuthMethod,
      codeVerifier: oauth2.codeVerifier,
      codeChallengeMethod: oauth2.codeChallengeMethod,
    ),
    tokenEndpoint: tokenEndpoint,
  );
}

/// Executes an OAuth2 form-urlencoded POST to [tokenEndpoint] with a 10s
/// timeout, supporting `client_secret_basic`, `client_secret_post`, and `none`.
Future<Map<String, Object?>> defaultOAuth2TokenPost({
  required String tokenEndpoint,
  required String clientId,
  String? clientSecret,
  required String tokenEndpointAuthMethod,
  required Map<String, String> formParams,
  Duration timeout = oauth2TokenRequestTimeout,
}) async {
  final Uri uri = Uri.parse(tokenEndpoint);
  final Map<String, String> body = Map<String, String>.from(formParams);
  final Map<String, String> headers = <String, String>{
    'content-type': 'application/x-www-form-urlencoded',
    'accept': 'application/json',
  };

  final String effectiveMethod = (clientSecret == null || clientSecret.isEmpty)
      ? 'none'
      : tokenEndpointAuthMethod;
  if (effectiveMethod == 'client_secret_basic') {
    final String credentials = base64Encode(
      utf8.encode('$clientId:${clientSecret ?? ''}'),
    );
    headers['authorization'] = 'Basic $credentials';
  } else if (effectiveMethod == 'client_secret_post') {
    body['client_id'] = clientId;
    if (clientSecret != null && clientSecret.isNotEmpty) {
      body['client_secret'] = clientSecret;
    }
  } else {
    body['client_id'] = clientId;
  }

  final http.Client client = http.Client();
  try {
    final String encodedBody = Uri(queryParameters: body).query;
    final http.Response response = await client
        .post(uri, headers: headers, body: encodedBody)
        .timeout(timeout);
    final String rawBody = response.body;
    final Object? decoded = rawBody.trim().isEmpty
        ? const <String, Object?>{}
        : jsonDecode(rawBody);
    final Map<String, Object?> map = decoded is Map
        ? decoded.map(
            (Object? key, Object? value) =>
                MapEntry<String, Object?>('$key', value),
          )
        : <String, Object?>{};
    final String? oauthError = map['error']?.toString();
    if (response.statusCode >= 400 ||
        (oauthError != null && oauthError.isNotEmpty)) {
      throw OAuth2TokenEndpointException(
        message:
            map['error_description']?.toString() ??
            'Token request failed with status ${response.statusCode}',
        error: oauthError,
        statusCode: response.statusCode,
      );
    }
    return map;
  } finally {
    client.close();
  }
}

/// Updates [authCredential] in place with exchanged token fields.
void updateCredentialWithTokens(
  AuthCredential authCredential,
  Map<String, Object?> tokens,
) {
  final OAuth2Auth? oauth2 = authCredential.oauth2;
  if (oauth2 == null || tokens.isEmpty) {
    return;
  }

  oauth2.accessToken = tokens['access_token']?.toString();
  // RFC 6749 section 6 leaves issuing a new refresh token optional and
  // keeps the submitted one valid until one is issued, so a response
  // without one must not erase the stored token.
  final Object? rotatedRefreshToken = tokens['refresh_token'];
  if (rotatedRefreshToken is String && rotatedRefreshToken.isNotEmpty) {
    oauth2.refreshToken = rotatedRefreshToken;
  }
  oauth2.idToken = tokens['id_token']?.toString();
  oauth2.expiresAt = _asInt(tokens['expires_at']);
  oauth2.expiresIn = _asInt(tokens['expires_in']);
}

int? _asInt(Object? value) {
  if (value == null) {
    return null;
  }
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
