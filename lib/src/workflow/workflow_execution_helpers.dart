part of 'workflow.dart';

String _workflowRootPath(Workflow workflow, [InvocationContext? context]) {
  if (context != null && context.branch != null && context.branch!.isNotEmpty) {
    return context.branch!;
  }
  final String workflowName = workflow.name.isEmpty
      ? 'workflow'
      : workflow.name;
  return '$workflowName@1';
}

String _workflowRootPathFromInvocationContext(InvocationContext context) {
  if (context.branch != null && context.branch!.isNotEmpty) {
    return context.branch!;
  }
  final String workflowName = context.agent.name.isEmpty
      ? 'workflow'
      : context.agent.name;
  return '$workflowName@1';
}

bool _isPreviouslyCompletedOutput(
  WorkflowResult? previousResult,
  String key, {
  required Iterable<Event> historyEvents,
  required String workflowPath,
}) {
  if (previousResult == null || !previousResult.outputs.containsKey(key)) {
    return false;
  }
  final NodeState? previousState = previousResult.nodeStates[key];
  if (previousState == null || !_isCompletedNodeState(previousState)) {
    return false;
  }
  final String nodePath = key.contains('@') ? key : '$key@1';
  final String fullNodePath = workflowPath.isEmpty
      ? nodePath
      : '$workflowPath/$nodePath';
  return historyEvents.any((Event event) {
    if (event.nodeInfo.path != fullNodePath) {
      return false;
    }
    return (event.hasOutput || event.content != null) &&
        event.getFunctionCalls().isEmpty &&
        event.getFunctionResponses().isEmpty &&
        event.longRunningToolIds?.isNotEmpty != true;
  });
}

Event _rewriteNestedWorkflowEvent(
  Event event, {
  required Workflow nestedWorkflow,
  required String ownerPath,
}) {
  final String nestedRootPath = _workflowRootPath(nestedWorkflow);
  return event.copyWith(
    nodeInfo: _rewriteNestedWorkflowNodeInfo(
      event.nodeInfo,
      nestedRootPath: nestedRootPath,
      ownerPath: ownerPath,
    ),
  );
}

NodeInfo _rewriteNestedWorkflowNodeInfo(
  NodeInfo nodeInfo, {
  required String nestedRootPath,
  required String ownerPath,
}) {
  return nodeInfo.copyWith(
    path: _rewriteNestedWorkflowPath(
      nodeInfo.path,
      nestedRootPath: nestedRootPath,
      ownerPath: ownerPath,
    ),
    outputFor: nodeInfo.outputFor
        ?.map(
          (String path) => _rewriteNestedWorkflowPath(
            path,
            nestedRootPath: nestedRootPath,
            ownerPath: ownerPath,
          ),
        )
        .toList(growable: false),
  );
}

String _rewriteNestedWorkflowPath(
  String path, {
  required String nestedRootPath,
  required String ownerPath,
}) {
  if (path == nestedRootPath) {
    return ownerPath;
  }
  if (path.startsWith('$nestedRootPath/')) {
    return '$ownerPath/${path.substring(nestedRootPath.length + 1)}';
  }
  return path;
}

void _validateStaticGraphEdges(Iterable<BaseNode> nodes, Iterable<Edge> edges) {
  final Map<String, int> nameCounts = <String, int>{};
  for (final BaseNode node in nodes) {
    nameCounts[node.name] = (nameCounts[node.name] ?? 0) + 1;
  }
  final List<String> duplicateNames = nameCounts.entries
      .where((MapEntry<String, int> entry) => entry.value > 1)
      .map((MapEntry<String, int> entry) => entry.key)
      .toList(growable: false)
    ..sort();
  if (duplicateNames.isNotEmpty) {
    throw GraphValidationError(
      'Graph validation failed. Duplicate node names found: $duplicateNames.',
    );
  }

  final Map<String, BaseNode> byName = <String, BaseNode>{
    for (final BaseNode node in nodes) node.name: node,
  };
  _validateStartEdges(edges);
  _validateNoIncomingToStart(edges);
  _validateNoDuplicateEdges(edges);
  _validateDefaultRoutes(edges);
  _detectUnconditionalCycles(nodes, edges);
  for (final Edge edge in edges) {
    _validateChatModeEdge(edge, byName);
  }
  for (final BaseNode node in nodes) {
    final List<Edge> outgoing = edges
        .where((Edge edge) => edge.fromNode == node.name)
        .toList(growable: false);
    node.validateOutgoingEdges(outgoing);
  }
}

void _validateStartEdges(Iterable<Edge> edges) {
  for (final Edge edge in edges) {
    if (edge.fromNode == START && edge.route != null) {
      throw GraphValidationError(
        'Graph validation failed. Edges from START must not have routes '
        '(edge to ${edge.toNode} has route ${edge.route}).',
      );
    }
  }
}

void _validateNoIncomingToStart(Iterable<Edge> edges) {
  for (final Edge edge in edges) {
    if (edge.toNode == START) {
      throw GraphValidationError(
        'Graph validation failed. START node must not have incoming edges.',
      );
    }
  }
}

void _validateNoDuplicateEdges(Iterable<Edge> edges) {
  final Map<(String, String), Set<Object?>> seenRoutes =
      <(String, String), Set<Object?>>{};
  for (final Edge edge in edges) {
    final (String, String) key = (edge.fromNode, edge.toNode);
    final Set<Object?> newRoutes = _routeSet(edge.route);
    final Set<Object?>? existingRoutes = seenRoutes[key];
    if (existingRoutes != null) {
      final bool hasOverlap =
          existingRoutes.contains(null) ||
          newRoutes.contains(null) ||
          existingRoutes.any(newRoutes.contains);
      if (hasOverlap) {
        throw GraphValidationError(
          'Graph validation failed. Duplicate edge found: '
          'from=${edge.fromNode}, to=${edge.toNode}',
        );
      }
      existingRoutes.addAll(newRoutes);
    } else {
      seenRoutes[key] = Set<Object?>.from(newRoutes);
    }
  }
}

void _validateDefaultRoutes(Iterable<Edge> edges) {
  for (final Edge edge in edges) {
    if (edge.route is Iterable &&
        (edge.route as Iterable).contains(DEFAULT_ROUTE)) {
      throw GraphValidationError(
        'Graph validation failed. DEFAULT_ROUTE cannot be combined with '
        'other routes in a list (edge from=${edge.fromNode}, to=${edge.toNode}). '
        'Use a separate edge for DEFAULT_ROUTE.',
      );
    }
  }
}

void _detectUnconditionalCycles(
  Iterable<BaseNode> nodes,
  Iterable<Edge> edges,
) {
  final Set<String> nodeNames = <String>{
    START,
    for (final BaseNode node in nodes) node.name,
    for (final Edge edge in edges) ...<String>[edge.fromNode, edge.toNode],
  };
  final Map<String, List<String>> unconditionalAdj = <String, List<String>>{
    for (final String name in nodeNames) name: <String>[],
  };
  for (final Edge edge in edges) {
    if (edge.route == null) {
      unconditionalAdj[edge.fromNode]?.add(edge.toNode);
    }
  }

  final Set<String> inStack = <String>{};
  final Set<String> done = <String>{};

  void dfs(String node, List<String> path) {
    inStack.add(node);
    path.add(node);
    for (final String neighbor
        in unconditionalAdj[node] ?? const <String>[]) {
      if (inStack.contains(neighbor)) {
        final int cycleStart = path.indexOf(neighbor);
        final List<String> cycle = <String>[
          ...path.sublist(cycleStart),
          neighbor,
        ];
        throw GraphValidationError(
          'Graph validation failed. Unconditional cycle detected: '
          '${cycle.join(' -> ')}. Cycles must include at least one '
          'conditional (routed) edge to avoid infinite loops.',
        );
      }
      if (!done.contains(neighbor)) {
        dfs(neighbor, path);
      }
    }
    path.removeLast();
    inStack.remove(node);
    done.add(node);
  }

  for (final String name in nodeNames) {
    if (!done.contains(name)) {
      dfs(name, <String>[]);
    }
  }
}

void _validateChatModeEdge(Edge edge, Map<String, BaseNode> byName) {
  if (edge.fromNode == START) {
    return;
  }
  final BaseNode? toNode = byName[edge.toNode];
  if (toNode == null) {
    return;
  }
  final LlmAgent? agent = _chatModeAgentInNode(toNode);
  if (agent == null) {
    return;
  }
  throw GraphValidationError(
    "The agent '${agent.name}' has been added to the workflow with "
    "mode='chat' following node '${edge.fromNode}'. This is not supported "
    'because chat-mode agents rely on conversational history and cannot '
    'consume direct node inputs from preceding nodes. Please change the '
    "agent's mode to 'single_turn'.",
  );
}

LlmAgent? _chatModeAgentInNode(BaseNode node) {
  if (node is AgentNode && node.agent is LlmAgent) {
    final LlmAgent agent = node.agent as LlmAgent;
    return agent.mode == 'chat' ? agent : null;
  }
  return null;
}

// Outcome of awaiting a single scheduled node task.
//
// Wraps either a successful [_NodeRunResult] or a captured error so the
// orchestration loop can process all completed sibling tasks in a batch
// before propagating the first failure.
class _TaskOutcome {
  _TaskOutcome.success(_NodeRunResult this.result)
    : name = result.name,
      error = null,
      stackTrace = null;

  _TaskOutcome.failure(this.name, Object this.error, StackTrace this.stackTrace)
    : result = null;

  final String name;
  final _NodeRunResult? result;
  final Object? error;
  final StackTrace? stackTrace;
}

class _NodeRunResult {
  _NodeRunResult({
    required this.name,
    required this.output,
    this.route,
    Map<String, Object?>? stateDelta,
    Map<String, int>? artifactDelta,
    this.eventOutput,
    this.nodeContext,
    Set<String>? interruptIds,
    this.waiting = false,
  }) : stateDelta = stateDelta ?? <String, Object?>{},
       artifactDelta = artifactDelta ?? <String, int>{},
       interruptIds = interruptIds ?? <String>{};

