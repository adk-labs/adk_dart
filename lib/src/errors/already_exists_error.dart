/// Error thrown when attempting to create an already existing resource.
library;

/// Exception indicating that a resource already exists.
class AlreadyExistsError([
  /// Human-readable error message.
  final String message = 'The resource already exists.',
]) implements Exception {
  /// Creates an already-exists error with optional [message].
  this;

  @override
  String toString() => 'AlreadyExistsError: $message';
}
