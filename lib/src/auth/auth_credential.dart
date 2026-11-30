/// Authentication credential models used by auth tooling.
library;

/// Secret field names stripped when redacting credentials for untrusted clients.
const Set<String> credentialSecretKeys = <String>{
  'password',
  'token',
  'additionalHeaders',
  'additional_headers',
  'clientSecret',
  'client_secret',
  'authResponseUri',
  'auth_response_uri',
  'authCode',
  'auth_code',
  'accessToken',
  'access_token',
  'refreshToken',
  'refresh_token',
  'idToken',
  'id_token',
  'codeVerifier',
  'code_verifier',
  'privateKeyId',
  'private_key_id',
  'privateKey',
  'private_key',
  'apiKey',
  'api_key',
};

const Set<String> _validTokenEndpointAuthMethods = <String>{
  'client_secret_basic',
  'client_secret_post',
  'client_secret_jwt',
  'private_key_jwt',
};

const String _redacted = '***REDACTED***';

String _redactScalar(String? value) =>
    (value == null || value.isEmpty) ? 'null' : _redacted;

Object? _redactAuthConfigSecrets(Object? value) {
  if (value is Map) {
    final Map<String, Object?> out = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      final String key = '${entry.key}';
      if (credentialSecretKeys.contains(key)) {
        continue;
      }
      out[key] = _redactAuthConfigSecrets(entry.value);
    }
    return out;
  }
  if (value is List) {
    return value.map(_redactAuthConfigSecrets).toList(growable: false);
  }
  return value;
}

/// Strips credential secrets from auth carriers and credential payloads.
Object? redactCredentialSecrets(Object? value) {
  if (value is Map) {
    final Map<String, Object?> map = value.map(
      (Object? key, Object? val) => MapEntry('$key', val),
    );
    if (map['name'] == 'adk_request_credential') {
      final Map<String, Object?> out = <String, Object?>{};
      for (final MapEntry<String, Object?> entry in map.entries) {
        if (entry.key == 'args' && entry.value is Map) {
          final Map<String, Object?> argsMap = (entry.value! as Map).map(
            (Object? k, Object? v) => MapEntry('$k', v),
          );
          final Map<String, Object?> newArgs = <String, Object?>{};
          for (final MapEntry<String, Object?> argEntry in argsMap.entries) {
            if (argEntry.key == 'authConfig' || argEntry.key == 'auth_config') {
              newArgs[argEntry.key] = _redactAuthConfigSecrets(argEntry.value);
            } else {
              newArgs[argEntry.key] = redactCredentialSecrets(argEntry.value);
            }
          }
          out[entry.key] = newArgs;
        } else if (entry.key == 'response') {
          out[entry.key] = _redactAuthConfigSecrets(entry.value);
        } else {
          out[entry.key] = redactCredentialSecrets(entry.value);
        }
      }
      return out;
    }

    if (map.containsKey('requestedAuthConfigs') ||
        map.containsKey('requested_auth_configs')) {
      final Map<String, Object?> out = <String, Object?>{};
      for (final MapEntry<String, Object?> entry in map.entries) {
        if (entry.key == 'requestedAuthConfigs' ||
            entry.key == 'requested_auth_configs') {
          out[entry.key] = _redactAuthConfigSecrets(entry.value);
        } else {
          out[entry.key] = redactCredentialSecrets(entry.value);
        }
      }
      return out;
    }

    if (map.containsKey('authConfig') ||
        map.containsKey('auth_config') ||
        map.containsKey('rawAuthCredential') ||
        map.containsKey('raw_auth_credential') ||
        map.containsKey('exchangedAuthCredential') ||
        map.containsKey('exchanged_auth_credential')) {
      final Map<String, Object?> out = <String, Object?>{};
      for (final MapEntry<String, Object?> entry in map.entries) {
        if (entry.key == 'authConfig' ||
            entry.key == 'auth_config' ||
            entry.key == 'rawAuthCredential' ||
            entry.key == 'raw_auth_credential' ||
            entry.key == 'exchangedAuthCredential' ||
            entry.key == 'exchanged_auth_credential') {
          out[entry.key] = _redactAuthConfigSecrets(entry.value);
        } else {
          out[entry.key] = redactCredentialSecrets(entry.value);
        }
      }
      return out;
    }

    if (map.containsKey('authType') || map.containsKey('auth_type')) {
      return _redactAuthConfigSecrets(map);
    }

    return map.map(
      (String key, Object? val) => MapEntry(key, redactCredentialSecrets(val)),
    );
  }
  if (value is List) {
    return value.map(redactCredentialSecrets).toList(growable: false);
  }
  return value;
}

