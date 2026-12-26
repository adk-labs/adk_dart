/// In-memory message model for A2A router flows.
library;

import '../platform/time.dart';

/// A routed message exchanged between two local agents.
class A2AMessage({
  /// Sender agent name.
  required final String fromAgent,

  /// Recipient agent name.
  required final String toAgent,

  /// Message text payload.
  required final String content,
  DateTime? timestamp,
}) {
  /// Creates an A2A message.
  this;

  /// Message creation timestamp in UTC.
  final DateTime timestamp = timestamp ?? getUtcNow();
}
