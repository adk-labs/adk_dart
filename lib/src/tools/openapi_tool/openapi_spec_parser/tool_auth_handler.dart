/// Auth preparation and refresh handling for OpenAPI tool invocations.
library;

import 'dart:convert';

import '../../../auth/auth_credential.dart';
import '../../../auth/auth_schemes.dart';
import '../../../auth/auth_tool.dart';
import '../../../auth/exchanger/base_credential_exchanger.dart';
import '../../../auth/exchanger/oauth2_credential_exchanger.dart';
import '../../../auth/refresher/oauth2_credential_refresher.dart';
import '../../tool_context.dart';
import '../auth/credential_exchangers/auto_auth_credential_exchanger.dart';
import '../auth/credential_exchangers/base_credential_exchanger.dart';
import '../auth/credential_exchangers/service_account_exchanger.dart';

/// Maximum number of reactive 401 token refreshes allowed per credential.
const int _maxRecoveryRefreshes = 2;

/// Outcome of [ToolAuthHandler.handleUnauthorizedError].
typedef UnauthorizedRecoveryState = String;

/// Result of auth preparation for one tool invocation.
class AuthPreparationResult {
  /// Creates a result object for tool auth preparation state.
  AuthPreparationResult({
    required this.state,
    this.authScheme,
    this.authCredential,
    this.sourceAuthType,
  });

  /// The preparation state, typically `done` or `pending`.
  final String state;

  /// The auth scheme used during preparation.
  final Object? authScheme;

  /// The prepared credential, when available.
  final AuthCredential? authCredential;

  /// Original credential type before exchange (e.g. [AuthCredentialType.serviceAccount]).
  final AuthCredentialType? sourceAuthType;
}

/// Credential cache backed by [ToolContext.state].
class ToolContextCredentialStore {
  /// Creates a credential store backed by [toolContext] state.
  ToolContextCredentialStore({required this.toolContext});

  /// The current tool context used for state persistence.
  final ToolContext? toolContext;

  String _legacyStableDigest(String text) {
    return _stableFnv1a64Hex(text);
  }

  String _getLegacyCredentialKey(
    Object? authScheme,
    AuthCredential? authCredential,
  ) {
    final AuthCredential? normalizedCredential = _normalizeCredentialForKey(
      authCredential,
    );
    final String schemeName = authScheme == null
        ? ''
        : '${_authSchemeTypeName(authScheme)}_${_legacyStableDigest(_canonicalJson(_authSchemeToPrimitive(authScheme)))}';
    final String credentialName = normalizedCredential == null
        ? ''
        : '${normalizedCredential.authType.name}_${_legacyStableDigest(_canonicalJson(_authCredentialToPrimitive(normalizedCredential)))}';
    return '${schemeName}_${credentialName}_existing_exchanged_credential';
  }

  /// Builds a deterministic cache key for [authScheme] and [authCredential].
  String getCredentialKey(Object? authScheme, AuthCredential? authCredential) {
    final AuthCredential? normalizedCredential = _normalizeCredentialForKey(
      authCredential,
    );
    final String schemeName = authScheme == null
        ? ''
        : '${_authSchemeTypeName(authScheme)}_${_stableFnv1a64Hex(_canonicalJson(_authSchemeToPrimitive(authScheme)))}';
    final String credentialName = normalizedCredential == null
        ? ''
        : '${normalizedCredential.authType.name}_${_stableFnv1a64Hex(_canonicalJson(_authCredentialToPrimitive(normalizedCredential)))}';
    return '${schemeName}_${credentialName}_existing_exchanged_credential';
  }

  /// Returns a stored credential for [authScheme] and [authCredential] key data.
  AuthCredential? getCredential(
    Object? authScheme,
    AuthCredential? authCredential,
  ) {
    final ToolContext? context = toolContext;
    if (context == null) {
      return null;
    }

    final String tokenKey = getCredentialKey(authScheme, authCredential);
    final AuthCredential? credential = _credentialFromObject(
      context.state[tokenKey],
    );
    if (credential != null) {
      return credential;
    }

    final String legacyKey = _getLegacyCredentialKey(
      authScheme,
      authCredential,
    );
    if (legacyKey == tokenKey) {
      return null;
    }

    final AuthCredential? legacyCredential = _credentialFromObject(
      context.state[legacyKey],
    );
    if (legacyCredential == null) {
      return null;
    }

    context.state[tokenKey] = legacyCredential.copyWith();
    return legacyCredential;
  }