/// Supported credential payload types.
enum AuthCredentialType {
  /// Static API key credential.
  apiKey,

  /// HTTP authentication credential (such as Basic or Bearer).
  http,

  /// OAuth 2.0 token and flow credential.
  oauth2,

  /// OpenID Connect token and flow credential.
  openIdConnect,

  /// Google Cloud service account credential.
  serviceAccount,
}

AuthCredentialType _parseAuthCredentialType(Object? raw) {
  final String normalized = '$raw'.trim();
  return switch (normalized) {
    'apiKey' || 'api_key' => AuthCredentialType.apiKey,
    'http' => AuthCredentialType.http,
    'oauth2' => AuthCredentialType.oauth2,
    'openIdConnect' || 'open_id_connect' => AuthCredentialType.openIdConnect,
    'serviceAccount' || 'service_account' => AuthCredentialType.serviceAccount,
    _ => throw ArgumentError('Unsupported AuthCredentialType: $raw'),
  };
}

/// HTTP credential components.
class HttpCredentials {
  /// Creates HTTP credentials.
  HttpCredentials({this.username, this.password, this.token});

  /// Decodes [HttpCredentials] from a JSON map (camelCase or snake_case).
  factory HttpCredentials.fromJson(Map<String, Object?> json) {
    return HttpCredentials(
      username: json['username'] as String?,
      password: json['password'] as String?,
      token: json['token'] as String?,
    );
  }

  /// Optional basic-auth username.
  String? username;

  /// Optional basic-auth password.
  String? password;

  /// Optional bearer/token value.
  String? token;

  /// Returns a deep copy of these HTTP credentials.
  HttpCredentials copyWith({
    Object? username = _sentinel,
    Object? password = _sentinel,
    Object? token = _sentinel,
  }) {
    return HttpCredentials(
      username: identical(username, _sentinel)
          ? this.username
          : username as String?,
      password: identical(password, _sentinel)
          ? this.password
          : password as String?,
      token: identical(token, _sentinel) ? this.token : token as String?,
    );
  }

  /// Serializes these HTTP credentials to a JSON map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (username != null) 'username': username,
      if (password != null) 'password': password,
      if (token != null) 'token': token,
    };
  }

  @override
  String toString() =>
      'HttpCredentials(username: $username, '
      'password: ${_redactScalar(password)}, '
      'token: ${_redactScalar(token)})';
}

/// HTTP authentication configuration.
class HttpAuth {
  /// Creates HTTP auth configuration.
  HttpAuth({
    required this.scheme,
    required this.credentials,
    Map<String, String>? additionalHeaders,
  }) : additionalHeaders = additionalHeaders ?? <String, String>{};

  /// Decodes [HttpAuth] from a JSON map (camelCase or snake_case).
  factory HttpAuth.fromJson(Map<String, Object?> json) {
    final Object? rawCredentials = json['credentials'];
    final Object? rawHeaders =
        json['additionalHeaders'] ?? json['additional_headers'];
    return HttpAuth(
      scheme: (json['scheme'] ?? '') as String,
      credentials: rawCredentials is Map
          ? HttpCredentials.fromJson(
              rawCredentials.map((Object? k, Object? v) => MapEntry('$k', v)),
            )
          : HttpCredentials(),
      additionalHeaders: rawHeaders is Map
          ? rawHeaders.map((Object? k, Object? v) => MapEntry('$k', '$v'))
          : null,
    );
  }

  /// HTTP auth scheme, such as `basic` or `bearer`.
  String scheme;

  /// HTTP credentials payload.
  HttpCredentials credentials;

  /// Additional headers to attach to requests.
  Map<String, String> additionalHeaders;

  /// Returns a deep copy of this HTTP auth configuration.
  HttpAuth copyWith({
    String? scheme,
    HttpCredentials? credentials,
    Map<String, String>? additionalHeaders,
  }) {
    return HttpAuth(
      scheme: scheme ?? this.scheme,
      credentials: credentials ?? this.credentials.copyWith(),
      additionalHeaders:
          additionalHeaders ?? Map<String, String>.from(this.additionalHeaders),
    );
  }

