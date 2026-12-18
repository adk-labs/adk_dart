/// Base contracts and utilities for agent implementations.
library;

import 'dart:async';
import 'dart:developer' as developer;

import '../events/event.dart';
import '../events/event_actions.dart';
import '../types/content.dart';
import 'abort_signal.dart';
import 'agent_state.dart';
import 'callback_context.dart';
import 'context.dart';
import 'invocation_context.dart';

/// Callback signature for agent lifecycle hooks.
typedef AgentLifecycleCallback =
    FutureOr<Content?> Function(CallbackContext callbackContext);

/// Base class for all agent implementations.
abstract class BaseAgent {
  /// Creates a base agent with optional lifecycle callbacks and sub-agents.
  BaseAgent({
    required this.name,
    this.description = '',
    List<BaseAgent>? subAgents,
    this.beforeAgentCallback,
    this.afterAgentCallback,
  }) : subAgents = subAgents ?? <BaseAgent>[] {
    _validateName(name);
    _setParentAgentForSubAgents();
    _validateSubAgentUniqueNames();
  }

  /// Agent name.
  String name;

  /// Human-readable description.
  String description;

  /// Parent agent in the hierarchy, if any.
  BaseAgent? parentAgent;

  /// Child agents that this agent may delegate to.
  List<BaseAgent> subAgents;

  /// Callback(s) invoked before agent execution.
  ///
  /// Returning `Content` skips the agent run; setting actions on the callback
  /// context without returning `Content` emits an action-only event and still
  /// runs the agent.
  Object? beforeAgentCallback;

  /// Callback(s) invoked after agent execution.
  Object? afterAgentCallback;

  /// Fields accepted by the default clone update validator.
  static const Set<String> baseCloneUpdateFields = <String>{
    'name',
    'description',
    'parentAgent',
    'subAgents',
    'beforeAgentCallback',
    'afterAgentCallback',
  };

  /// Loads this agent's serialized state from [context], if present.
  BaseAgentState? loadAgentState(InvocationContext context) {
    final String key = context.agentStateKey(name);
    final Map<String, Object?>? raw =
        context.agentStates[key] ?? context.agentStates[name];
    if (raw == null) {
      return null;
    }
    return BaseAgentState(data: Map<String, Object?>.from(raw));
  }

