/// OAuth2-based credential refresh helpers.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../auth_credential.dart';
import '../oauth2_credential_util.dart';
import 'base_credential_refresher.dart';

/// Callback signature for refreshing OAuth2 tokens.
typedef OAuth2RefreshHandler =
    Future<Map<String, Object?>> Function(
      OAuth2Auth oauth2,
      String? authScheme,
    );

/// Refreshes OAuth2 credentials when tokens are expired.
class OAuth2CredentialRefresher extends BaseCredentialRefresher {
  /// Creates an OAuth2 credential refresher.
  OAuth2CredentialRefresher({this.refreshHandler});

  /// Refresh handler implementation.
  final OAuth2RefreshHandler? refreshHandler;

  /// Returns whether [authCredential] should be refreshed.
  @override
  Future<bool> isRefreshNeeded({
    required AuthCredential authCredential,
    String? authScheme,
  }) async {
    if (authCredential.authType != AuthCredentialType.oauth2 &&
        authCredential.authType != AuthCredentialType.openIdConnect) {
      return false;
    }

    final OAuth2Auth? oauth2 = authCredential.oauth2;
    if (oauth2 == null) {
      return false;
    }
    if (oauth2.accessToken == null || oauth2.accessToken!.isEmpty) {
      return false;
    }

    final int nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final int? expiresAt = oauth2.expiresAt;
    if (expiresAt != null) {
      return nowSeconds >= expiresAt;
    }

    final int? expiresIn = oauth2.expiresIn;
    if (expiresIn != null) {
      return expiresIn <= 0;
    }
    return false;
  }

  /// Refreshes [authCredential] when a refresh is needed and possible.
  @override
  Future<AuthCredential> refresh({
    required AuthCredential authCredential,
    String? authScheme,
  }) async {
    final bool needed = await isRefreshNeeded(
      authCredential: authCredential,
      authScheme: authScheme,
    );
    if (!needed) {
      return authCredential;
    }

    final OAuth2Auth? oauth2 = authCredential.oauth2;
    if (oauth2 == null) {
      return authCredential;
    }

    if (oauth2.refreshToken == null || oauth2.refreshToken!.isEmpty) {
      developer.log(
        'OAuth2 token expired and has no refresh token; cannot refresh',
        name: 'adk_dart.oauth2_credential_refresher',
      );
      return authCredential;
    }

    final OAuth2RefreshHandler handler =
        refreshHandler ?? _defaultRefreshHandler;

    try {
      final Map<String, Object?> tokens = await handler(oauth2, authScheme);
      if (tokens.isEmpty) {
        return authCredential;
      }
      return _applyTokens(authCredential, tokens);
    } on CredentialRevokedError {
      rethrow;
    } catch (error) {
      if (_isInvalidGrantError(error)) {
        throw CredentialRevokedError(
          'OAuth2 refresh token was rejected: $error',
        );
      }
      developer.log(
        'Failed to refresh OAuth2 tokens: $error',
        name: 'adk_dart.oauth2_credential_refresher',
      );
      return authCredential;
    }
  }

  Future<Map<String, Object?>> _defaultRefreshHandler(
    OAuth2Auth oauth2,
    String? authScheme,
  ) async {
    final String? tokenEndpoint = _resolveTokenEndpoint(authScheme);
    final String? clientId = oauth2.clientId;
    final String? refreshToken = oauth2.refreshToken;
    if (tokenEndpoint == null ||
        tokenEndpoint.isEmpty ||
        clientId == null ||
        clientId.isEmpty ||
        refreshToken == null ||
        refreshToken.isEmpty) {
      return const <String, Object?>{};
    }
    return defaultOAuth2TokenPost(
      tokenEndpoint: tokenEndpoint,
      clientId: clientId,
      clientSecret: oauth2.clientSecret,
      tokenEndpointAuthMethod:
          oauth2.tokenEndpointAuthMethod ?? 'client_secret_basic',
      formParams: <String, String>{
        'grant_type': 'refresh_token',
        'refresh_token': refreshToken,
      },
    );
  }

  String? _resolveTokenEndpoint(String? authScheme) {
    if (authScheme == null || authScheme.trim().isEmpty) {
      return null;
    }
    final String trimmed = authScheme.trim();
    if (!trimmed.startsWith('{')) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) {
      return null;
    }
    final Object? rawFlows = decoded['flows'];
    if (rawFlows is Map) {
      final Object? ac =
          rawFlows['authorizationCode'] ?? rawFlows['authorization_code'];
      if (ac is Map) {
        final String? tokenUrl = (ac['tokenUrl'] ?? ac['token_url'])
            ?.toString();
        if (tokenUrl != null && tokenUrl.isNotEmpty) {
          return tokenUrl;
        }
      }
      final Object? cc =
          rawFlows['clientCredentials'] ?? rawFlows['client_credentials'];
      if (cc is Map) {
        final String? tokenUrl = (cc['tokenUrl'] ?? cc['token_url'])
            ?.toString();
        if (tokenUrl != null && tokenUrl.isNotEmpty) {
          return tokenUrl;
        }
      }
    }
    final String? oidcTokenEndpoint =
        (decoded['tokenEndpoint'] ?? decoded['token_endpoint'])?.toString();
    if (oidcTokenEndpoint != null && oidcTokenEndpoint.isNotEmpty) {
      return oidcTokenEndpoint;
    }
    return null;
  }

  bool _isInvalidGrantError(Object error) {
    try {
      final dynamic dynamicError = error;
      if (dynamicError.error == 'invalid_grant') {
        return true;
      }
    } catch (_) {
      // Ignore if `.error` getter is not defined on the thrown object.
    }
    final String text = error.toString().toLowerCase();
    return text.contains('invalid_grant');
  }

  AuthCredential _applyTokens(
    AuthCredential original,
    Map<String, Object?> tokens,
  ) {
    final OAuth2Auth? oauth2 = original.oauth2;
    if (oauth2 == null) {
      return original;
    }

    final OAuth2Auth updated = oauth2.copyWith(
      accessToken: _readToken(tokens, 'access_token') ?? oauth2.accessToken,
      refreshToken: _readToken(tokens, 'refresh_token') ?? oauth2.refreshToken,
      idToken: _readToken(tokens, 'id_token') ?? oauth2.idToken,
      expiresAt:
          _readInt(tokens, 'expires_at') ??
          _deriveExpiresAt(_readInt(tokens, 'expires_in'), oauth2.expiresAt),
      expiresIn: _readInt(tokens, 'expires_in') ?? oauth2.expiresIn,
    );

    return original.copyWith(oauth2: updated);
  }

  String? _readToken(Map<String, Object?> tokens, String key) {
    final Object? raw = tokens[key];
    if (raw is String && raw.isNotEmpty) {
      return raw;
    }
    return null;
  }

  int? _readInt(Map<String, Object?> tokens, String key) {
    final Object? raw = tokens[key];
    if (raw is int) {
      return raw;
    }
    if (raw is num) {
      return raw.toInt();
    }
    if (raw is String) {
      return int.tryParse(raw);
    }
    return null;
  }

  int? _deriveExpiresAt(int? expiresIn, int? currentExpiresAt) {
    if (expiresIn == null) {
      return currentExpiresAt;
    }
    final int nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return nowSeconds + expiresIn;
  }
}