  /// Serializes this HTTP auth configuration to a JSON map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'scheme': scheme,
      'credentials': credentials.toJson(),
      if (additionalHeaders.isNotEmpty) 'additionalHeaders': additionalHeaders,
    };
  }

  @override
  String toString() =>
      'HttpAuth(scheme: $scheme, credentials: $credentials, '
      'additionalHeaders: ${additionalHeaders.isEmpty ? '{}' : _redacted})';
}

/// OAuth2 authentication payload.
class OAuth2Auth {
  /// Creates OAuth2 authentication data.
  OAuth2Auth({
    this.clientId,
    this.clientSecret,
    this.authUri,
    this.nonce,
    this.state,
    this.redirectUri,
    this.authResponseUri,
    this.authCode,
    this.accessToken,
    this.refreshToken,
    this.idToken,
    this.expiresAt,
    this.expiresIn,
    this.audience,
    this.prompt,
    this.codeVerifier,
    this.codeChallengeMethod,
    String? tokenEndpointAuthMethod = 'client_secret_basic',
  }) : _tokenEndpointAuthMethod = _validateTokenEndpointAuthMethod(
         tokenEndpointAuthMethod,
       );

  /// Decodes [OAuth2Auth] from a JSON map (camelCase or snake_case).
  factory OAuth2Auth.fromJson(Map<String, Object?> json) {
    final bool hasTokenMethod =
        json.containsKey('tokenEndpointAuthMethod') ||
        json.containsKey('token_endpoint_auth_method');
    final Object? rawTokenMethod = hasTokenMethod
        ? (json['tokenEndpointAuthMethod'] ??
              json['token_endpoint_auth_method'])
        : 'client_secret_basic';
    return OAuth2Auth(
      clientId: (json['clientId'] ?? json['client_id']) as String?,
      clientSecret: (json['clientSecret'] ?? json['client_secret']) as String?,
      authUri: (json['authUri'] ?? json['auth_uri']) as String?,
      nonce: json['nonce'] as String?,
      state: json['state'] as String?,
      redirectUri: (json['redirectUri'] ?? json['redirect_uri']) as String?,
      authResponseUri:
          (json['authResponseUri'] ?? json['auth_response_uri']) as String?,
      authCode: (json['authCode'] ?? json['auth_code']) as String?,
      accessToken: (json['accessToken'] ?? json['access_token']) as String?,
      refreshToken: (json['refreshToken'] ?? json['refresh_token']) as String?,
      idToken: (json['idToken'] ?? json['id_token']) as String?,
      expiresAt: ((json['expiresAt'] ?? json['expires_at']) as num?)?.toInt(),
      expiresIn: ((json['expiresIn'] ?? json['expires_in']) as num?)?.toInt(),
      audience: json['audience'] as String?,
      prompt: json['prompt'] as String?,
      codeVerifier: (json['codeVerifier'] ?? json['code_verifier']) as String?,
      codeChallengeMethod:
          (json['codeChallengeMethod'] ?? json['code_challenge_method'])
              as String?,
      tokenEndpointAuthMethod: rawTokenMethod as String?,
    );
  }

  /// OAuth2 client ID.
  String? clientId;

  /// OAuth2 client secret.
  String? clientSecret;

  /// Authorization URI.
  String? authUri;

  /// Nonce value used to bind an OAuth/OpenID Connect authorization request.
  String? nonce;

  /// OAuth state parameter.
  String? state;

  /// Redirect URI used by the client.
  String? redirectUri;

  /// Redirect response URI.
  String? authResponseUri;

  /// Authorization code.
  String? authCode;

  /// Access token.
  String? accessToken;

  /// Refresh token.
  String? refreshToken;

  /// OpenID ID token.
  String? idToken;

  /// Absolute token expiry time in epoch seconds.
  int? expiresAt;

  /// Relative token expiry in seconds.
  int? expiresIn;

  /// Audience for token exchange or ID token.
  String? audience;

  /// OAuth `prompt` parameter used when building the authorization URL.
  ///
  /// Defaults to `consent` when unset.
  String? prompt;

  /// PKCE code verifier retained for authorization-code token exchange.
  String? codeVerifier;

  /// PKCE code challenge method, for example `S256`.
  String? codeChallengeMethod;