  final String name;
  final Object? output;
  final Object? route;
  final Map<String, Object?> stateDelta;
  final Map<String, int> artifactDelta;
  final Event? eventOutput;
  final WorkflowContext? nodeContext;
  final Set<String> interruptIds;
  final bool waiting;
}

bool _delegatesItemRetry(BaseNode node) =>
    node is ParallelWorker || (node is Node && node.parallelWorker);

Future<Object?> _runNodeWithRetry({
  required WorkflowContext context,
  required BaseNode node,
  required Object? nodeInput,
  String? stateKey,
  String? runId,
  String? parentKey,
}) async {
  final RetryConfig? retry =
      node.retryConfig ??
      (node is AgentNode && node.agent is Workflow
          ? (node.agent as Workflow).retryConfig
          : null);
  _validateRetryExceptionFilters(retry);
  final bool delegatesItemRetry = _delegatesItemRetry(node);
  final bool canRetryOuter = retry != null && !delegatesItemRetry;
  final int maxAttempts = canRetryOuter
      ? (retry.maxAttempts < 1 ? 1 : retry.maxAttempts)
      : 1;
  final String key = stateKey ?? node.name;
  final NodeState state = context.nodeStates.putIfAbsent(key, NodeState.new);
  state.parentKey ??= parentKey;
  context._currentNode = node;
  context._currentNodeKey = key;
  context._currentNodeRerunOnResume = node.rerunOnResume;
  state.input = nodeInput;
  if (state.status == NodeStatus.inactive ||
      state.status == NodeStatus.completed ||
      state.status == NodeStatus.succeeded ||
      state.runId == null ||
      (node.waitForOutput &&
          !_rerunsWhileWaiting(node) &&
          state.status == NodeStatus.waiting &&
          state.interrupts.isEmpty &&
          state.resumeInputs.isEmpty)) {
    state.runCounter += 1;
    state.runId = runId ?? '${state.runCounter}';
  }

  Object? lastError;
  for (int attempt = 1; attempt <= maxAttempts; attempt += 1) {
    try {
      context.throwIfCancelled();
    } on AdkAbortException catch (error) {
      _updateNodeStatus(context, state, NodeStatus.cancelled);
      state.error = error;
      rethrow;
    }
    _updateNodeStatus(context, state, NodeStatus.running);
    state.attemptCount = attempt;
    context._failedInDynamicChild = false;
    context._failedInWorkflowChild = false;
    final Map<String, int>? countersAtStart = canRetryOuter
        ? Map<String, int>.from(context._childRunCounters)
        : null;
    final Object? attemptInput = maxAttempts > 1
        ? _cloneNodeInputForAttempt(nodeInput)
        : nodeInput;
    try {
      Future<Object?> future = Future<Object?>.sync(
        () => node.run(context, attemptInput),
      );
      final Duration? timeout = node.timeout;
      if (timeout != null) {
        future = future.timeout(
          timeout,
          onTimeout: () =>
              throw NodeTimeoutError(nodeName: node.name, timeout: timeout),
        );
      }
      final Object? output = await future;
      // A node that ran to completion keeps its result even if a sibling
      // failed or the workflow was cancelled while it was in-flight. This
      // mirrors upstream's batch completion: sibling nodes that finish in the
      // same tick as a failure still have their outputs recorded. Nodes that
      // must abort early cooperatively check `context.throwIfCancelled()`
      // inside their own body.
      if (_hasReturnedWorkflowOutput(output) &&
          context._hasDirectOutput &&
          !context._outputDelegated) {
        throw StateError(
          'Workflow node `${node.name}` produced both a return output and '
          'ctx.output.',
        );
      }
      if (_routeFromOutput(output) != null && context.route != null) {
        throw StateError(
          'Workflow node `${node.name}` produced both a return route and '
          'ctx.route.',
        );
      }
      if (output is Event && _isUnpromotedErrorEvent(output)) {
        _updateNodeStatus(context, state, NodeStatus.failed);
        state.error = output.errorMessage ?? output.errorCode;
        return output;
      }
      _updateNodeStatus(context, state, NodeStatus.completed);
      state.error = null;
      return output;
    } on AdkAbortException catch (error) {
      _updateNodeStatus(context, state, NodeStatus.cancelled);
      state.error = error;
      rethrow;
    } catch (error) {
      final bool failedInChild = context._failedInDynamicChild;
      final bool failedInWorkflowChild = context._failedInWorkflowChild;
      lastError = error;
      if (attempt >= maxAttempts ||
          delegatesItemRetry ||
          failedInWorkflowChild ||
          !_shouldRetryError(error, retry)) {
        _updateNodeStatus(context, state, NodeStatus.failed);
        state.error = error;
        rethrow;
      }
      _resetDynamicChildrenForRetry(
        context,
        key,
        countersSnapshot: failedInChild ? countersAtStart : null,
      );
      await Future<void>.delayed(_retryDelay(retry!, attempt));
    }
  }
  throw StateError('Workflow node failed unexpectedly: $lastError');
}

void _resetDynamicChildrenForRetry(
  WorkflowContext context,
  String parentKey, {
  Map<String, int>? countersSnapshot,
}) {
  if (countersSnapshot != null) {
    context._childRunCounters
      ..clear()
      ..addAll(countersSnapshot);
  }
  context._outputDelegated = false;
  context._delegatedOutput = null;
  context._directOutput = null;
  context._hasDirectOutput = false;
  context.route = null;
  final Set<String> toPrune = <String>{};
  void collectFailedDescendants(String key) {
    for (final MapEntry<String, NodeState> entry
        in context.nodeStates.entries) {
      if (entry.value.parentKey == key) {
        if (!_isCompletedNodeState(entry.value)) {
          toPrune.add(entry.key);
        }
        collectFailedDescendants(entry.key);
      }
    }
  }

  collectFailedDescendants(parentKey);
  for (final String childKey in toPrune) {
    context.nodeStates.remove(childKey);
    context.outputs.remove(childKey);
  }
}

void _validateRetryExceptionFilters(RetryConfig? retry) {
  final List<Object>? filters = retry?.exceptions;
  if (filters == null) {
    return;
  }
  if (filters is TypedData) {
    throw ArgumentError.value(
      filters,
      'exceptions',
      'RetryConfig.exceptions must be a List of exception class names '
          '(String) or exception classes (Type), not TypedData.',
    );
  }
  for (final Object filter in filters) {
    if (filter is String || filter is Type) {
      continue;
    }
    throw ArgumentError.value(
      filter,
      'exceptions',
      'RetryConfig.exceptions must contain exception class names (String) '
          'or exception classes (Type).',
    );
  }
}

final Map<Type, bool Function(Object)> _baseExceptionTypeMatchers =
    <Type, bool Function(Object)>{
      Exception: (Object e) => e is Exception,
      Error: (Object e) => e is Error,
      ArgumentError: (Object e) => e is ArgumentError,
      RangeError: (Object e) => e is RangeError,
      StateError: (Object e) => e is StateError,
      UnsupportedError: (Object e) => e is UnsupportedError,
      UnimplementedError: (Object e) => e is UnimplementedError,
      ConcurrentModificationError: (Object e) =>
          e is ConcurrentModificationError,
      TypeError: (Object e) => e is TypeError,
      FormatException: (Object e) => e is FormatException,
      TimeoutException: (Object e) => e is TimeoutException,
      ...ioExceptionTypeMatchers,
      A2aClientError: (Object e) => e is A2aClientError,
      A2aClientHttpError: (Object e) => e is A2aClientHttpError,
      AgentCardResolutionError: (Object e) => e is AgentCardResolutionError,
      WorkflowDataError: (Object e) => e is WorkflowDataError,
      NodeTimeoutError: (Object e) => e is NodeTimeoutError,
      NodeInterruptedError: (Object e) => e is NodeInterruptedError,
      AdkAbortException: (Object e) => e is AdkAbortException,
      InputValidationError: (Object e) => e is InputValidationError,
    };

final Map<String, bool Function(Object)> _baseExceptionNameMatchers =
    <String, bool Function(Object)>{
      for (final MapEntry<Type, bool Function(Object)> entry
          in _baseExceptionTypeMatchers.entries)
        entry.key.toString(): entry.value,
    };

bool _matchesRetryExceptionFilters(Object error, List<Object>? filters) {
  if (filters == null) {
    return true;
  }
  if (filters.isEmpty) {
    return false;
  }

  final String errorTypeName = error.runtimeType.toString();
  for (final Object filter in filters) {
    if (filter == Object || filter == 'Object') {
      continue;
    }
    if (filter is String) {
      if (filter == errorTypeName) {
        return true;
      }
      final bool Function(Object)? matcher = _baseExceptionNameMatchers[filter];
      if (matcher != null && matcher(error)) {
        return true;
      }
    } else if (filter is Type) {
      if (filter == error.runtimeType || filter.toString() == errorTypeName) {
        return true;
      }
      final bool Function(Object)? matcher = _baseExceptionTypeMatchers[filter];
      if (matcher != null && matcher(error)) {
        return true;
      }
    }
  }
  return false;
}

bool _shouldRetryError(Object error, RetryConfig? retry) {
  if (retry == null) {
    return false;
  }
  return retry.shouldRetry(error, 1);
}

Duration _retryDelay(RetryConfig retry, int attempt) {
  return retry.getRetryDelay(attempt);
}

