/// Utilities for mTLS regional endpoint resolution and client certificates (Web/WASM stub).
library;

import 'system_environment/system_environment.dart';

const String _googleApisSuffix = '.googleapis.com';
const String _mtlsGoogleApisSuffix = '.mtls.googleapis.com';
const String _sandboxGoogleApisSuffix = '.sandbox.googleapis.com';
const String _pscGoogleApisSuffix = '.p.googleapis.com';
const List<String> _noMtlsGoogleApisSuffixes = <String>[
  '.us.rep.googleapis.com',
  '.eu.rep.googleapis.com',
];

/// Enum for the `GOOGLE_API_USE_MTLS_ENDPOINT` setting.
enum MtlsEndpoint {
  /// Automatically select mTLS when a client certificate is available.
  auto('auto'),

  /// Always use the `.mtls.googleapis.com` endpoint.
  always('always'),

  /// Never use the `.mtls.googleapis.com` endpoint.
  never('never');

  const MtlsEndpoint(this.value);

  /// String configuration value (`auto`, `always`, or `never`).
  final String value;

  /// Parses an [MtlsEndpoint] from [raw], defaulting to [MtlsEndpoint.auto].
  static MtlsEndpoint parse(String? raw) {
    final String normalized = (raw ?? 'auto').trim().toLowerCase();
    for (final MtlsEndpoint mode in MtlsEndpoint.values) {
      if (mode.value == normalized) {
        return mode;
      }
    }
    return MtlsEndpoint.auto;
  }
}

MtlsEndpoint _mtlsEndpointSetting({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  return MtlsEndpoint.parse(env['GOOGLE_API_USE_MTLS_ENDPOINT']);
}

/// Returns whether client certificates should be used for mTLS.
bool useClientCertEffective({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  return (env['GOOGLE_API_USE_CLIENT_CERTIFICATE'] ?? 'false')
          .trim()
          .toLowerCase() ==
      'true';
}

bool _isMultiRegionEndpoint(String endpoint) {
  final String candidate = endpoint.contains('://') ? endpoint : '//$endpoint';
  final Uri? parsed = Uri.tryParse(candidate);
  final String host = (parsed?.host ?? '').toLowerCase();
  for (final String suffix in _noMtlsGoogleApisSuffixes) {
    if (host.endsWith(suffix)) {
      return true;
    }
  }
  return false;
}

/// RFC 1123 single DNS label pattern for Google Cloud location tokens.
const String locationLabelPattern =
    r'[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?';

final RegExp _locationRe = RegExp('^(?:$locationLabelPattern)?\$');

/// Returns the API endpoint based on mTLS configuration and cert availability.
///
/// Multi-region endpoints (`.us.rep.googleapis.com`, `.eu.rep.googleapis.com`)
/// have no `.mtls` DNS records and are always returned unchanged.
///
/// Throws [ArgumentError] if [location] is not a valid single DNS label (or
/// empty string).
String getApiEndpoint(
  String location,
  String defaultTemplate,
  String mtlsTemplate, {
  Map<String, String>? environment,
  bool hasClientCert = false,
}) {
  if (!_locationRe.hasMatch(location)) {
    throw ArgumentError(
      'Invalid location; expected a single DNS label (letters, digits, and '
      "hyphens), got: '$location'",
    );
  }
  final String defaultEndpoint = defaultTemplate.replaceAll(
    '{location}',
    location,
  );
  if (_isMultiRegionEndpoint(defaultEndpoint)) {
    return defaultEndpoint;
  }
  final MtlsEndpoint setting = _mtlsEndpointSetting(environment: environment);
  if (setting == MtlsEndpoint.always ||
      (setting == MtlsEndpoint.auto &&
          useClientCertEffective(environment: environment) &&
          hasClientCert)) {
    return mtlsTemplate.replaceAll('{location}', location);
  }
  return defaultEndpoint;
}

/// Returns whether [url] is an `https://*.googleapis.com` URL.
bool isGoogleApisUrl(String? url) {
  if (url == null || url.isEmpty) {
    return false;
  }
  final String trimmed = url.trim();
  if (!trimmed.toLowerCase().startsWith('https://')) {
    return false;
  }
  final String afterScheme = trimmed.substring('https://'.length);
  final int slashIdx = afterScheme.indexOf('/');
  final int queryIdx = afterScheme.indexOf('?');
  final int fragIdx = afterScheme.indexOf('#');
  int authorityEnd = afterScheme.length;
  for (final int idx in <int>[slashIdx, queryIdx, fragIdx]) {
    if (idx >= 0 && idx < authorityEnd) {
      authorityEnd = idx;
    }
  }
  final String authority = afterScheme.substring(0, authorityEnd);
  if (authority.isEmpty ||
      authority.contains('@') ||
      authority.contains(r'\')) {
    return false;
  }
  final Uri? parsed = Uri.tryParse(trimmed);
  if (parsed == null || parsed.scheme.toLowerCase() != 'https') {
    return false;
  }
  final String host = parsed.host.toLowerCase();
  return host.endsWith(_googleApisSuffix) &&
      host.length > _googleApisSuffix.length;
}

/// Returns whether [url] is a `*.googleapis.com` URL with an mTLS variant.
bool isNonMtlsGoogleApisEndpoint(String url) {
  if (url.isEmpty) {
    return false;
  }
  final Uri? parsed = Uri.tryParse(url);
  final String host = (parsed?.host ?? '').toLowerCase();
  return host.endsWith(_googleApisSuffix) &&
      host.length > _googleApisSuffix.length &&
      !host.contains('.mtls.') &&
      !host.endsWith(_pscGoogleApisSuffix) &&
      !_isMultiRegionEndpoint(url);
}

/// Rewrites a `*.googleapis.com` URL to its `.mtls.googleapis.com` variant.
String effectiveGoogleApisEndpoint(
  String url, {
  Map<String, String>? environment,
}) {
  if (!isNonMtlsGoogleApisEndpoint(url)) {
    return url;
  }
  if (_mtlsEndpointSetting(environment: environment) == MtlsEndpoint.never) {
    return url;
  }
  final Uri parsed = Uri.parse(url);
  final String host = parsed.host;
  final String suffix = host.toLowerCase().endsWith(_sandboxGoogleApisSuffix)
      ? _sandboxGoogleApisSuffix
      : _googleApisSuffix;
  final String newHost =
      '${host.substring(0, host.length - suffix.length)}.mtls$suffix';
  return parsed.replace(host: newHost).toString();
}

/// Rewrites a `*.mtls.googleapis.com` URL to its plain `*.googleapis.com` variant.
String plainGoogleApisUrl(String url) {
  final Uri? parsed = Uri.tryParse(url);
  if (parsed == null) {
    return url;
  }
  final String host = parsed.host;
  if (!host.toLowerCase().endsWith(_mtlsGoogleApisSuffix)) {
    return url;
  }
  final String newHost =
      '${host.substring(0, host.length - _mtlsGoogleApisSuffix.length)}'
      '$_googleApisSuffix';
  return parsed.replace(host: newHost).toString();
}

/// Callback that writes cert/key PEMs and returns optional passphrase bytes.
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
void clearClientCertCache() {}

/// Clears any cached mTLS certificate entries.
void clearClientCertCacheForTesting() => clearClientCertCache();
