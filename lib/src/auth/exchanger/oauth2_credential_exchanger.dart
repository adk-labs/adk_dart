/// OAuth2-based credential exchange helpers.
library;

import 'dart:convert';

import '../auth_credential.dart';
import '../oauth2_credential_util.dart';
import 'base_credential_exchanger.dart';

/// Callback signature for OAuth2 token exchange.
typedef OAuth2ExchangeHandler =
    Future<Map<String, Object?>> Function(
      OAuth2Auth oauth2,
      String? authScheme,
    );

/// Exchanges OAuth2 credentials into token-bearing credentials.
class OAuth2CredentialExchanger extends BaseCredentialExchanger {
  /// Creates an OAuth2 credential exchanger.
  OAuth2CredentialExchanger({this.exchangeHandler});

  /// Exchange handler implementation.
  final OAuth2ExchangeHandler? exchangeHandler;

  /// Exchanges [authCredential] when OAuth2 tokens are missing.
  @override
  Future<ExchangeResult> exchange({
    required AuthCredential authCredential,
    String? authScheme,
  }) async {
    if (authScheme == null || authScheme.trim().isEmpty) {
      throw CredentialExchangeError(
        'authScheme is required for OAuth2 credential exchange',
      );
    }

    if (authCredential.authType != AuthCredentialType.oauth2 &&
        authCredential.authType != AuthCredentialType.openIdConnect) {
      return ExchangeResult(credential: authCredential, wasExchanged: false);
    }

    final OAuth2Auth? oauth2 = authCredential.oauth2;
    if (oauth2 == null) {
      return ExchangeResult(credential: authCredential, wasExchanged: false);
    }

    if (_isTokenAlreadyAvailable(oauth2)) {
      return ExchangeResult(credential: authCredential, wasExchanged: false);
    }

    final OAuth2ExchangeHandler handler =
        exchangeHandler ?? _defaultExchangeHandler;

    try {
      final Map<String, Object?> tokens = await handler(oauth2, authScheme);
      if (tokens.isEmpty) {
        return ExchangeResult(credential: authCredential, wasExchanged: false);
      }
      final AuthCredential updated = _applyTokens(authCredential, tokens);
      final bool exchanged = updated.oauth2?.accessToken?.isNotEmpty ?? false;
      return ExchangeResult(credential: updated, wasExchanged: exchanged);
    } catch (_) {
      return ExchangeResult(credential: authCredential, wasExchanged: false);
    }
  }

  Future<Map<String, Object?>> _defaultExchangeHandler(
    OAuth2Auth oauth2,
    String? authScheme,
  ) async {
    final ({String tokenEndpoint, String grantType})? resolved =
        _resolveSchemeEndpointAndGrant(authScheme);
    if (resolved == null) {
      return const <String, Object?>{};
    }
    final String? clientId = oauth2.clientId;
    if (clientId == null || clientId.isEmpty) {
      return const <String, Object?>{};
    }

    final Map<String, String> formParams = <String, String>{
      'grant_type': resolved.grantType,
    };
    if (resolved.grantType == 'authorization_code') {
      String? code = oauth2.authCode;
      if ((code == null || code.isEmpty) &&
          oauth2.authResponseUri != null &&
          oauth2.authResponseUri!.isNotEmpty) {
        code = Uri.tryParse(oauth2.authResponseUri!)?.queryParameters['code'];
      }
      if (code == null || code.isEmpty) {
        return const <String, Object?>{};
      }
      formParams['code'] = code;
      if (oauth2.redirectUri != null && oauth2.redirectUri!.isNotEmpty) {
        formParams['redirect_uri'] = oauth2.redirectUri!;
      }
      if (oauth2.codeVerifier != null && oauth2.codeVerifier!.isNotEmpty) {
        formParams['code_verifier'] = oauth2.codeVerifier!;
      }
    }

    return defaultOAuth2TokenPost(
      tokenEndpoint: resolved.tokenEndpoint,
      clientId: clientId,
      clientSecret: oauth2.clientSecret,
      tokenEndpointAuthMethod:
          oauth2.tokenEndpointAuthMethod ?? 'client_secret_basic',
      formParams: formParams,
    );
  }

  ({String tokenEndpoint, String grantType})? _resolveSchemeEndpointAndGrant(
    String? authScheme,
  ) {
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
      final Object? cc =
          rawFlows['clientCredentials'] ?? rawFlows['client_credentials'];
      if (cc is Map) {
        final String? tokenUrl = (cc['tokenUrl'] ?? cc['token_url'])
            ?.toString();
        if (tokenUrl != null && tokenUrl.isNotEmpty) {
          return (tokenEndpoint: tokenUrl, grantType: 'client_credentials');
        }
      }
      final Object? ac =
          rawFlows['authorizationCode'] ?? rawFlows['authorization_code'];
      if (ac is Map) {
        final String? tokenUrl = (ac['tokenUrl'] ?? ac['token_url'])
            ?.toString();
        if (tokenUrl != null && tokenUrl.isNotEmpty) {
          return (tokenEndpoint: tokenUrl, grantType: 'authorization_code');
        }
      }
    }
    final String? oidcTokenEndpoint =
        (decoded['tokenEndpoint'] ?? decoded['token_endpoint'])?.toString();
    if (oidcTokenEndpoint != null && oidcTokenEndpoint.isNotEmpty) {
      final Object? grants =
          decoded['grantTypesSupported'] ?? decoded['grant_types_supported'];
      final bool isClientCreds =
          grants is List && grants.contains('client_credentials');
      return (
        tokenEndpoint: oidcTokenEndpoint,
        grantType: isClientCreds ? 'client_credentials' : 'authorization_code',
      );
    }
    return null;
  }

  bool _isTokenAlreadyAvailable(OAuth2Auth oauth2) {
    final String? accessToken = oauth2.accessToken;
    return accessToken != null && accessToken.isNotEmpty;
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