_NodeRunResult _resultFromRawNodeOutput(
  BaseNode node,
  Object? rawOutput, {
  WorkflowContext? context,
  String? name,
}) {
  context?._recordPendingStateWrites();
  final bool outputDelegated = context?._outputDelegated == true;
  final Set<String> interruptIds = <String>{
    ..._interruptIdsFromOutput(rawOutput),
    ...?context?.interruptIds,
  };
  final Object? explicitOutput = context?._hasDirectOutput == true
      ? context!._directOutput
      : _workflowOutputFromRaw(rawOutput);
  final Object? rawWorkflowOutput =
      explicitOutput ??
      (interruptIds.isEmpty ? context?._delegatedOutput : null);
  final Object? workflowOutput =
      explicitOutput == null &&
          interruptIds.isEmpty &&
          context?._delegatedOutput != null &&
          node.outputSchema != null
      ? validateNodeData(node.outputSchema, rawWorkflowOutput)
      : rawWorkflowOutput;
  final Object? route = _routeFromOutput(rawOutput) ?? context?.route;
  final bool hasOutput =
      outputDelegated ||
      context?._hasDirectOutput == true ||
      _hasWorkflowOutput(rawOutput);
  final Map<String, Object?> stateDelta = <String, Object?>{
    ..._stateDeltaFromOutput(rawOutput),
    if (context?._hasDirectOutput == true)
      ..._stateDeltaFromOutput(context!._directOutput),
    ...?context?._eventActions.stateDelta,
  };
  final Map<String, int> artifactDelta = <String, int>{
    if (rawOutput is Event) ...rawOutput.actions.artifactDelta,
    if (context?._hasDirectOutput == true && context?._directOutput is Event)
      ...(context!._directOutput as Event).actions.artifactDelta,
    ...?context?._eventActions.artifactDelta,
  };
  final Event? eventOutput = _eventOutputFromRaw(rawOutput, context);
  return _NodeRunResult(
    name: name ?? node.name,
    output: workflowOutput,
    route: route,
    stateDelta: stateDelta,
    artifactDelta: artifactDelta,
    eventOutput: eventOutput,
    nodeContext: context,
    interruptIds: interruptIds,
    waiting:
        (node.waitForOutput ||
            node is Workflow ||
            (node is AgentNode && node.agent is Workflow)) &&
        !hasOutput &&
        route == null &&
        !(rawOutput is Event && _isUnpromotedErrorEvent(rawOutput)),
  );
}

bool _recordNodeResult(
  WorkflowContext context,
  _NodeRunResult result, {
  WorkflowContext? nodeContext,
}) {
  nodeContext?._recordPendingStateWrites();
  if (nodeContext != null) {
    nodeContext._eventActions.stateDelta.addAll(result.stateDelta);
    nodeContext._eventActions.artifactDelta.addAll(result.artifactDelta);
  }
  final NodeState? state = context.nodeStates[result.name];
  final Session? session = context.invocationContext?.session;
  if (session != null) {
    _mergeStateDelta(session, result.stateDelta);
    if (result.stateDelta.isNotEmpty) {
      recordCommittedStateWriteKeys(session.state, result.stateDelta.keys);
    }
  } else if (result.stateDelta.isNotEmpty) {
    context._fallbackState.addAll(result.stateDelta);
    recordCommittedStateWriteKeys(
      context._fallbackState,
      result.stateDelta.keys,
    );
  }
  if (result.eventOutput != null) {
    context._nodeOutputEvents[result.name] = result.eventOutput!;
  } else {
    context._nodeOutputEvents.remove(result.name);
  }
  if (state != null) {
    state.route = result.route;
  }
  if (result.output != null || result.route != null) {
    context.outputs[result.name] = result.output;
  } else {
    context.outputs.remove(result.name);
  }
  if (result.interruptIds.isNotEmpty || result.waiting) {
    if (state != null) {
      _updateNodeStatus(context, state, NodeStatus.waiting);
      state.interrupts
        ..clear()
        ..addAll(result.interruptIds);
      if (result.waiting && result.output == null) {
        state.outputFor.remove(_workflowOutputOwner);
      }
    }
    return false;
  }
  if (result.output != null || result.route != null) {
    context.outputs[result.name] = result.output;
  } else {
    context.outputs.remove(result.name);
  }
  if (state != null) {
    state.interrupts.clear();
    state.resumeInputs.clear();
  }
  return true;
}

void _markTerminalOutputOwner(WorkflowContext context, String nodeName) {
  final NodeState? state = context.nodeStates[nodeName];
  for (final NodeState childState in context.nodeStates.values) {
    if (identical(childState, state)) {
      continue;
    }
    if (childState.outputFor.contains(nodeName)) {
      _addOutputOwner(childState.outputFor, _workflowOutputOwner);
    }
  }
  if (!context.outputs.containsKey(nodeName) ||
      context.outputs[nodeName] == null) {
    return;
  }
  if (state == null) {
    return;
  }
  _addOutputOwner(state.outputFor, nodeName);
  _addOutputOwner(state.outputFor, _workflowOutputOwner);
}

void _validateSingleTerminalOutput(
  WorkflowContext context,
  Set<String> terminalNodeNames, {
  required String workflowName,
}) {
  final List<String> terminalOutputs = <String>[
    for (final String nodeName in terminalNodeNames)
      if (context.outputs[nodeName] != null &&
          context.outputs[nodeName] is! RequestInput &&
          context.nodeStates[nodeName]?.status != NodeStatus.waiting)
        nodeName,
  ];
  if (terminalOutputs.length <= 1) {
    return;
  }
  throw StateError(
    'Workflow $workflowName: multiple terminal nodes produced output '
    '(${terminalOutputs.length}). A workflow must have at most one terminal '
    'output.',
  );
}

void _addOutputOwner(List<String> outputFor, String owner) {
  if (!outputFor.contains(owner)) {
    outputFor.add(owner);
  }
}

bool _seedNodeResumeInputs(
  NodeState state,
  Map<String, Object?> resumeInputs, {
  bool rerunOnResume = false,
}) {
  if (state.status != NodeStatus.waiting ||
      state.interrupts.isEmpty ||
      resumeInputs.isEmpty) {
    return false;
  }
  final Map<String, Object?> resolved = <String, Object?>{
    for (final String interruptId in state.interrupts)
      if (resumeInputs.containsKey(interruptId))
        interruptId: resumeInputs[interruptId],
  };
  if (resolved.isEmpty) {
    return false;
  }
  state.resumeInputs.addAll(resolved);
  state.interrupts.removeWhere(resolved.containsKey);
  return true;
}