  String? _tokenEndpointAuthMethod;

  /// Token endpoint auth method.
  String? get tokenEndpointAuthMethod => _tokenEndpointAuthMethod;

  set tokenEndpointAuthMethod(String? value) {
    _tokenEndpointAuthMethod = _validateTokenEndpointAuthMethod(value);
  }

  static String? _validateTokenEndpointAuthMethod(String? value) {
    if (value != null && !_validTokenEndpointAuthMethods.contains(value)) {
      throw ArgumentError.value(
        value,
        'tokenEndpointAuthMethod',
        'Must be one of $_validTokenEndpointAuthMethods',
      );
    }
    return value;
  }

  /// Returns a deep copy of this OAuth2 auth payload.
  OAuth2Auth copyWith({
    Object? clientId = _sentinel,
    Object? clientSecret = _sentinel,
    Object? authUri = _sentinel,
    Object? nonce = _sentinel,
    Object? state = _sentinel,
    Object? redirectUri = _sentinel,
    Object? authResponseUri = _sentinel,
    Object? authCode = _sentinel,
    Object? accessToken = _sentinel,
    Object? refreshToken = _sentinel,
    Object? idToken = _sentinel,
    Object? expiresAt = _sentinel,
    Object? expiresIn = _sentinel,
    Object? audience = _sentinel,
    Object? prompt = _sentinel,
    Object? codeVerifier = _sentinel,
    Object? codeChallengeMethod = _sentinel,
    Object? tokenEndpointAuthMethod = _sentinel,
  }) {
    return OAuth2Auth(
      clientId: identical(clientId, _sentinel)
          ? this.clientId
          : clientId as String?,
      clientSecret: identical(clientSecret, _sentinel)
          ? this.clientSecret
          : clientSecret as String?,
      authUri: identical(authUri, _sentinel)
          ? this.authUri
          : authUri as String?,
      nonce: identical(nonce, _sentinel) ? this.nonce : nonce as String?,
      state: identical(state, _sentinel) ? this.state : state as String?,
      redirectUri: identical(redirectUri, _sentinel)
          ? this.redirectUri
          : redirectUri as String?,
      authResponseUri: identical(authResponseUri, _sentinel)
          ? this.authResponseUri
          : authResponseUri as String?,
      authCode: identical(authCode, _sentinel)
          ? this.authCode
          : authCode as String?,
      accessToken: identical(accessToken, _sentinel)
          ? this.accessToken
          : accessToken as String?,
      refreshToken: identical(refreshToken, _sentinel)
          ? this.refreshToken
          : refreshToken as String?,
      idToken: identical(idToken, _sentinel)
          ? this.idToken
          : idToken as String?,
      expiresAt: identical(expiresAt, _sentinel)
          ? this.expiresAt
          : expiresAt as int?,
      expiresIn: identical(expiresIn, _sentinel)
          ? this.expiresIn
          : expiresIn as int?,
      audience: identical(audience, _sentinel)
          ? this.audience
          : audience as String?,
      prompt: identical(prompt, _sentinel) ? this.prompt : prompt as String?,
      codeVerifier: identical(codeVerifier, _sentinel)
          ? this.codeVerifier
          : codeVerifier as String?,
      codeChallengeMethod: identical(codeChallengeMethod, _sentinel)
          ? this.codeChallengeMethod
          : codeChallengeMethod as String?,
      tokenEndpointAuthMethod: identical(tokenEndpointAuthMethod, _sentinel)
          ? this.tokenEndpointAuthMethod
          : tokenEndpointAuthMethod as String?,
    );
  }

