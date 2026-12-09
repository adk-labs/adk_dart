/// Credentials for calling the Vertex AI Decisions API.
class VertexDecisionsCredentials {
  /// Creates Vertex AI Decisions credentials.
  const VertexDecisionsCredentials({
    required this.token,
    this.projectId,
    this.quotaProjectId,
    this.expiry,
  });

  /// OAuth bearer access token.
  final String token;

  /// Optional Google Cloud project ID associated with these credentials.
  final String? projectId;

  /// Optional quota project ID sent in `x-goog-user-project`.
  final String? quotaProjectId;

  /// Optional expiration timestamp of [token].
  final DateTime? expiry;

  /// Whether [token] is non-empty and not expired.
  bool get isValid =>
      token.isNotEmpty &&
      (expiry == null || DateTime.now().toUtc().isBefore(expiry!.toUtc()));
}

/// Callback that loads or refreshes [VertexDecisionsCredentials].
typedef VertexDecisionsCredentialsProvider =
    Future<VertexDecisionsCredentials> Function();
