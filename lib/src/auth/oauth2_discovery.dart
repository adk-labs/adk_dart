/// OAuth2/OpenID discovery models and network helper utilities.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../utils/platform_io/file_io.dart';

/// Authorization server metadata discovered from well-known endpoints.
class AuthorizationServerMetadata {
  /// Creates authorization server metadata.
  AuthorizationServerMetadata({
    required this.issuer,
    required this.authorizationEndpoint,
    required this.tokenEndpoint,
    List<String>? scopesSupported,
    this.registrationEndpoint,
  }) : scopesSupported = scopesSupported ?? <String>[];

  /// Issuer URL.
  final String issuer;

  /// Authorization endpoint URL.
  final String authorizationEndpoint;

  /// Token endpoint URL.
  final String tokenEndpoint;

  /// Supported scopes.
  final List<String> scopesSupported;

  /// Optional dynamic client registration endpoint.
  final String? registrationEndpoint;

  /// Creates metadata from JSON payload.
  factory AuthorizationServerMetadata.fromJson(Map<String, Object?> json) {
    final String? issuer = json['issuer'] is String
        ? (json['issuer'] as String).trim()
        : null;
    final String? authorizationEndpoint =
        json['authorization_endpoint'] is String
        ? (json['authorization_endpoint'] as String).trim()
        : null;
    final String? tokenEndpoint = json['token_endpoint'] is String
        ? (json['token_endpoint'] as String).trim()
        : null;
    if (issuer == null ||
        issuer.isEmpty ||
        authorizationEndpoint == null ||
        authorizationEndpoint.isEmpty ||
        tokenEndpoint == null ||
        tokenEndpoint.isEmpty) {
      throw const FormatException(
        'Missing required authorization server metadata fields.',
      );
    }
    return AuthorizationServerMetadata(
      issuer: issuer,
      authorizationEndpoint: authorizationEndpoint,
      tokenEndpoint: tokenEndpoint,
      scopesSupported:
          (json['scopes_supported'] as List<Object?>?)
              ?.map((Object? value) => value?.toString() ?? '')
              .where((String value) => value.isNotEmpty)
              .toList() ??
          <String>[],
      registrationEndpoint: json['registration_endpoint']?.toString(),
    );
  }
}

/// Protected resource metadata discovered via RFC 9728 endpoints.
class ProtectedResourceMetadata {
  /// Creates protected resource metadata.
  ProtectedResourceMetadata({
    required this.resource,
    List<String>? authorizationServers,
  }) : authorizationServers = authorizationServers ?? <String>[];

  /// Protected resource URL.
  final String resource;

  /// Authorization servers trusted by the resource.
  final List<String> authorizationServers;

  /// Creates metadata from JSON payload.
  factory ProtectedResourceMetadata.fromJson(Map<String, Object?> json) {
    final String? resource = json['resource'] is String
        ? (json['resource'] as String).trim()
        : null;
    if (resource == null || resource.isEmpty) {
      throw const FormatException(
        'Missing required protected resource metadata field: resource.',
      );
    }
    return ProtectedResourceMetadata(
      resource: resource,
      authorizationServers:
          (json['authorization_servers'] as List<Object?>?)
              ?.map((Object? value) => value?.toString() ?? '')
              .where((String value) => value.isNotEmpty)
              .toList() ??
          <String>[],
    );
  }
}

/// HTTP GET function signature used by discovery.
typedef DiscoveryHttpGet =
    Future<({int statusCode, String body})> Function(Uri uri);

/// Performs OAuth2/OpenID discovery against standard well-known endpoints.
class OAuth2DiscoveryManager {
  /// Creates a discovery manager with optional custom HTTP transport.
  OAuth2DiscoveryManager({DiscoveryHttpGet? httpGet})
    : _httpGet = httpGet ?? _defaultHttpGet;

  final DiscoveryHttpGet _httpGet;

  /// Discovers authorization-server metadata for [issuerUrl].
  Future<AuthorizationServerMetadata?> discoverAuthServerMetadata(
    String issuerUrl,
  ) async {
    final Uri? parsed = Uri.tryParse(issuerUrl);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      return null;
    }

