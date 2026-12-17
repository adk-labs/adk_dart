/// Auth flow coordinator for exchanging and storing credentials in state.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../sessions/state.dart';
import 'auth_credential.dart';
import 'auth_resume.dart';
import 'auth_tool.dart';
import 'exchanger/base_credential_exchanger.dart';
import 'exchanger/oauth2_credential_exchanger.dart';
import 'oauth2_credential_util.dart';

/// Builds an [AuthCredential] from a raw token or key string [val] according
/// to [authScheme].
///
/// Throws an [ArgumentError] if [val] is empty or if [authScheme] specifies
/// HTTP `basic` authentication.
AuthCredential credentialFromString(String val, [Object? authScheme]) {
  if (val.isEmpty) {
    throw ArgumentError('Credential string cannot be empty.');
  }

  if (authScheme == null || (authScheme is String && authScheme.isEmpty)) {
    return AuthCredential(
      authType: AuthCredentialType.oauth2,
      oauth2: OAuth2Auth(accessToken: val),
    );
  }

  String? schemeType;
  String httpScheme = 'bearer';

  Object? resolvedScheme = authScheme;
  if (resolvedScheme is String) {
    final String trimmed = resolvedScheme.trim();
    if (trimmed.startsWith('{')) {
      try {
        resolvedScheme = jsonDecode(trimmed);
      } catch (_) {
        schemeType = trimmed.toLowerCase();
      }
    } else {
      final String lower = trimmed.toLowerCase();
      if (lower == 'apikey' || lower == 'api_key') {
        schemeType = 'apikey';
      } else if (lower == 'basic') {
        schemeType = 'http';
        httpScheme = 'basic';
      } else if (lower == 'http' || lower == 'bearer') {
        schemeType = 'http';
        httpScheme = 'bearer';
      } else {
        schemeType = lower;
      }
    }
  }

  if (resolvedScheme is Map) {
    final Object? rawType =
        resolvedScheme['type'] ??
        resolvedScheme['type_'] ??
        resolvedScheme['auth_type'];
    if (rawType != null) {
      schemeType = '$rawType'.trim().toLowerCase();
    }
    final Object? rawHttpScheme = resolvedScheme['scheme'];
    if (rawHttpScheme is String && rawHttpScheme.trim().isNotEmpty) {
      httpScheme = rawHttpScheme.trim();
    }
  } else if (resolvedScheme is! String) {
    final dynamic dyn = resolvedScheme;
    try {
      final Object? rawType = dyn.type_;
      if (rawType != null) {
        schemeType = '$rawType'.split('.').last.toLowerCase();
      }
    } catch (_) {
      try {
        final Object? rawType = dyn.type;
        if (rawType != null) {
          schemeType = '$rawType'.split('.').last.toLowerCase();
        }
      } catch (_) {}
    }
    try {
      final Object? rawHttpScheme = dyn.scheme;
      if (rawHttpScheme is String && rawHttpScheme.isNotEmpty) {
        httpScheme = rawHttpScheme;
      }
    } catch (_) {}
  }

  if (schemeType == 'apikey' || schemeType == 'api_key') {
    return AuthCredential(authType: AuthCredentialType.apiKey, apiKey: val);
  }
  if (schemeType == 'http') {
    if (httpScheme.toLowerCase() == 'basic') {
      throw ArgumentError(
        'HTTP basic authentication requires username and password '
        'credentials, not a raw token string.',
      );
    }
    return AuthCredential(
      authType: AuthCredentialType.http,
      http: HttpAuth(
        scheme: httpScheme,
        credentials: HttpCredentials(token: val),
      ),
    );
  }
  return AuthCredential(
    authType: AuthCredentialType.oauth2,
    oauth2: OAuth2Auth(accessToken: val),
  );
}

/// Internal auth orchestration helper mirroring Python ADK behavior.
///
/// ```dart
/// final handler = AuthHandler(authConfig: authConfig);
/// final requestConfig = handler.generateAuthRequest();
/// await handler.parseAndStoreAuthResponse(sessionState);
/// ```
class AuthHandler {
  /// Creates an auth flow coordinator for [authConfig].
  AuthHandler({
    required this.authConfig,
    BaseCredentialExchanger? oauth2Exchanger,
  }) : _oauth2Exchanger = oauth2Exchanger ?? OAuth2CredentialExchanger();

  /// Auth configuration currently being orchestrated.
  final AuthConfig authConfig;
  final BaseCredentialExchanger _oauth2Exchanger;

