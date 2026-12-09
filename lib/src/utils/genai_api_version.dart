/// Helpers for keeping default Gemini Developer API clients on `v1beta`.
library;

import '../models/llm_request.dart';

/// Default API version used for Gemini Developer API requests when a client
/// uses the SDK default API version.
const String geminiApiVersion = 'v1beta';

final RegExp _googleApiVersionSuffixPattern = RegExp(
  r'^/?(v[0-9][a-z0-9.-]*)/?$',
);

/// Extracts a Google API version suffix from [baseUrl] when present.
///
/// Returns `(normalizedBaseUrl, apiVersion)`. Non-Google URLs, URLs with query
/// or fragment parts, and URLs without a trailing version segment are returned
/// unchanged with `null` as the extracted version.
(String?, String?) normalizeBaseUrlAndApiVersion(String? baseUrl) {
  if (baseUrl == null || baseUrl.isEmpty) {
    return (null, null);
  }
  final Uri? parsed = Uri.tryParse(baseUrl);
  if (parsed == null ||
      !parsed.host.toLowerCase().endsWith('.googleapis.com') ||
      parsed.hasQuery ||
      parsed.hasFragment) {
    return (baseUrl, null);
  }
  final String path = parsed.path;
  if (path.isEmpty || path == '/') {
    return (baseUrl, null);
  }
  final RegExpMatch? match = _googleApiVersionSuffixPattern.firstMatch(path);
  if (match == null) {
    return (baseUrl, null);
  }
  final String normalizedBaseUrl = parsed
      .replace(path: '/', query: null, fragment: null)
      .toString();
  return (normalizedBaseUrl, match.group(1));
}

/// Returns the explicit API version configured via [baseUrl] or [apiVersion].
String? explicitGeminiApiVersion(String? baseUrl, String? apiVersion) {
  final (_, String? baseUrlApiVersion) = normalizeBaseUrlAndApiVersion(baseUrl);
  if (baseUrlApiVersion != null && baseUrlApiVersion.isNotEmpty) {
    return baseUrlApiVersion;
  }
  if (apiVersion != null && apiVersion.isNotEmpty) {
    return apiVersion;
  }
  return null;
}

/// Returns the per-request API version for a default Gemini Developer API client.
///
/// Returns `null` for Vertex AI clients or clients with an explicit non-default
/// API version, and returns [explicitApiVersion] or [geminiApiVersion]
/// otherwise.
String? defaultGeminiApiVersion({
  required bool isVertexAi,
  required bool isDefaultApiVersion,
  String? explicitApiVersion,
}) {
  if (isVertexAi || !isDefaultApiVersion) {
    return null;
  }
  if (explicitApiVersion != null && explicitApiVersion.isNotEmpty) {
    return explicitApiVersion;
  }
  return geminiApiVersion;
}

/// Returns [httpOptions] with [apiVersion] populated on a copy when unset.
HttpOptions? withDefaultApiVersion(
  HttpOptions? httpOptions,
  String? apiVersion,
) {
  if (apiVersion == null ||
      apiVersion.isEmpty ||
      (httpOptions != null &&
          httpOptions.apiVersion != null &&
          httpOptions.apiVersion!.isNotEmpty)) {
    return httpOptions;
  }
  if (httpOptions == null) {
    return HttpOptions(apiVersion: apiVersion);
  }
  return httpOptions.copyWith(apiVersion: apiVersion);
}

/// Returns a copy of [config] with `httpOptions.apiVersion` filled when unset.
GenerateContentConfig withDefaultGenerateContentConfigApiVersion(
  GenerateContentConfig config,
  String? apiVersion,
) {
  if (apiVersion == null ||
      apiVersion.isEmpty ||
      (config.httpOptions != null &&
          config.httpOptions!.apiVersion != null &&
          config.httpOptions!.apiVersion!.isNotEmpty)) {
    return config;
  }
  return config.copyWith(
    httpOptions: withDefaultApiVersion(config.httpOptions, apiVersion),
  );
}

/// Returns a copy of [config] with `httpOptions.apiVersion` filled when unset.
LiveConnectConfig withDefaultLiveConnectConfigApiVersion(
  LiveConnectConfig config,
  String? apiVersion,
) {
  if (apiVersion == null ||
      apiVersion.isEmpty ||
      (config.httpOptions != null &&
          config.httpOptions!.apiVersion != null &&
          config.httpOptions!.apiVersion!.isNotEmpty)) {
    return config;
  }
  return config.copyWith(
    httpOptions: withDefaultApiVersion(config.httpOptions, apiVersion),
  );
}