    final String baseUrl =
        '${parsed.scheme}://${parsed.host}'
        '${parsed.hasPort ? ':${parsed.port}' : ''}';
    final String path = parsed.path.replaceFirst(RegExp(r'/+$'), '');
    final List<String> endpointsToTry;
    if (path.isNotEmpty) {
      endpointsToTry = <String>[
        '$baseUrl/.well-known/oauth-authorization-server$path',
        '$baseUrl/.well-known/openid-configuration$path',
        '$baseUrl$path/.well-known/openid-configuration',
      ];
    } else {
      endpointsToTry = <String>[
        '$baseUrl/.well-known/oauth-authorization-server',
        '$baseUrl/.well-known/openid-configuration',
      ];
    }

    for (final String endpoint in endpointsToTry) {
      final Uri? uri = Uri.tryParse(endpoint);
      if (uri == null) {
        continue;
      }
      try {
        final ({int statusCode, String body}) response = await _httpGet(
          uri,
        ).timeout(const Duration(seconds: 5));
        if (response.statusCode < 200 || response.statusCode >= 300) {
          continue;
        }
        final Object? decoded = jsonDecode(response.body);
        if (decoded is! Map) {
          continue;
        }
        final AuthorizationServerMetadata metadata =
            AuthorizationServerMetadata.fromJson(
              decoded.map(
                (Object? key, Object? value) =>
                    MapEntry<String, Object?>(key.toString(), value),
              ),
            );
        if (_normalizeUrl(metadata.issuer) == _normalizeUrl(issuerUrl)) {
          return metadata;
        }
      } on TimeoutException {
        continue;
      } on FormatException {
        continue;
      } on http.ClientException {
        continue;
      } catch (error) {
        if (isIoNetworkException(error)) {
          continue;
        }
        rethrow;
      }
    }

    return null;
  }

  /// Discovers protected-resource metadata for [resourceUrl].
  Future<ProtectedResourceMetadata?> discoverResourceMetadata(
    String resourceUrl,
  ) async {
    final Uri? parsed = Uri.tryParse(resourceUrl);
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      return null;
    }

    final String baseUrl =
        '${parsed.scheme}://${parsed.host}'
        '${parsed.hasPort ? ':${parsed.port}' : ''}';
    final String path = parsed.path.replaceFirst(RegExp(r'/+$'), '');
    final List<String> endpointsToTry;
    if (path.isNotEmpty) {
      endpointsToTry = <String>[
        if (parsed.path.endsWith('/'))
          '$baseUrl/.well-known/oauth-protected-resource$path/',
        '$baseUrl/.well-known/oauth-protected-resource$path',
      ];
    } else {
      endpointsToTry = <String>[
        '$baseUrl/.well-known/oauth-protected-resource',
      ];
    }

    for (final String endpoint in endpointsToTry) {
      final Uri? uri = Uri.tryParse(endpoint);
      if (uri == null) {
        continue;
      }

      try {
        final ({int statusCode, String body}) response = await _httpGet(
          uri,
        ).timeout(const Duration(seconds: 5));
        if (response.statusCode < 200 || response.statusCode >= 300) {
          continue;
        }
        final Object? decoded = jsonDecode(response.body);
        if (decoded is! Map) {
          continue;
        }
        final ProtectedResourceMetadata metadata =
            ProtectedResourceMetadata.fromJson(
              decoded.map(
                (Object? key, Object? value) =>
                    MapEntry<String, Object?>(key.toString(), value),
              ),
            );
        if (_normalizeUrl(metadata.resource) == _normalizeUrl(resourceUrl)) {
          return metadata;
        }
      } on TimeoutException {
        continue;
      } on FormatException {
        continue;
      } on http.ClientException {
        continue;
      } catch (error) {
        if (isIoNetworkException(error)) {
          continue;
        }
        rethrow;
      }
    }

    return null;
  }
}

Future<({int statusCode, String body})> _defaultHttpGet(Uri uri) async {
  final http.Client client = http.Client();
  try {
    final http.Response response = await client
        .get(uri, headers: const <String, String>{'accept': 'application/json'})
        .timeout(const Duration(seconds: 5));
    return (statusCode: response.statusCode, body: response.body);
  } finally {
    client.close();
  }
}

String _normalizeUrl(String url) {
  return url.replaceFirst(RegExp(r'/+$'), '');
}
