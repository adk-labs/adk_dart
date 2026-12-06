/// Web/WASM stub for Google Cloud metadata and enterprise setting lookups.
library;

import 'system_environment/system_environment.dart';

const String _enterpriseSettingEnvVar = 'GOOGLE_ADK_ENTERPRISE_SETTING';
const String _googleCloudProjectEnvVar = 'GOOGLE_CLOUD_PROJECT';

/// Resets the cached GCP metadata project ID for testing.
void resetGcpMetadataCacheForTesting() {}

/// Returns `null` on Web/WASM where instance metadata servers are unreachable.
Future<String?> getProjectIdFromMetadata({
  Object? httpClient,
  Duration timeout = const Duration(milliseconds: 500),
}) async {
  return null;
}

/// Returns the enterprise setting flag parsed from environment variables, if set.
bool? getEnterpriseSetting({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  final String? raw = env[_enterpriseSettingEnvVar]?.trim().toLowerCase();
  if (raw == null || raw.isEmpty) {
    return null;
  }
  if (raw == '1' || raw == 'true' || raw == 'yes' || raw == 'on') {
    return true;
  }
  if (raw == '0' || raw == 'false' || raw == 'no' || raw == 'off') {
    return false;
  }
  return null;
}

/// Returns default GCP client configuration resolved from environment variables.
Future<Map<String, Object?>> getGcpClientDefaults({
  Map<String, Object?>? clientKwargs,
  Map<String, String>? environment,
  Object? httpClient,
}) async {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  final String? projectId = env[_googleCloudProjectEnvVar]?.trim();
  return <String, Object?>{
    'project_id': (projectId != null && projectId.isNotEmpty) ? projectId : null,
    'has_api_key':
        (env['GOOGLE_API_KEY']?.trim().isNotEmpty ?? false) ||
        (env['GEMINI_API_KEY']?.trim().isNotEmpty ?? false),
    'has_credentials': false,
    'enterprise': getEnterpriseSetting(
      clientKwargs: clientKwargs,
      environment: env,
    ),
  };
}
