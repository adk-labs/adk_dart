/// Service-account credential exchanger for OpenAPI tools.
library;

import '../../../../auth/auth_credential.dart';
import 'base_credential_exchanger.dart';

/// Callback used to exchange service-account auth for an access token.
typedef ServiceAccountTokenResolver =
    Future<String?> Function(ServiceAccountAuth serviceAccount);

final Map<String, AuthCredential> _accessTokenCache =
    <String, AuthCredential>{};
final Map<String, AuthCredential> _idTokenCache = <String, AuthCredential>{};
int _resetGeneration = 0;
final Map<String, int> _cacheGenerations = <String, int>{};

String _serviceAccountCacheKey(ServiceAccountAuth sa) {
  final List<String> scopes = List<String>.from(sa.scopes ?? const <String>[])
    ..sort();
  final ServiceAccountCredential? cred = sa.serviceAccountCredential;
  return <Object?>[
    sa.useDefaultCredential,
    sa.useIdToken,
    sa.audience ?? '',
    scopes.join(','),
    cred?.clientEmail ?? '',
    cred?.projectId ?? '',
    cred?.privateKeyId ?? '',
  ].join('\u0000');
}

/// Evicts any cached access or ID token for [serviceAccount].
///
/// Returns `true` if a cached entry was present and removed.
bool evictCachedServiceAccountToken(ServiceAccountAuth serviceAccount) {
  final String key = _serviceAccountCacheKey(serviceAccount);
  _cacheGenerations[key] = (_cacheGenerations[key] ?? 0) + 1;
  final Map<String, AuthCredential> cache =
      serviceAccount.useIdToken ? _idTokenCache : _accessTokenCache;
  return cache.remove(key) != null;
}

/// Clears all cached service-account tokens for testing.
void resetServiceAccountTokenCacheForTesting() {
  _resetGeneration += 1;
  _cacheGenerations.clear();
  _accessTokenCache.clear();
  _idTokenCache.clear();
}

/// Exchanges service-account credentials into HTTP bearer credentials.
class ServiceAccountCredentialExchanger extends BaseAuthCredentialExchanger {
  /// Creates a service-account exchanger with optional [tokenResolver].
  ServiceAccountCredentialExchanger({this.tokenResolver});

  /// Resolver used to mint or fetch an access token.
  final ServiceAccountTokenResolver? tokenResolver;

  /// Exchanges [authCredential] for [authScheme] using [tokenResolver].
  @override
  Future<AuthCredential?> exchangeCredential(
    Object authScheme, [
    AuthCredential? authCredential,
  ]) async {
    final AuthCredential? credential = authCredential;
    final ServiceAccountAuth? serviceAccount = credential?.serviceAccount;
    if (credential == null ||
        serviceAccount == null ||
        (!serviceAccount.useDefaultCredential &&
            serviceAccount.serviceAccountCredential == null)) {
      throw AuthCredentialMissingError(
        'Service account credentials are missing. '
        'Provide serviceAccountCredential or set useDefaultCredential=true.',
      );
    }
    if (serviceAccount.useIdToken &&
        (serviceAccount.audience == null || serviceAccount.audience!.isEmpty)) {
      throw AuthCredentialMissingError(
        'audience is required when useIdToken=true for service account auth.',
      );
    }

    final ServiceAccountTokenResolver? resolver = tokenResolver;
    if (resolver == null) {
      return null;
    }

    final String cacheKey = _serviceAccountCacheKey(serviceAccount);
    final Map<String, AuthCredential> cache =
        serviceAccount.useIdToken ? _idTokenCache : _accessTokenCache;
    final int resetGen = _resetGeneration;
    final int keyGen = _cacheGenerations[cacheKey] ?? 0;

    final AuthCredential? cached = cache[cacheKey];
    if (cached != null) {
      return cached;
    }

    final String? token = await resolver(serviceAccount);
    if (token == null || token.isEmpty) {
      throw AuthCredentialMissingError(
        'Failed to exchange service account token.',
      );
    }
    final AuthCredential exchanged = AuthCredential(
      authType: AuthCredentialType.http,
      http: HttpAuth(
        scheme: 'bearer',
        credentials: HttpCredentials(token: token),
      ),
    );
    if (_resetGeneration == resetGen &&
        (_cacheGenerations[cacheKey] ?? 0) == keyGen) {
      cache[cacheKey] = exchanged;
    }
    return exchanged;
  }
}