  /// Stores [authCredential] under [key] in the context state.
  void storeCredential(String key, AuthCredential? authCredential) {
    if (toolContext == null || authCredential == null) {
      return;
    }
    toolContext!.state[key] = authCredential.copyWith();
  }

  /// Removes the credential stored at [key].
  void removeCredential(String key) {
    toolContext?.state.remove(key);
  }
}

/// Coordinates credential lookup, exchange, refresh, and auth prompting.
class ToolAuthHandler {
  /// Creates a tool auth handler for the provided context and credentials.
  ToolAuthHandler(
    this.toolContext,
    this.authScheme,
    this.authCredential, {
    BaseAuthCredentialExchanger? credentialExchanger,
    this.credentialStore,
    String? credentialKey,
    OAuth2CredentialRefresher? oauth2CredentialRefresher,
    OAuth2CredentialExchanger? oauth2CredentialExchanger,
  }) : _credentialKey = credentialKey,
       credentialExchanger =
           credentialExchanger ?? AutoAuthCredentialExchanger(),
       _oauth2CredentialRefresher =
           oauth2CredentialRefresher ?? OAuth2CredentialRefresher(),
       _oauth2CredentialExchanger =
           oauth2CredentialExchanger ?? OAuth2CredentialExchanger();

  /// The active tool context for auth request and state persistence.
  final ToolContext? toolContext;

  /// The auth scheme definition for the operation.
  final Object? authScheme;

  /// The raw auth credential provided to the tool.
  final AuthCredential? authCredential;
  final String? _credentialKey;

  /// The credential exchanger used to obtain request-ready credentials.
  final BaseAuthCredentialExchanger credentialExchanger;

  /// The credential store used to cache exchanged credentials.
  final ToolContextCredentialStore? credentialStore;
  final OAuth2CredentialRefresher _oauth2CredentialRefresher;
  final OAuth2CredentialExchanger _oauth2CredentialExchanger;

  /// Whether exchanged credentials should be cached in [credentialStore].
  bool shouldStoreCredential = true;

  String? _getCredentialKeyOverride() {
    if (_credentialKey != null && _credentialKey.isNotEmpty) {
      return _credentialKey;
    }

    final Object? scheme = authScheme;
    if (scheme is Map) {
      final Object? camel = scheme['credentialKey'];
      final Object? snake = scheme['credential_key'];
      if (camel is String && camel.isNotEmpty) {
        return camel;
      }
      if (snake is String && snake.isNotEmpty) {
        return snake;
      }
    }

    return null;
  }

  AuthConfig _buildAuthConfig() {
    return AuthConfig(
      authScheme: _serializeAuthScheme(authScheme),
      rawAuthCredential: authCredential?.copyWith(),
      credentialKey: _getCredentialKeyOverride(),
    );
  }

  /// Creates a [ToolAuthHandler] and default credential store from [toolContext].
  static ToolAuthHandler fromToolContext(
    ToolContext? toolContext,
    Object? authScheme,
    AuthCredential? authCredential, {
    BaseAuthCredentialExchanger? credentialExchanger,
    String? credentialKey,
    OAuth2CredentialRefresher? oauth2CredentialRefresher,
    OAuth2CredentialExchanger? oauth2CredentialExchanger,
  }) {
    final ToolContextCredentialStore? store = toolContext == null
        ? null
        : ToolContextCredentialStore(toolContext: toolContext);
    return ToolAuthHandler(
      toolContext,
      authScheme,
      authCredential?.copyWith(),
      credentialKey: credentialKey,
      credentialExchanger: credentialExchanger,
      credentialStore: store,
      oauth2CredentialRefresher: oauth2CredentialRefresher,
      oauth2CredentialExchanger: oauth2CredentialExchanger,
    );
  }

  AuthCredential _credentialWithoutClientSecret(AuthCredential credential) {
    final AuthCredential copy = credential.copyWith();
    if (copy.oauth2 != null) {
      copy.oauth2!.clientSecret = null;
    }
    return copy;
  }

