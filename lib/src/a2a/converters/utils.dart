/// Shared conversion helpers for ADK-specific A2A metadata and context IDs.
library;

import '../protocol.dart';

/// The metadata key prefix reserved for ADK-specific fields.
const String adkMetadataKeyPrefix = 'adk_';

/// Error code set on ADK events when a remote A2A task fails.
const String a2aTaskFailedErrorCode = 'A2A_TASK_FAILED';

/// Error code set on ADK events for client-side A2A exchange failures
/// (card/auth resolution, HTTP/transport error, truncated stream, or
/// response-handling error).
const String a2aClientErrorCode = 'A2A_CLIENT_ERROR';

/// Fallback error message set on ADK events when a remote A2A task fails
/// without providing status message text.
const String a2aTaskFailedErrorMessage = 'Remote agent task failed';

/// Returns true when [status] represents a failed A2A task state.
bool isFailedStatus(A2aTaskStatus? status) {
  return status != null && status.state == A2aTaskState.failed;
}

/// The fixed prefix used in encoded ADK A2A context identifiers.
const String adkContextIdPrefix = 'ADK';

/// The delimiter used to join context identifier segments.
const String adkContextIdSeparator = '/';

/// The ADK-scoped metadata key for [key].
///
/// Throws an [ArgumentError] when [key] is empty after trimming.
String getAdkMetadataKey(String key) {
  if (key.trim().isEmpty) {
    throw ArgumentError('Metadata key cannot be empty or null.');
  }
  return '$adkMetadataKeyPrefix$key';
}

/// The encoded A2A context identifier for [appName], [userId], and [sessionId].
///
/// Throws an [ArgumentError] when any identifier is empty after trimming.
String toA2aContextId(String appName, String userId, String sessionId) {
  if (appName.trim().isEmpty ||
      userId.trim().isEmpty ||
      sessionId.trim().isEmpty) {
    throw ArgumentError(
      'All parameters (appName, userId, sessionId) must be non-empty.',
    );
  }
  return <String>[
    adkContextIdPrefix,
    Uri.encodeComponent(appName),
    Uri.encodeComponent(userId),
    Uri.encodeComponent(sessionId),
  ].join(adkContextIdSeparator);
}

/// The parsed `(appName, userId, sessionId)` tuple from [contextId].
///
/// Returns `(null, null, null)` when [contextId] is null, empty, or malformed.
(String?, String?, String?) fromA2aContextId(String? contextId) {
  if (contextId == null || contextId.trim().isEmpty) {
    return (null, null, null);
  }

  final List<String> parts = contextId.split(adkContextIdSeparator);
  if (parts.length != 4) {
    return (null, null, null);
  }

  final String prefix = parts[0];
  if (prefix != adkContextIdPrefix ||
      parts[1].isEmpty ||
      parts[2].isEmpty ||
      parts[3].isEmpty) {
    return (null, null, null);
  }

  final String appName;
  final String userId;
  final String sessionId;
  try {
    appName = Uri.decodeComponent(parts[1]);
    userId = Uri.decodeComponent(parts[2]);
    sessionId = Uri.decodeComponent(parts[3]);
  } on ArgumentError {
    return (null, null, null);
  }

  if (appName.isEmpty || userId.isEmpty || sessionId.isEmpty) {
    return (null, null, null);
  }

  return (appName, userId, sessionId);
}