WorkflowResult _workflowResultFromEvents(
  Iterable<Event> events, {
  required String workflowName,
  required Map<String, BaseNode> staticNodes,
  String? invocationId,
  String? workflowPath,
}) {
  final String effectiveWorkflowName = workflowName.isEmpty
      ? 'workflow'
      : workflowName;
  final String effectiveWorkflowPath =
      workflowPath ?? '$effectiveWorkflowName@1';
  final Map<String, Object?> outputs = <String, Object?>{};
  final Map<String, NodeState> states = <String, NodeState>{};
  final Map<String, Set<String>> interruptOwners = <String, Set<String>>{};
  final Map<String, Object?> responseSchemas = <String, Object?>{};
  final Set<String> resumedWaitingNodes = <String>{};

  NodeState stateFor(String key, String? runId, String? parentRunId) {
    return states.putIfAbsent(
      key,
      () => NodeState(
        status: NodeStatus.inactive,
        runId: runId,
        runCounter: _runCounterFromRunId(runId),
        parentRunId: parentRunId,
      ),
    );
  }

  for (final Event event in events) {
    if (invocationId != null && event.invocationId != invocationId) {
      continue;
    }

    if (event.author == 'user' && event.getFunctionResponses().isNotEmpty) {
      _applyWorkflowResumeResponses(
        event,
        states: states,
        outputs: outputs,
        staticNodes: staticNodes,
        interruptOwners: interruptOwners,
        responseSchemas: responseSchemas,
        resumedWaitingNodes: resumedWaitingNodes,
      );
      continue;
    }

    final String path = event.nodeInfo.path;
    if (event.errorCode != null && event.getFunctionResponses().isNotEmpty) {
      final bool hasEventPath = path.isNotEmpty;
      final _WorkflowEventOwner? sealPathOwner =
          hasEventPath && _isWorkflowNodePath(path, effectiveWorkflowPath)
          ? _workflowEventOwnerForPath(
              path,
              workflowPath: effectiveWorkflowPath,
              staticNodes: staticNodes,
            )
          : null;
      final bool isDirectSeal =
          sealPathOwner != null && !sealPathOwner.hasDescendants;
      final String? sealOwnerKey = sealPathOwner?.key;
      for (final FunctionResponse fr in event.getFunctionResponses()) {
        final String? frId = fr.id;
        if (frId == null || frId.isEmpty) {
          continue;
        }
        final List<String> ownersToSeal;
        if (hasEventPath) {
          final Set<String>? waiting = interruptOwners[frId];
          if (sealOwnerKey != null &&
              waiting != null &&
              waiting.remove(sealOwnerKey)) {
            if (waiting.isEmpty) {
              interruptOwners.remove(frId);
            }
            ownersToSeal = <String>[sealOwnerKey];
          } else {
            ownersToSeal = const <String>[];
          }
        } else {
          ownersToSeal =
              interruptOwners.remove(frId)?.toList(growable: false) ??
              const <String>[];
        }
        if (!interruptOwners.containsKey(frId)) {
          responseSchemas.remove(frId);
        }
        for (final String ownerKey in ownersToSeal) {
          final NodeState? oState = states[ownerKey];
          if (oState != null) {
            oState.interrupts.remove(frId);
            if (!hasEventPath || isDirectSeal) {
              outputs.remove(ownerKey);
              oState.route = null;
              resumedWaitingNodes.remove(ownerKey);
            } else if (oState.status == NodeStatus.waiting &&
                oState.interrupts.isEmpty &&
                (outputs.containsKey(ownerKey) || oState.route != null)) {
              oState.status = NodeStatus.completed;
              oState.error = null;
            }
            if (!hasEventPath) {
              oState.status = NodeStatus.failed;
              oState.error = event.errorMessage ?? event.errorCode;
            }
          }
        }
      }
    }
    if (!_isWorkflowNodePath(path, effectiveWorkflowPath)) {
      continue;
    }

    final _WorkflowEventOwner? owner = _workflowEventOwnerForPath(
      path,
      workflowPath: effectiveWorkflowPath,
      staticNodes: staticNodes,
    );
    if (owner == null) {
      continue;
    }

    final NodeState state = stateFor(owner.key, owner.runId, owner.parentRunId);
    if (owner.runId != null) {
      final int prevCounter = state.runCounter;
      final int newCounter = _runCounterFromRunId(owner.runId);
      state.runId = owner.runId;
      if (newCounter > prevCounter) {
        state.runCounter = newCounter;
        final BaseNode? ownerStaticNode = staticNodes[owner.key];
        if (prevCounter > 0 &&
            ownerStaticNode != null &&
            !ownerStaticNode.waitForOutput) {
          // A static node started a new loop iteration: invalidate older
          // completed static nodes so downstream nodes re-run on resume.
          for (final MapEntry<String, NodeState> entry in states.entries) {
            if (entry.key == owner.key || !staticNodes.containsKey(entry.key)) {
              continue;
            }
            if (_isCompletedNodeState(entry.value) &&
                entry.value.runCounter < newCounter) {
              entry.value.status = NodeStatus.inactive;
              outputs.remove(entry.key);
              entry.value.outputFor.remove(_workflowOutputOwner);
            }
          }
        }
      }
    }
    final bool hasOutput = event.hasOutput || _hasMessageAsOutput(event);
    final bool hasClaimedBranch =
        hasOutput &&
        (event.nodeInfo.outputFor?.length ?? 0) > 1 &&
        event.getFunctionResponses().isEmpty;
    if (event.branch != null) {
      if (hasClaimedBranch) {
        state.outputBranch = event.branch;
      } else {
        final bool isNativeEvent =
            event.author.isEmpty ||
            _workflowPathSegments(path)
                .map(_workflowNodeNameFromSegment)
                .contains(event.author);
        if (isNativeEvent || state.branch == null) {
          state.branch = event.branch;
        }
      }
    }
    final List<String>? outputFor = _outputKeysFromPaths(
      event.nodeInfo.outputFor,
      workflowPath: effectiveWorkflowPath,
      staticNodes: staticNodes,
    );
    if (outputFor != null) {
      state.outputFor
        ..clear()
        ..addAll(outputFor);
    }

    final bool isDelegatedToOwner =
        outputFor != null && outputFor.contains(owner.key);
    final bool isDirectOrDelegated =
        !owner.hasDescendants || isDelegatedToOwner;

    final Object? route = event.actions.route;
    final bool hasRoute = route != null && isDirectOrDelegated;
    if (hasRoute) {
      state.route = route;
    }

    final Object? eventOutput = isDirectOrDelegated
        ? _workflowOutputFromEvent(
            event,
            node:
                staticNodes[owner.key] ??
                staticNodes[_workflowNodeNameFromSegment(owner.key)],
          )
        : null;
    if (hasOutput && isDirectOrDelegated) {
      outputs[owner.key] = eventOutput;
    }

    final bool hasResult = (hasOutput && isDirectOrDelegated) || hasRoute;
    final bool hasError = event.errorCode != null && isDirectOrDelegated;
    if (hasResult) {
      state.error = null;
      if (state.status != NodeStatus.waiting ||
          state.interrupts.isEmpty ||
          resumedWaitingNodes.contains(owner.key)) {
        state.status = NodeStatus.completed;
        state.interrupts.clear();
        state.resumeInputs.clear();
        resumedWaitingNodes.remove(owner.key);
      }
    } else if (hasError) {
      state.status = NodeStatus.failed;
      state.error = event.errorMessage ?? event.errorCode;
      state.route = null;
      outputs.remove(owner.key);
      resumedWaitingNodes.remove(owner.key);
    }

    final Set<String> interruptIds = _interruptIdsFromEvent(event);
    if (interruptIds.isEmpty) {
      if (isDirectOrDelegated &&
          !hasResult &&
          !hasError &&
          state.status != NodeStatus.failed &&
          (state.status != NodeStatus.waiting ||
              resumedWaitingNodes.contains(owner.key))) {
        final BaseNode? staticNode = staticNodes[owner.key];
        if (staticNode == null || !staticNode.waitForOutput) {
          state.status = NodeStatus.completed;
          state.interrupts.clear();
          state.resumeInputs.clear();
          outputs.remove(owner.key);
          resumedWaitingNodes.remove(owner.key);
        } else {
          state.status = NodeStatus.waiting;
        }
      }
      continue;
    }

    if (resumedWaitingNodes.remove(owner.key)) {
      state.interrupts.clear();
      state.resumeInputs.clear();
    }

    final RequestInput? requestInput = _requestInputFromEvent(event);
    if (requestInput != null) {
      outputs[owner.key] = requestInput;
    }
    state.status = NodeStatus.waiting;
    for (final String interruptId in interruptIds) {
      if (!state.interrupts.contains(interruptId)) {
        state.interrupts.add(interruptId);
      }
      state.resumeInputs.remove(interruptId);
      interruptOwners.putIfAbsent(interruptId, () => <String>{}).add(owner.key);
      final Object? schema = _responseSchemaFromEvent(event, interruptId);
      if (schema != null) {
        responseSchemas[interruptId] = schema;
      }
    }
  }

  return WorkflowResult(outputs: outputs, nodeStates: states);
}

void _applyWorkflowResumeResponses(
  Event event, {
  required Map<String, NodeState> states,
  required Map<String, Object?> outputs,
  required Map<String, BaseNode> staticNodes,
  required Map<String, Set<String>> interruptOwners,
  required Map<String, Object?> responseSchemas,
  Set<String>? resumedWaitingNodes,
}) {
  for (final FunctionResponse response in event.getFunctionResponses()) {
    final String? interruptId = response.id;
    if (interruptId == null) {
      continue;
    }
    String? resolvedInterruptId;
    String? ownerKey;
    final Set<String>? directOwners = interruptOwners[interruptId];
    if (directOwners != null && directOwners.isNotEmpty) {
      if (directOwners.length > 1) {
        final List<String> sortedOwners = directOwners.toList()..sort();
        throw WorkflowDataError(
          "Ambiguous interrupt id '$interruptId': multiple active nodes "
          '$sortedOwners are waiting on it.',
        );
      }
      resolvedInterruptId = interruptId;
      ownerKey = directOwners.first;
      interruptOwners.remove(interruptId);
    } else if ((event.branch ?? '').isNotEmpty) {
      final Set<String> branchRunIds = BranchPath.fromString(
        event.branch,
      ).orderedRunIds.toSet();
      for (final MapEntry<String, NodeState> entry in states.entries) {
        for (final String intId in entry.value.interrupts) {
          if (!branchRunIds.contains(intId)) {
            continue;
          }
          final Set<String>? owners = interruptOwners[intId];
          if (owners == null || !owners.contains(entry.key)) {
            continue;
          }
          if (owners.length > 1) {
            final List<String> sortedOwners = owners.toList()..sort();
            throw WorkflowDataError(
              "Ambiguous interrupt id '$intId': multiple active nodes "
              '$sortedOwners are waiting on it.',
            );
          }
          resolvedInterruptId = intId;
          ownerKey = entry.key;
          interruptOwners.remove(intId);
          break;
        }
        if (ownerKey != null) {
          break;
        }
      }
    }
    if (ownerKey == null || resolvedInterruptId == null) {
      continue;
    }
    final NodeState state = states.putIfAbsent(
      ownerKey,
      () => NodeState(status: NodeStatus.waiting),
    );
    final Object? schema = responseSchemas.remove(resolvedInterruptId);
    Object? responseData = _unwrapWorkflowResumeResponse(
      response.response,
      parseJson: !_schemaExpectsText(schema),
    );
    if (schema is Map &&
        schema['type'] == 'object' &&
        schema['properties'] is Map &&
        (schema['properties'] as Map).containsKey('result') &&
        !(response.response['result'] is String &&
            _isWorkflowObjectAnswer(responseData, schema))) {
      responseData = response.response;
    }
    responseData = _validateWorkflowResumeResponse(responseData, schema);
    state.resumeInputs[resolvedInterruptId] = responseData;
    state.interrupts.remove(resolvedInterruptId);

    final BaseNode? staticNode = staticNodes[ownerKey];
    if (staticNode != null && staticNode.rerunOnResume) {
      state.status = NodeStatus.waiting;
      resumedWaitingNodes?.add(ownerKey);
      continue;
    }

    if (state.interrupts.isNotEmpty) {
      state.status = NodeStatus.waiting;
      resumedWaitingNodes?.add(ownerKey);
      continue;
    }

    if (staticNode != null && !staticNode.rerunOnResume) {
      outputs[ownerKey] = _outputFromResumeInputs(state.resumeInputs);
      state.status = NodeStatus.completed;
      state.resumeInputs.clear();
      resumedWaitingNodes?.remove(ownerKey);
    } else {
      state.status = NodeStatus.waiting;
      resumedWaitingNodes?.add(ownerKey);
    }
  }
}

class _WorkflowEventOwner {
  _WorkflowEventOwner({
    required this.key,
    required this.runId,
    required this.parentRunId,
    this.hasDescendants = false,
  });

  final String key;
  final String? runId;
  final String? parentRunId;
  final bool hasDescendants;
}