  bool _isClientCredentialsFlow() {
    final AuthCredential? cred = authCredential;
    if (cred == null || cred.oauth2 == null) {
      return false;
    }
    if (cred.authType != AuthCredentialType.oauth2 &&
        cred.authType != AuthCredentialType.openIdConnect) {
      return false;
    }
    final Object? scheme = authScheme;
    if (scheme is ExtendedOAuth2) {
      final OAuthFlows flows = scheme.flows;
      return flows.clientCredentials != null &&
          flows.authorizationCode == null &&
          flows.implicit == null &&
          flows.password == null;
    }
    if (scheme is OpenIdConnectWithConfig) {
      final Set<String> grants = scheme.grantTypesSupported.toSet();
      return grants.length == 1 && grants.contains('client_credentials');
    }
    if (scheme is Map) {
      final Object? rawFlows = scheme['flows'];
      if (rawFlows is Map) {
        final Object? cc =
            rawFlows['clientCredentials'] ?? rawFlows['client_credentials'];
        final Object? authCode =
            rawFlows['authorizationCode'] ?? rawFlows['authorization_code'];
        final Object? implicit = rawFlows['implicit'];
        final Object? password = rawFlows['password'];
        return cc != null &&
            authCode == null &&
            implicit == null &&
            password == null;
      }
      final Object? rawGrants =
          scheme['grantTypesSupported'] ?? scheme['grant_types_supported'];
      if (rawGrants is List) {
        final Set<String> grants = rawGrants.whereType<String>().toSet();
        return grants.length == 1 && grants.contains('client_credentials');
      }
    }
    return false;
  }

  Future<AuthCredential?> _exchangeClientCredentials() async {
    final AuthCredential? cred = authCredential;
    if (cred == null || cred.oauth2 == null) {
      return null;
    }
    final AuthCredential candidate = cred.copyWith();
    candidate.oauth2!.accessToken = null;
    final ExchangeResult result = await _oauth2CredentialExchanger.exchange(
      authCredential: candidate,
      authScheme: _serializeAuthScheme(authScheme),
    );
    final String? accessToken = result.credential.oauth2?.accessToken;
    if (!result.wasExchanged || accessToken == null || accessToken.isEmpty) {
      return null;
    }
    return _credentialWithoutClientSecret(result.credential);
  }

  Future<AuthCredential?> _getExistingCredential() async {
    final ToolContextCredentialStore? store = credentialStore;
    if (store == null) {
      return null;
    }

    AuthCredential? existing = store.getCredential(authScheme, authCredential);
    if (existing?.oauth2 != null) {
      final bool refreshNeeded = await _oauth2CredentialRefresher
          .isRefreshNeeded(
            authCredential: existing!,
            authScheme: _serializeAuthScheme(authScheme),
          );
      if (refreshNeeded) {
        final String? refreshToken = existing.oauth2!.refreshToken;
        if ((refreshToken == null || refreshToken.isEmpty) &&
            _isClientCredentialsFlow()) {
          final AuthCredential? minted = await _exchangeClientCredentials();
          if (minted != null) {
            _storeCredential(minted);
            return minted;
          }
          throw CredentialExchangeError(
            'Failed to exchange OAuth2 client credentials for an access token.',
          );
        }
        final String? existingSecret = existing.oauth2!.clientSecret;
        final String? configSecret = authCredential?.oauth2?.clientSecret;
        final bool restoreSecret =
            (existingSecret == null || existingSecret.isEmpty) &&
            _isClientCredentialsFlow() &&
            configSecret != null &&
            configSecret.isNotEmpty;
        final AuthCredential toRefresh = restoreSecret
            ? (existing.copyWith()..oauth2!.clientSecret = configSecret)
            : existing;
        try {
          final AuthCredential refreshed = await _oauth2CredentialRefresher
              .refresh(
                authCredential: toRefresh,
                authScheme: _serializeAuthScheme(authScheme),
              );
          existing = restoreSecret
              ? _credentialWithoutClientSecret(refreshed)
              : refreshed;
          _storeCredential(existing);
        } catch (_) {
          return null;
        }
      }
    }
    return existing;
  }

  Future<AuthCredential?> _exchangeCredential(AuthCredential credential) async {
    try {
      final AuthCredential? exchanged = await Future<AuthCredential?>(
        () => credentialExchanger.exchangeCredential(
          authScheme ?? '',
          credential,
        ),
      );
      if (exchanged == null || _isUnexchangedOAuthCredential(exchanged)) {
        return null;
      }
      return exchanged;
    } catch (_) {
      return null;
    }
  }

