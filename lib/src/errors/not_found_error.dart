/// Error thrown when a requested resource cannot be found.
library;

/// Exception indicating missing resources.
class NotFoundError([
  /// Human-readable error message.
  final String message = 'The requested resource was not found.',
]) implements Exception {
  /// Creates a not-found error with optional [message].
  this;

  @override
  String toString() => 'NotFoundError: $message';
}
