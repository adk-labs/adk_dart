/// Generic lazy session lifecycle container for MCP resources.
library;

import 'dart:async';

/// Lifecycle helper that lazily starts and closes session resources.
class SessionContext<T> {
  /// Creates a session lifecycle context.
  SessionContext({
    required Future<T> Function() startSession,
    Future<void> Function(T session)? closeSession,
    this.timeout = const Duration(seconds: 5),
    this.messageHandler,
  }) : _startSession = startSession,
       _closeSession = closeSession;

  final Future<T> Function() _startSession;
  final Future<void> Function(T session)? _closeSession;

  /// Timeout applied when starting sessions.
  final Duration timeout;

  /// Optional message/notification handler associated with this session context.
  final Object? messageHandler;

  Future<T>? _starting;
  T? _session;
  bool _closed = false;

  /// Current started session, if any.
  T? get session => _session;

  /// Starts the session lazily and returns the shared instance.
  Future<T> start() async {
    if (_session != null) {
      return _session as T;
    }
    if (_closed) {
      throw StateError('SessionContext is already closed.');
    }
    if (_starting != null) {
      return _starting as Future<T>;
    }

    final Completer<T> completer = Completer<T>();
    _starting = completer.future;
    // Observe background startup failures even when a caller abandons start().
    _starting!.ignore();

    () async {
      try {
        final T created = await _startSession().timeout(timeout);
        _session = created;
        completer.complete(created);
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        _starting = null;
      }
    }();

    return completer.future;
  }

  /// Closes the started session and marks this context as closed.
  Future<void> close({Duration? timeout}) async {
    _closed = true;
    final Future<T>? pendingStart = _starting;
    if (pendingStart != null && _session == null) {
      // Unready startup cleanup: swallow errors from an abandoned start task.
      try {
        await (timeout != null ? pendingStart.timeout(timeout) : pendingStart);
      } on TimeoutException {
        // Best-effort bounded wait for unready startup.
      } catch (_) {
        // Absorb startup cancellation/errors when closing an unready session.
      }
    }
    final T? created = _session;
    try {
      if (created != null && _closeSession != null) {
        final Future<void> closing = _closeSession(created);
        try {
          await (timeout != null ? closing.timeout(timeout) : closing);
        } on TimeoutException {
          // Bounded drain so a stalled close callback does not hang close().
          const Duration drainTimeout = Duration(seconds: 2);
          try {
            await closing.timeout(drainTimeout);
          } on TimeoutException {
            // Let background teardown finish on its own.
          }
        }
      }
    } finally {
      _session = null;
    }
  }
}
