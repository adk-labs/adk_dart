/// Artifact URI parsing and conversion helpers.
library;

import '../errors/input_validation_error.dart';
import '../types/content.dart';

/// Parsed components of an `artifact://` URI.
class ParsedArtifactUri {
  /// Creates parsed artifact URI fields.
  const ParsedArtifactUri({
    required this.appName,
    required this.userId,
    required this.sessionId,
    required this.filename,
    required this.version,
  });

  /// Application scope in the artifact URI.
  final String appName;

  /// User scope in the artifact URI.
  final String userId;

  /// Optional session scope in the artifact URI.
  final String? sessionId;

  /// Artifact filename segment.
  final String filename;

  /// Artifact version number.
  final int version;
}

final RegExp _windowsDriveRe = RegExp(r'^[A-Za-z]:');

const Set<String> _reservedPathSegments = <String>{
  'apps',
  'users',
  'sessions',
  'artifacts',
  'versions',
};

const String _reservedSegmentsLookahead =
    r'(?!/(?:apps|artifacts|sessions|users|versions)/)';
const String _pathSegmentPattern = '(?:$_reservedSegmentsLookahead.)+?';

final RegExp _sessionScopedArtifactUriRe = RegExp(
  '^artifact://apps/($_pathSegmentPattern)/users/($_pathSegmentPattern)/sessions/($_pathSegmentPattern)/artifacts/(.+)/versions/(\\d+)\$',
);
final RegExp _userScopedArtifactUriRe = RegExp(
  '^artifact://apps/($_pathSegmentPattern)/users/($_pathSegmentPattern)/artifacts/(.+)/versions/(\\d+)\$',
);

/// Parses [uri] into a [ParsedArtifactUri] when it matches known formats.
ParsedArtifactUri? parseArtifactUri(String uri) {
  if (uri.isEmpty || !uri.startsWith('artifact://')) {
    return null;
  }

  final RegExpMatch? sessionMatch = _sessionScopedArtifactUriRe.firstMatch(uri);
  if (sessionMatch != null) {
    return ParsedArtifactUri(
      appName: sessionMatch.group(1)!,
      userId: sessionMatch.group(2)!,
      sessionId: sessionMatch.group(3)!,
      filename: sessionMatch.group(4)!,
      version: int.parse(sessionMatch.group(5)!),
    );
  }

  final RegExpMatch? userMatch = _userScopedArtifactUriRe.firstMatch(uri);
  if (userMatch != null) {
    return ParsedArtifactUri(
      appName: userMatch.group(1)!,
      userId: userMatch.group(2)!,
      sessionId: null,
      filename: userMatch.group(3)!,
      version: int.parse(userMatch.group(4)!),
    );
  }

  return null;
}

/// Builds an artifact URI from the provided scope and version fields.
String getArtifactUri(
  String appName,
  String userId,
  String filename,
  int version, {
  String? sessionId,
}) {
  if (sessionId != null && sessionId.isNotEmpty) {
    return 'artifact://apps/$appName/users/$userId/sessions/$sessionId/artifacts/$filename/versions/$version';
  }
  return 'artifact://apps/$appName/users/$userId/artifacts/$filename/versions/$version';
}

/// Whether [artifact] references an `artifact://` file URI.
bool isArtifactRef(Part artifact) {
  final FileData? fileData = artifact.fileData;
  return fileData != null && fileData.fileUri.startsWith('artifact://');
}

/// Returns the marker [Part] saved during a session rewind to mark an artifact
/// as absent.
Part newRewindTombstone() {
  return Part.fromInlineData(
    mimeType: 'application/octet-stream',
    data: const <int>[],
  );
}

/// Whether [artifact] is the tombstone part saved by session rewind.
bool isRewindTombstone(Part artifact) {
  final InlineData? inlineData = artifact.inlineData;
  return inlineData != null &&
      inlineData.mimeType == 'application/octet-stream' &&
      inlineData.data.isEmpty &&
      inlineData.displayName == null &&
      artifact.text == null &&
      artifact.functionCall == null &&
      artifact.functionResponse == null &&
      artifact.fileData == null &&
      artifact.executableCode == null &&
      artifact.codeExecutionResult == null;
}