  bool _isUnexchangedOAuthCredential(AuthCredential credential) {
    if (credential.authType != AuthCredentialType.oauth2 &&
        credential.authType != AuthCredentialType.openIdConnect) {
      return false;
    }
    if (credential.http != null) {
      return false;
    }
    final String? accessToken = credential.oauth2?.accessToken;
    return accessToken == null || accessToken.isEmpty;
  }

  void _storeCredential(AuthCredential credential) {
    if (!shouldStoreCredential) {
      return;
    }
    final ToolContextCredentialStore? store = credentialStore;
    if (store == null) {
      return;
    }

    final String key = store.getCredentialKey(authScheme, authCredential);
    store.storeCredential(key, credential);
  }

  void _requestCredential() {
    final AuthSchemeType? schemeType = _authSchemeType(authScheme);
    if (schemeType == AuthSchemeType.openIdConnect ||
        schemeType == AuthSchemeType.oauth2) {
      final OAuth2Auth? oauth2 = authCredential?.oauth2;
      if (oauth2 == null) {
        throw ArgumentError(
          'authCredential is empty for scheme $schemeType. '
          'Please create AuthCredential using OAuth2Auth.',
        );
      }

      if (oauth2.clientId == null || oauth2.clientId!.isEmpty) {
        throw AuthCredentialMissingError(
          'OAuth2 credentials client_id is missing.',
        );
      }
      if (oauth2.clientSecret == null || oauth2.clientSecret!.isEmpty) {
        throw AuthCredentialMissingError(
          'OAuth2 credentials client_secret is missing.',
        );
      }
    }

    toolContext?.requestCredential(_buildAuthConfig());
  }

  Future<AuthCredential?> _getAuthResponse() async {
    final ToolContext? context = toolContext;
    if (context == null) {
      return null;
    }
    return context.getAuthResponseAsync(_buildAuthConfig());
  }

  bool _externalExchangeRequired(AuthCredential credential) {
    if (credential.authType != AuthCredentialType.oauth2 &&
        credential.authType != AuthCredentialType.openIdConnect) {
      return false;
    }
    if (credential.http != null) {
      return false;
    }
    final String? accessToken = credential.oauth2?.accessToken;
    final String? refreshToken = credential.oauth2?.refreshToken;
    return (accessToken == null || accessToken.isEmpty) &&
        (refreshToken == null || refreshToken.isEmpty);
  }

  /// Prepares credentials for tool execution, requesting auth when needed.
  ///
  /// Returns [AuthPreparationResult] with `pending` when user interaction is
  /// required, otherwise returns `done` with an exchanged credential.
  Future<AuthPreparationResult> prepareAuthCredentials() async {
    if (authScheme == null) {
      return AuthPreparationResult(state: 'done');
    }

    final AuthCredential? existingCredential = await _getExistingCredential();
    AuthCredential? credential =
        existingCredential ?? authCredential?.copyWith();

    if (credential != null && !_externalExchangeRequired(credential)) {
      final AuthCredential? exchanged = await _exchangeCredential(credential);
      if (exchanged != null) {
        return AuthPreparationResult(
          state: 'done',
          authScheme: authScheme,
          authCredential: exchanged,
          sourceAuthType: credential.authType,
        );
      }
    }

    if (_isClientCredentialsFlow()) {
      final AuthCredential? minted = await _exchangeClientCredentials();
      if (minted == null) {
        throw CredentialExchangeError(
          'Failed to exchange OAuth2 client credentials for an access token.',
        );
      }
      _storeCredential(minted);
      final AuthCredential? exchanged = await _exchangeCredential(minted);
      return AuthPreparationResult(
        state: 'done',
        authScheme: authScheme,
        authCredential: exchanged ?? minted,
        sourceAuthType: minted.authType,
      );
    }

    credential = await _getAuthResponse();
    if (credential != null) {
      _storeCredential(credential);
    } else {
      _requestCredential();
      return AuthPreparationResult(
        state: 'pending',
        authScheme: authScheme,
        authCredential: authCredential,
      );
    }

    final AuthCredential? exchangedCredential = await _exchangeCredential(
      credential,
    );
    return AuthPreparationResult(
      state: 'done',
      authScheme: authScheme,
      authCredential: exchangedCredential,
      sourceAuthType: credential.authType,
    );
  }

