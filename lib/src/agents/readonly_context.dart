/// Read-only invocation context exposed to agents and tools.
library;

import 'dart:collection';

import '../auth/auth_credential.dart';
import '../events/internal_metadata.dart';
import '../sessions/session.dart';
import '../types/content.dart';
import 'abort_signal.dart';
import 'invocation_context.dart';
import 'run_config.dart';

final Expando<Map<String, Object?>> _invocationCustomMetadata =
    Expando<Map<String, Object?>>('invocationCustomMetadata');

/// Returns the mutable invocation-scoped custom metadata map for
/// [invocationContext].
Map<String, Object?> resolveInvocationCustomMetadata(
  InvocationContext invocationContext,
) {
  final Map<Object?, Object?> anchor = invocationContext.privateMetadata;
  final Map<String, Object?>? existing = _invocationCustomMetadata[anchor];
  if (existing != null) {
    return existing;
  }
  final Map<String, Object?> created =
      withoutInternalMetadata(invocationContext.runConfig?.customMetadata) ??
      <String, Object?>{};
  _invocationCustomMetadata[anchor] = created;
  return created;
}

/// Immutable view over [InvocationContext] data.
class ReadonlyContext {
  /// Creates a read-only view backed by [_invocationContext].
  ReadonlyContext(this._invocationContext);

  final InvocationContext _invocationContext;

  /// Underlying invocation context.
  InvocationContext get invocationContext => _invocationContext;

  /// Latest user-authored content for this turn.
  Content? get userContent => _invocationContext.userContent;

  /// Invocation identifier for this run.
  String get invocationId => _invocationContext.invocationId;

  /// Active agent name.
  String get agentName => _invocationContext.agent.name;

  /// Read-only session state snapshot.
  Map<String, Object?> get state {
    return UnmodifiableMapView<String, Object?>(
      _invocationContext.session.state,
    );
  }

  /// Current session object.
  Session get session => _invocationContext.session;

  /// Active end-user identifier.
  String get userId => _invocationContext.userId;

  /// Optional run configuration for this invocation.
  RunConfig? get runConfig => _invocationContext.runConfig;

  /// Returns the custom metadata dictionary as a read-only view.
  Map<String, Object?> get customMetadata {
    return UnmodifiableMapView<String, Object?>(
      resolveInvocationCustomMetadata(_invocationContext),
    );
  }

  /// Cooperative cancellation signal for this invocation.
  AdkAbortSignal? get abortSignal => _invocationContext.abortSignal;

  /// Whether this invocation has been requested to abort.
  bool get isAborted => _invocationContext.isAborted;

  /// Returns an invocation-scoped credential for [key], if available.
  AuthCredential? getCredential(String key) {
    return _invocationContext.credentialByKey[key];
  }
}