_WorkflowEventOwner? _workflowEventOwnerForPath(
  String path, {
  required String workflowPath,
  required Map<String, BaseNode> staticNodes,
}) {
  final List<String> segments = _workflowPathSegments(path);
  final List<String> workflowPathSegments = _workflowPathSegments(workflowPath);
  if (segments.length < workflowPathSegments.length + 1) {
    return null;
  }
  for (int i = 0; i < workflowPathSegments.length; i += 1) {
    if (segments[i] != workflowPathSegments[i]) {
      return null;
    }
  }
  final String directChildSegment = segments[workflowPathSegments.length];
  final String directChildName = _workflowNodeNameFromSegment(
    directChildSegment,
  );
  final bool hasDescendants = segments.length > workflowPathSegments.length + 1;
  final String leaf = segments.last;
  final String leafName = _workflowNodeNameFromSegment(leaf);

  if (hasDescendants) {
    final String key = staticNodes.containsKey(directChildName)
        ? directChildName
        : directChildSegment;
    return _WorkflowEventOwner(
      key: key,
      runId: _workflowRunIdFromSegment(directChildSegment),
      parentRunId: _workflowRunIdFromSegment(workflowPathSegments.last),
      hasDescendants: true,
    );
  } else {
    if (leafName.isEmpty) {
      return null;
    }
    final bool staticNode = staticNodes.containsKey(leafName);
    return _WorkflowEventOwner(
      key: staticNode ? leafName : leaf,
      runId: _workflowRunIdFromSegment(leaf),
      parentRunId: _workflowRunIdFromSegment(workflowPathSegments.last),
    );
  }
}

List<String>? _outputKeysFromPaths(
  List<String>? paths, {
  required String workflowPath,
  required Map<String, BaseNode> staticNodes,
}) {
  if (paths == null) {
    return null;
  }
  final List<String> keys = <String>[];
  for (final String path in paths) {
    if (path == workflowPath) {
      keys.add(_workflowOutputOwner);
      continue;
    }
    final _WorkflowEventOwner? owner = _workflowEventOwnerForPath(
      path,
      workflowPath: workflowPath,
      staticNodes: staticNodes,
    );
    if (owner != null) {
      keys.add(owner.key);
    }
  }
  return keys;
}

bool _isWorkflowNodePath(String path, String workflowPath) {
  final NodePathBuilder nodePath = NodePathBuilder.fromString(path);
  final NodePathBuilder workflowNodePath = NodePathBuilder.fromString(
    workflowPath,
  );
  return nodePath == workflowNodePath ||
      nodePath.isDescendantOf(workflowNodePath);
}

List<String> _workflowPathSegments(String path) {
  return NodePathBuilder.fromString(path).segments;
}

String _workflowNodeNameFromSegment(String segment) {
  return NodePathBuilder(<String>[segment]).nodeName;
}

String? _workflowRunIdFromSegment(String segment) {
  return NodePathBuilder(<String>[segment]).runId;
}

int _runCounterFromRunId(String? runId) {
  final int? parsed = runId == null ? null : int.tryParse(runId);
  return parsed == null || parsed < 0 ? 0 : parsed;
}

bool _hasMessageAsOutput(Event event) {
  return event.nodeInfo.messageAsOutput == true && event.content != null;
}

bool _expectsBytesOutput(BaseNode? node) {
  if (node == null) {
    return false;
  }
  final Object? schema = node.outputSchema;
  if (schema == Uint8List ||
      '$schema' == 'List<int>' ||
      schema == 'bytes' ||
      schema == 'Uint8List') {
    return true;
  }
  if (schema is Map &&
      (schema['format'] == 'byte' || schema['format'] == 'binary')) {
    return true;
  }
  if (node is FunctionNode) {
    final String fnType = node.function.runtimeType.toString();
    final int arrowIndex = fnType.lastIndexOf('=>');
    if (arrowIndex >= 0) {
      final String returnType = fnType.substring(arrowIndex + 2).trim();
      if (returnType.contains('Uint8List')) {
        return true;
      }
    }
  }
  return false;
}

Uint8List _decodeBase64Bytes(String encoded) {
  final String normalized = base64Url.normalize(encoded.trim());
  try {
    return base64Url.decode(normalized);
  } on FormatException {
    return base64.decode(base64.normalize(encoded.trim()));
  }
}

String _stripJsonCodeFence(String text) {
  final String trimmed = text.trim();
  if (!trimmed.startsWith('```')) {
    return text;
  }
  final int firstNewline = trimmed.indexOf('\n');
  if (firstNewline < 0) {
    return text;
  }
  final String body = trimmed.substring(firstNewline + 1);
  if (body.endsWith('```')) {
    return body.substring(0, body.length - 3).trim();
  }
  return text;
}

Object? _effectiveNodeOutputSchema(BaseNode? node) {
  if (node == null) {
    return null;
  }
  if (node.outputSchema != null) {
    return node.outputSchema;
  }
  if (node is AgentNode && node.agent is LlmAgent) {
    return (node.agent as LlmAgent).outputSchema;
  }
  if (node is AgentNode && node.agent is RemoteA2aAgent) {
    return (node.agent as RemoteA2aAgent).outputSchema;
  }
  return null;
}

Object? _workflowOutputFromEvent(Event event, {BaseNode? node}) {
  if (event.hasOutput) {
    final Object? raw = event.output;
    if (_expectsBytesOutput(node)) {
      if (raw is Uint8List) {
        return raw;
      }
      if (raw is String) {
        return _decodeBase64Bytes(raw);
      }
      if (raw is List<int>) {
        return Uint8List.fromList(raw);
      }
    }
    if (raw is String) {
      final Object? schema = _effectiveNodeOutputSchema(node);
      final bool isNonStringSchema =
          schema != null && !_schemaExpectsText(schema);
      if (isNonStringSchema) {
        final String stripped = _stripJsonCodeFence(raw);
        try {
          return jsonDecode(stripped);
        } on FormatException {
          return stripped;
        }
      }
    }
    return raw;
  }
  if (!_hasMessageAsOutput(event)) {
    return null;
  }
  final Object? raw = _outputFromAgentEvent(event);
  if (raw is String) {
    final Object? schema = _effectiveNodeOutputSchema(node);
    final bool isNonStringSchema =
        schema != null && !_schemaExpectsText(schema);
    if (isNonStringSchema) {
      final String stripped = _stripJsonCodeFence(raw);
      try {
        return jsonDecode(stripped);
      } on FormatException {
        return stripped;
      }
    }
  }
  return raw;
}

Set<String> _interruptIdsFromEvent(Event event) {
  return <String>{
    ...?event.longRunningToolIds,
    ...getRequestInputInterruptIds(event),
  };
}

RequestInput? _requestInputFromEvent(Event event) {
  final List<FunctionCall> calls = event
      .getFunctionCalls()
      .where((FunctionCall call) => call.name == requestInputFunctionCallName)
      .toList(growable: false);
  if (calls.length != 1) {
    return null;
  }
  return RequestInput.fromJson(calls.single.args);
}

Object? _responseSchemaFromEvent(Event event, String interruptId) {
  for (final FunctionCall call in event.getFunctionCalls()) {
    if (call.name != requestInputFunctionCallName || call.id != interruptId) {
      continue;
    }
    return call.args['response_schema'] ?? call.args['responseSchema'];
  }
  return null;
}

Set<String>? _schemaTypeNames(Object? node) {
  if (node is! Map) {
    return null;
  }
  final Object? raw = node['type'];
  if (raw is String) {
    return <String>{raw.toLowerCase()};
  }
  if (raw is List && raw.isNotEmpty && raw.every((Object? t) => t is String)) {
    return <String>{for (final Object? t in raw) (t as String).toLowerCase()};
  }
  return null;
}

bool _isWorkflowObjectAnswer(Object? value, Map<dynamic, dynamic> schema) {
  if (value is! Map) {
    return false;
  }
  final Map<dynamic, dynamic> properties =
      schema['properties'] as Map<dynamic, dynamic>;
  if (!_schemaExpectsText(properties['result'])) {
    return true;
  }
  if (value.isEmpty) {
    return false;
  }
  final Set<String> schemaKeys = properties.keys
      .map((Object? k) => '$k')
      .toSet();
  return value.keys.every((Object? k) => schemaKeys.contains('$k'));
}

bool _schemaExpectsText(Object? schema) {
  if (schema == String || schema == 'string') {
    return true;
  }
  if (schema is! Map) {
    return false;
  }
  final Set<String>? directTypes = _schemaTypeNames(schema);
  if (directTypes != null) {
    return directTypes.contains('string') &&
        directTypes.difference(const <String>{'string', 'null'}).isEmpty;
  }
  final Object? options = schema['anyOf'] ?? schema['oneOf'];
  if (options is List && options.isNotEmpty) {
    final Set<String> optionTypes = <String>{};
    for (final Object? option in options) {
      final Set<String>? names = _schemaTypeNames(option);
      if (names == null || names.isEmpty) {
        return false;
      }
      optionTypes.addAll(names);
    }
    return optionTypes.contains('string') &&
        optionTypes.difference(const <String>{'string', 'null'}).isEmpty;
  }
  return false;
}

Object? _unwrapWorkflowResumeResponse(
  Object? response, {
  bool parseJson = true,
}) {
  if (response is Map &&
      response.length == 1 &&
      response.containsKey('result')) {
    final Object? value = response['result'];
    if (value is String && parseJson) {
      try {
        return jsonDecode(value);
      } on FormatException {
        return value;
      }
    }
    return value;
  }
  return response;
}

/// Validates and coerces a workflow resume [value] against JSON [schema].
Object? validateWorkflowResumeResponse(Object? value, Object? schema) =>
    _validateWorkflowResumeResponse(value, schema);

