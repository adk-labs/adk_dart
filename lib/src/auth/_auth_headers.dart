/// Conversion of resolved [AuthCredential] objects into HTTP headers.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import 'auth_credential.dart';
import 'auth_schemes.dart';

/// Builds HTTP headers carrying an exchanged [credential].
///
/// Returns `null` when [credential] is `null` or cannot be expressed as HTTP
/// headers.
Map<String, String>? buildAuthHeaders(
  AuthCredential? credential, {
  SecurityScheme? authScheme,
}) {
  if (credential == null) {
    return null;
  }

  Map<String, String>? headers;

  final OAuth2Auth? oauth2 = credential.oauth2;
  final HttpAuth? httpAuth = credential.http;
  final String? apiKey = credential.apiKey;

  if (oauth2 != null) {
    final String? accessToken = oauth2.accessToken;
    if (accessToken != null && accessToken.isNotEmpty) {
      headers = <String, String>{'Authorization': 'Bearer $accessToken'};
    }
  } else if (httpAuth != null) {
    final String schemeLower = httpAuth.scheme.toLowerCase();
    final HttpCredentials creds = httpAuth.credentials;
    if (schemeLower == 'bearer' &&
        creds.token != null &&
        creds.token!.isNotEmpty) {
      headers = <String, String>{'Authorization': 'Bearer ${creds.token}'};
    } else if (schemeLower == 'basic' &&
        creds.username != null &&
        creds.password != null) {
      final String encoded = base64Encode(
        utf8.encode('${creds.username}:${creds.password}'),
      );
      headers = <String, String>{'Authorization': 'Basic $encoded'};
    } else if (creds.token != null && creds.token!.isNotEmpty) {
      headers = <String, String>{
        'Authorization': '${httpAuth.scheme} ${creds.token}',
      };
    }

    final Map<String, String> extraHeaders = httpAuth.additionalHeaders;
    if (extraHeaders.isNotEmpty) {
      headers = <String, String>{...?headers, ...extraHeaders};
    }
  } else if (apiKey != null && apiKey.isNotEmpty && authScheme != null) {
    final String? location = authScheme.inLocation;
    final String? headerName = authScheme.name;
    if (location != null && location.toLowerCase() != 'header') {
      developer.log(
        'Only header-based API key authentication is supported. '
        'Configured location: $location',
        name: 'adk_dart.auth._auth_headers',
        level: 900,
      );
    } else if (headerName != null && headerName.isNotEmpty) {
      headers = <String, String>{headerName: apiKey};
    }
  }

  return headers;
}
