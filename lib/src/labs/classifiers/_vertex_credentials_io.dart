import 'package:googleapis_auth/auth_io.dart' as auth;

import 'vertex_decisions_credentials.dart';

/// Loads Application Default Credentials on VM platforms.
Future<VertexDecisionsCredentials> loadDefaultVertexDecisionsCredentials({
  required List<String> scopes,
  Map<String, String>? environment,
}) async {
  final auth.AutoRefreshingAuthClient client =
      await auth.clientViaApplicationDefaultCredentials(scopes: scopes);
  try {
    final auth.AccessCredentials creds = client.credentials;
    final String? quotaProject = environment?['GOOGLE_CLOUD_QUOTA_PROJECT'];
    return VertexDecisionsCredentials(
      token: creds.accessToken.data,
      expiry: creds.accessToken.expiry,
      quotaProjectId:
          (quotaProject != null && quotaProject.isNotEmpty)
          ? quotaProject
          : null,
    );
  } finally {
    client.close();
  }
}
