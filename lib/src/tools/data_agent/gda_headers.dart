/// Shared Gemini Data Analytics (GDA) HTTP header helpers.
library;

/// Regex pattern for a valid GCP project ID (with optional `domain:` prefix).
const String projectIdPattern =
    r'(?:[a-zA-Z0-9][a-zA-Z0-9-]*(?:\.[a-zA-Z0-9][a-zA-Z0-9-]*)+:)?'
    r'[a-zA-Z0-9][a-zA-Z0-9_.-]*';

final RegExp _projectIdRe = RegExp('^$projectIdPattern\$');

/// Throws [ArgumentError] if [projectId] is not a valid GCP project ID.
void validateProjectId(String projectId) {
  if (!_projectIdRe.hasMatch(projectId)) {
    throw ArgumentError(
      'Invalid project_id format. Expected alphanumeric characters, '
      "hyphens, underscores, or periods (with an optional 'domain:' "
      "prefix), got: '$projectId'",
    );
  }
}

/// API client identifier sent to Gemini Data Analytics endpoints.
const String gdaClientId = 'GOOGLE_ADK';

const String _gdaClientToolTokenPrefix = 'gda-tool/';
final RegExp _gdaClientToolNameRe = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// Returns the standard headers used for Gemini Data Analytics API requests
/// made on behalf of [toolName].
Map<String, String> gdaHeaders(String toolName) {
  if (!_gdaClientToolNameRe.hasMatch(toolName)) {
    throw ArgumentError.value(
      toolName,
      'toolName',
      'Invalid GDA client tool name: $toolName',
    );
  }
  return <String, String>{
    'Content-Type': 'application/json',
    // Lowercase so auth layers append cred-type/* without overwriting.
    'x-goog-api-client': '$gdaClientId $_gdaClientToolTokenPrefix$toolName',
  };
}
