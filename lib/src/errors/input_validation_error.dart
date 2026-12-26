/// Error thrown when input validation fails.
library;

/// Exception indicating invalid user or API input.
class InputValidationError([
  /// Human-readable error message.
  final String message = 'Invalid input.',
]) implements Exception {
  /// Creates an input-validation error with optional [message].
  this;

  @override
  String toString() => 'InputValidationError: $message';
}