  /// Exchanges the currently stored auth credential for access tokens.
  Future<AuthCredential> exchangeAuthToken() async {
    final AuthCredential? credential = authConfig.exchangedAuthCredential;
    if (credential == null) {
      throw StateError('Missing exchanged auth credential for token exchange.');
    }
    final ExchangeResult result = await _oauth2Exchanger.exchange(
      authCredential: credential,
      authScheme: authConfig.authScheme,
    );
    return result.credential;
  }

  /// Parses auth response data and stores normalized credential state.
  Future<void> parseAndStoreAuthResponse(State state) async {
    final AuthCredential? initial =
        authConfig.exchangedAuthCredential ?? authConfig.rawAuthCredential;
    if (initial == null) {
      return;
    }

    final AuthCredential pinned =
        withConfiguredClient(
          credential: initial,
          rawCredential: authConfig.rawAuthCredential,
        ) ??
        initial.copyWith();

    final OAuth2Auth? exchangedOauth2 = pinned.oauth2;
    if (exchangedOauth2 != null &&
        (exchangedOauth2.authCode == null ||
            exchangedOauth2.authCode!.isEmpty) &&
        exchangedOauth2.authResponseUri != null &&
        exchangedOauth2.authResponseUri!.isNotEmpty) {
      final String? code = Uri.tryParse(
        exchangedOauth2.authResponseUri!,
      )?.queryParameters['code'];
      if (code != null && code.isNotEmpty) {
        exchangedOauth2.authCode = code;
      }
    }

    authConfig.exchangedAuthCredential = pinned;

    final String tempKey = authTemporaryStateKey(authConfig.credentialKey);
    AuthCredential parsed = pinned.copyWith();
    if (_requiresOAuthExchange(parsed)) {
      parsed = await exchangeAuthToken();
    }
    state[tempKey] = credentialWithoutClientSecret(parsed);
  }

  /// Returns whether an auth response is stored in [state], without exchanging it.
  bool hasAuthResponse(State state) {
    final (String _, AuthCredential? credential) = _readAuthResponseWithKey(
      state,
    );
    return credential != null;
  }

  /// Returns the stored auth response credential, if present.
  AuthCredential? getAuthResponse(State state) {
    final (String _, AuthCredential? credential) = _readAuthResponseWithKey(
      state,
    );
    return credential;
  }

  /// Asynchronously retrieves the stored auth response credential from [state],
  /// exchanging an unredeemed OAuth2 authorization code (including public PKCE
  /// flows without `client_secret`) and writing the exchanged credential
  /// (without `client_secret`) back to [state].
  ///
  /// Concurrent redemptions sharing the same credential key and [lockScope]
  /// are serialized so single-use authorization codes are exchanged once.
  Future<AuthCredential?> getAuthResponseAsync(
    State state, {
    List<String> lockScope = const <String>[],
  }) async {
    final (String _, AuthCredential? stored) = _readAuthResponseWithKey(state);
    if (stored == null) {
      return null;
    }

    final AuthCredential credential =
        withConfiguredClient(
          credential: stored,
          rawCredential: authConfig.rawAuthCredential,
        ) ??
        stored.copyWith();
    if (!_isExchangeable(credential, allowPublic: true)) {
      return credential;
    }

    final String scopeKey =
        '${authConfig.credentialKey}\u0000${lockScope.join('\u0000')}';
    return _withAuthHandlerCredentialLock(scopeKey, () async {
      final (String key, AuthCredential? latestStored) =
          _readAuthResponseWithKey(state);
      if (latestStored == null) {
        return null;
      }
      final AuthCredential latestCredential =
          withConfiguredClient(
            credential: latestStored,
            rawCredential: authConfig.rawAuthCredential,
          ) ??
          latestStored.copyWith();
      if (!_isExchangeable(latestCredential, allowPublic: true)) {
        return latestCredential;
      }

      final ExchangeResult result = await _oauth2Exchanger.exchange(
        authCredential: latestCredential,
        authScheme: authConfig.authScheme,
      );
      state[key] = credentialWithoutClientSecret(result.credential);
      return result.credential;
    });
  }