Object? _validateWorkflowResumeResponse(Object? value, Object? schema) {
  if (schema == null) {
    return value;
  }
  if (schema is! Map) {
    developer.log(
      'Skipping validation of resume response: $schema is not a JSON Schema.',
      name: 'adk_dart.workflow',
    );
    return value;
  }
  if (_schemaExpectsText(schema)) {
    if (value == null && _schemaAllowsNull(schema)) {
      return null;
    }
    return value is String ? value : '$value';
  }
  final Object? rawType = schema['type'];
  final String? type = rawType is String ? rawType : null;
  switch (type) {
    case 'integer':
      return _coerceWorkflowInt(value);
    case 'number':
      return _coerceWorkflowNum(value);
    case 'string':
      return value is String ? value : '$value';
    case 'boolean':
      return _coerceWorkflowBool(value);
    case 'array':
      if (value is List) {
        return value;
      }
      throw ArgumentError.value(value, 'response', 'Expected array response.');
    case 'object':
      if (value is Map) {
        final Map<String, Object?> result = <String, Object?>{
          for (final MapEntry<dynamic, dynamic> entry in value.entries)
            '${entry.key}': entry.value,
        };
        final Object? properties = schema['properties'];
        if (properties is Map) {
          for (final MapEntry<dynamic, dynamic> prop in properties.entries) {
            final String propName = '${prop.key}';
            if (result.containsKey(propName)) {
              continue;
            }
            final Object? propSchema = prop.value;
            if (propSchema is Map && propSchema.containsKey('default')) {
              result[propName] = propSchema['default'];
            }
          }
        }
        return result;
      }
      throw ArgumentError.value(value, 'response', 'Expected object response.');
    default:
      return value;
  }
}

bool _schemaAllowsNull(Map<dynamic, dynamic> schema) {
  if (schema['nullable'] == true) {
    return true;
  }
  final Object? typeValue = schema['type'];
  if (typeValue is String && typeValue.toLowerCase() == 'null') {
    return true;
  }
  if (typeValue is List &&
      typeValue.any(
        (Object? item) => item is String && item.toLowerCase() == 'null',
      )) {
    return true;
  }
  final Object? options = schema['anyOf'] ?? schema['oneOf'];
  if (options is List) {
    return options.any(
      (Object? option) => option is Map && _schemaAllowsNull(option),
    );
  }
  return false;
}

int _coerceWorkflowInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num && value.toInt() == value) {
    return value.toInt();
  }
  if (value is String) {
    final int? parsed = int.tryParse(value);
    if (parsed != null) {
      return parsed;
    }
  }
  throw ArgumentError.value(value, 'response', 'Expected integer response.');
}

num _coerceWorkflowNum(Object? value) {
  if (value is num) {
    return value;
  }
  if (value is String) {
    final num? parsed = num.tryParse(value);
    if (parsed != null) {
      return parsed;
    }
  }
  throw ArgumentError.value(value, 'response', 'Expected number response.');
}

bool _coerceWorkflowBool(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    final String normalized = value.toLowerCase();
    if (normalized == 'true' || normalized == '1') {
      return true;
    }
    if (normalized == 'false' || normalized == '0') {
      return false;
    }
  }
  throw ArgumentError.value(value, 'response', 'Expected boolean response.');
}

Map<String, NodeState> _copyNodeStates(Map<String, NodeState> states) {
  return <String, NodeState>{
    for (final MapEntry<String, NodeState> entry in states.entries)
      entry.key: NodeState(
        status: entry.value.status,
        input: entry.value.input,
        attemptCount: entry.value.attemptCount,
        interrupts: List<String>.from(entry.value.interrupts),
        resumeInputs: Map<String, Object?>.from(entry.value.resumeInputs),
        outputFor: List<String>.from(entry.value.outputFor),
        branch: entry.value.branch,
        outputBranch: entry.value.outputBranch,
        runCounter: entry.value.runCounter,
        runId: entry.value.runId,
        parentRunId: entry.value.parentRunId,
        parentKey: entry.value.parentKey,
        route: entry.value.route,
        error: entry.value.error,
      ),
  };
}

Object? _extractTaskOutput(
  Object? outputSchema,
  Map<String, dynamic> finishArgs,
) {
  if (outputSchema == null) {
    return finishArgs['result'];
  }
  if (outputSchema is Map) {
    final Object? type = outputSchema['type'];
    final bool isObjectSchema =
        type == 'object' ||
        (type == null && outputSchema.containsKey('properties'));
    if (isObjectSchema) {
      return Map<String, Object?>.from(finishArgs);
    }
  }
  if (finishArgs.length == 1 && finishArgs.containsKey('result')) {
    return finishArgs['result'];
  }
  return Map<String, Object?>.from(finishArgs);
}

Object? _cloneNodeInputForAttempt(Object? input) {
  if (input is Map) {
    return <Object?, Object?>{
      for (final MapEntry<Object?, Object?> entry in input.entries)
        entry.key: _cloneNodeInputForAttempt(entry.value),
    };
  }
  if (input is List) {
    return <Object?>[
      for (final Object? element in input) _cloneNodeInputForAttempt(element),
    ];
  }
  if (input is Set) {
    return <Object?>{
      for (final Object? element in input) _cloneNodeInputForAttempt(element),
    };
  }
  if (input is Content) {
    return input.copyWith();
  }
  return input;
}

bool _isCompletedNodeState(NodeState state) {
  return state.status == NodeStatus.completed ||
      state.status == NodeStatus.succeeded;
}

bool _rerunsWhileWaiting(BaseNode node) {
  return node.rerunOnResume || node is AgentNode || node is BaseAgent;
}

bool _isWaitingForPredecessorTrigger(NodeState? state, BaseNode? node) {
  if (state == null || node == null) {
    return false;
  }
  if (state.status != NodeStatus.waiting) {
    return false;
  }
  if (state.interrupts.isNotEmpty || state.resumeInputs.isNotEmpty) {
    return false;
  }
  return node.waitForOutput && !_rerunsWhileWaiting(node);
}

bool _usesTriggerBuffer(
  BaseNode node,
  Map<String, Set<String>> edgePredecessors,
) {
  return !node.requiresAllPredecessors &&
      node.dependsOn.isEmpty &&
      (edgePredecessors[node.name]?.isNotEmpty ?? false);
}

bool _hasUnresolvedWaitingInterrupts(
  NodeState? state, {
  bool rerunOnResume = false,
}) {
  if (state == null || state.status != NodeStatus.waiting) {
    return false;
  }
  if (rerunOnResume && state.resumeInputs.isNotEmpty) {
    return false;
  }
  return state.interrupts.isNotEmpty;
}

Object? _outputFromResumeInputs(Map<String, Object?> resumeInputs) {
  if (resumeInputs.length == 1) {
    return resumeInputs.values.single;
  }
  return Map<String, Object?>.from(resumeInputs);
}

String _nodeName(Object node) {
  if (node is BaseNode) {
    return node.name;
  }
  if (node is BaseAgent) {
    return node.name;
  }
  if (node is BaseTool) {
    return node.name;
  }
  return '$node';
}

Event _createWorkflowAuthRequestEvent({
  required InvocationContext invocationContext,
  required AuthConfig authConfig,
  required String interruptId,
  required State state,
  required String author,
}) {
  final AuthHandler authHandler = AuthHandler(authConfig: authConfig);
  final AuthConfig authRequest = authHandler.generateAuthRequest();
  final AuthCredential? generatedCredential =
      authRequest.exchangedAuthCredential;
  if (generatedCredential != null && generatedCredential.oauth2 != null) {
    final OAuth2Auth oauth2 = generatedCredential.oauth2!;
    if (oauth2.state != null && oauth2.state!.isNotEmpty) {
      state[oauthStateKey(interruptId)] = oauth2.state!;
    }
    if (oauth2.codeVerifier != null && oauth2.codeVerifier!.isNotEmpty) {
      state[oauthCredentialKey(interruptId)] = AuthCredential(
        authType: generatedCredential.authType,
        oauth2: OAuth2Auth(
          codeVerifier: oauth2.codeVerifier,
          codeChallengeMethod: oauth2.codeChallengeMethod,
        ),
      ).toJson();
      oauth2.codeVerifier = null;
    }
  }

  final Map<String, Object?> args = AuthToolArguments(
    functionCallId: interruptId,
    authConfig: authRequest,
  ).toJson();
  final AuthCredential? rawCred = authConfig.rawAuthCredential;
  final String message;
  if (rawCred == null) {
    message = 'Please provide your authentication credentials.';
  } else if (rawCred.authType == AuthCredentialType.apiKey) {
    message = 'Please provide your API key.';
  } else if (rawCred.authType == AuthCredentialType.oauth2 ||
      rawCred.authType == AuthCredentialType.openIdConnect) {
    message = 'Please complete the authentication flow.';
  } else {
    message = 'Please provide your authentication credentials.';
  }
  args['message'] = message;

  return Event(
    invocationId: invocationContext.invocationId,
    author: author,
    branch: invocationContext.branch,
    content: Content(
      role: 'model',
      parts: <Part>[
        Part.fromFunctionCall(
          name: requestEucFunctionCallName,
          id: interruptId,
          args: args,
        ),
      ],
    ),
    longRunningToolIds: <String>{interruptId},
  );
}

Map<String, dynamic> _toolArgsFromInput(
  Object? nodeInput, {
  FunctionDeclaration? declaration,
}) {
  Object? args = nodeInput;
  if (args is Content) {
    args = _textFromContent(args);
  }

  if (args is String) {
    final String trimmed = args.trim();
    if (trimmed.isEmpty) {
      args = null;
    } else {
      try {
        final Object? decoded = jsonDecode(trimmed);
        if (decoded is Map) {
          args = decoded;
        }
      } catch (_) {
        // Leave as string so single-param tools can receive scalar strings.
      }
    }
  }

  if (args == null) {
    return <String, dynamic>{};
  }

  if (args is Map) {
    return <String, dynamic>{
      for (final MapEntry<Object?, Object?> entry in args.entries)
        '${entry.key}': entry.value,
    };
  }

  final List<String> allParams = <String>[];
  final List<String> requiredParams = <String>[];
  if (declaration != null) {
    final Object? props = declaration.parameters['properties'];
    if (props is Map) {
      for (final Object? key in props.keys) {
        if (key is String) {
          allParams.add(key);
        }
      }
    }
    final Object? req = declaration.parameters['required'];
    if (req is List) {
      for (final Object? key in req) {
        if (key is String) {
          requiredParams.add(key);
        }
      }
    }
  }

  if (allParams.length == 1) {
    return <String, dynamic>{allParams.first: args};
  }
  if (requiredParams.length == 1) {
    return <String, dynamic>{requiredParams.first: args};
  }

  throw ArgumentError(
    'The input to ToolNode must be a dictionary (Map), JSON string representing a Map, or null.',
  );
}