  /// Recovers from an HTTP 401 Unauthorized error by refreshing OAuth2 or
  /// evicting and re-exchanging a cached service account token.
  ///
  /// Returns `'refreshed'`, `'reauth_requested'`, or `'failed'`.
  Future<UnauthorizedRecoveryState> handleUnauthorizedError({
    AuthCredential? activeCredential,
  }) async {
    final AuthCredential? existing = credentialStore?.getCredential(
      authScheme,
      authCredential,
    );
    final AuthCredential? target =
        existing ?? authCredential ?? activeCredential;
    final String refreshKey =
        'temp:_adk_401_refreshes_${authScheme.hashCode}';
    final int refreshes =
        (toolContext?.state[refreshKey] as int?) ?? 0;

    if (target != null &&
        target.authType == AuthCredentialType.serviceAccount &&
        target.serviceAccount != null) {
      if (authScheme == null || refreshes >= _maxRecoveryRefreshes) {
        return 'failed';
      }
      evictCachedServiceAccountToken(target.serviceAccount!);
      final AuthCredential? reExchanged = await _exchangeCredential(target);
      if (reExchanged == null) {
        return 'failed';
      }
      toolContext?.state[refreshKey] = refreshes + 1;
      return 'refreshed';
    }

    if (target?.oauth2?.refreshToken != null &&
        target!.oauth2!.refreshToken!.isNotEmpty) {
      if (refreshes >= _maxRecoveryRefreshes) {
        return 'failed';
      }
      final ToolContextCredentialStore? store = credentialStore;
      if (store != null && toolContext != null) {
        final String key = store.getCredentialKey(authScheme, authCredential);
        final Object? stored = toolContext!.state[key];
        if (stored is AuthCredential && stored.oauth2 != null) {
          stored.oauth2!.accessToken = null;
        }
      }
      final AuthPreparationResult retryAuth = await prepareAuthCredentials();
      if (retryAuth.state == 'done' && retryAuth.authCredential != null) {
        toolContext?.state[refreshKey] = refreshes + 1;
        return 'refreshed';
      }
    }

    if (_isClientCredentialsFlow()) {
      if (toolContext == null ||
          credentialStore == null ||
          refreshes >= _maxRecoveryRefreshes) {
        return 'failed';
      }
      final AuthCredential? minted = await _exchangeClientCredentials();
      final String? oldAccessToken = target?.oauth2?.accessToken;
      final String? newAccessToken = minted?.oauth2?.accessToken;
      if (minted != null &&
          newAccessToken != null &&
          newAccessToken.isNotEmpty &&
          newAccessToken != oldAccessToken) {
        _storeCredential(minted);
        toolContext!.state[refreshKey] = refreshes + 1;
        return 'refreshed';
      }
      return 'failed';
    }

    return 'failed';
  }
}

String _serializeAuthScheme(Object? authScheme) {
  if (authScheme == null) {
    return '';
  }
  if (authScheme is SecurityScheme) {
    return _canonicalJson(authScheme.toJson());
  }
  if (authScheme is Map) {
    return _canonicalJson(
      authScheme.map((Object? key, Object? value) => MapEntry('$key', value)),
    );
  }
  return '$authScheme';
}

AuthSchemeType? _authSchemeType(Object? authScheme) {
  if (authScheme is SecurityScheme) {
    return authScheme.type;
  }
  if (authScheme is Map) {
    final String type = '${authScheme['type'] ?? ''}'.toLowerCase();
    switch (type) {
      case 'apikey':
      case 'api_key':
        return AuthSchemeType.apiKey;
      case 'http':
        return AuthSchemeType.http;
      case 'oauth2':
        return AuthSchemeType.oauth2;
      case 'openidconnect':
      case 'openid_connect':
      case 'open_id_connect':
        return AuthSchemeType.openIdConnect;
    }
  }
  return null;
}

String _authSchemeTypeName(Object? authScheme) {
  final AuthSchemeType? type = _authSchemeType(authScheme);
  if (type != null) {
    return type.name;
  }
  if (authScheme is Map) {
    return '${authScheme['type'] ?? ''}';
  }
  return '$authScheme';
}

