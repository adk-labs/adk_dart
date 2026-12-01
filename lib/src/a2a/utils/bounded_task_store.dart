/// Bounded, TTL-expiring, creator-scoped A2A task store.
library;

import 'dart:collection';

import '../protocol.dart';

/// Default maximum number of tasks retained by [BoundedA2aTaskStore].
const int defaultA2aMaxTasks = 10000;

/// Default TTL after a task enters a terminal state before eviction.
const Duration defaultA2aTerminalTaskTtl = Duration(hours: 1);

const Set<A2aTaskState> _terminalTaskStates = <A2aTaskState>{
  A2aTaskState.completed,
  A2aTaskState.failed,
  A2aTaskState.canceled,
  A2aTaskState.rejected,
};

final Stopwatch _defaultMonotonicStopwatch = Stopwatch()..start();

double _defaultMonotonicClockSeconds() {
  return _defaultMonotonicStopwatch.elapsedMicroseconds /
      Duration.microsecondsPerSecond;
}

A2aCallContext _effectiveTaskStoreContext(A2aCallContext? context) {
  final A2aUser? user = context?.user;
  if (user != null && user.isAuthenticated) {
    return context!;
  }
  return A2aCallContext(user: A2aUser(userName: '', isAuthenticated: false));
}

bool _sameTaskOwner(A2aUser a, A2aUser b) {
  return a.isAuthenticated == b.isAuthenticated && a.userName == b.userName;
}

/// Abstract storage interface for A2A [A2aTask] records.
abstract class A2aTaskStore {
  /// Persists [task] on behalf of the caller in [context].
  Future<void> save(A2aTask task, {A2aCallContext? context});

  /// Retrieves a task by [taskId] for the caller in [context], or `null`.
  Future<A2aTask?> get(String taskId, {A2aCallContext? context});

  /// Lists tasks visible to the caller in [context].
  Future<List<A2aTask>> list({A2aCallContext? context});

  /// Deletes the task identified by [taskId] for the caller in [context].
  Future<void> delete(String taskId, {A2aCallContext? context});
}

/// Simple in-memory [A2aTaskStore] backed by a [Map].
class InMemoryA2aTaskStore implements A2aTaskStore {
  /// Creates an in-memory task store, optionally wrapping [tasks].
  InMemoryA2aTaskStore({Map<String, A2aTask>? tasks})
    : tasks = tasks ?? <String, A2aTask>{};

  /// Backing map of task ID to [A2aTask].
  final Map<String, A2aTask> tasks;

  @override
  Future<void> save(A2aTask task, {A2aCallContext? context}) async {
    tasks[task.id] = task;
  }

  @override
  Future<A2aTask?> get(String taskId, {A2aCallContext? context}) async {
    return tasks[taskId];
  }

  @override
  Future<List<A2aTask>> list({A2aCallContext? context}) async {
    return tasks.values.toList(growable: false);
  }

  @override
  Future<void> delete(String taskId, {A2aCallContext? context}) async {
    tasks.remove(taskId);
  }
}

/// Task store that serves each task only to the user who created it, drops
/// terminal tasks after `terminalTaskTtl`, and evicts the least recently saved
/// task when more than `maxTasks` are stored.
///
/// A missing or unauthenticated context is normalized to a shared anonymous
/// user (`isAuthenticated: false`, empty `userName`).
class BoundedA2aTaskStore implements A2aTaskStore {
  /// Creates a bounded, creator-scoped wrapper around `store`.
  BoundedA2aTaskStore(
    this._store, {
    int maxTasks = defaultMaxTasks,
    Duration terminalTaskTtl = defaultTerminalTaskTtl,
    double Function()? clock,
  }) : _maxTasks = maxTasks < 1 ? 1 : maxTasks,
       _terminalTaskTtlSeconds =
           terminalTaskTtl.inMicroseconds / Duration.microsecondsPerSecond,
       _clock = clock ?? _defaultMonotonicClockSeconds;

  /// Default maximum number of tasks retained before LRU eviction.
  static const int defaultMaxTasks = defaultA2aMaxTasks;

  /// Default TTL after a task reaches a terminal state.
  static const Duration defaultTerminalTaskTtl = defaultA2aTerminalTaskTtl;

  final A2aTaskStore _store;
  final int _maxTasks;
  final double _terminalTaskTtlSeconds;
  final double Function() _clock;
  final LinkedHashMap<String, A2aUser> _owners = LinkedHashMap<String, A2aUser>();
  final LinkedHashMap<String, double> _expiries =
      LinkedHashMap<String, double>();

  @override
  Future<void> save(A2aTask task, {A2aCallContext? context}) async {
    final A2aCallContext effective = _effectiveTaskStoreContext(context);
    final A2aUser caller = effective.user!;
    final A2aUser? existingOwner = _owners[task.id];
    if (existingOwner != null && !_sameTaskOwner(existingOwner, caller)) {
      return;
    }
    final A2aUser owner = existingOwner ?? caller;
    _owners.remove(task.id);
    _owners[task.id] = owner;

    _expiries.remove(task.id);
    if (_terminalTaskStates.contains(task.status.state)) {
      _expiries[task.id] = _clock() + _terminalTaskTtlSeconds;
    }

    await _store.save(task, context: effective);
    await _evict();
  }

  @override
  Future<A2aTask?> get(String taskId, {A2aCallContext? context}) async {
    final A2aCallContext effective = _effectiveTaskStoreContext(context);
    await _evict();
    if (!_isOwner(taskId, effective)) {
      return null;
    }
    return _store.get(taskId, context: effective);
  }

  @override
  Future<List<A2aTask>> list({A2aCallContext? context}) async {
    final A2aCallContext effective = _effectiveTaskStoreContext(context);
    await _evict();
    final List<A2aTask> all = await _store.list(context: effective);
    return all
        .where((A2aTask task) => _isOwner(task.id, effective))
        .toList(growable: false);
  }

  @override
  Future<void> delete(String taskId, {A2aCallContext? context}) async {
    final A2aCallContext effective = _effectiveTaskStoreContext(context);
    if (_isOwner(taskId, effective)) {
      await _drop(taskId);
    }
  }

  bool _isOwner(String taskId, A2aCallContext context) {
    final A2aUser? owner = _owners[taskId];
    final A2aUser? caller = context.user;
    if (owner == null || caller == null) {
      return false;
    }
    return _sameTaskOwner(owner, caller);
  }

  Future<void> _evict() async {
    final double now = _clock();
    while (_expiries.isNotEmpty) {
      final String firstKey = _expiries.keys.first;
      final double expiry = _expiries[firstKey]!;
      if (expiry > now) {
        break;
      }
      await _drop(firstKey);
    }
    while (_owners.length > _maxTasks) {
      await _drop(_owners.keys.first);
    }
  }

  Future<void> _drop(String taskId) async {
    final A2aUser? owner = _owners.remove(taskId);
    _expiries.remove(taskId);
    if (owner != null) {
      await _store.delete(taskId, context: A2aCallContext(user: owner));
    }
  }
}