InvocationContext _standaloneInvocationContext(String nodeName) {
  final InMemorySessionService sessionService = InMemorySessionService();
  return InvocationContext(
    sessionService: sessionService,
    invocationId: 'workflow_${nodeName}_tool',
    agent: LlmAgent(name: 'workflow_${nodeName}_tool_agent'),
    session: Session(
      id: 'workflow_${nodeName}_session',
      appName: 'workflow',
      userId: 'workflow',
    ),
  );
}

Object? _toJsonSafe(Object? value) {
  if (value == null || value is num || value is bool || value is String) {
    return value;
  }
  if (value is DateTime) {
    return value.toIso8601String();
  }
  if (value is Uri) {
    return value.toString();
  }
  if (value is BigInt) {
    return value.toString();
  }
  if (value is Duration) {
    return value.inMicroseconds;
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _toJsonSafe(entry.value),
    };
  }
  if (value is Iterable) {
    return value.map(_toJsonSafe).toList(growable: false);
  }
  try {
    final Object? encoded = (value as dynamic).toJson();
    return _toJsonSafe(encoded);
  } catch (_) {
    return '$value';
  }
}

Content _contentFromNodeInput(Object nodeInput) {
  if (nodeInput is Content) {
    return nodeInput.copyWith(role: 'user');
  }
  if (nodeInput is String) {
    return Content.userText(nodeInput);
  }
  if (nodeInput is Map || nodeInput is List) {
    try {
      return Content.userText(jsonEncode(nodeInput));
    } on JsonUnsupportedObjectError {
      return Content.userText(jsonEncode(_toJsonSafe(nodeInput)));
    }
  }
  return Content.userText('$nodeInput');
}

// Extracts and concatenates the non-thought text parts of a [Content] instance.
String _textFromContent(Content content) {
  return content.parts
      .where((Part part) => !part.thought && part.text != null)
      .map((Part part) => part.text!)
      .join();
}

/// Validates and sanitizes node input [data] against [schema].
///
/// Mirrors upstream's `validate_node_data(schema, data,
/// preserve_content=False)`: enforces the input boundary of an LlmAgent
/// workflow node before the payload is wrapped into [Content] for the model.
///
/// A `null` [schema] or [data] is returned unchanged. Descriptive JSON schemas
/// (a plain type-name [String]) are treated as pass-through. When [schema] is a
/// JSON-schema [Map], [Content] values are unwrapped to text and JSON strings
/// are parsed before validation. Throws [InputValidationError] when the data
/// does not satisfy the schema.
Object? validateNodeData(Object? schema, Object? data) {
  if (data == null || schema == null) {
    return data;
  }

  // Descriptive schemas (bare type-name strings) do not enforce structure.
  if (schema is! Map) {
    return data;
  }

  final Map<String, Object?> jsonSchema = <String, Object?>{
    for (final MapEntry<Object?, Object?> entry in schema.entries)
      '${entry.key}': entry.value,
  };
  final String? schemaType = _resolveNonNullSchemaType(jsonSchema['type']);

  Object? payload = data;
  if (payload is Content) {
    final String text = _textFromContent(payload);
    if (schemaType == 'string') {
      payload = text;
    } else {
      // Try to parse the text as JSON first, falling back to the raw string.
      try {
        payload = jsonDecode(text);
      } on FormatException {
        payload = text;
      }
    }
  } else if (payload is String && schemaType != 'string') {
    // A raw JSON string is parsed so it can be validated structurally.
    try {
      payload = jsonDecode(payload);
    } on FormatException {
      // Leave as-is; validation below reports the mismatch.
    }
  }

  final List<String> errors = <String>[];
  _validateNodeValue(payload, jsonSchema, path: r'$', errors: errors);
  if (errors.isNotEmpty) {
    throw InputValidationError(
      'Input does not match input schema:\n${errors.join('\n')}',
    );
  }
  return payload;
}

String? _resolveNonNullSchemaType(Object? rawType) {
  if (rawType is String) {
    return rawType;
  }
  if (rawType is List) {
    for (final Object? entry in rawType) {
      if (entry is String && entry != 'null') {
        return entry;
      }
    }
    if (rawType.contains('null')) {
      return 'null';
    }
  }
  return null;
}

// Validates [value] against a JSON [schema], appending failures to [errors].
void _validateNodeValue(
  Object? value,
  Map<String, Object?> schema, {
  required String path,
  required List<String> errors,
}) {
  if (value == null) {
    if (_schemaAllowsNull(schema)) {
      return;
    }
  }
  final String? type = _resolveNonNullSchemaType(schema['type']);
  switch (type) {
    case 'object':
      if (value is! Map) {
        errors.add('$path: expected object');
        return;
      }
      final Object? required = schema['required'];
      if (required is List) {
        for (final Object? field in required) {
          if (!value.containsKey(field)) {
            errors.add('$path.$field: missing required field');
          }
        }
      }
      final Object? properties = schema['properties'];
      if (properties is Map) {
        for (final MapEntry<Object?, Object?> entry in value.entries) {
          final Object? propSchema = properties['${entry.key}'];
          if (propSchema is Map) {
            _validateNodeValue(
              entry.value,
              <String, Object?>{
                for (final MapEntry<Object?, Object?> e in propSchema.entries)
                  '${e.key}': e.value,
              },
              path: '$path.${entry.key}',
              errors: errors,
            );
          }
        }
      }
      return;
    case 'array':
      if (value is! List) {
        errors.add('$path: expected array');
      }
      return;
    case 'string':
      if (value is! String) {
        errors.add('$path: expected string');
      }
      return;
    case 'integer':
      if (value is! int && !(value is num && value == value.toInt())) {
        errors.add('$path: expected integer');
      }
      return;
    case 'number':
      if (value is! num) {
        errors.add('$path: expected number');
      }
      return;
    case 'boolean':
      if (value is! bool) {
        errors.add('$path: expected boolean');
      }
      return;
    default:
      return;
  }
}

bool _isUnpromotedErrorEvent(Event event) {
  return event.errorCode != null &&
      !event.hasOutput &&
      event.nodeInfo.messageAsOutput != true;
}

Object? _outputFromAgentEvent(Event event) {
  if (event.partial == true) {
    return null;
  }
  if (event.hasOutput) {
    return event.output;
  }
  if (_isUnpromotedErrorEvent(event)) {
    return null;
  }
  final Content? content = event.content;
  if (content == null) {
    return null;
  }
  if (event.getFunctionCalls().isNotEmpty ||
      event.getFunctionResponses().isNotEmpty) {
    return event;
  }
  final String text = content.parts
      .where((Part part) => part.text != null && !part.thought)
      .map((Part part) => part.text!)
      .join();
  if (text.isNotEmpty ||
      content.parts.every((Part part) => part.text != null)) {
    return text;
  }
  return content;
}

void _mergeStateDelta(Session session, Map<String, Object?> stateDelta) {
  if (stateDelta.isEmpty) {
    return;
  }
  session.state.addAll(stateDelta);
}

Object? _routeFromOutput(Object? output) {
  if (output is Event) {
    return output.actions.route;
  }
  return null;
}

Map<String, Object?> _stateDeltaFromOutput(Object? output) {
  if (output is Event) {
    return output.actions.stateDelta;
  }
  return const <String, Object?>{};
}

Event? _eventOutputFromRaw(Object? rawOutput, WorkflowContext? context) {
  if (rawOutput is Event) {
    if (context?._outputDelegated == true &&
        rawOutput.errorCode == null &&
        rawOutput.errorMessage == null &&
        rawOutput.hasOutput) {
      return rawOutput.copyWith(output: null);
    }
    if (context?._hasDirectOutput == true &&
        !rawOutput.hasOutput &&
        rawOutput.content == null) {
      return rawOutput.copyWith(output: context!._directOutput);
    }
    return rawOutput;
  }
  final Object? directOutput = context?._directOutput;
  return directOutput is Event ? directOutput : null;
}

Object? _workflowOutputFromRaw(Object? output) {
  if (output is Event) {
    if (output.hasOutput) {
      return output.output;
    }
    if (_isUnpromotedErrorEvent(output)) {
      return null;
    }
    if (output.content == null) {
      return null;
    }
  }
  return output;
}

bool _hasWorkflowOutput(Object? output) {
  if (output is Event) {
    if (_isUnpromotedErrorEvent(output)) {
      return false;
    }
    return output.hasOutput || output.content != null;
  }
  return output != null;
}

bool _hasReturnedWorkflowOutput(Object? output) {
  if (output is Event) {
    return output.hasOutput ||
        (output.nodeInfo.messageAsOutput == true && output.content != null);
  }
  return output != null;
}

Set<String> _interruptIdsFromOutput(Object? output) {
  if (output is RequestInput) {
    return <String>{output.interruptId};
  }
  if (output is Event) {
    return <String>{
      ...?output.longRunningToolIds,
      ...getRequestInputInterruptIds(output),
    };
  }
  return <String>{};
}