Object? _authSchemeToPrimitive(Object? authScheme) {
  if (authScheme is SecurityScheme) {
    return authScheme.toJson();
  }
  if (authScheme is Map) {
    return authScheme.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
  }
  return authScheme;
}

Object? _authCredentialToPrimitive(AuthCredential credential) {
  final HttpAuth? http = credential.http;
  final OAuth2Auth? oauth2 = credential.oauth2;
  final ServiceAccountAuth? serviceAccount = credential.serviceAccount;

  return <String, Object?>{
    'authType': credential.authType.name,
    'resourceRef': credential.resourceRef,
    'apiKey': credential.apiKey,
    if (http != null)
      'http': <String, Object?>{
        'scheme': http.scheme,
        'credentials': <String, Object?>{
          'username': http.credentials.username,
          'password': http.credentials.password,
          'token': http.credentials.token,
        },
        'additionalHeaders': Map<String, String>.from(http.additionalHeaders),
      },
    if (oauth2 != null)
      'oauth2': <String, Object?>{
        'clientId': oauth2.clientId,
        'clientSecret': oauth2.clientSecret,
        'authUri': oauth2.authUri,
        if (oauth2.nonce != null) 'nonce': oauth2.nonce,
        'state': oauth2.state,
        'redirectUri': oauth2.redirectUri,
        'authResponseUri': oauth2.authResponseUri,
        'authCode': oauth2.authCode,
        'accessToken': oauth2.accessToken,
        'refreshToken': oauth2.refreshToken,
        'expiresAt': oauth2.expiresAt,
        'expiresIn': oauth2.expiresIn,
        'audience': oauth2.audience,
        if (oauth2.codeVerifier != null) 'codeVerifier': oauth2.codeVerifier,
        if (oauth2.codeChallengeMethod != null)
          'codeChallengeMethod': oauth2.codeChallengeMethod,
        'tokenEndpointAuthMethod': oauth2.tokenEndpointAuthMethod,
      },
    if (serviceAccount != null)
      'serviceAccount': <String, Object?>{
        'serviceAccountCredential':
            serviceAccount.serviceAccountCredential == null
            ? null
            : <String, Object?>{
                'projectId': serviceAccount.serviceAccountCredential!.projectId,
                'privateKeyId':
                    serviceAccount.serviceAccountCredential!.privateKeyId,
                'privateKey':
                    serviceAccount.serviceAccountCredential!.privateKey,
                'clientEmail':
                    serviceAccount.serviceAccountCredential!.clientEmail,
                'clientId': serviceAccount.serviceAccountCredential!.clientId,
                'authUri': serviceAccount.serviceAccountCredential!.authUri,
                'tokenUri': serviceAccount.serviceAccountCredential!.tokenUri,
              },
        'scopes': List<String>.from(serviceAccount.scopes ?? const <String>[]),
        'useDefaultCredential': serviceAccount.useDefaultCredential,
        'useIdToken': serviceAccount.useIdToken,
        'audience': serviceAccount.audience,
      },
  };
}

AuthCredential? _credentialFromObject(Object? value) {
  if (value is AuthCredential) {
    return value.copyWith();
  }
  if (value is! Map) {
    return null;
  }

  final Map<String, Object?> map = value.map(
    (Object? key, Object? item) => MapEntry('$key', item),
  );
  final AuthCredentialType? authType = _authCredentialTypeFromString(
    _readString(map['authType']) ?? _readString(map['auth_type']),
  );
  if (authType == null) {
    return null;
  }

  return AuthCredential(
    authType: authType,
    resourceRef:
        _readString(map['resourceRef']) ?? _readString(map['resource_ref']),
    apiKey: _readString(map['apiKey']) ?? _readString(map['api_key']),
    http: _httpAuthFromObject(map['http']),
    oauth2: _oauth2FromObject(map['oauth2']),
    serviceAccount: _serviceAccountFromObject(
      map['serviceAccount'] ?? map['service_account'],
    ),
  );
}

