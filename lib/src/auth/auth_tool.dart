/// Authentication tool payload models and helper key builders.
library;

import 'dart:convert';

import 'auth_credential.dart';

/// The prefix used for deterministic toolset credential identifiers.
const String toolsetAuthCredentialIdPrefix = '_adk_toolset_auth_';

/// Authentication payload used during credential request/exchange flows.
class AuthConfig {
  /// Creates an auth configuration payload.
  AuthConfig({
    required this.authScheme,
    this.rawAuthCredential,
    this.exchangedAuthCredential,
    String? credentialKey,
  }) : credentialKey =
           credentialKey ??
           _buildCredentialKey(
             authScheme: authScheme,
             rawAuthCredential: rawAuthCredential,
           );

  /// Serialized auth scheme descriptor.
  final String authScheme;

  /// Raw user-provided auth credential.
  AuthCredential? rawAuthCredential;

  /// Exchanged credential ready for tool execution.
  AuthCredential? exchangedAuthCredential;

  /// Stable key used to store auth responses in session state.
  String credentialKey;

  /// Returns a copy with optional field overrides.
  AuthConfig copyWith({
    String? authScheme,
    Object? rawAuthCredential = _sentinel,
    Object? exchangedAuthCredential = _sentinel,
    Object? credentialKey = _sentinel,
  }) {
    return AuthConfig(
      authScheme: authScheme ?? this.authScheme,
      rawAuthCredential: identical(rawAuthCredential, _sentinel)
          ? _copyCredential(this.rawAuthCredential)
          : rawAuthCredential as AuthCredential?,
      exchangedAuthCredential: identical(exchangedAuthCredential, _sentinel)
          ? _copyCredential(this.exchangedAuthCredential)
          : exchangedAuthCredential as AuthCredential?,
      credentialKey: identical(credentialKey, _sentinel)
          ? this.credentialKey
          : credentialKey as String?,
    );
  }

  /// Serializes this auth config to a JSON map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'authScheme': authScheme,
      if (rawAuthCredential != null)
        'rawAuthCredential': rawAuthCredential!.toJson(),
      if (exchangedAuthCredential != null)
        'exchangedAuthCredential': exchangedAuthCredential!.toJson(),
      'credentialKey': credentialKey,
    };
  }
}

String _buildCredentialKey({
  required String authScheme,
  required AuthCredential? rawAuthCredential,
}) {
  Object? credentialPayload;
  if (rawAuthCredential != null) {
    final AuthCredential stripped = rawAuthCredential.copyWith();
    if (stripped.oauth2 != null) {
      stripped.oauth2 = stripped.oauth2!.copyWith(
        authUri: null,
        state: null,
        authResponseUri: null,
        authCode: null,
        accessToken: null,
        refreshToken: null,
        idToken: null,
        expiresAt: null,
        expiresIn: null,
        redirectUri: null,
        nonce: null,
        codeVerifier: null,
        codeChallengeMethod: null,
      );
    }
    credentialPayload = stripped.toJson();
  }
  final Map<String, Object?> payload = <String, Object?>{
    'authScheme': authScheme,
    'rawAuthCredential': credentialPayload,
  };
  final String encoded = jsonEncode(payload);
  return 'adk_${_stableFnv1a64Hex(encoded)}';
}

/// Session state key used by auth preprocessors and credential manager.
String authResponseStateKey(String credentialKey) => 'auth:$credentialKey';

/// Session state key used for transient auth flow state.
String authTemporaryStateKey(String credentialKey) => 'temp:$credentialKey';

/// Function-call-scoped auth request arguments.
class AuthToolArguments {
  /// Creates auth tool arguments.
  AuthToolArguments({required this.functionCallId, required this.authConfig});

  /// Function call identifier requesting authentication.
  final String functionCallId;

  /// Auth configuration for the request.
  final AuthConfig authConfig;

  /// Encodes this payload for transport.
  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'function_call_id': functionCallId,
      'auth_config': authConfig.toJson(),
    };
  }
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

AuthCredential? _copyCredential(AuthCredential? credential) {
  return credential?.copyWith();
}

const Object _sentinel = Object();
final BigInt _int64Mask = BigInt.parse('ffffffffffffffff', radix: 16);
final BigInt _int64SignBit = BigInt.parse('8000000000000000', radix: 16);
final BigInt _int64Modulus = BigInt.parse('10000000000000000', radix: 16);
