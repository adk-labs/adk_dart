/// Generic lazy session lifecycle container for MCP resources.
library;

import 'dart:async';

/// Exception raised when an MCP session transport terminates before or during
/// an operation.
class McpSessionConnectionException implements Exception {
  /// Creates an MCP session connection exception.
  McpSessionConnectionException(this.message, {this.cause});

  /// Human-readable error message.
  final String message;

  /// Optional underlying transport failure.
  final Object? cause;

  @override
  String toString() => 'McpSessionConnectionException: $message';
}

/// Lifecycle helper that lazily starts and closes session resources.
class SessionContext<T> {
  /// Creates a session lifecycle context.
  SessionContext({
    required Future<T> Function() startSession,
    Future<void> Function(T session)? closeSession,
    this.timeout = const Duration(seconds: 5),
    this.cancelDrainTimeout = const Duration(seconds: 5),
    this.messageHandler,
  }) : _startSession = startSession,
       _closeSession = closeSession;

  final Future<T> Function() _startSession;
  final Future<void> Function(T session)? _closeSession;

  /// Timeout applied when starting sessions.
  final Duration timeout;

  /// Maximum duration waited when draining an in-flight start after cancel.
  final Duration cancelDrainTimeout;

  /// Optional message/notification handler associated with this session context.
  final Object? messageHandler;

  Future<T>? _starting;
  Future<void>? _runnerTask;
  Completer<T>? _startCompleter;
  Future<void>? _activeTeardown;
  T? _session;
  bool _closed = false;
  final Completer<void> _transportFailureCompleter = Completer<void>();
  Object? _transportError;
  bool _transportFailed = false;

  /// Signals that the underlying session transport has crashed or exited.
  void failTransport(Object error, [StackTrace? stackTrace]) {
    if (_transportFailed) {
      return;
    }
    _transportFailed = true;
    _transportError = error;
    if (!_transportFailureCompleter.isCompleted) {
      _transportFailureCompleter.complete();
    }
  }

  /// Runs [operation] while racing against background transport termination.
  Future<R> runGuarded<R>(Future<R> Function() operation) async {
    if (_session == null && _starting == null) {
      throw McpSessionConnectionException(
        'MCP session task has not been started',
      );
    }
    if (_transportFailed || _closed) {
      throw McpSessionConnectionException(
        'MCP session task has already terminated: $_transportError',
        cause: _transportError,
      );
    }
    final Future<R> opFuture = operation();
    // Prevent unhandled async error if transport failure wins the race.
    opFuture.ignore();
    final Future<R> failureFuture = _transportFailureCompleter.future.then<R>(
      (_) => throw McpSessionConnectionException(
        'MCP session task terminated unexpectedly: $_transportError',
        cause: _transportError,
      ),
    );
    failureFuture.ignore();
    return Future.any<R>(<Future<R>>[opFuture, failureFuture]);
  }

  /// Current started session, if any.
  T? get session => _session;

  /// Whether this context has been closed or cancelled.
  bool get isClosed => _closed;