HttpAuth? _httpAuthFromObject(Object? value) {
  if (value is HttpAuth) {
    return value;
  }
  if (value is! Map) {
    return null;
  }

  final Map<String, Object?> map = value.map(
    (Object? key, Object? item) => MapEntry('$key', item),
  );
  final Map<String, String> headers = <String, String>{};
  final Object? additionalHeaders =
      map['additionalHeaders'] ?? map['additional_headers'];
  if (additionalHeaders is Map) {
    for (final MapEntry<Object?, Object?> entry in additionalHeaders.entries) {
      final Object? key = entry.key;
      if (key is String) {
        headers[key] = '${entry.value ?? ''}';
      }
    }
  }

  final Map<String, Object?> credentialsMap = _readMap(
    map['credentials'] ?? map,
  );
  return HttpAuth(
    scheme: _readString(map['scheme']) ?? 'bearer',
    credentials: HttpCredentials(
      username: _readString(credentialsMap['username']),
      password: _readString(credentialsMap['password']),
      token: _readString(credentialsMap['token']),
    ),
    additionalHeaders: headers,
  );
}

OAuth2Auth? _oauth2FromObject(Object? value) {
  if (value is OAuth2Auth) {
    return value;
  }
  if (value is! Map) {
    return null;
  }
  final Map<String, Object?> map = value.map(
    (Object? key, Object? item) => MapEntry('$key', item),
  );

  return OAuth2Auth(
    clientId: _readString(map['clientId']) ?? _readString(map['client_id']),
    clientSecret:
        _readString(map['clientSecret']) ?? _readString(map['client_secret']),
    authUri: _readString(map['authUri']) ?? _readString(map['auth_uri']),
    nonce: _readString(map['nonce']),
    state: _readString(map['state']),
    redirectUri:
        _readString(map['redirectUri']) ?? _readString(map['redirect_uri']),
    authResponseUri:
        _readString(map['authResponseUri']) ??
        _readString(map['auth_response_uri']),
    authCode: _readString(map['authCode']) ?? _readString(map['auth_code']),
    accessToken:
        _readString(map['accessToken']) ?? _readString(map['access_token']),
    refreshToken:
        _readString(map['refreshToken']) ?? _readString(map['refresh_token']),
    expiresAt: _readInt(map['expiresAt']) ?? _readInt(map['expires_at']),
    expiresIn: _readInt(map['expiresIn']) ?? _readInt(map['expires_in']),
    audience: _readString(map['audience']),
    codeVerifier:
        _readString(map['codeVerifier']) ?? _readString(map['code_verifier']),
    codeChallengeMethod:
        _readString(map['codeChallengeMethod']) ??
        _readString(map['code_challenge_method']),
    tokenEndpointAuthMethod:
        _readString(map['tokenEndpointAuthMethod']) ??
        _readString(map['token_endpoint_auth_method']) ??
        'client_secret_basic',
  );
}

ServiceAccountAuth? _serviceAccountFromObject(Object? value) {
  if (value is ServiceAccountAuth) {
    return value;
  }
  if (value is! Map) {
    return null;
  }

  final Map<String, Object?> map = value.map(
    (Object? key, Object? item) => MapEntry('$key', item),
  );
  final Map<String, Object?> credentialMap = _readMap(
    map['serviceAccountCredential'] ?? map['service_account_credential'],
  );

  ServiceAccountCredential? credential;
  if (credentialMap.isNotEmpty) {
    credential = ServiceAccountCredential(
      projectId:
          _readString(credentialMap['projectId']) ??
          _readString(credentialMap['project_id']) ??
          '',
      privateKeyId:
          _readString(credentialMap['privateKeyId']) ??
          _readString(credentialMap['private_key_id']) ??
          '',
      privateKey:
          _readString(credentialMap['privateKey']) ??
          _readString(credentialMap['private_key']) ??
          '',
      clientEmail:
          _readString(credentialMap['clientEmail']) ??
          _readString(credentialMap['client_email']) ??
          '',
      clientId:
          _readString(credentialMap['clientId']) ??
          _readString(credentialMap['client_id']) ??
          '',
      authUri:
          _readString(credentialMap['authUri']) ??
          _readString(credentialMap['auth_uri']) ??
          '',
      tokenUri:
          _readString(credentialMap['tokenUri']) ??
          _readString(credentialMap['token_uri']) ??
          '',
    );
  }

  final List<String> scopes = _readList(
    map['scopes'],
  ).map((Object? value) => '$value').toList(growable: false);
  return ServiceAccountAuth(
    serviceAccountCredential: credential,
    scopes: scopes,
    useDefaultCredential: _readBool(
      map['useDefaultCredential'] ?? map['use_default_credential'],
    ),
    useIdToken: _readBool(map['useIdToken'] ?? map['use_id_token']),
    audience: _readString(map['audience']),
  );
}

