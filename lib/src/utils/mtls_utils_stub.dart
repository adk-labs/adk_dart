import 'system_environment/system_environment.dart';

const String _mtlsGoogleApisSuffix = '.mtls.googleapis.com';
const String _googleApisSuffix = '.googleapis.com';

/// Target mTLS endpoint mode for Google API requests.
enum MtlsEndpoint {
  /// Standard non-mTLS endpoint.
  regular,

  /// Mutual TLS endpoint (`*.mtls.googleapis.com`).
  mtls,

  /// Automatic endpoint selection based on environment/client certs.
  auto,
}

/// Returns `false` on Web/WASM unless explicitly overridden by environment.
bool useClientCertEffective({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  final String? explicit =
      env['GOOGLE_API_USE_CLIENT_CERTIFICATE']?.trim().toLowerCase();
  if (explicit == 'true') {
    return true;
  }
  return false;
}

/// Resolves the effective Google API endpoint for [baseUrl].
String getApiEndpoint({
  required String baseUrl,
  MtlsEndpoint mode = MtlsEndpoint.auto,
  Map<String, String>? environment,
}) {
  if (mode == MtlsEndpoint.regular) {
    return plainGoogleApisUrl(baseUrl);
  }
  if (mode == MtlsEndpoint.mtls) {
    return effectiveGoogleApisEndpoint(baseUrl, useMtls: true);
  }
  return effectiveGoogleApisEndpoint(
    baseUrl,
    useMtls: useClientCertEffective(environment: environment),
  );
}

/// Returns `true` when [url] targets a `*.googleapis.com` host.
bool isGoogleApisUrl(String? url) {
  if (url == null || url.isEmpty) {
    return false;
  }
  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null) {
    return false;
  }
  final String host = parsed.host.toLowerCase();
  return host == 'googleapis.com' || host.endsWith(_googleApisSuffix);
}

/// Returns `true` when [url] is a non-mTLS `*.googleapis.com` endpoint.
bool isNonMtlsGoogleApisEndpoint(String url) {
  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null) {
    return false;
  }
  final String host = parsed.host.toLowerCase();
  return host.endsWith(_googleApisSuffix) &&
      !host.endsWith(_mtlsGoogleApisSuffix);
}

/// Converts [url] to its mTLS or regular `*.googleapis.com` variant.
String effectiveGoogleApisEndpoint(String url, {required bool useMtls}) {
  if (!useMtls) {
    return plainGoogleApisUrl(url);
  }
  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null) {
    return url;
  }
  final String host = parsed.host;
  if (host.endsWith(_mtlsGoogleApisSuffix) || !host.endsWith(_googleApisSuffix)) {
    return url;
  }
  final String newHost =
      '${host.substring(0, host.length - _googleApisSuffix.length)}'
      '$_mtlsGoogleApisSuffix';
  return parsed.replace(host: newHost).toString();
}

/// Converts an mTLS `*.mtls.googleapis.com` [url] back to `*.googleapis.com`.
String plainGoogleApisUrl(String url) {
  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null) {
    return url;
  }
  final String host = parsed.host;
  if (!host.endsWith(_mtlsGoogleApisSuffix)) {
    return url;
  }
  final String newHost =
      '${host.substring(0, host.length - _mtlsGoogleApisSuffix.length)}'
      '$_googleApisSuffix';
  return parsed.replace(host: newHost).toString();
}

/// Callback type for loading client certificates into a directory.
typedef ClientCertLoader =
    (String? certPath, String? keyPath, List<int>? passphrase) Function(
      Object tempDir,
    );

/// Stub mTLS client certificate manager on Web/WASM.
class MtlsClientCerts {
  /// Creates an mTLS client certificate manager.
  MtlsClientCerts({ClientCertLoader? loader});

  /// Extracted certificate file path (always `null` on Web/WASM).
  String? certPath;

  /// Extracted private key file path (always `null` on Web/WASM).
  String? keyPath;

  /// Optional passphrase bytes for the private key.
  List<int>? passphrase;

  /// Returns `(null, null, null)` on Web/WASM.
  (String?, String?, List<int>?) getCerts() => (null, null, null);

  /// Releases any resources held by this certificate manager.
  void close() {}
}

/// Returns `null` on Web/WASM where `SecurityContext` is unavailable.
Object? getClientCertSecurityContext({
  String? url,
  String? certPath,
  String? keyPath,
  String? passphrase,
  Map<String, String>? environment,
  DateTime Function()? now,
}) {
  return null;
}

/// Clears any cached mTLS certificate entries.
void clearClientCertCacheForTesting() {}
