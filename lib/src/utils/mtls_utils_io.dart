/// Utilities for mTLS regional endpoint resolution and client certificates.
library;

import 'dart:io';

const String _googleApisSuffix = '.googleapis.com';
const String _mtlsGoogleApisSuffix = '.mtls.googleapis.com';
const String _sandboxGoogleApisSuffix = '.sandbox.googleapis.com';
const String _pscGoogleApisSuffix = '.p.googleapis.com';
const List<String> _noMtlsGoogleApisSuffixes = <String>[
  '.us.rep.googleapis.com',
  '.eu.rep.googleapis.com',
];

const Duration _clientCertCacheDuration = Duration(seconds: 300);

class _CachedSecurityContext {
  _CachedSecurityContext(this.context, this.expiresAt);

  final SecurityContext? context;
  final DateTime expiresAt;
}

final Map<String, _CachedSecurityContext> _clientCertCache =
    <String, _CachedSecurityContext>{};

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
  final Map<String, String> env = environment ?? Platform.environment;
  return MtlsEndpoint.parse(env['GOOGLE_API_USE_MTLS_ENDPOINT']);
}

/// Returns whether client certificates should be used for mTLS.
bool useClientCertEffective({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? Platform.environment;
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
///
/// Rejects userinfo (`@`) or backslashes (`\`) in the authority segment,
/// non-`https` schemes, and the bare `googleapis.com` host.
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
///
/// Returns `false` for hosts that are already `.mtls.googleapis.com` hosts and
/// for multi-region hosts.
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
///
/// Sandbox hosts become `*.mtls.sandbox.googleapis.com`. Honors
/// `GOOGLE_API_USE_MTLS_ENDPOINT=never` as an opt-out. Non-Google hosts and
/// hosts already using `.mtls.` or Private Service Connect are returned
/// unchanged.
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
///
/// Other URLs are returned unchanged.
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
      Directory tempDir,
    );

/// Manages the creation and lifecycle of client certificates for mTLS.
class MtlsClientCerts {
  /// Creates an mTLS client certificate manager.
  MtlsClientCerts({ClientCertLoader? loader}) : _loader = loader;

  final ClientCertLoader? _loader;
  Directory? _tempDir;

  /// Extracted certificate file path, if available.
  String? certPath;

  /// Extracted private key file path, if available.
  String? keyPath;

  /// Optional passphrase bytes for the private key.
  List<int>? passphrase;

  bool _initialized = false;

  /// Extracts and returns `(certPath, keyPath, passphrase)` if available.
  (String?, String?, List<int>?) getCerts() {
    if (_initialized) {
      return (certPath, keyPath, passphrase);
    }
    if (_loader == null) {
      _initialized = true;
      return (null, null, null);
    }
    final Directory tempDir = Directory.systemTemp.createTempSync('adk_mtls_');
    _tempDir = tempDir;
    try {
      final (String? cert, String? key, List<int>? pass) = _loader(tempDir);
      certPath = cert;
      keyPath = key;
      passphrase = pass;
      _initialized = true;
      return (certPath, keyPath, passphrase);
    } catch (error) {
      try {
        tempDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Ignore cleanup failure.
      }
      _tempDir = null;
      throw StateError(
        'Failed to extract default client certificates for mTLS: $error',
      );
    }
  }

  /// Cleans up the temporary certificate directory and resets state.
  void close() {
    final Directory? dir = _tempDir;
    if (dir != null && dir.existsSync()) {
      try {
        dir.deleteSync(recursive: true);
      } on FileSystemException {
        // Ignore cleanup failure.
      }
    }
    _tempDir = null;
    certPath = null;
    keyPath = null;
    passphrase = null;
    _initialized = false;
  }
}

/// Returns a cached [SecurityContext] for mTLS requests when enabled and
/// [url] (if provided) is a `*.googleapis.com` URL.
///
/// Cached entries expire after 300 seconds.
SecurityContext? getClientCertSecurityContext({
  String? url,
  String? certPath,
  String? keyPath,
  String? passphrase,
  Map<String, String>? environment,
  DateTime Function()? now,
}) {
  if (url != null && !isGoogleApisUrl(url)) {
    return null;
  }
  if (!useClientCertEffective(environment: environment)) {
    return null;
  }
  if (certPath == null ||
      certPath.isEmpty ||
      keyPath == null ||
      keyPath.isEmpty) {
    return null;
  }

  final DateTime currentTime = (now ?? DateTime.now)();
  final String cacheKey = '$certPath|$keyPath';
  final _CachedSecurityContext? cached = _clientCertCache[cacheKey];
  if (cached != null && currentTime.isBefore(cached.expiresAt)) {
    return cached.context;
  }

  SecurityContext? context;
  try {
    final SecurityContext ctx = SecurityContext(withTrustedRoots: true);
    ctx.useCertificateChain(certPath);
    ctx.usePrivateKey(keyPath, password: passphrase);
    context = ctx;
  } on Exception {
    context = null;
  }
  _clientCertCache[cacheKey] = _CachedSecurityContext(
    context,
    currentTime.add(_clientCertCacheDuration),
  );
  return context;
}

/// Clears the cached mTLS [SecurityContext] entries so the next call reloads.
void clearClientCertCache() {
  _clientCertCache.clear();
}

/// Clears the cached mTLS [SecurityContext] entries for testing.
void clearClientCertCacheForTesting() => clearClientCertCache();
