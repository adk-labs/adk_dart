/// Path segment validation helpers for filesystem-backed evaluation stores.
library;

final RegExp _windowsDrivePattern = RegExp(r'^[A-Za-z]:');

/// Rejects [value] if it could alter a filesystem path.
void validatePathSegment(String value, String fieldName) {
  if (value.isEmpty) {
    throw ArgumentError('$fieldName must not be empty.');
  }
  if (value.contains('\x00')) {
    throw ArgumentError('$fieldName must not contain null bytes.');
  }
  if (value.contains('/') || value.contains(r'\')) {
    throw ArgumentError(
      "$fieldName '$value' must not contain path separators.",
    );
  }
  if (_windowsDrivePattern.hasMatch(value)) {
    throw ArgumentError("$fieldName '$value' must not be drive-qualified.");
  }
  if (value == '.' || value == '..') {
    throw ArgumentError(
      "$fieldName '$value' must not contain traversal segments.",
    );
  }
}
