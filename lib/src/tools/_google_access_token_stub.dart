/// Web/WASM stub for default Google Cloud access-token resolution.
library;

import '../utils/system_environment/system_environment.dart';

/// Resolves a default Google OAuth2 access token from environment variables on Web/WASM.
Future<String> resolveDefaultGoogleAccessToken({
  List<String> scopes = const <String>[
    'https://www.googleapis.com/auth/cloud-platform',
  ],
}) async {
  final Map<String, String> env = readSystemEnvironment();
  for (final String key in const <String>[
    'GOOGLE_OAUTH_ACCESS_TOKEN',
    'GOOGLE_ACCESS_TOKEN',
    'CLOUDSDK_AUTH_ACCESS_TOKEN',
  ]) {
    final String? value = env[key]?.trim();
    if (value != null && value.isNotEmpty) {
      return value;
    }
  }
  throw StateError(
    'Unable to resolve a Google Cloud access token on Web/WASM. '
    'Pass an explicit accessToken or configure token exchange.',
  );
}