  /// Creates an event containing this agent's latest serialized state.
  Event createAgentStateEvent(InvocationContext context) {
    final EventActions actions = EventActions();
    final String key = context.agentStateKey(name);
    final Map<String, Object?>? state =
        context.agentStates[key] ?? context.agentStates[name];
    if (state != null) {
      actions.agentState = Map<String, Object?>.from(state);
    }
    if (context.endOfAgents[key] == true ||
        (key != name &&
            !context.endOfAgents.containsKey(key) &&
            context.endOfAgents[name] == true)) {
      actions.endOfAgent = true;
    }

    return Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      isolationScope: context.isolationScope,
      actions: actions,
    );
  }

  /// Runs the agent asynchronously with lifecycle callbacks.
  Stream<Event> runAsync(InvocationContext parentContext) async* {
    final InvocationContext context = createInvocationContext(parentContext);
    if (context.isAborted) {
      return;
    }

    // Wrap the full agent lifecycle (before/impl/after callbacks) so that any
    // unhandled error is surfaced to on_agent_error_callback before being
    // re-raised. Notification-only; the original error always propagates.
    bool beforeCallbackCompleted = false;
    bool afterCallbackCalled = false;
    try {
      final Event? before = await handleBeforeAgentCallback(context);
      beforeCallbackCompleted = true;
      if (context.isAborted) {
        return;
      }
      if (before != null) {
        _stampIsolationScope(context, before);
        yield before;
      }

      if (context.endInvocation) {
        return;
      }

      await for (final Event event in runAsyncImpl(context)) {
        if (context.isAborted) {
          return;
        }
        _stampIsolationScope(context, event);
        yield event;
      }

      if (context.endInvocation || context.isAborted) {
        return;
      }

      afterCallbackCalled = true;
      final Event? after = await _handleAfterAgentCallback(context);
      if (context.isAborted) {
        return;
      }
      if (after != null) {
        _stampIsolationScope(context, after);
        yield after;
      }
    } on AdkAbortException {
      if (beforeCallbackCompleted &&
          !afterCallbackCalled &&
          !context.endInvocation) {
        try {
          await _handleAfterAgentCallback(context);
        } on AdkAbortException {
          rethrow;
        } catch (error, stackTrace) {
          developer.log(
            'after_agent_callback raised on cancellation; suppressing so '
            'original cancellation propagates.',
            name: 'adk_dart.agents',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      rethrow;
    } catch (error) {
      await _handleAgentErrorCallback(context, error);
      rethrow;
    }
  }

  /// Runs the agent in live mode with lifecycle callbacks.
  Stream<Event> runLive(InvocationContext parentContext) async* {
    final InvocationContext context = createInvocationContext(parentContext);
    if (context.isAborted) {
      return;
    }

    // Wrap the full agent lifecycle so that any unhandled error is surfaced to
    // on_agent_error_callback before being re-raised. Notification-only.
    bool beforeCallbackCompleted = false;
    bool afterCallbackCalled = false;
    try {
      final Event? before = await handleBeforeAgentCallback(context);
      beforeCallbackCompleted = true;
      if (context.isAborted) {
        return;
      }
      if (before != null) {
        _stampIsolationScope(context, before);
        yield before;
      }

      if (context.endInvocation) {
        return;
      }

      await for (final Event event in runLiveImpl(context)) {
        parentContext.liveSessionResumptionHandle =
            context.liveSessionResumptionHandle;
        if (context.isAborted) {
          return;
        }
        _stampIsolationScope(context, event);
        yield event;
      }
      parentContext.liveSessionResumptionHandle =
          context.liveSessionResumptionHandle;

      if (context.endInvocation || context.isAborted) {
        return;
      }
      afterCallbackCalled = true;
      final Event? after = await _handleAfterAgentCallback(context);
      if (context.isAborted) {
        return;
      }
      if (after != null) {
        _stampIsolationScope(context, after);
        yield after;
      }
    } on AdkAbortException {
      if (beforeCallbackCompleted &&
          !afterCallbackCalled &&
          !context.endInvocation) {
        try {
          await _handleAfterAgentCallback(context);
        } on AdkAbortException {
          rethrow;
        } catch (error, stackTrace) {
          developer.log(
            'after_agent_callback raised on cancellation; suppressing so '
            'original cancellation propagates.',
            name: 'adk_dart.agents',
            error: error,
            stackTrace: stackTrace,
          );
        }
      }
      rethrow;
    } catch (error) {
      await _handleAgentErrorCallback(context, error);
      rethrow;
    }
  }

  void _stampIsolationScope(InvocationContext context, Event event) {
    event.isolationScope ??= context.isolationScope;
  }

  /// Runs the agent's async implementation.
  Stream<Event> runAsyncImpl(InvocationContext context);

  /// Runs the agent's live implementation.
  ///
  /// The default behavior delegates to [runAsyncImpl].
  Stream<Event> runLiveImpl(InvocationContext context) async* {
    // Default live behavior falls back to non-live execution.
    await for (final Event event in runAsyncImpl(context)) {
      yield event;
    }
  }

  /// Returns a clone of this agent with optional [update] overrides.
  BaseAgent clone({Map<String, Object?>? update}) {
    throw UnsupportedError('clone() is not implemented for `$runtimeType`.');
  }

  @override
  String toString() {
    // Exclude parentAgent: following it would print every ancestor's whole
    // agent tree and cause infinite recursion.
    return '$runtimeType(name: $name, description: $description, '
        'subAgents: $subAgents)';
  }

  /// The top-most ancestor in this agent hierarchy.
  BaseAgent get rootAgent {
    BaseAgent current = this;
    while (current.parentAgent != null) {
      current = current.parentAgent!;
    }
    return current;
  }

  /// Finds an agent named [targetName] in this subtree.
  BaseAgent? findAgent(String targetName) {
    if (name == targetName) {
      return this;
    }
    return findSubAgent(targetName);
  }

  /// Finds a descendant agent named [targetName].
  BaseAgent? findSubAgent(String targetName) {
    for (final BaseAgent subAgent in subAgents) {
      final BaseAgent? found = subAgent.findAgent(targetName);
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  /// Creates a child invocation context for this agent.
  InvocationContext createInvocationContext(InvocationContext parentContext) {
    return parentContext.copyWith(agent: this);
  }

  static const Map<String, String> _baseCloneFieldAliases = <String, String>{
    'parent_agent': 'parentAgent',
    'sub_agents': 'subAgents',
    'before_agent_callback': 'beforeAgentCallback',
    'after_agent_callback': 'afterAgentCallback',
  };

  /// Normalizes clone [update] maps into mutable JSON-like maps.
  Map<String, Object?> normalizeCloneUpdate(Map<String, Object?>? update) {
    if (update == null) {
      return <String, Object?>{};
    }
    return <String, Object?>{
      for (final MapEntry<String, Object?> entry in update.entries)
        (_baseCloneFieldAliases[entry.key] ?? entry.key): entry.value,
    };
  }

  /// Validates clone-update [update] keys against [allowedFields].
  void validateCloneUpdateFields({
    required Map<String, Object?> update,
    required Set<String> allowedFields,
  }) {
    if (update.containsKey('parentAgent')) {
      throw ArgumentError(
        'Cannot update `parentAgent` field in clone. Parent agent is set only '
        'when the parent agent is instantiated with the sub-agents.',
      );
    }

    final Set<String> invalidFields = update.keys
        .where((String field) => !allowedFields.contains(field))
        .toSet();
    if (invalidFields.isNotEmpty) {
      throw ArgumentError(
        'Cannot update nonexistent fields in $runtimeType: $invalidFields',
      );
    }
  }

  /// Reads typed field overrides for clone operations.
  T cloneFieldValue<T>({
    required Map<String, Object?> update,
    required String fieldName,
    required T currentValue,
  }) {
    if (!update.containsKey(fieldName)) {
      return currentValue;
    }
    return update[fieldName] as T;
  }

  /// Reads object field overrides while preserving list copy semantics.
  Object? cloneObjectFieldValue({
    required Map<String, Object?> update,
    required String fieldName,
    required Object? currentValue,
  }) {
    if (update.containsKey(fieldName)) {
      return update[fieldName];
    }
    if (currentValue is List) {
      return List<Object?>.from(currentValue);
    }
    return currentValue;
  }

  /// Reads list field overrides for clone operations.
  List<T> cloneListFieldValue<T>({
    required Map<String, Object?> update,
    required String fieldName,
    required List<T> currentValue,
  }) {
    if (!update.containsKey(fieldName)) {
      return List<T>.from(currentValue);
    }

    final Object? updatedValue = update[fieldName];
    if (updatedValue is! List<T>) {
      throw ArgumentError.value(
        updatedValue,
        fieldName,
        'Expected `List<$T>` for `$fieldName`.',
      );
    }
    return updatedValue;
  }

  /// Resolves cloned sub-agent lists from [update] or existing sub-agents.
  List<BaseAgent> cloneSubAgentsField(Map<String, Object?> update) {
    if (update.containsKey('subAgents')) {
      final Object? updatedValue = update['subAgents'];
      if (updatedValue is! List<BaseAgent>) {
        throw ArgumentError.value(
          updatedValue,
          'subAgents',
          'Expected `List<BaseAgent>` for `subAgents`.',
        );
      }
      return updatedValue;
    }

    return subAgents
        .map((BaseAgent subAgent) => subAgent.clone())
        .toList(growable: true);
  }

  /// Re-links parent pointers for [clonedAgent] and its sub-agents.
  void relinkClonedSubAgents(BaseAgent clonedAgent) {
    for (final BaseAgent subAgent in clonedAgent.subAgents) {
      subAgent.parentAgent = clonedAgent;
    }
    clonedAgent.parentAgent = null;
  }

  /// Canonical before-agent callbacks.
  List<AgentLifecycleCallback> get canonicalBeforeAgentCallbacks {
    return _coerceAgentCallbacks(beforeAgentCallback);
  }

  /// Canonical after-agent callbacks.
  List<AgentLifecycleCallback> get canonicalAfterAgentCallbacks {
    return _coerceAgentCallbacks(afterAgentCallback);
  }

  /// Runs before-agent callbacks and returns any short-circuit or delta event.
  Future<Event?> handleBeforeAgentCallback(InvocationContext context) async {
    final CallbackContext callbackContext = Context(context);

    Content? callbackContent = await context.pluginManager
        .runBeforeAgentCallback(agent: this, callbackContext: callbackContext);

    if (callbackContent == null) {
      for (final AgentLifecycleCallback callback
          in canonicalBeforeAgentCallbacks) {
        final Content? value = await runWithCallbackScope<Content?>(
          CallbackInfo(
            type: CallbackType.beforeAgent,
            name: resolveCallbackName(callback),
          ),
          () => callback(callbackContext),
          callbackContext: callbackContext,
        );
        if (value != null) {
          callbackContent = value;
          break;
        }
      }
    }

    if (callbackContent != null) {
      context.endInvocation = true;
      return Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        content: callbackContent,
        actions: callbackContext.actions,
      );
    }

    final EventActions actions = callbackContext.actions;
    if (actions.isNotEmpty) {
      return Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        actions: actions,
      );
    }

    return null;
  }

  Future<Event?> _handleAfterAgentCallback(InvocationContext context) async {
    final CallbackContext callbackContext = Context(context);

    Content? callbackContent = await context.pluginManager
        .runAfterAgentCallback(agent: this, callbackContext: callbackContext);

    if (callbackContent == null) {
      for (final AgentLifecycleCallback callback
          in canonicalAfterAgentCallbacks) {
        final Content? value = await runWithCallbackScope<Content?>(
          CallbackInfo(
            type: CallbackType.afterAgent,
            name: resolveCallbackName(callback),
          ),
          () => callback(callbackContext),
          callbackContext: callbackContext,
        );
        if (value != null) {
          callbackContent = value;
          break;
        }
      }
    }

    if (callbackContent != null) {
      return Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        content: callbackContent,
        actions: callbackContext.actions,
      );
    }

    final EventActions actions = callbackContext.actions;
    if (actions.isNotEmpty) {
      return Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        actions: actions,
      );
    }

    return null;
  }

  /// Runs the on_agent_error_callback for all plugins.
  ///
  /// This is notification-only and best-effort: the triggering [error] is
  /// always re-raised by the caller, and any exception from the callback itself
  /// is suppressed so it can never mask the original error.
  Future<void> _handleAgentErrorCallback(
    InvocationContext context,
    Object error,
  ) async {
    final CallbackContext callbackContext = Context(context);
    try {
      await context.pluginManager.runOnAgentErrorCallback(
        agent: this,
        callbackContext: callbackContext,
        error: error,
      );
    } catch (_) {
      // Suppress so the original agent error propagates.
    }
  }

  List<AgentLifecycleCallback> _coerceAgentCallbacks(Object? callback) {
    if (callback == null) {
      return const <AgentLifecycleCallback>[];
    }
    if (callback is AgentLifecycleCallback) {
      return <AgentLifecycleCallback>[callback];
    }
    if (callback is List<AgentLifecycleCallback>) {
      return callback;
    }
    if (callback is List) {
      final List<AgentLifecycleCallback> callbacks = <AgentLifecycleCallback>[];
      for (final Object? entry in callback) {
        if (entry is! AgentLifecycleCallback) {
          throw ArgumentError(
            'Invalid callback entry type `${entry.runtimeType}` for '
            'agent `$name`.',
          );
        }
        callbacks.add(entry);
      }
      return callbacks;
    }
    throw ArgumentError(
      'Invalid callback type `${callback.runtimeType}` for agent `$name`.',
    );
  }

  void _validateName(String value) {
    final RegExp identifier = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');
    if (!identifier.hasMatch(value)) {
      throw ArgumentError(
        'Invalid agent name `$value`. Agent name must be a valid identifier.',
      );
    }
    if (value == 'user') {
      throw ArgumentError(
        'Agent name cannot be `user`. `user` is reserved for end-user input.',
      );
    }
  }

  void _setParentAgentForSubAgents() {
    for (final BaseAgent subAgent in subAgents) {
      if (subAgent.parentAgent != null) {
        throw ArgumentError(
          'Agent `${subAgent.name}` already has a parent `${subAgent.parentAgent!.name}`.',
        );
      }
      subAgent.parentAgent = this;
    }
  }

  void _validateSubAgentUniqueNames() {
    final Set<String> seenNames = <String>{};
    final Set<String> duplicates = <String>{};
    int selfNameInSubtreeCount = 0;
    for (final BaseAgent subAgent in subAgents) {
      final Set<String> branchNames = _subtreeNames(
        subAgent,
        Set<BaseAgent>.identity(),
      );
      if (branchNames.contains(name)) {
        selfNameInSubtreeCount += 1;
      }
      duplicates.addAll(seenNames.intersection(branchNames));
      seenNames.addAll(branchNames);
    }
    _warnDuplicateAgentNames(duplicates);
    if (selfNameInSubtreeCount == 1) {
      _warnDuplicateAgentNames(<String>{name});
    }
  }

  Set<String> _subtreeNames(BaseAgent? agent, Set<BaseAgent> visited) {
    if (agent == null || !visited.add(agent)) {
      return <String>{};
    }
    final Set<String> names = <String>{agent.name};
    for (final BaseAgent child in agent.subAgents) {
      names.addAll(_subtreeNames(child, visited));
    }
    return names;
  }

  void _warnDuplicateAgentNames(Set<String> duplicates) {
    if (duplicates.isEmpty) {
      return;
    }
    final List<String> sorted = duplicates.toList(growable: false)..sort();
    final String duplicateNamesStr = sorted
        .map((String item) => '`$item`')
        .join(', ');
    developer.log(
      'Found duplicate agent names: $duplicateNamesStr. '
      'All agents in the tree must have unique names. '
      'find_agent() returns the first match in a depth-first walk.',
      name: 'adk_dart.agents',
    );
  }
}