AuthCredential? _normalizeCredentialForKey(AuthCredential? credential) {
  if (credential == null) {
    return null;
  }
  final AuthCredential clone = credential.copyWith();
  final OAuth2Auth? oauth2 = clone.oauth2;
  if (oauth2 != null) {
    clone.oauth2 = OAuth2Auth(
      clientId: oauth2.clientId,
      clientSecret: oauth2.clientSecret,
      authUri: null,
      nonce: oauth2.nonce,
      state: null,
      redirectUri: null,
      authResponseUri: null,
      authCode: null,
      accessToken: null,
      refreshToken: null,
      expiresAt: null,
      expiresIn: null,
      audience: oauth2.audience,
      codeVerifier: oauth2.codeVerifier,
      codeChallengeMethod: oauth2.codeChallengeMethod,
      tokenEndpointAuthMethod: oauth2.tokenEndpointAuthMethod,
    );
  }
  return clone;
}

String _canonicalJson(Object? value) {
  if (value is Map) {
    final List<String> keys = value.keys.map((Object? key) => '$key').toList()
      ..sort();
    final StringBuffer buffer = StringBuffer('{');
    for (int i = 0; i < keys.length; i += 1) {
      if (i > 0) {
        buffer.write(',');
      }
      final String key = keys[i];
      buffer
        ..write(jsonEncode(key))
        ..write(':')
        ..write(_canonicalJson(value[key]));
    }
    buffer.write('}');
    return buffer.toString();
  }

  if (value is List) {
    final StringBuffer buffer = StringBuffer('[');
    for (int i = 0; i < value.length; i += 1) {
      if (i > 0) {
        buffer.write(',');
      }
      buffer.write(_canonicalJson(value[i]));
    }
    buffer.write(']');
    return buffer.toString();
  }

  return jsonEncode(value);
}

String _stableFnv1a64Hex(String value) {
  final BigInt fnvOffsetBasis = _signedInt64FromHex('cbf29ce484222325');
  final BigInt fnvPrime = BigInt.parse('100000001b3', radix: 16);

  BigInt hash = fnvOffsetBasis;
  for (int i = 0; i < value.length; i += 1) {
    hash = _toSignedInt64(hash ^ BigInt.from(value.codeUnitAt(i)));
    hash = _toSignedInt64(hash * fnvPrime);
  }
  return hash.toRadixString(16).padLeft(16, '0');
}

BigInt _signedInt64FromHex(String value) {
  return _toSignedInt64(BigInt.parse(value, radix: 16));
}

BigInt _toSignedInt64(BigInt value) {
  final BigInt masked = value & _int64Mask;
  if (masked >= _int64SignBit) {
    return masked - _int64Modulus;
  }
  return masked;
}

AuthCredentialType? _authCredentialTypeFromString(String? value) {
  final String normalized = (value ?? '').toLowerCase();
  switch (normalized) {
    case 'apikey':
    case 'api_key':
      return AuthCredentialType.apiKey;
    case 'http':
      return AuthCredentialType.http;
    case 'oauth2':
      return AuthCredentialType.oauth2;
    case 'openidconnect':
    case 'open_id_connect':
    case 'openid_connect':
      return AuthCredentialType.openIdConnect;
    case 'serviceaccount':
    case 'service_account':
      return AuthCredentialType.serviceAccount;
  }
  return null;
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

List<Object?> _readList(Object? value) {
  if (value is List<Object?>) {
    return List<Object?>.from(value);
  }
  if (value is List) {
    return value.cast<Object?>();
  }
  return <Object?>[];
}

String? _readString(Object? value) {
  if (value == null) {
    return null;
  }
  final String text = '$value';
  return text.isEmpty ? null : text;
}

int? _readInt(Object? value) {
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

bool _readBool(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    final String normalized = value.toLowerCase();
    return normalized == 'true' || normalized == '1';
  }
  return false;
}

final BigInt _int64Mask = BigInt.parse('ffffffffffffffff', radix: 16);
final BigInt _int64SignBit = BigInt.parse('8000000000000000', radix: 16);
final BigInt _int64Modulus = BigInt.parse('10000000000000000', radix: 16);