/// Ensures artifact references cannot escape the caller's scope.
///
/// Throws [InputValidationError] when [parsedUri] points at a different app or
/// user, or when a session-scoped reference targets a different session than
/// [sessionId].
void validateArtifactReferenceScope({
  required String appName,
  required String userId,
  required String? sessionId,
  required ParsedArtifactUri parsedUri,
}) {
  if (parsedUri.appName != appName || parsedUri.userId != userId) {
    throw InputValidationError(
      'Artifact references must stay within the same app and user scope.',
    );
  }
  if (parsedUri.sessionId != null && parsedUri.sessionId != sessionId) {
    throw InputValidationError(
      'Session-scoped artifact references must stay within the same session'
      ' scope.',
    );
  }
}

/// Validates a [sessionId] used by flat storage artifact backends.
///
/// In addition to [validatePathSegment], rejects values whose first path
/// segment is `'user'`, which flat storage backends reserve for user-scoped
/// artifacts.
void validateSessionIdForFlatStorage(String sessionId) {
  validatePathSegment(sessionId, 'sessionId');
  if (sessionId.replaceAll('\\', '/').split('/').first == 'user') {
    throw InputValidationError(
      "sessionId must not be or start with the reserved value 'user'.",
    );
  }
}

/// Rejects values that could alter the constructed path.
///
/// Throws [InputValidationError] if [value] contains traversal segments, null
/// bytes, is empty, starts with a slash or backslash, is drive-qualified, or
/// contains slashes along with reserved path segments.
void validatePathSegment(String value, String fieldName) {
  if (value.trim().isEmpty) {
    throw InputValidationError('$fieldName must not be empty.');
  }
  if (value.contains('\x00')) {
    throw InputValidationError('$fieldName must not contain null bytes.');
  }
  if (value.startsWith('/') || value.startsWith('\\')) {
    throw InputValidationError(
      '$fieldName "$value" must not be an absolute path or start with a slash.',
    );
  }
  if (_windowsDriveRe.hasMatch(value)) {
    throw InputValidationError(
      '$fieldName "$value" must not be drive-qualified.',
    );
  }
  if (value == '.' ||
      value == '..' ||
      value.replaceAll('\\', '/').split('/').contains('..')) {
    throw InputValidationError(
      '$fieldName "$value" must not contain traversal segments.',
    );
  }
  if (value.contains('/') || value.contains('\\')) {
    final Set<String> segments = value
        .replaceAll('\\', '/')
        .split('/')
        .map((String s) => s.toLowerCase())
        .toSet();
    if (segments.intersection(_reservedPathSegments).isNotEmpty) {
      throw InputValidationError(
        '$fieldName "$value" must not contain reserved path segments.',
      );
    }
  }
}

/// The maximum number of `artifact://` references a single lookup may follow
/// before giving up.
///
/// Shared by every artifact service so that a self-referential or cyclic
/// reference chain fails with a clear error instead of exhausting the stack.
const int maxArtifactReferenceDepth = 5;

/// Validates an artifact reference URI before following it.
ParsedArtifactUri resolveArtifactReference({
  required String fileUri,
  required String appName,
  required String userId,
  required String? sessionId,
  required int remainingDepth,
}) {
  if (remainingDepth <= 0) {
    throw InputValidationError(
      'Exceeded maximum recursion depth resolving artifact reference: $fileUri',
    );
  }
  final ParsedArtifactUri? parsedUri = parseArtifactUri(fileUri);
  if (parsedUri == null) {
    throw InputValidationError('Invalid artifact reference URI: $fileUri');
  }
  validateArtifactReferenceScope(
    appName: appName,
    userId: userId,
    sessionId: sessionId,
    parsedUri: parsedUri,
  );
  return parsedUri;
}

