import 'vertex_decisions_credentials.dart';

/// Loads Application Default Credentials on VM platforms (unsupported on Web).
Future<VertexDecisionsCredentials> loadDefaultVertexDecisionsCredentials({
  required List<String> scopes,
  Map<String, String>? environment,
}) {
  throw UnsupportedError(
    'Application Default Credentials are not available on Web. '
    'Pass explicit credentials or credentialsProvider to '
    'GeminiDecisionsClassifier.',
  );
}