  /// Starts the session lazily and returns the shared instance.
  ///
  /// When [cancel] completes before startup finishes, the context is marked
  /// closed, in-flight startup/teardown is drained up to [cancelDrainTimeout]
  /// (or this instance's [cancelDrainTimeout]), and [StateError] is thrown.
  Future<T> start({
    Future<void>? cancel,
    Duration? cancelDrainTimeout,
  }) async {
    if (_closed) {
      throw StateError(
        'Failed to create MCP session: session already closed.',
      );
    }
    final T? existing = _session;
    if (existing != null) {
      return existing;
    }

    Future<T>? pending = _starting;
    if (pending == null) {
      final Completer<T> completer = Completer<T>();
      _startCompleter = completer;
      pending = completer.future;
      _starting = pending;
      // Observe background startup failures even when a caller abandons start().
      pending.ignore();

      late final Future<void> runner;
      runner = () async {
        try {
          // Defer across one microtask so an immediate close() before the
          // first tick skips invoking _startSession() and unblocks start().
          await Future<void>.microtask(() {});
          if (_closed) {
            if (!completer.isCompleted) {
              completer.completeError(
                StateError('Failed to create MCP session: task cancelled.'),
              );
            }
            return;
          }

          final Future<T> rawStart = _startSession();
          // Ensure a late completion after timeout/cancel still closes cleanly.
          final Future<void> leakGuard = rawStart.then(
            (T created) async {
              if (_closed && !identical(_session, created)) {
                await _closeLeakedSession(created);
              }
            },
            onError: (Object _, StackTrace _) {
              // Handled by rawStart awaiter or absorbed after cancel/close.
            },
          );
          _trackTeardown(leakGuard);

          final T created = await rawStart.timeout(timeout);
          if (_closed) {
            if (!completer.isCompleted) {
              completer.completeError(
                StateError(
                  'Failed to create MCP session: session already closed.',
                ),
              );
            }
            return;
          }
          _session = created;
          if (!completer.isCompleted) {
            completer.complete(created);
          }
        } catch (error, stackTrace) {
          if (!completer.isCompleted) {
            completer.completeError(error, stackTrace);
          }
        } finally {
          if (identical(_starting, pending)) {
            _starting = null;
          }
          if (identical(_startCompleter, completer)) {
            _startCompleter = null;
          }
          if (identical(_runnerTask, runner)) {
            _runnerTask = null;
          }
        }
      }();
      _runnerTask = runner;
    }

    final T result;
    if (cancel != null) {
      bool cancelled = false;
      try {
        result = await Future.any<T>(<Future<T>>[
          pending,
          cancel.then<T>((_) {
            cancelled = true;
            throw StateError('Failed to create MCP session: task cancelled.');
          }),
        ]);
      } catch (error) {
        if (cancelled) {
          _closed = true;
          _session = null;
          final Completer<T>? activeCompleter = _startCompleter;
          if (activeCompleter != null && !activeCompleter.isCompleted) {
            activeCompleter.completeError(error);
          }
          final Duration drain = cancelDrainTimeout ?? this.cancelDrainTimeout;
          final Stopwatch stopwatch = Stopwatch()..start();
          final Future<void>? runner = _runnerTask;
          if (runner != null) {
            try {
              await runner.timeout(drain);
            } catch (_) {
              // Bounded drain.
            }
          }
          final Duration remaining = drain - stopwatch.elapsed;
          final Future<void>? teardown = _activeTeardown;
          if (teardown != null && remaining > Duration.zero) {
            try {
              await teardown.timeout(remaining);
            } catch (_) {
              // Bounded drain.
            }
          }
          _session = null;
        }
        rethrow;
      }
    } else {
      result = await pending;
    }

    if (_closed) {
      throw StateError(
        'Failed to create MCP session: session already closed.',
      );
    }
    return result;
  }

  void _trackTeardown(Future<void> teardown) {
    late final Future<void> tracked;
    tracked = teardown.whenComplete(() {
      if (identical(_activeTeardown, tracked)) {
        _activeTeardown = null;
      }
    });
    _activeTeardown = tracked;
  }

  Future<void> _closeLeakedSession(T session) async {
    final Future<void> Function(T session)? closer = _closeSession;
    if (closer == null) {
      return;
    }
    try {
      await closer(session);
    } catch (_) {
      // Absorb teardown errors on abandoned sessions.
    }
  }

  /// Closes the started session and marks this context as closed.
  Future<void> close({Duration? timeout}) async {
    _closed = true;
    final Completer<T>? completer = _startCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(
        StateError('Failed to create MCP session: session already closed.'),
      );
    }
    final Future<void>? runner = _runnerTask;
    if (runner != null && _session == null) {
      // Unready startup cleanup: swallow errors from an abandoned start task.
      try {
        await (timeout != null ? runner.timeout(timeout) : runner);
      } on TimeoutException {
        // Best-effort bounded wait for unready startup.
      } catch (_) {
        // Absorb startup cancellation/errors when closing an unready session.
      }
    }
    final Future<void>? startupTeardown = _activeTeardown;
    if (startupTeardown != null) {
      try {
        await (timeout != null
            ? startupTeardown.timeout(timeout)
            : startupTeardown);
      } on TimeoutException {
        // Best-effort bounded wait for leaked-session teardown.
      } catch (_) {
        // Absorb teardown errors.
      }
    }
    final T? created = _session;
    _session = null;
    if (created != null && _closeSession != null) {
      final Future<void> closing = _closeSession(created);
      _trackTeardown(closing);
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
    final Future<void>? teardown = _activeTeardown;
    if (teardown != null) {
      try {
        await teardown.timeout(timeout ?? const Duration(seconds: 2));
      } catch (_) {
        // Bounded drain.
      }
    }
  }
}