  /// Serializes this OAuth2 auth payload to a JSON map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (clientId != null) 'clientId': clientId,
      if (clientSecret != null) 'clientSecret': clientSecret,
      if (authUri != null) 'authUri': authUri,
      if (nonce != null) 'nonce': nonce,
      if (state != null) 'state': state,
      if (redirectUri != null) 'redirectUri': redirectUri,
      if (authResponseUri != null) 'authResponseUri': authResponseUri,
      if (authCode != null) 'authCode': authCode,
      if (accessToken != null) 'accessToken': accessToken,
      if (refreshToken != null) 'refreshToken': refreshToken,
      if (idToken != null) 'idToken': idToken,
      if (expiresAt != null) 'expiresAt': expiresAt,
      if (expiresIn != null) 'expiresIn': expiresIn,
      if (audience != null) 'audience': audience,
      if (prompt != null) 'prompt': prompt,
      if (codeVerifier != null) 'codeVerifier': codeVerifier,
      if (codeChallengeMethod != null)
        'codeChallengeMethod': codeChallengeMethod,
      if (tokenEndpointAuthMethod != null)
        'tokenEndpointAuthMethod': tokenEndpointAuthMethod,
    };
  }

  @override
  String toString() =>
      'OAuth2Auth(clientId: $clientId, '
      'clientSecret: ${_redactScalar(clientSecret)}, '
      'authUri: $authUri, '
      'accessToken: ${_redactScalar(accessToken)}, '
      'refreshToken: ${_redactScalar(refreshToken)}, '
      'idToken: ${_redactScalar(idToken)}, '
      'authCode: ${_redactScalar(authCode)}, '
      'codeVerifier: ${_redactScalar(codeVerifier)}, '
      'tokenEndpointAuthMethod: $tokenEndpointAuthMethod)';
}

/// Google service account key fields.
class ServiceAccountCredential {
  /// Creates service-account credentials.
  ServiceAccountCredential({
    this.type = '',
    required this.projectId,
    required this.privateKeyId,
    required this.privateKey,
    required this.clientEmail,
    required this.clientId,
    required this.authUri,
    required this.tokenUri,
    this.authProviderX509CertUrl = '',
    this.clientX509CertUrl = '',
    this.universeDomain = '',
  });

  /// Decodes [ServiceAccountCredential] from a JSON map (camelCase or snake_case).
  factory ServiceAccountCredential.fromJson(Map<String, Object?> json) {
    return ServiceAccountCredential(
      type: (json['type'] ?? '') as String,
      projectId: (json['projectId'] ?? json['project_id'] ?? '') as String,
      privateKeyId:
          (json['privateKeyId'] ?? json['private_key_id'] ?? '') as String,
      privateKey: (json['privateKey'] ?? json['private_key'] ?? '') as String,
      clientEmail:
          (json['clientEmail'] ?? json['client_email'] ?? '') as String,
      clientId: (json['clientId'] ?? json['client_id'] ?? '') as String,
      authUri: (json['authUri'] ?? json['auth_uri'] ?? '') as String,
      tokenUri: (json['tokenUri'] ?? json['token_uri'] ?? '') as String,
      authProviderX509CertUrl:
          (json['authProviderX509CertUrl'] ??
                  json['auth_provider_x509_cert_url'] ??
                  '')
              as String,
      clientX509CertUrl:
          (json['clientX509CertUrl'] ?? json['client_x509_cert_url'] ?? '')
              as String,
      universeDomain:
          (json['universeDomain'] ?? json['universe_domain'] ?? '') as String,
    );
  }

  /// Credential type (typically `'service_account'`).
  String type;

  /// Project ID from the service account JSON.
  String projectId;

  /// Private key identifier.
  String privateKeyId;

  /// PEM private key.
  String privateKey;

  /// Service account email.
  String clientEmail;

  /// OAuth client ID.
  String clientId;

  /// Auth URI.
  String authUri;

  /// Token URI.
  String tokenUri;

  /// URL for auth provider's X.509 cert.
  String authProviderX509CertUrl;

  /// URL for the client's X.509 cert.
  String clientX509CertUrl;

  /// The universe domain.
  String universeDomain;

  /// Returns a copy of this service-account credential with optional overrides.
  ServiceAccountCredential copyWith({
    String? type,
    String? projectId,
    String? privateKeyId,
    String? privateKey,
    String? clientEmail,
    String? clientId,
    String? authUri,
    String? tokenUri,
    String? authProviderX509CertUrl,
    String? clientX509CertUrl,
    String? universeDomain,
  }) {
    return ServiceAccountCredential(
      type: type ?? this.type,
      projectId: projectId ?? this.projectId,
      privateKeyId: privateKeyId ?? this.privateKeyId,
      privateKey: privateKey ?? this.privateKey,
      clientEmail: clientEmail ?? this.clientEmail,
      clientId: clientId ?? this.clientId,
      authUri: authUri ?? this.authUri,
      tokenUri: tokenUri ?? this.tokenUri,
      authProviderX509CertUrl:
          authProviderX509CertUrl ?? this.authProviderX509CertUrl,
      clientX509CertUrl: clientX509CertUrl ?? this.clientX509CertUrl,
      universeDomain: universeDomain ?? this.universeDomain,
    );
  }