  (String, AuthCredential?) _readAuthResponseWithKey(State state) {
    final List<String> keys = <String>[
      authTemporaryStateKey(authConfig.credentialKey),
      authResponseStateKey(authConfig.credentialKey),
      authConfig.credentialKey,
    ];
    for (final String key in keys) {
      final Object? value = state[key];
      if (value == null) {
        continue;
      }
      if (value is AuthCredential) {
        return (key, value.copyWith());
      }
      if (value is Map) {
        try {
          final Map<String, Object?> normalized = value.map(
            (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
          );
          if (normalized.containsKey('oauth2') ||
              normalized.containsKey('authType') ||
              normalized.containsKey('auth_type')) {
            final AuthCredential? parsed = parseAuthCredentialPayload(
              normalized,
            );
            if (parsed != null) {
              return (key, parsed);
            }
          }
        } catch (_) {}
      }
      try {
        if (value is String && value.isNotEmpty) {
          return (key, credentialFromString(value, authConfig.authScheme));
        }
      } on Object catch (error) {
        if (error is ArgumentError ||
            error is FormatException ||
            error is TypeError) {
          continue;
        }
        rethrow;
      }
    }
    return ('', null);
  }

  bool _isExchangeable(
    AuthCredential? credential, {
    bool allowPublic = false,
  }) {
    if (credential == null || !_isOAuthScheme(authConfig.authScheme)) {
      return false;
    }
    final OAuth2Auth? oauth2 = credential.oauth2;
    if (oauth2 == null) {
      return false;
    }
    if (oauth2.accessToken != null && oauth2.accessToken!.isNotEmpty) {
      return false;
    }
    if (oauth2.clientId == null || oauth2.clientId!.isEmpty) {
      return false;
    }
    final bool hasCodeOrUri =
        (oauth2.authCode != null && oauth2.authCode!.isNotEmpty) ||
        (oauth2.authResponseUri != null && oauth2.authResponseUri!.isNotEmpty);
    if (!hasCodeOrUri) {
      return false;
    }
    return allowPublic ||
        (oauth2.clientSecret != null && oauth2.clientSecret!.isNotEmpty);
  }

  /// Returns whether the configured credential still needs an OAuth2 token
  /// exchange.
  bool hasExchangeableCredential({bool allowPublic = false}) {
    final AuthCredential? exchanged = authConfig.exchangedAuthCredential;
    final AuthCredential? raw = authConfig.rawAuthCredential;
    if (exchanged == null) {
      return _isExchangeable(raw, allowPublic: allowPublic);
    }
    final AuthCredential effective = exchanged.copyWith();
    if (effective.oauth2 != null && raw?.oauth2 != null) {
      effective.oauth2!.clientId ??= raw!.oauth2!.clientId;
      effective.oauth2!.clientSecret ??= raw!.oauth2!.clientSecret;
    }
    return _isExchangeable(effective, allowPublic: allowPublic);
  }

  /// Produces an auth request config for interactive auth flows.
  AuthConfig generateAuthRequest() {
    if (!_isOAuthScheme(authConfig.authScheme)) {
      return _redactConfiguredSecrets(authConfig.copyWith());
    }

    final AuthCredential? exchanged = authConfig.exchangedAuthCredential;
    if (exchanged?.oauth2?.authUri?.isNotEmpty == true) {
      return _redactConfiguredSecrets(authConfig.copyWith());
    }

    final AuthCredential? raw = authConfig.rawAuthCredential;
    if (raw == null) {
      throw ArgumentError(
        'Auth scheme `${authConfig.authScheme}` requires auth_credential.',
      );
    }
    final OAuth2Auth? oauth2 = raw.oauth2;
    if (oauth2 == null) {
      throw ArgumentError(
        'Auth scheme `${authConfig.authScheme}` requires oauth2 in auth_credential.',
      );
    }
    final String? codeChallengeMethod = oauth2.codeChallengeMethod;
    if (codeChallengeMethod != null &&
        codeChallengeMethod.isNotEmpty &&
        codeChallengeMethod != 'S256') {
      throw ArgumentError(
        'Unsupported code_challenge_method: $codeChallengeMethod. '
        "Only 'S256' is supported.",
      );
    }

    if (oauth2.authUri?.isNotEmpty == true) {
      return _redactConfiguredSecrets(
        authConfig.copyWith(exchangedAuthCredential: raw.copyWith()),
      );
    }

    if (oauth2.clientId == null || oauth2.clientId!.isEmpty) {
      throw ArgumentError(
        'Auth scheme `${authConfig.authScheme}` requires client_id in '
        'auth_credential.oauth2.',
      );
    }

    final AuthCredential? generated = generateAuthUri();
    return _redactConfiguredSecrets(
      authConfig.copyWith(exchangedAuthCredential: generated),
    );
  }

  /// Generates an [AuthCredential] containing the authorization URI, state,
  /// and PKCE parameters for user sign-in.
  AuthCredential? generateAuthUri() {
    final AuthCredential? raw = authConfig.rawAuthCredential;
    final OAuth2Auth? oauth2 = raw?.oauth2;
    if (raw == null || oauth2 == null) {
      throw ArgumentError('rawAuthCredential or oauth2 is empty');
    }
    final OAuth2Auth synthesizedOauth2 = _synthesizeOAuth2Auth(
      oauth2,
      authConfig.authScheme,
    );
    return raw.copyWith(oauth2: synthesizedOauth2);
  }

  OAuth2Auth _synthesizeOAuth2Auth(OAuth2Auth oauth2, String authScheme) {
    final _ExtractedSchemeAuthEndpoint? endpoint =
        _extractSchemeAuthorizationEndpoint(authScheme);
    if (endpoint == null || endpoint.authorizationUrl.isEmpty) {
      return oauth2.copyWith();
    }

    final Uri? parsedBase = Uri.tryParse(endpoint.authorizationUrl);
    if (parsedBase == null) {
      return oauth2.copyWith();
    }

    String? codeChallengeMethod = oauth2.codeChallengeMethod;
    if ((oauth2.clientSecret == null || oauth2.clientSecret!.isEmpty) &&
        (codeChallengeMethod == null || codeChallengeMethod.isEmpty)) {
      codeChallengeMethod = 'S256';
    }

    String? codeVerifier = oauth2.codeVerifier;
    String? codeChallenge;
    if (codeChallengeMethod != null && codeChallengeMethod.isNotEmpty) {
      if (codeChallengeMethod != 'S256') {
        throw ArgumentError(
          'Unsupported code_challenge_method: $codeChallengeMethod. '
          "Only 'S256' is supported.",
        );
      }
      if (codeVerifier == null || codeVerifier.isEmpty) {
        codeVerifier = _generateCodeVerifier(48);
      }
      final List<int> digest = sha256.convert(utf8.encode(codeVerifier)).bytes;
      codeChallenge = base64UrlEncode(digest).replaceAll('=', '');
    }

    final String state = (oauth2.state != null && oauth2.state!.isNotEmpty)
        ? oauth2.state!
        : _generateRandomState();
    final String prompt = (oauth2.prompt != null && oauth2.prompt!.isNotEmpty)
        ? oauth2.prompt!
        : 'consent';
    final Map<String, String> queryParams = <String, String>{
      ...parsedBase.queryParameters,
      'response_type': endpoint.isImplicit ? 'token' : 'code',
      if (oauth2.clientId != null && oauth2.clientId!.isNotEmpty)
        'client_id': oauth2.clientId!,
      if (oauth2.redirectUri != null && oauth2.redirectUri!.isNotEmpty)
        'redirect_uri': oauth2.redirectUri!,
      'state': state,
      'access_type': 'offline',
      'prompt': prompt,
      if (endpoint.scopes.isNotEmpty) 'scope': endpoint.scopes.join(' '),
      if (oauth2.audience != null && oauth2.audience!.isNotEmpty)
        'audience': oauth2.audience!,
      if (oauth2.nonce != null && oauth2.nonce!.isNotEmpty)
        'nonce': oauth2.nonce!,
      'code_challenge': ?codeChallenge,
      if (codeChallengeMethod != null && codeChallengeMethod.isNotEmpty)
        'code_challenge_method': codeChallengeMethod,
    };
    final Uri authUri = parsedBase.replace(queryParameters: queryParams);
    return oauth2.copyWith(
      authUri: authUri.toString(),
      state: state,
      codeVerifier: codeVerifier,
      codeChallengeMethod: codeChallengeMethod,
    );
  }

  String _generateCodeVerifier(int length) {
    const String chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final Random random = Random.secure();
    return List<String>.generate(
      length,
      (_) => chars[random.nextInt(chars.length)],
    ).join();
  }

  _ExtractedSchemeAuthEndpoint? _extractSchemeAuthorizationEndpoint(
    String authScheme,
  ) {
    final String trimmed = authScheme.trim();
    if (!trimmed.startsWith('{')) {
      return null;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(trimmed);
    } catch (_) {
      return null;
    }
    if (decoded is! Map) {
      return null;
    }

    final String? directEndpoint = _nonEmptyString(
      decoded['authorization_endpoint'] ??
          decoded['authorizationEndpoint'] ??
          decoded['authorization_url'] ??
          decoded['authorizationUrl'] ??
          decoded['open_id_connect_url'] ??
          decoded['openIdConnectUrl'],
    );
    if (directEndpoint != null) {
      return _ExtractedSchemeAuthEndpoint(
        authorizationUrl: directEndpoint,
        scopes: _extractScopeList(decoded['scopes']),
      );
    }

    final Object? flowsRaw = decoded['flows'];
    if (flowsRaw is Map) {
      for (final String flowKey in <String>[
        'authorization_code',
        'authorizationCode',
        'implicit',
        'client_credentials',
        'clientCredentials',
        'password',
      ]) {
        final Object? flow = flowsRaw[flowKey];
        if (flow is Map) {
          final String? url = _nonEmptyString(
            flow['authorization_url'] ?? flow['authorizationUrl'],
          );
          if (url != null) {
            return _ExtractedSchemeAuthEndpoint(
              authorizationUrl: url,
              scopes: _extractScopeList(flow['scopes'] ?? decoded['scopes']),
              isImplicit: flowKey == 'implicit',
            );
          }
        }
      }
    }
    return null;
  }

  List<String> _extractScopeList(Object? rawScopes) {
    if (rawScopes is List) {
      return rawScopes
          .map((Object? item) => '$item'.trim())
          .where((String item) => item.isNotEmpty)
          .toList(growable: false);
    }
    if (rawScopes is Map) {
      return rawScopes.keys
          .map((Object? key) => '$key'.trim())
          .where((String key) => key.isNotEmpty)
          .toList(growable: false);
    }
    return const <String>[];
  }

  String? _nonEmptyString(Object? value) {
    if (value is String && value.trim().isNotEmpty) {
      return value.trim();
    }
    return null;
  }

  String _generateRandomState() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  AuthConfig _redactConfiguredSecrets(AuthConfig config) {
    for (final AuthCredential? credential in <AuthCredential?>[
      config.rawAuthCredential,
      config.exchangedAuthCredential,
    ]) {
      if (credential == null) {
        continue;
      }
      credential.apiKey = null;
      credential.serviceAccount = null;
      if (credential.oauth2 != null) {
        credential.oauth2!.clientSecret = null;
        credential.oauth2!.authCode = null;
        credential.oauth2!.accessToken = null;
        credential.oauth2!.refreshToken = null;
        credential.oauth2!.idToken = null;
        credential.oauth2!.authResponseUri = null;
      }
      if (credential.http != null) {
        credential.http!.credentials.password = null;
        credential.http!.credentials.token = null;
        credential.http!.additionalHeaders.clear();
      }
    }
    return config;
  }

  bool _isOAuthScheme(String authScheme) {
    final String normalized = authScheme.toLowerCase();
    return normalized.contains('oauth2') || normalized.contains('openid');
  }

  bool _requiresOAuthExchange(AuthCredential credential) {
    if (credential.authType != AuthCredentialType.oauth2 &&
        credential.authType != AuthCredentialType.openIdConnect) {
      return false;
    }

    final OAuth2Auth? oauth2 = credential.oauth2;
    if (oauth2 == null) {
      return false;
    }

    if (oauth2.accessToken?.isNotEmpty == true) {
      return false;
    }

    return (oauth2.authCode?.isNotEmpty == true) ||
        (oauth2.authResponseUri?.isNotEmpty == true);
  }
}

class _ExtractedSchemeAuthEndpoint {
  const _ExtractedSchemeAuthEndpoint({
    required this.authorizationUrl,
    this.scopes = const <String>[],
    this.isImplicit = false,
  });

  final String authorizationUrl;
  final List<String> scopes;
  final bool isImplicit;
}

final Map<String, Future<void>> _authHandlerCredentialLocks =
    <String, Future<void>>{};

Future<T> _withAuthHandlerCredentialLock<T>(
  String lockKey,
  Future<T> Function() action,
) async {
  while (true) {
    final Future<void>? pending = _authHandlerCredentialLocks[lockKey];
    if (pending == null) {
      break;
    }
    await pending.catchError((Object _) {});
  }
  final Completer<void> current = Completer<void>();
  _authHandlerCredentialLocks[lockKey] = current.future;
  try {
    return await action();
  } finally {
    if (identical(_authHandlerCredentialLocks[lockKey], current.future)) {
      _authHandlerCredentialLocks.remove(lockKey);
    }
    if (!current.isCompleted) {
      current.complete();
    }
  }
}