NodeInfo _nodeInfoForOutput(
  InvocationContext context,
  String outputKey, {
  List<String>? outputForKeys,
}) {
  final String nodePath = _nodePathForOutputKey(context, outputKey);
  final List<String> outputFor = outputForKeys == null || outputForKeys.isEmpty
      ? <String>[nodePath]
      : outputForKeys
            .map((String key) => _nodePathForOutputKey(context, key))
            .toList();
  return NodeInfo(path: nodePath, outputFor: outputFor);
}

String _nodePathForOutputKey(InvocationContext context, String outputKey) {
  final String workflowName = context.agent.name.isEmpty
      ? 'workflow'
      : context.agent.name;
  if (outputKey == _workflowOutputOwner) {
    return '$workflowName@1';
  }
  final int separator = outputKey.lastIndexOf('@');
  if (separator > 0 && separator < outputKey.length - 1) {
    final String nodeName = outputKey.substring(0, separator);
    final String runId = outputKey.substring(separator + 1);
    return '$workflowName@1/$nodeName@$runId';
  }
  return '$workflowName@1/$outputKey@1';
}

bool _routeMatches(Object? edgeRoute, Object? emittedRoute) {
  final Set<Object?> edgeRoutes = _routeSet(edgeRoute);
  if (emittedRoute is Iterable && emittedRoute is! String) {
    return emittedRoute.any(edgeRoutes.contains);
  }
  return edgeRoutes.contains(emittedRoute);
}

Set<Object?> _routeSet(Object? route) {
  if (route is Iterable && route is! String) {
    return route.toSet();
  }
  return <Object?>{route};
}

void _updateNodeStatus(
  WorkflowContext context,
  NodeState state,
  NodeStatus status,
) {
  if (state.status != status) {
    state.status = status;
    context.onNodeStateChange?.call();
  }
}

Event? _eventFromWorkflowOutput(
  InvocationContext context,
  String author,
  Object? output, {
  NodeState? state,
}) {
  final NodeInfo nodeInfo = _nodeInfoForOutput(
    context,
    author,
    outputForKeys: state?.outputFor,
  );
  final String? publishBranch =
      (output is Event && output.getFunctionResponses().isNotEmpty)
      ? (state?.branch ?? context.branch)
      : (state?.outputBranch ?? state?.branch ?? context.branch);
  if (output == null) {
    if (state?.route != null) {
      return Event(
        invocationId: context.invocationId,
        author: author,
        branch: publishBranch,
        isolationScope: context.isolationScope,
        nodeInfo: nodeInfo,
        actions: EventActions(route: state!.route),
      );
    }
    return null;
  }
  if (output is Event) {
    Event event = output.nodeInfo.isEmpty
        ? output.copyWith(nodeInfo: nodeInfo)
        : output;
    if (event.invocationId.isEmpty) {
      event = event.copyWith(invocationId: context.invocationId);
    }
    if (event.author.isEmpty) {
      event = event.copyWith(author: author);
    }
    if (event.branch == null) {
      event = event.copyWith(branch: publishBranch);
    }
    if (event.isolationScope == null) {
      event = event.copyWith(isolationScope: context.isolationScope);
    }
    if (state?.route != null && event.actions.route == null) {
      event = event.copyWith(
        actions: event.actions.copyWith(route: state!.route),
      );
    }
    return event;
  }
  if (output is RequestInput) {
    final Event event = createRequestInputEvent(
      output,
      invocationId: context.invocationId,
      author: author,
    );
    return event.copyWith(
      actions: state?.route == null
          ? event.actions
          : event.actions.copyWith(route: state?.route),
      nodeInfo: nodeInfo,
      branch: publishBranch,
      isolationScope: event.isolationScope ?? context.isolationScope,
    );
  }
  if (output is Content) {
    return Event(
      invocationId: context.invocationId,
      author: author,
      branch: publishBranch,
      isolationScope: context.isolationScope,
      nodeInfo: nodeInfo.copyWith(messageAsOutput: true),
      content: output,
      actions: state?.route == null ? null : EventActions(route: state!.route),
    );
  }
  if (output is Uint8List) {
    return Event(
      invocationId: context.invocationId,
      author: author,
      branch: publishBranch,
      isolationScope: context.isolationScope,
      nodeInfo: nodeInfo,
      output: output,
      actions: state?.route == null ? null : EventActions(route: state!.route),
    );
  }
  late final String text;
  if (output is String) {
    text = output;
  } else {
    try {
      text = jsonEncode(output);
    } on JsonUnsupportedObjectError {
      text = jsonEncode(_toJsonSafe(output));
    }
  }
  return Event(
    invocationId: context.invocationId,
    author: author,
    branch: publishBranch,
    isolationScope: context.isolationScope,
    nodeInfo: nodeInfo.copyWith(messageAsOutput: true),
    content: Content.modelText(text),
    actions: state?.route == null ? null : EventActions(route: state!.route),
  );
}

void _emitContextNodeEvent(
  WorkflowContext context,
  String key, {
  WorkflowContext? nodeContext,
  WorkflowResult? previousResult,
  String? workflowPath,
}) {
  final InvocationContext? ic = context.invocationContext;
  if (ic == null || context._onEvent == null) {
    return;
  }

  // First flush any deferred useAsOutput dynamic children belonging to [key],
  // since terminal ownership for [key] may just have updated their outputFor.
  final List<String> deferredKeys = <String>[
    for (final String childKey in context._deferredChildContexts.keys)
      if (context.nodeStates[childKey]?.parentKey == key) childKey,
  ];
  for (final String childKey in deferredKeys) {
    final WorkflowContext? childCtx =
        context._deferredChildContexts.remove(childKey);
    _emitContextNodeEvent(
      context,
      childKey,
      nodeContext: childCtx,
      previousResult: previousResult,
      workflowPath: workflowPath,
    );
  }

  if (key == START ||
      context._emittedNodeKeys.contains(key) ||
      context._liveEmittedNodeKeys.contains(key) ||
      context.requestInputNodeKeys.contains(key)) {
    return;
  }

  final List<Event>? nodeEvents = context._nodeEvents[key];
  if (nodeEvents != null) {
    context._emittedNodeKeys.add(key);
    for (final Event event in nodeEvents) {
      context._emitEvent(event);
    }
    return;
  }

  nodeContext?._recordPendingStateWrites();
  final Map<String, Object?> stateDelta = Map<String, Object?>.from(
    nodeContext?._eventActions.stateDelta ?? const <String, Object?>{},
  );
  final Map<String, int> artifactDelta = Map<String, int>.from(
    nodeContext?._eventActions.artifactDelta ?? const <String, int>{},
  );
  nodeContext?._eventActions.stateDelta.clear();
  nodeContext?._eventActions.artifactDelta.clear();

  final bool isPrevCompleted =
      previousResult != null &&
      workflowPath != null &&
      _isPreviouslyCompletedOutput(
        previousResult,
        key,
        historyEvents: ic.session.events,
        workflowPath: workflowPath,
      );
  if (isPrevCompleted && stateDelta.isEmpty && artifactDelta.isEmpty) {
    return;
  }

  final NodeState? state = context.nodeStates[key];
  final Event? recordedOutputEvent = context._nodeOutputEvents[key];
  final bool hasRecordedErrorEvent =
      recordedOutputEvent != null &&
      (recordedOutputEvent.errorCode != null ||
          recordedOutputEvent.errorMessage != null);
  if (nodeContext?._outputDelegated == true && !hasRecordedErrorEvent) {
    if (stateDelta.isNotEmpty || artifactDelta.isNotEmpty) {
      final NodeInfo nodeInfo = _nodeInfoForOutput(
        ic,
        key,
        outputForKeys: state?.outputFor,
      );
      context._emittedNodeKeys.add(key);
      context._emitEvent(
        Event(
          invocationId: ic.invocationId,
          author: key,
          branch: state?.outputBranch ?? state?.branch ?? ic.branch,
          isolationScope: ic.isolationScope,
          nodeInfo: nodeInfo,
          actions: EventActions(
            stateDelta: stateDelta,
            artifactDelta: artifactDelta,
            route: state?.route,
          ),
        ),
      );
    }
    return;
  }

  final Object? eventOutput = recordedOutputEvent ?? context.outputs[key];
  Event? event = _eventFromWorkflowOutput(
    ic,
    key,
    eventOutput,
    state: state,
  );
  if (event != null) {
    if (stateDelta.isNotEmpty || artifactDelta.isNotEmpty) {
      final Map<String, Object?> mergedState = <String, Object?>{
        ...stateDelta,
        ...event.actions.stateDelta,
      };
      final Map<String, int> mergedArtifacts = <String, int>{
        ...artifactDelta,
        ...event.actions.artifactDelta,
      };
      event = event.copyWith(
        actions: event.actions.copyWith(
          stateDelta: mergedState,
          artifactDelta: mergedArtifacts,
        ),
      );
    }
    context._emittedNodeKeys.add(key);
    context._emitEvent(event);
  } else if (stateDelta.isNotEmpty || artifactDelta.isNotEmpty) {
    final NodeInfo nodeInfo = _nodeInfoForOutput(
      ic,
      key,
      outputForKeys: state?.outputFor,
    );
    context._emittedNodeKeys.add(key);
    context._emitEvent(
      Event(
        invocationId: ic.invocationId,
        author: key,
        branch: state?.outputBranch ?? state?.branch ?? ic.branch,
        isolationScope: ic.isolationScope,
        nodeInfo: nodeInfo,
        actions: EventActions(
          stateDelta: stateDelta,
          artifactDelta: artifactDelta,
          route: state?.route,
        ),
      ),
    );
  }
}

/// Exception thrown when a dynamic workflow node pauses for user input or an interrupt.
class NodeInterruptedError implements Exception {
  /// Creates a node interrupted error.
  NodeInterruptedError({Iterable<String>? interruptIds})
    : interruptIds = Set<String>.unmodifiable(interruptIds ?? const <String>{});

  /// Interrupt identifiers waiting for a response when the node paused.
  final Set<String> interruptIds;
}