  /// Serializes this service-account credential to a JSON map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (type.isNotEmpty) 'type': type,
      'projectId': projectId,
      'privateKeyId': privateKeyId,
      'privateKey': privateKey,
      'clientEmail': clientEmail,
      'clientId': clientId,
      'authUri': authUri,
      'tokenUri': tokenUri,
      if (authProviderX509CertUrl.isNotEmpty)
        'authProviderX509CertUrl': authProviderX509CertUrl,
      if (clientX509CertUrl.isNotEmpty)
        'clientX509CertUrl': clientX509CertUrl,
      if (universeDomain.isNotEmpty) 'universeDomain': universeDomain,
    };
  }

  @override
  String toString() =>
      'ServiceAccountCredential(type: $type, projectId: $projectId, '
      'privateKeyId: ${_redactScalar(privateKeyId)}, '
      'privateKey: ${_redactScalar(privateKey)}, '
      'clientEmail: $clientEmail, clientId: $clientId)';
}

/// Service-account auth configuration.
class ServiceAccountAuth {
  /// Creates service-account auth settings.
  ServiceAccountAuth({
    this.serviceAccountCredential,
    this.scopes,
    this.useDefaultCredential = false,
    this.useIdToken = false,
    this.audience,
  }) {
    if (!useDefaultCredential && serviceAccountCredential == null) {
      throw ArgumentError(
        'serviceAccountCredential is required when '
        'useDefaultCredential is false.',
      );
    }
    if (useIdToken && (audience == null || audience!.isEmpty)) {
      throw ArgumentError(
        'audience is required when useIdToken is true. '
        'Set it to the target service URL.',
      );
    }
  }

  /// Decodes [ServiceAccountAuth] from a JSON map (camelCase or snake_case).
  factory ServiceAccountAuth.fromJson(Map<String, Object?> json) {
    final Object? rawCredential =
        json['serviceAccountCredential'] ?? json['service_account_credential'];
    final Object? rawScopes = json['scopes'];
    return ServiceAccountAuth(
      serviceAccountCredential: rawCredential is Map
          ? ServiceAccountCredential.fromJson(
              rawCredential.map((Object? k, Object? v) => MapEntry('$k', v)),
            )
          : null,
      scopes: rawScopes is List
          ? rawScopes.map((Object? item) => '$item').toList()
          : null,
      useDefaultCredential:
          (json['useDefaultCredential'] ?? json['use_default_credential']) ==
          true,
      useIdToken: (json['useIdToken'] ?? json['use_id_token']) == true,
      audience: json['audience'] as String?,
    );
  }

  /// Optional embedded service-account credentials.
  ServiceAccountCredential? serviceAccountCredential;

  /// OAuth scopes requested for token issuance.
  List<String>? scopes;

  /// Whether to use environment default credentials.
  bool useDefaultCredential;

  /// Whether to request an ID token instead of access token.
  bool useIdToken;

  /// Target audience when [useIdToken] is enabled.
  String? audience;

  /// Returns a copy of this service-account auth configuration.
  ServiceAccountAuth copyWith({
    Object? serviceAccountCredential = _sentinel,
    Object? scopes = _sentinel,
    bool? useDefaultCredential,
    bool? useIdToken,
    Object? audience = _sentinel,
  }) {
    return ServiceAccountAuth(
      serviceAccountCredential: identical(serviceAccountCredential, _sentinel)
          ? this.serviceAccountCredential?.copyWith()
          : serviceAccountCredential as ServiceAccountCredential?,
      scopes: identical(scopes, _sentinel)
          ? (this.scopes == null ? null : List<String>.from(this.scopes!))
          : (scopes as List<String>?),
      useDefaultCredential: useDefaultCredential ?? this.useDefaultCredential,
      useIdToken: useIdToken ?? this.useIdToken,
      audience: identical(audience, _sentinel)
          ? this.audience
          : audience as String?,
    );
  }

