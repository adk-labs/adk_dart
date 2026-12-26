/// Error thrown when a session write loses an optimistic concurrency race.
library;

/// Exception indicating an optimistic concurrency conflict during session update.
class StaleSessionError([
  super.message = 'Session has been updated by another process.',
]) extends StateError implements Exception {
  /// Creates a stale-session error with optional [message].
  this;

  @override
  String toString() => 'StaleSessionError: $message';
}