  /// Serializes this service-account auth configuration to a JSON map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (serviceAccountCredential != null)
        'serviceAccountCredential': serviceAccountCredential!.toJson(),
      if (scopes != null) 'scopes': List<String>.from(scopes!),
      'useDefaultCredential': useDefaultCredential,
      'useIdToken': useIdToken,
      if (audience != null) 'audience': audience,
    };
  }

  @override
  String toString() =>
      'ServiceAccountAuth(serviceAccountCredential: $serviceAccountCredential, '
      'scopes: $scopes, useDefaultCredential: $useDefaultCredential, '
      'useIdToken: $useIdToken, audience: $audience)';
}

/// Alias for [ServiceAccountAuth] matching Python `ServiceAccount`.
typedef ServiceAccount = ServiceAccountAuth;

/// Union model for all supported authentication credentials.
class AuthCredential {
  /// Creates an authentication credential payload.
  AuthCredential({
    required this.authType,
    this.resourceRef,
    this.apiKey,
    this.http,
    this.oauth2,
    this.serviceAccount,
  });

  /// Decodes [AuthCredential] from a JSON map (camelCase or snake_case).
  factory AuthCredential.fromJson(Map<String, Object?> json) {
    final Object? rawHttp = json['http'];
    final Object? rawOAuth2 = json['oauth2'];
    final Object? rawServiceAccount =
        json['serviceAccount'] ?? json['service_account'];
    return AuthCredential(
      authType: _parseAuthCredentialType(json['authType'] ?? json['auth_type']),
      resourceRef: (json['resourceRef'] ?? json['resource_ref']) as String?,
      apiKey: (json['apiKey'] ?? json['api_key']) as String?,
      http: rawHttp is Map
          ? HttpAuth.fromJson(
              rawHttp.map((Object? k, Object? v) => MapEntry('$k', v)),
            )
          : null,
      oauth2: rawOAuth2 is Map
          ? OAuth2Auth.fromJson(
              rawOAuth2.map((Object? k, Object? v) => MapEntry('$k', v)),
            )
          : null,
      serviceAccount: rawServiceAccount is Map
          ? ServiceAccountAuth.fromJson(
              rawServiceAccount.map(
                (Object? k, Object? v) => MapEntry('$k', v),
              ),
            )
          : null,
    );
  }

  /// Credential type discriminator.
  AuthCredentialType authType;

  /// Optional resource reference.
  String? resourceRef;

  /// Optional API key value.
  String? apiKey;

  /// Optional HTTP auth payload.
  HttpAuth? http;

  /// Optional OAuth2 auth payload.
  OAuth2Auth? oauth2;

  /// Optional service-account auth payload.
  ServiceAccountAuth? serviceAccount;

  /// Returns a copied credential payload with optional overrides.
  AuthCredential copyWith({
    AuthCredentialType? authType,
    Object? resourceRef = _sentinel,
    Object? apiKey = _sentinel,
    Object? http = _sentinel,
    Object? oauth2 = _sentinel,
    Object? serviceAccount = _sentinel,
  }) {
    return AuthCredential(
      authType: authType ?? this.authType,
      resourceRef: identical(resourceRef, _sentinel)
          ? this.resourceRef
          : resourceRef as String?,
      apiKey: identical(apiKey, _sentinel) ? this.apiKey : apiKey as String?,
      http: identical(http, _sentinel)
          ? this.http?.copyWith()
          : http as HttpAuth?,
      oauth2: identical(oauth2, _sentinel)
          ? this.oauth2?.copyWith()
          : oauth2 as OAuth2Auth?,
      serviceAccount: identical(serviceAccount, _sentinel)
          ? this.serviceAccount?.copyWith()
          : serviceAccount as ServiceAccountAuth?,
    );
  }

  /// Serializes this credential payload to a JSON map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'authType': authType.name,
      if (resourceRef != null) 'resourceRef': resourceRef,
      if (apiKey != null) 'apiKey': apiKey,
      if (http != null) 'http': http!.toJson(),
      if (oauth2 != null) 'oauth2': oauth2!.toJson(),
      if (serviceAccount != null) 'serviceAccount': serviceAccount!.toJson(),
    };
  }

  @override
  String toString() =>
      'AuthCredential(authType: $authType, resourceRef: $resourceRef, '
      'apiKey: ${_redactScalar(apiKey)}, http: $http, '
      'oauth2: $oauth2, serviceAccount: $serviceAccount)';
}

const Object _sentinel = Object();

/// Alias for [AuthCredentialType] matching Python `AuthCredentialTypes`.
typedef AuthCredentialTypes = AuthCredentialType;
