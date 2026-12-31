/// Experimental node-based workflow runtime.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;
import 'dart:typed_data';

import '../agents/abort_signal.dart';
import '../agents/base_agent.dart';
import '../agents/context.dart';
import '../agents/invocation_context.dart';
import '../agents/llm/task/finish_task_tool.dart';
import '../agents/llm_agent.dart';
import '../agents/remote_a2a_agent.dart';
import '../auth/auth_credential.dart';
import '../auth/auth_handler.dart';
import '../auth/auth_resume.dart';
import '../auth/auth_tool.dart';
import '../errors/input_validation_error.dart';
import '../events/event.dart';
import '../events/event_actions.dart';
import '../events/internal_metadata.dart';
import '../events/interrupts.dart';
import '../events/node_path_builder.dart';
import '../events/request_input.dart';
import '../events/rewind_events.dart';
import '../flows/llm_flows/functions.dart';
import '../flows/llm_flows/persist_barrier.dart';
import '../models/llm_request.dart';
import '../sessions/in_memory_session_service.dart';
import '../sessions/session.dart';
import '../sessions/state.dart';
import '../tools/agent_tool.dart';
import '../tools/base_authenticated_tool.dart';
import '../tools/base_tool.dart';
import '../tools/node_tool.dart';
import '../tools/tool_confirmation.dart';
import '../types/content.dart';
import '../utils/platform_io/file_io.dart';
import 'edges_builder.dart';
import 'replay_manager.dart';
import 'workflow_tool.dart';


part 'workflow_models_and_context.dart';
part 'workflow_nodes_and_edges.dart';
part 'workflow_execution_helpers.dart';
/// Sentinel node name used for workflow start edges.
// ignore: constant_identifier_names
const String START = 'START';

/// Default route value used by routed workflow edges.
// ignore: constant_identifier_names
const String DEFAULT_ROUTE = '__DEFAULT__';

/// Lower-camel alias for [DEFAULT_ROUTE].
const String defaultRoute = DEFAULT_ROUTE;

const String _workflowOutputOwner = r'$workflow';

Set<String> _collectOwnRetryNodeNames(List<BaseNode> nodes) {
  return Set<String>.unmodifiable(<String>{
    for (final BaseNode node in nodes)
      if (node.name != START && hasOwnRetryConfig(node)) node.name,
  });
}

({
  List<BaseNode> nodes,
  Set<String> ownRetryNodeNames,
  RetryConfig? graphRetryConfig,
})
_propagateRetryConfig({
  required List<BaseNode> nodes,
  required RetryConfig? retryConfig,
  required RetryConfig? graphRetryConfig,
  required Set<String> ownRetryNodeNames,
}) {
  if (retryConfig == graphRetryConfig) {
    return (
      nodes: List<BaseNode>.unmodifiable(nodes),
      ownRetryNodeNames: ownRetryNodeNames,
      graphRetryConfig: graphRetryConfig,
    );
  }
  final Set<String> effectiveOwnNames = graphRetryConfig == null
      ? _collectOwnRetryNodeNames(nodes)
      : ownRetryNodeNames;
  final Map<BaseNode, BaseNode> resolvedMap = Map<BaseNode, BaseNode>.identity();
  BaseNode resolveNode(BaseNode node) {
    final BaseNode? existing = resolvedMap[node];
    if (existing != null) {
      return existing;
    }
    final BaseNode resolved =
        (node.name == START || effectiveOwnNames.contains(node.name))
        ? node
        : _withRetryConfig(node, retryConfig);
    resolvedMap[node] = resolved;
    return resolved;
  }

  return (
    nodes: List<BaseNode>.unmodifiable(nodes.map(resolveNode)),
    ownRetryNodeNames: effectiveOwnNames,
    graphRetryConfig: retryConfig,
  );
}

/// Node-based workflow agent.
///
/// ```dart
/// final step1 = node((ctx, input) => 'Processed: $input', name: 'step_1');
/// final step2 = node((ctx, input) => '$input -> done', name: 'step_2');
///
/// final workflow = Workflow(
///   name: 'my_pipeline',
///   nodes: [step1, step2],
///   edges: [
///     Edge(fromNode: START, toNode: step1),
///     Edge(fromNode: step1, toNode: step2),
///   ],
/// );
/// ```
class Workflow extends BaseAgent {
  /// Creates a workflow.
  ///
  /// When [retryConfig] is provided, static graph children without their own
  /// retry policy inherit it on construction (or copy via [copyWith]/[clone]).
  /// [nodes] holds copies of inheriting children (cloning agents where
  /// supported) and leaves the caller's original nodes unchanged.
  Workflow({
    required super.name,
    super.description,
    List<BaseNode>? nodes,
    List<Edge> edges = const <Edge>[],
    Graph? graph,
    this.maxConcurrency,
    this.retryConfig,
    super.beforeAgentCallback,
    super.afterAgentCallback,
  }) : super(subAgents: const <BaseAgent>[]) {
    if (graph != null && (nodes != null || edges.isNotEmpty)) {
      throw ArgumentError('Pass either graph or nodes/edges, not both.');
    }
    if (graph != null) {
      graph.validateGraph();
    }
    final List<BaseNode> initialNodes = graph?.nodes ?? nodes ?? const <BaseNode>[];
    final List<Edge> initialEdges = graph?.edges ?? edges;
    this.edges = List<Edge>.unmodifiable(initialEdges);
    this.graph = graph;
    final ({
      List<BaseNode> nodes,
      Set<String> ownRetryNodeNames,
      RetryConfig? graphRetryConfig,
    })
    propagated = _propagateRetryConfig(
      nodes: initialNodes,
      retryConfig: retryConfig,
      graphRetryConfig: null,
      ownRetryNodeNames: const <String>{},
    );
    this.nodes = propagated.nodes;
    _ownRetryNodeNames = propagated.ownRetryNodeNames;
    _graphRetryConfig = propagated.graphRetryConfig;
    _validateStaticGraphEdges(this.nodes, this.edges);
  }

  Workflow._copy({
    required super.name,
    super.description,
    required List<BaseNode> nodes,
    required List<Edge> edges,
    this.graph,
    bool validatePassedGraph = false,
    this.maxConcurrency,
    this.retryConfig,
    required Set<String> ownRetryNodeNames,
    required RetryConfig? graphRetryConfig,
    super.beforeAgentCallback,
    super.afterAgentCallback,
  }) : edges = List<Edge>.unmodifiable(edges),
       super(subAgents: const <BaseAgent>[]) {
    if (validatePassedGraph && graph != null) {
      graph!.validateGraph();
    }
    final ({
      List<BaseNode> nodes,
      Set<String> ownRetryNodeNames,
      RetryConfig? graphRetryConfig,
    })
    propagated = _propagateRetryConfig(
      nodes: nodes,
      retryConfig: retryConfig,
      graphRetryConfig: graphRetryConfig,
      ownRetryNodeNames: ownRetryNodeNames,
    );
    this.nodes = propagated.nodes;
    _ownRetryNodeNames = propagated.ownRetryNodeNames;
    _graphRetryConfig = propagated.graphRetryConfig;
    _validateStaticGraphEdges(this.nodes, this.edges);
  }

  /// Creates a workflow using an [EdgesBuilder] graph definition callback.
  ///
  /// ```dart
  /// final workflow = Workflow.build(
  ///   name: 'support_triage',
  ///   nodes: [classify, category, billing, summarize],
  ///   buildEdges: (g) {
  ///     g.fromStart().chain([classify, category]).route((r) {
  ///       r.on('billing').then(billing);
  ///       r.otherwise(summarize);
  ///     });
  ///     g.from(billing).then(summarize);
  ///   },
  /// );
  /// ```
  factory Workflow.build({
    required String name,
    String description = '',
    required List<BaseNode> nodes,
    required void Function(EdgesBuilder g) buildEdges,
    int? maxConcurrency,
    RetryConfig? retryConfig,
    Object? beforeAgentCallback,
    Object? afterAgentCallback,
  }) {
    return Workflow(
      name: name,
      description: description,
      nodes: nodes,
      edges: EdgesBuilder.buildEdges(buildEdges),
      maxConcurrency: maxConcurrency,
      retryConfig: retryConfig,
      beforeAgentCallback: beforeAgentCallback,
      afterAgentCallback: afterAgentCallback,
    );
  }

  /// Nodes in this workflow.
  late final List<BaseNode> nodes;

  /// Directed edges between nodes.
  late final List<Edge> edges;

  /// Optional compiled [Graph] passed directly to [Workflow.new].
  late final Graph? graph;

  /// Maximum number of graph-scheduled nodes to run at once.
  ///
  /// A null or non-positive value means unlimited concurrency. Dynamic child
  /// nodes run through [WorkflowContext.runNode] are not limited by this value.
  final int? maxConcurrency;

  /// Immutable retry policy inherited by static children without their own.
  ///
  /// Use `Workflow(..., retryConfig: ...)` or [copyWith]/[clone] to configure
  /// or change the policy.
  final RetryConfig? retryConfig;

  late final Set<String> _ownRetryNodeNames;
  late final RetryConfig? _graphRetryConfig;

  static const Set<String> _workflowCloneUpdateFields = <String>{
    ...BaseAgent.baseCloneUpdateFields,
    'nodes',
    'edges',
    'graph',
    'maxConcurrency',
    'retryConfig',
  };

  static const Map<String, String> _workflowCloneFieldAliases =
      <String, String>{
        'max_concurrency': 'maxConcurrency',
        'retry_config': 'retryConfig',
      };

  /// Returns a copy of this workflow, propagating updated [retryConfig] or
  /// [nodes]/[edges]/[graph] to inheriting static children while preserving
  /// children's own policies.
  Workflow copyWith({
    String? name,
    String? description,
    List<BaseNode>? nodes,
    List<Edge>? edges,
    Graph? graph,
    int? maxConcurrency,
    bool clearMaxConcurrency = false,
    RetryConfig? retryConfig,
    bool clearRetryConfig = false,
    Object? beforeAgentCallback,
    Object? afterAgentCallback,
  }) {
    final bool replacedGraph = graph != null;
    final bool replacedNodes = nodes != null || replacedGraph;
    return Workflow._copy(
      name: name ?? this.name,
      description: description ?? this.description,
      nodes: graph?.nodes ?? nodes ?? this.nodes,
      edges: graph?.edges ?? edges ?? this.edges,
      graph: graph ?? this.graph,
      validatePassedGraph: replacedGraph,
      maxConcurrency: clearMaxConcurrency
          ? null
          : (maxConcurrency ?? this.maxConcurrency),
      retryConfig: clearRetryConfig ? null : (retryConfig ?? this.retryConfig),
      ownRetryNodeNames: replacedNodes ? const <String>{} : _ownRetryNodeNames,
      graphRetryConfig: replacedNodes ? null : _graphRetryConfig,
      beforeAgentCallback: beforeAgentCallback ?? this.beforeAgentCallback,
      afterAgentCallback: afterAgentCallback ?? this.afterAgentCallback,
    );
  }

  @override
  Workflow clone({Map<String, Object?>? update}) {
    final Map<String, Object?> baseNormalized = normalizeCloneUpdate(update);
    final Map<String, Object?> normalized = <String, Object?>{
      for (final MapEntry<String, Object?> entry in baseNormalized.entries)
        (_workflowCloneFieldAliases[entry.key] ?? entry.key): entry.value,
    };
    validateCloneUpdateFields(
      update: normalized,
      allowedFields: _workflowCloneUpdateFields,
    );
    final bool replacedGraph = normalized.containsKey('graph');
    final Graph? updatedGraph = cloneFieldValue<Graph?>(
      update: normalized,
      fieldName: 'graph',
      currentValue: graph,
    );
    final bool replacedNodes =
        normalized.containsKey('nodes') || replacedGraph;
    final Workflow cloned = Workflow._copy(
      name: cloneFieldValue<String>(
        update: normalized,
        fieldName: 'name',
        currentValue: name,
      ),
      description: cloneFieldValue<String>(
        update: normalized,
        fieldName: 'description',
        currentValue: description,
      ),
      nodes: (replacedGraph && updatedGraph != null)
          ? updatedGraph.nodes
          : cloneListFieldValue<BaseNode>(
              update: normalized,
              fieldName: 'nodes',
              currentValue: nodes,
            ),
      edges: (replacedGraph && updatedGraph != null)
          ? updatedGraph.edges
          : cloneListFieldValue<Edge>(
              update: normalized,
              fieldName: 'edges',
              currentValue: edges,
            ),
      graph: updatedGraph,
      validatePassedGraph: replacedGraph && updatedGraph != null,
      maxConcurrency: cloneFieldValue<int?>(
        update: normalized,
        fieldName: 'maxConcurrency',
        currentValue: maxConcurrency,
      ),
      retryConfig: cloneFieldValue<RetryConfig?>(
        update: normalized,
        fieldName: 'retryConfig',
        currentValue: retryConfig,
      ),
      ownRetryNodeNames: replacedNodes ? const <String>{} : _ownRetryNodeNames,
      graphRetryConfig: replacedNodes ? null : _graphRetryConfig,
      beforeAgentCallback: cloneObjectFieldValue(
        update: normalized,
        fieldName: 'beforeAgentCallback',
        currentValue: beforeAgentCallback,
      ),
      afterAgentCallback: cloneObjectFieldValue(
        update: normalized,
        fieldName: 'afterAgentCallback',
        currentValue: afterAgentCallback,
      ),
    );
    relinkClonedSubAgents(cloned);
    return cloned;
  }

  /// Runs the workflow without requiring an ADK [InvocationContext].
  ///
  /// When [previousResult] and [resumeInputs] are provided, completed nodes from
  /// the previous run are reused and waiting nodes whose interrupt ids are
  /// resolved by [resumeInputs] are rerun with `context.resumeInputs`.
  Future<WorkflowResult> runWorkflow({
    Object? input,
    Map<String, Object?>? resumeInputs,
    WorkflowResult? previousResult,
    InvocationContext? invocationContext,
  }) async {
    final WorkflowContext context = WorkflowContext(
      invocationContext: invocationContext,
      input: input,
      outputs: previousResult == null
          ? null
          : Map<String, Object?>.from(previousResult.outputs),
      nodeStates: previousResult == null
          ? null
          : _copyNodeStates(previousResult.nodeStates),
      resumeInputs: resumeInputs,
      workflowRoot: _workflowRootPath(this),
    );
    await _execute(context);
    return WorkflowResult(
      outputs: Map<String, Object?>.from(context.outputs),
      nodeStates: Map<String, NodeState>.from(context.nodeStates),
    );
  }

  /// Reconstructs a [WorkflowResult] from previously emitted workflow [events].
  ///
  /// The returned result can be passed to [runWorkflow] as `previousResult`.
  /// This mirrors the Python workflow rehydration path: completed node outputs,
  /// routes, waiting request-input interrupts, and user function responses are
  /// recovered from stored session events.
  WorkflowResult rehydrateResultFromEvents(
    Iterable<Event> events, {
    String? invocationId,
    String? workflowPath,
  }) {
    final Map<String, BaseNode> byName = <String, BaseNode>{
      for (final BaseNode node in nodes) node.name: node,
    };
    return _workflowResultFromEvents(
      events,
      workflowName: name,
      staticNodes: byName,
      invocationId: invocationId,
      workflowPath: workflowPath,
    );
  }

  /// Wraps this workflow into an invokable [BaseTool].
  BaseTool asTool({
    String? name,
    String? description,
    Map<String, dynamic>? inputSchema,
    Map<String, dynamic>? outputSchema,
  }) {
    return WorkflowTool(
      workflow: this,
      name: name,
      description: description,
      inputSchema: inputSchema,
      outputSchema: outputSchema,
    );
  }

  /// Returns the downstream target node names matched from [nodeName] for
  /// [routesToMatch], preserving first-seen edge order without duplicates.
  List<String> getNextPendingNodes(
    String nodeName, {
    Object? routesToMatch,
  }) {
    return resolveNextPendingNodes(
      edges,
      nodeName,
      routesToMatch: routesToMatch,
    );
  }

  /// Resolves the downstream target node names in [graphEdges] originating
  /// from [nodeName] that match [routesToMatch].
  ///
  /// When multiple edges between the same pair of nodes carry disjoint routes
  /// matched by [routesToMatch], each target node name is returned at most
  /// once in first-matched order.
  static List<String> resolveNextPendingNodes(
    Iterable<Edge> graphEdges,
    String nodeName, {
    Object? routesToMatch,
  }) {
    bool matchedSpecificRoute = false;
    final List<String> defaultTargets = <String>[];
    final List<String> nextPendingNodes = <String>[];
    for (final Edge edge in graphEdges) {
      if (edge.fromNode != nodeName) {
        continue;
      }
      if (edge.route == null) {
        nextPendingNodes.add(edge.toNode);
        continue;
      }
      if (edge.route == DEFAULT_ROUTE) {
        defaultTargets.add(edge.toNode);
        continue;
      }
      if (_routeMatches(edge.route, routesToMatch)) {
        matchedSpecificRoute = true;
        nextPendingNodes.add(edge.toNode);
      }
    }
    if (!matchedSpecificRoute) {
      nextPendingNodes.addAll(defaultTargets);
    }
    // Edges between the same two nodes may carry disjoint routes, so a list of
    // routes can match more than one of them. Trigger each target once, in
    // first-matched order.
    return nextPendingNodes.toSet().toList(growable: false);
  }

  bool _flushNodeCheckpoint(WorkflowContext context) {
    if (!context._checkpointPending) {
      return false;
    }
    context._checkpointPending = false;
    _emitNodeCheckpoint(context);
    return true;
  }

  void _emitNodeCheckpoint(WorkflowContext context) {
    final InvocationContext? ic = context.invocationContext;
    if (ic == null || !ic.isResumable) {
      return;
    }
    final Map<String, Object?> nodes = <String, Object?>{
      for (final MapEntry<String, NodeState> entry
          in context.nodeStates.entries)
        entry.key: <String, Object?>{
          'status': entry.value.status.name,
          'interrupts': List<String>.from(entry.value.interrupts),
        },
    };
    context._emitEvent(
      Event(
        invocationId: ic.invocationId,
        author: name,
        branch: ic.branch,
        actions: EventActions(agentState: <String, Object?>{'nodes': nodes}),
      ),
    );
  }

  void _emitEndOfAgent(WorkflowContext context) {
    final InvocationContext? ic = context.invocationContext;
    if (ic == null || !ic.isResumable) {
      return;
    }
    context._emitEvent(
      Event(
        invocationId: ic.invocationId,
        author: name,
        branch: ic.branch,
        actions: EventActions(endOfAgent: true),
      ),
    );
  }

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) {
    late final StreamController<Event> controller;
    WorkflowContext? activeWorkflowContext;
    controller = StreamController<Event>(
      onListen: () {
        unawaited(
          _runAsyncStream(
            context: context,
            controller: controller,
            onContextCreated: (WorkflowContext wfCtx) {
              activeWorkflowContext = wfCtx;
            },
          ),
        );
      },
      onCancel: () {
        activeWorkflowContext?._cancel(
          AdkAbortException('Workflow event stream cancelled.'),
        );
      },
    );
    return controller.stream;
  }

  Future<void> _runAsyncStream({
    required InvocationContext context,
    required StreamController<Event> controller,
    required void Function(WorkflowContext wfCtx) onContextCreated,
  }) async {
    final WorkflowResult? previousResult = _rehydratedResultForContext(
      this,
      context,
    );
    final String workflowPath = _workflowRootPath(this, context);
    final ReplayManager replayManager = ReplayManager();
    final WorkflowContext workflowContext = WorkflowContext(
      invocationContext: context,
      input: context.userContent,
      outputs: previousResult == null
          ? null
          : Map<String, Object?>.from(previousResult.outputs),
      nodeStates: previousResult == null
          ? null
          : _copyNodeStates(previousResult.nodeStates),
      workflowRoot: workflowPath,
      onEvent: (Event event) {
        if (!controller.isClosed) {
          controller.add(event);
        }
      },
      replayManager: replayManager,
    );
    workflowContext.onNodeStateChange = () {
      workflowContext._checkpointPending = true;
    };
    onContextCreated(workflowContext);

    Object? executionError;
    StackTrace? executionStackTrace;
    try {
      // Emit initial checkpoint of recovered node states when workflow starts.
      _emitNodeCheckpoint(workflowContext);

      await _execute(workflowContext, previousResult: previousResult);
      _flushNodeCheckpoint(workflowContext);

      final Map<String, BaseNode> byName = <String, BaseNode>{
        for (final BaseNode node in nodes) node.name: node,
      };
      // Flush any deferred delegated dynamic children whose parent did not run
      // or complete through the normal emission hook.
      for (final String childKey
          in workflowContext._deferredChildContexts.keys.toList()) {
        final WorkflowContext? childCtx =
            workflowContext._deferredChildContexts.remove(childKey);
        _emitContextNodeEvent(
          workflowContext,
          childKey,
          nodeContext: childCtx,
          previousResult: previousResult,
          workflowPath: workflowPath,
        );
      }
      // Emit waiting-for-predecessor events for nodes that ended waiting.
      for (final MapEntry<String, NodeState> entry
          in workflowContext.nodeStates.entries) {
        final String key = entry.key;
        if (key == START ||
            workflowContext._emittedNodeKeys.contains(key) ||
            workflowContext._liveEmittedNodeKeys.contains(key) ||
            workflowContext.requestInputNodeKeys.contains(key)) {
          continue;
        }
        if (_isWaitingForPredecessorTrigger(entry.value, byName[key]) &&
            previousResult?.nodeStates[key]?.status != NodeStatus.waiting) {
          workflowContext._emittedNodeKeys.add(key);
          workflowContext._emitEvent(
            Event(
              invocationId: context.invocationId,
              author: key,
              branch: entry.value.branch ?? context.branch,
              isolationScope: context.isolationScope,
              nodeInfo: _nodeInfoForOutput(
                context,
                key,
                outputForKeys: entry.value.outputFor,
              ),
            ),
          );
        }
      }

      final bool hasPendingInterrupts = workflowContext.nodeStates.values.any(
        (NodeState state) => _hasUnresolvedWaitingInterrupts(state),
      );
      if (!hasPendingInterrupts && !workflowContext.isCancelled) {
        _emitEndOfAgent(workflowContext);
      }
    } catch (error, stackTrace) {
      executionError = error;
      executionStackTrace = stackTrace;
      _flushNodeCheckpoint(workflowContext);
    } finally {
      if (executionError != null && !controller.isClosed) {
        controller.addError(executionError, executionStackTrace);
      }
      if (!controller.isClosed) {
        await controller.close();
      }
    }
  }

  Future<void> _execute(
    WorkflowContext context, {
    WorkflowResult? previousResult,
  }) async {
    final Map<String, BaseNode> byName = <String, BaseNode>{
      for (final BaseNode node in nodes) node.name: node,
    };
    if (byName.length != nodes.length) {
      throw ArgumentError('Workflow node names must be unique.');
    }

    final Map<String, Set<String>> dependencies = _dependencies(byName);
    final Map<String, Set<String>> edgePredecessors = _edgePredecessors(byName);
    final Map<String, Set<String>> reachableFrom = _reachableFrom(byName);
    final Set<String> terminalNodeNames = _terminalNodeNames(dependencies);
    final Map<String, Set<String>> joinArrivals = <String, Set<String>>{};
    final Map<String, List<_QueuedTrigger>> triggerBuffer =
        <String, List<_QueuedTrigger>>{};
    _seedResumeInputs(context, byName);
    final Set<String> completed = <String>{
      START,
      for (final MapEntry<String, NodeState> entry
          in context.nodeStates.entries)
        if (_isCompletedNodeState(entry.value) && byName.containsKey(entry.key))
          entry.key,
    };
    context.outputs[START] = context.input;

    final InvocationContext? ic = context.invocationContext;
    final String? rootPath = ic != null ? _workflowRootPath(this, ic) : null;
    Map<String, int> recoveredSequenceIndices = const <String, int>{};
    if (ic != null &&
        context._replayManager != null &&
        rootPath != null) {
      final List<String> sequence = context._replayManager.scanWorkflowEvents(
        Context(ic),
        workflowPath: rootPath,
      );
      recoveredSequenceIndices = <String, int>{
        for (int i = 0; i < sequence.length; i += 1) sequence[i]: i,
      };
      for (final String completedName in completed) {
        if (completedName == START) {
          continue;
        }
        final String runId = context.nodeStates[completedName]?.runId ?? '1';
        context._replayManager.advanceSequence(
          rootPath,
          '$completedName@$runId',
        );
      }
    }

    final Set<String> pending = <String>{};
    for (final String name in byName.keys) {
      if (completed.contains(name)) {
        continue;
      }
      final BaseNode node = byName[name]!;
      final NodeState? state = context.nodeStates[name];
      if (_hasUnresolvedWaitingInterrupts(
        state,
        rerunOnResume:
            node.rerunOnResume &&
            context.nodeStates.values.any(
              (NodeState s) => s.parentKey == name && s.interrupts.isNotEmpty,
            ),
      )) {
        continue;
      }
      if (_isWaitingForPredecessorTrigger(state, node)) {
        continue;
      }
      if (_usesTriggerBuffer(node, edgePredecessors)) {
        final bool isInactive =
            state == null ||
            state.status == NodeStatus.inactive ||
            state.status == NodeStatus.failed;
        if (isInactive && dependencies[name]!.contains(START)) {
          triggerBuffer.putIfAbsent(name, () => <_QueuedTrigger>[]).add(
            _QueuedTrigger(
              input: context.outputs[START],
              branch: context.invocationContext?.branch,
            ),
          );
          pending.add(name);
        } else if (state?.status == NodeStatus.waiting &&
            (_rerunsWhileWaiting(node) || state!.resumeInputs.isNotEmpty)) {
          triggerBuffer.putIfAbsent(name, () => <_QueuedTrigger>[]).add(
            _QueuedTrigger(
              input:
                  state?.input ??
                  _nodeInput(
                    context: context,
                    dependencies: dependencies[name]!,
                    node: node,
                  ),
              branch: state?.branch ?? context.invocationContext?.branch,
            ),
          );
          pending.add(name);
        }
        continue;
      }
      pending.add(name);
    }
    final Set<String> active = edges.isEmpty
        ? byName.keys.toSet()
        : _initialActiveNodes(byName);
    for (final String completedNode in completed.toList()) {
      if (completedNode == START) {
        continue;
      }
      final Set<String> activatedTargets = _activateDownstream(
        context: context,
        fromNode: completedNode,
        route: context.nodeStates[completedNode]?.route,
        active: active,
        byName: byName,
        dependencies: dependencies,
        edgePredecessors: edgePredecessors,
        reachableFrom: reachableFrom,
        joinArrivals: joinArrivals,
        triggerBuffer: triggerBuffer,
        completed: completed,
        pending: pending,
        reactivateCompleted: false,
      );
      if (activatedTargets.isEmpty) {
        _markTerminalOutputOwner(context, completedNode);
      }
      if (context.outputs.containsKey(completedNode) ||
          context.nodeStates[completedNode]?.route != null) {
        _emitContextNodeEvent(
          context,
          completedNode,
          previousResult: previousResult,
          workflowPath: rootPath,
        );
      }
    }

    final int? concurrencyLimit = maxConcurrency;
    final int? effectiveLimit =
        (concurrencyLimit != null && concurrencyLimit > 0)
        ? concurrencyLimit
        : null;

    await _runEventDrivenLoop(
      context: context,
      byName: byName,
      dependencies: dependencies,
      edgePredecessors: edgePredecessors,
      reachableFrom: reachableFrom,
      terminalNodeNames: terminalNodeNames,
      joinArrivals: joinArrivals,
      triggerBuffer: triggerBuffer,
      pending: pending,
      completed: completed,
      active: active,
      concurrencyLimit: effectiveLimit,
      previousResult: previousResult,
      rootPath: rootPath,
      recoveredSequenceIndices: recoveredSequenceIndices,
    );

    if (context.isCancelled || context.invocationContext?.isAborted == true) {
      return;
    }

    await context._awaitDetachedDynamicChildren();
    _flushNodeCheckpoint(context);
    _validateSingleTerminalOutput(
      context,
      terminalNodeNames,
      workflowName: name,
    );
  }

  Future<void> _runEventDrivenLoop({
    required WorkflowContext context,
    required Map<String, BaseNode> byName,
    required Map<String, Set<String>> dependencies,
    required Map<String, Set<String>> edgePredecessors,
    required Map<String, Set<String>> reachableFrom,
    required Set<String> terminalNodeNames,
    required Map<String, Set<String>> joinArrivals,
    required Map<String, List<_QueuedTrigger>> triggerBuffer,
    required Set<String> pending,
    required Set<String> completed,
    required Set<String> active,
    required int? concurrencyLimit,
    required WorkflowResult? previousResult,
    required String? rootPath,
    required Map<String, int> recoveredSequenceIndices,
  }) async {
    final Map<String, _InFlightNodeTask> running =
        <String, _InFlightNodeTask>{};
    final Set<String> replayedInFlight = <String>{};

    while (pending.any(active.contains) || running.isNotEmpty) {
      if (context.invocationContext?.isAborted == true || context.isCancelled) {
        context._cancel(
          AdkAbortException(context.invocationContext?.onAbortSignal.reason),
        );
        return;
      }

      // Serialize concurrency when a task-mode agent node is waiting: do not
      // schedule further parallel branches. If nothing is in flight, the
      // workflow pauses until the task node is resumed.
      final bool waitingTaskAgent = _hasWaitingTaskAgent(context);
      if (waitingTaskAgent && running.isEmpty) {
        break;
      }

      if (!waitingTaskAgent &&
          !(recoveredSequenceIndices.isNotEmpty &&
              running.values.any((_InFlightNodeTask t) => t.isDone))) {
        final List<String> ready =
            pending
                .where(
                  (String name) => _isNodeReady(
                    name: name,
                    byName: byName,
                    dependencies: dependencies,
                    edgePredecessors: edgePredecessors,
                    reachableFrom: reachableFrom,
                    joinArrivals: joinArrivals,
                    triggerBuffer: triggerBuffer,
                    active: active,
                    pending: pending,
                    completed: completed,
                    running: running,
                    context: context,
                    recoveredSequenceIndices: recoveredSequenceIndices,
                  ),
                )
                .toList()
              ..sort();
        if (ready.isEmpty && running.isEmpty && pending.any(active.contains)) {
          if (_allPendingBlockedByWaiting(
            context: context,
            pending: pending,
            active: active,
            reachableFrom: reachableFrom,
          )) {
            break;
          }
          throw StateError(
            'Workflow graph has unresolved or cyclic dependencies.',
          );
        }

        final int activeLiveCount = running.keys
            .where((String key) => !replayedInFlight.contains(key))
            .length;
        int? remainingLiveSlots = concurrencyLimit == null
            ? null
            : concurrencyLimit - activeLiveCount;

        final List<String> held = <String>[];
        for (final String name in ready) {
          final NodeState? nodeState = context.nodeStates[name];
          final bool isReplayed =
              nodeState != null && _isCompletedNodeState(nodeState);
          if (_isHeldForReplay(
            context: context,
            name: name,
            joinArrivals: joinArrivals,
            triggerBuffer: triggerBuffer,
            recoveredSequenceIndices: recoveredSequenceIndices,
          )) {
            held.add(name);
            continue;
          }
          if (remainingLiveSlots != null) {
            if (!isReplayed) {
              if (remainingLiveSlots <= 0) {
                continue;
              }
              remainingLiveSlots -= 1;
            } else {
              replayedInFlight.add(name);
            }
          }
          pending.remove(name);
          final Set<String>? arrivals = joinArrivals[name];
          if (arrivals != null) {
            final Set<String>? reachable = reachableFrom[name];
            if (reachable != null && reachable.contains(name)) {
              arrivals.removeAll(reachable);
            } else {
              joinArrivals.remove(name);
            }
          }
          if (nodeState?.status == NodeStatus.waiting && rootPath != null) {
            final String runId = nodeState?.runId ?? '1';
            await context._replayManager?.releasePendingSequence(
              rootPath,
              '$name@$runId',
            );
          }
          running[name] = _InFlightNodeTask(
            name,
            _runReadyNode(
              context: context,
              byName: byName,
              dependencies: dependencies,
              triggerBuffer: triggerBuffer,
              terminalNodeNames: terminalNodeNames,
              name: name,
            ),
          );
        }

        // With nothing else in flight, nothing can release a held node, so
        // start one and let the replay barrier report any divergence.
        if (held.isNotEmpty && running.isEmpty) {
          final String name = held.first;
          final NodeState? nodeState = context.nodeStates[name];
          pending.remove(name);
          final Set<String>? arrivals = joinArrivals[name];
          if (arrivals != null) {
            final Set<String>? reachable = reachableFrom[name];
            if (reachable != null && reachable.contains(name)) {
              arrivals.removeAll(reachable);
            } else {
              joinArrivals.remove(name);
            }
          }
          if (nodeState?.status == NodeStatus.waiting && rootPath != null) {
            final String runId = nodeState?.runId ?? '1';
            await context._replayManager?.releasePendingSequence(
              rootPath,
              '$name@$runId',
            );
          }
          running[name] = _InFlightNodeTask(
            name,
            _runReadyNode(
              context: context,
              byName: byName,
              dependencies: dependencies,
              triggerBuffer: triggerBuffer,
              terminalNodeNames: terminalNodeNames,
              name: name,
            ),
          );
        }
      }

      // Coalesce all node starts (and prior-tick completions) into one
      // checkpoint per scheduler tick.
      if (!(recoveredSequenceIndices.isNotEmpty &&
          running.values.any((_InFlightNodeTask t) => t.isDone))) {
        _flushNodeCheckpoint(context);
      }
      if (running.isEmpty) {
        break;
      }

      final bool aborted = await _awaitFirstCompletedOrAbort(
        context: context,
        running: running,
      );
      if (aborted) {
        return;
      }

      final List<_InFlightNodeTask> settled = <_InFlightNodeTask>[
        for (final _InFlightNodeTask task in running.values)
          if (task.isDone) task,
      ];
      if (recoveredSequenceIndices.isNotEmpty && settled.length > 1) {
        // Stable sort by recovered chronological sequence order; ties/new
        // nodes keep their schedule insertion order in `running`.
        final Map<String, int> insertionOrder = <String, int>{
          for (int i = 0; i < settled.length; i += 1) settled[i].name: i,
        };
        settled.sort((_InFlightNodeTask a, _InFlightNodeTask b) {
          final String aRunId = context.nodeStates[a.name]?.runId ?? '1';
          final String bRunId = context.nodeStates[b.name]?.runId ?? '1';
          final int? aIdx = recoveredSequenceIndices['${a.name}@$aRunId'];
          final int? bIdx = recoveredSequenceIndices['${b.name}@$bRunId'];
          if (aIdx != null && bIdx != null) {
            return aIdx.compareTo(bIdx);
          }
          if (aIdx != null) {
            return -1;
          }
          if (bIdx != null) {
            return 1;
          }
          return insertionOrder[a.name]!.compareTo(insertionOrder[b.name]!);
        });
      }

      _TaskOutcome? firstFailure;
      for (final _InFlightNodeTask task in settled) {
        running.remove(task.name);
        replayedInFlight.remove(task.name);
        final _TaskOutcome outcome = task.outcome!;
        if (outcome.error != null) {
          if (firstFailure == null) {
            firstFailure = outcome;
            context._cancel(outcome.error!);
          }
          continue;
        }

        final _NodeRunResult result = outcome.result!;
        final bool completedNode = _recordNodeResult(
          context,
          result,
          nodeContext: result.nodeContext,
        );
        if (rootPath != null) {
          final String runId = context.nodeStates[result.name]?.runId ?? '1';
          context._replayManager?.advanceSequence(
            rootPath,
            '${result.name}@$runId',
          );
        }

        if (firstFailure != null) {
          if (completedNode) {
            _emitContextNodeEvent(
              context,
              result.name,
              nodeContext: result.nodeContext,
              previousResult: previousResult,
              workflowPath: rootPath,
            );
            completed.add(result.name);
          }
          continue;
        }

        if (!completedNode) {
          if (result.interruptIds.isEmpty &&
              (triggerBuffer[result.name]?.isNotEmpty ?? false)) {
            pending.add(result.name);
          }
          if (result.interruptIds.isNotEmpty ||
              !byName[result.name]!.waitForOutput) {
            _emitContextNodeEvent(
              context,
              result.name,
              nodeContext: result.nodeContext,
              previousResult: previousResult,
              workflowPath: rootPath,
            );
          }
          continue;
        }

        completed.add(result.name);
        final Set<String> activatedTargets = _activateDownstream(
          context: context,
          fromNode: result.name,
          route: result.route,
          active: active,
          byName: byName,
          dependencies: dependencies,
          edgePredecessors: edgePredecessors,
          reachableFrom: reachableFrom,
          joinArrivals: joinArrivals,
          triggerBuffer: triggerBuffer,
          completed: completed,
          pending: pending,
          reactivateCompleted: true,
        );
        if (activatedTargets.isEmpty) {
          _markTerminalOutputOwner(context, result.name);
        }
        _emitContextNodeEvent(
          context,
          result.name,
          nodeContext: result.nodeContext,
          previousResult: previousResult,
          workflowPath: rootPath,
        );
        if (triggerBuffer[result.name]?.isNotEmpty ?? false) {
          completed.remove(result.name);
          pending.add(result.name);
        }
      }

      if (firstFailure != null) {
        while (running.isNotEmpty) {
          final bool abortedDuringDrain = await _awaitFirstCompletedOrAbort(
            context: context,
            running: running,
          );
          if (abortedDuringDrain) {
            break;
          }
          final List<_InFlightNodeTask> drained = <_InFlightNodeTask>[
            for (final _InFlightNodeTask task in running.values)
              if (task.isDone) task,
          ];
          for (final _InFlightNodeTask sibling in drained) {
            running.remove(sibling.name);
            replayedInFlight.remove(sibling.name);
            final _TaskOutcome siblingOutcome = sibling.outcome!;
            if (siblingOutcome.error != null) {
              continue;
            }
            final _NodeRunResult res = siblingOutcome.result!;
            final bool siblingCompleted = _recordNodeResult(
              context,
              res,
              nodeContext: res.nodeContext,
            );
            if (siblingCompleted) {
              _emitContextNodeEvent(
                context,
                res.name,
                nodeContext: res.nodeContext,
                previousResult: previousResult,
                workflowPath: rootPath,
              );
              completed.add(res.name);
            }
          }
        }
        _flushNodeCheckpoint(context);
        Error.throwWithStackTrace(
          firstFailure.error!,
          firstFailure.stackTrace!,
        );
      }
    }
  }

  Future<bool> _awaitFirstCompletedOrAbort({
    required WorkflowContext context,
    required Map<String, _InFlightNodeTask> running,
  }) async {
    final AdkAbortSignal? abortSignal = context.invocationContext?.onAbortSignal;
    if (abortSignal != null &&
        (abortSignal.aborted || context.invocationContext?.isAborted == true)) {
      context._cancel(AdkAbortException(abortSignal.reason));
      return true;
    }

    Completer<void>? abortCompleter;
    void Function(Object?)? abortListener;
    if (abortSignal != null) {
      abortCompleter = Completer<void>();
      abortListener = (Object? _) {
        if (!abortCompleter!.isCompleted) {
          abortCompleter.complete();
        }
      };
      abortSignal.addListener(abortListener);
    }

    try {
      await Future.any<Object?>(<Future<Object?>>[
        for (final _InFlightNodeTask task in running.values) task.future,
        if (abortCompleter != null) abortCompleter.future,
      ]);
    } finally {
      if (abortSignal != null && abortListener != null) {
        abortSignal.removeListener(abortListener);
      }
    }

    if (abortSignal != null &&
        (abortSignal.aborted || context.invocationContext?.isAborted == true)) {
      context._cancel(AdkAbortException(abortSignal.reason));
      return true;
    }
    return false;
  }

  Map<String, Set<String>> _edgePredecessors(Map<String, BaseNode> byName) {
    final Map<String, Set<String>> preds = <String, Set<String>>{
      for (final String name in byName.keys) name: <String>{},
    };
    for (final Edge edge in edges) {
      if (edge.fromNode != START && preds.containsKey(edge.toNode)) {
        preds[edge.toNode]!.add(edge.fromNode);
      }
    }
    return preds;
  }

  Map<String, Set<String>> _reachableFrom(Map<String, BaseNode> byName) {
    final Map<String, Set<String>> adj = <String, Set<String>>{
      for (final String name in byName.keys) name: <String>{},
    };
    for (final BaseNode node in byName.values) {
      for (final String dep in node.dependsOn) {
        if (adj.containsKey(dep)) {
          adj[dep]!.add(node.name);
        }
      }
    }
    for (final Edge edge in edges) {
      if (edge.fromNode != START && adj.containsKey(edge.fromNode)) {
        adj[edge.fromNode]!.add(edge.toNode);
      }
    }
    final Map<String, Set<String>> reachable = <String, Set<String>>{};
    for (final String start in byName.keys) {
      final Set<String> visited = <String>{};
      final List<String> queue = <String>[...adj[start]!];
      while (queue.isNotEmpty) {
        final String current = queue.removeLast();
        if (visited.add(current)) {
          queue.addAll(adj[current] ?? const <String>{});
        }
      }
      reachable[start] = visited;
    }
    return reachable;
  }

  bool _isHeldForReplay({
    required WorkflowContext context,
    required String name,
    required Map<String, Set<String>> joinArrivals,
    required Map<String, List<Object?>> triggerBuffer,
    required Map<String, int> recoveredSequenceIndices,
  }) {
    final ReplaySequenceBarrier? barrier =
        context._replayManager?.sequenceBarrier;
    if (barrier == null || joinArrivals.isEmpty) {
      return false;
    }
    final NodeState? nodeState = context.nodeStates[name];
    final bool hasPriorStaticRun =
        (nodeState?.runCounter ?? 0) >= 1 || context.outputs.containsKey(name);
    if (!hasPriorStaticRun) {
      return false;
    }
    final int nextRunId = (nodeState?.runCounter ?? 0) + 1;
    final String rerunKey = '$name@$nextRunId';
    int rerunIndex =
        recoveredSequenceIndices[rerunKey] ?? recoveredSequenceIndices.length;
    if (barrier.pending.contains(rerunKey)) {
      final bool hasUnresolvedInterrupts =
          nodeState != null && nodeState.interrupts.isNotEmpty;
      final bool isRecorded = recoveredSequenceIndices.containsKey(rerunKey);
      if (!isRecorded || hasUnresolvedInterrupts) {
        rerunIndex = recoveredSequenceIndices.length;
      }
    }
    for (final MapEntry<String, Set<String>> entry in joinArrivals.entries) {
      if (!entry.value.contains(name)) {
        continue;
      }
      final String joinName = entry.key;
      final int joinRunId =
          (context.nodeStates[joinName]?.runCounter ?? 0) +
          (triggerBuffer[joinName]?.length ?? 0) +
          1;
      final int joinIndex =
          recoveredSequenceIndices['$joinName@$joinRunId'] ??
          recoveredSequenceIndices.length;
      if (joinIndex < rerunIndex) {
        return true;
      }
    }
    return false;
  }

  bool _isNodeReady({
    required String name,
    required Map<String, BaseNode> byName,
    required Map<String, Set<String>> dependencies,
    required Map<String, Set<String>> edgePredecessors,
    required Map<String, Set<String>> reachableFrom,
    required Map<String, Set<String>> joinArrivals,
    required Map<String, List<_QueuedTrigger>> triggerBuffer,
    required Set<String> active,
    required Set<String> pending,
    required Set<String> completed,
    required Map<String, _InFlightNodeTask> running,
    WorkflowContext? context,
    Map<String, int> recoveredSequenceIndices = const <String, int>{},
  }) {
    if (!active.contains(name)) {
      return false;
    }
    final BaseNode node = byName[name]!;
    if (_usesTriggerBuffer(node, edgePredecessors)) {
      return !running.containsKey(name) &&
          (triggerBuffer[name]?.isNotEmpty ?? false);
    }
    if (node.requiresAllPredecessors) {
      final Set<String> arrivals = joinArrivals[name] ?? const <String>{};
      final Set<String> edgePreds = edgePredecessors[name] ?? const <String>{};
      for (final String p in dependencies[name]!) {
        if (p == START) {
          continue;
        }
        final bool heldForReplay =
            context != null &&
            edgePreds.contains(p) &&
            arrivals.contains(p) &&
            !running.containsKey(p) &&
            _isHeldForReplay(
              context: context,
              name: p,
              joinArrivals: joinArrivals,
              triggerBuffer: triggerBuffer,
              recoveredSequenceIndices: recoveredSequenceIndices,
            );
        if (!heldForReplay && !completed.contains(p)) {
          return false;
        }
        if (edgePreds.contains(p) && !arrivals.contains(p)) {
          return false;
        }
        if (running.containsKey(p) ||
            (!heldForReplay && pending.contains(p) && active.contains(p))) {
          return false;
        }
      }
      return true;
    }

    for (final String dep in node.dependsOn) {
      if (!completed.contains(dep)) {
        return false;
      }
    }
    final Set<String> reachable = reachableFrom[name] ?? const <String>{};
    for (final String pred in edgePredecessors[name] ?? const <String>{}) {
      if (reachable.contains(pred)) {
        // Loop back-edge: do not block initial execution on a downstream loop body node.
        continue;
      }
      final bool predHasUnconditionalEdge = edges.any(
        (Edge e) => e.fromNode == pred && e.toNode == name && e.route == null,
      );
      if (!predHasUnconditionalEdge) {
        continue;
      }
      final bool predInFlight =
          running.containsKey(pred) ||
          (pending.contains(pred) && active.contains(pred));
      if (predInFlight || !completed.contains(pred)) {
        return false;
      }
    }
    return true;
  }

  // Whether any task-mode agent node in this graph is currently waiting.
  //
  // Task-mode agents are multi-turn and pause for user input. While one is
  // waiting, the scheduler stops dispatching further parallel branches so the
  // suspended task keeps exclusive control of the conversation.
  bool _allPendingBlockedByWaiting({
    required WorkflowContext context,
    required Set<String> pending,
    required Set<String> active,
    required Map<String, Set<String>> reachableFrom,
  }) {
    final List<String> waitingNodes = context.nodeStates.entries
        .where((MapEntry<String, NodeState> e) => e.value.status == NodeStatus.waiting)
        .map((MapEntry<String, NodeState> e) => e.key)
        .toList();
    if (waitingNodes.isEmpty) {
      return false;
    }
    for (final String nodeName in pending) {
      if (!active.contains(nodeName)) {
        continue;
      }
      final bool blockedByWaiting = waitingNodes.any(
        (String w) => w == nodeName || (reachableFrom[w]?.contains(nodeName) ?? false),
      );
      if (!blockedByWaiting) {
        return false;
      }
    }
    return true;
  }

  bool _hasWaitingTaskAgent(WorkflowContext context) {
    for (final BaseNode node in nodes) {
      if (node is AgentNode &&
          node.agent is LlmAgent &&
          (node.agent as LlmAgent).mode == 'task') {
        final NodeState? state = context.nodeStates[node.name];
        if (state != null && state.status == NodeStatus.waiting) {
          return true;
        }
      }
    }
    return false;
  }

  Future<_NodeRunResult> _runReadyNode({
    required WorkflowContext context,
    required Map<String, BaseNode> byName,
    required Map<String, Set<String>> dependencies,
    required Map<String, List<_QueuedTrigger>> triggerBuffer,
    required Set<String> terminalNodeNames,
    required String name,
  }) async {
    final BaseNode node = byName[name]!;
    if (node is RequestInput) {
      context.requestInputNodeKeys.add(name);
    }
    final List<_QueuedTrigger>? queuedTriggers = triggerBuffer[name];
    final _QueuedTrigger? trigger =
        (queuedTriggers != null && queuedTriggers.isNotEmpty)
        ? queuedTriggers.removeAt(0)
        : null;
    if (queuedTriggers != null && queuedTriggers.isEmpty) {
      triggerBuffer.remove(name);
    }
    final Object? nodeInput = trigger != null
        ? trigger.input
        : _nodeInput(
            context: context,
            dependencies: dependencies[name]!,
            node: node,
          );
    final NodeState? existingState = context.nodeStates[name];
    if (trigger != null && trigger.branch != null) {
      (existingState ??
              context.nodeStates.putIfAbsent(name, NodeState.new))
          .branch ??= trigger.branch;
    } else if (node.requiresAllPredecessors && dependencies[name]!.isNotEmpty) {
      final List<BranchPath> branchPaths = <BranchPath>[
        for (final String dep in dependencies[name]!)
          BranchPath.fromString(
            dep == START
                ? (context.invocationContext?.branch ?? '')
                : (context.nodeStates[dep]?.branch ??
                      context.invocationContext?.branch ??
                      ''),
          ),
      ];
      final String commonBranch = BranchPath.commonPrefix(branchPaths).toString();
      if (commonBranch.isNotEmpty) {
        (existingState ??
                context.nodeStates.putIfAbsent(name, NodeState.new))
            .branch ??= commonBranch;
      }
    }
    final NodeState? state = context.nodeStates[name];
    final WorkflowContext nodeContext = context._childExecutionContext(
      resumeInputs: state?.resumeInputs.isNotEmpty == true
          ? Map<String, Object?>.from(state!.resumeInputs)
          : const <String, Object?>{},
    ).._currentNodeIsTerminal = terminalNodeNames.contains(name);
    try {
      final Object? output = await _runNodeWithRetry(
        context: nodeContext,
        node: node,
        nodeInput: nodeInput,
      );
      return _resultFromRawNodeOutput(node, output, context: nodeContext);
    } on NodeInterruptedError catch (error) {
      return _NodeRunResult(
        name: name,
        output: null,
        nodeContext: nodeContext,
        interruptIds: <String>{
          ...nodeContext.interruptIds,
          ...error.interruptIds,
        },
        waiting: true,
      );
    } finally {
      nodeContext._callerFinished = true;
    }
  }

  void _seedResumeInputs(
    WorkflowContext context,
    Map<String, BaseNode> byName,
  ) {
    if (context.resumeInputs.isEmpty) {
      return;
    }
    for (final MapEntry<String, NodeState> entry
        in context.nodeStates.entries) {
      final BaseNode? node = byName[entry.key];
      if (node == null) {
        continue;
      }
      final NodeState state = entry.value;
      if (state.status != NodeStatus.waiting || state.interrupts.isEmpty) {
        continue;
      }
      if (!_seedNodeResumeInputs(
        state,
        context.resumeInputs,
        rerunOnResume: node.rerunOnResume,
      )) {
        continue;
      }
      if (state.interrupts.isEmpty && !node.rerunOnResume) {
        context.outputs[entry.key] = _outputFromResumeInputs(
          state.resumeInputs,
        );
        state.status = NodeStatus.completed;
        state.resumeInputs.clear();
      }
    }
  }

  Map<String, Set<String>> _dependencies(Map<String, BaseNode> byName) {
    final Map<String, Set<String>> dependencies = <String, Set<String>>{
      for (final BaseNode node in nodes) node.name: node.dependsOn.toSet(),
    };
    for (final Edge edge in edges) {
      if (!byName.containsKey(edge.toNode)) {
        throw ArgumentError('Unknown workflow edge target: ${edge.toNode}');
      }
      _validateChatModeEdge(edge, byName);
      if (edge.fromNode == START) {
        dependencies[edge.toNode]!.add(START);
        continue;
      }
      if (!byName.containsKey(edge.fromNode)) {
        throw ArgumentError('Unknown workflow edge source: ${edge.fromNode}');
      }
      dependencies[edge.toNode]!.add(edge.fromNode);
    }
    return dependencies;
  }

  Set<String> _initialActiveNodes(Map<String, BaseNode> byName) {
    final Set<String> targets = <String>{};
    final Set<String> startTargets = <String>{};
    for (final Edge edge in edges) {
      targets.add(edge.toNode);
      if (edge.fromNode == START) {
        startTargets.add(edge.toNode);
      }
    }
    return <String>{
      for (final BaseNode node in byName.values)
        if (!targets.contains(node.name) || startTargets.contains(node.name))
          node.name,
    };
  }

  Set<String> _terminalNodeNames(Map<String, Set<String>> dependencies) {
    final Set<String> nonTerminal = <String>{};
    for (final Edge edge in edges) {
      if (edge.fromNode != START) {
        nonTerminal.add(edge.fromNode);
      }
    }
    for (final Set<String> nodeDependencies in dependencies.values) {
      nonTerminal.addAll(nodeDependencies);
    }
    return <String>{
      for (final BaseNode node in nodes)
        if (!nonTerminal.contains(node.name)) node.name,
    };
  }

  Set<String> _activateDownstream({
    required WorkflowContext context,
    required String fromNode,
    required Object? route,
    required Set<String> active,
    required Map<String, BaseNode> byName,
    required Map<String, Set<String>> dependencies,
    required Map<String, Set<String>> edgePredecessors,
    required Map<String, Set<String>> reachableFrom,
    required Map<String, Set<String>> joinArrivals,
    required Map<String, List<_QueuedTrigger>> triggerBuffer,
    required Set<String> completed,
    required Set<String> pending,
    required bool reactivateCompleted,
  }) {
    final Set<String> activatedTargets = resolveNextPendingNodes(
      edges,
      fromNode,
      routesToMatch: route,
    ).toSet();
    active.addAll(activatedTargets);
    for (final String target in activatedTargets) {
      final BaseNode? targetNode = byName[target];
      if (targetNode == null) {
        continue;
      }
      if (_usesTriggerBuffer(targetNode, edgePredecessors)) {
        final NodeState? targetState = context.nodeStates[target];
        final bool isTargetInactive =
            targetState == null ||
            targetState.status == NodeStatus.inactive ||
            targetState.status == NodeStatus.failed;
        if (reactivateCompleted || isTargetInactive) {
          triggerBuffer.putIfAbsent(target, () => <_QueuedTrigger>[]).add(
            _QueuedTrigger(
              input: context.outputs[fromNode],
              branch:
                  context.nodeStates[fromNode]?.branch ??
                  context.invocationContext?.branch,
            ),
          );
          completed.remove(target);
          pending.add(target);
        }
        continue;
      }
      if (targetNode.requiresAllPredecessors) {
        joinArrivals.putIfAbsent(target, () => <String>{}).add(fromNode);
      }
      if (reactivateCompleted && completed.contains(target)) {
        if (!targetNode.requiresAllPredecessors) {
          completed.remove(target);
          pending.add(target);
          for (final MapEntry<String, Set<String>> entry
              in joinArrivals.entries) {
            final Set<String>? reachable = reachableFrom[entry.key];
            if (reachable == null ||
                !reachable.contains(entry.key) ||
                reachable.contains(target)) {
              entry.value.remove(target);
            }
          }
        } else {
          final Set<String> arrivals = joinArrivals[target] ?? const <String>{};
          final Set<String> edgePreds =
              edgePredecessors[target] ?? const <String>{};
          final bool allArrived = dependencies[target]!.every(
            (String p) =>
                p == START ||
                (completed.contains(p) &&
                    (!edgePreds.contains(p) || arrivals.contains(p))),
          );
          if (allArrived) {
            completed.remove(target);
            pending.add(target);
          }
        }
      }
    }
    return activatedTargets;
  }

  Object? _nodeInput({
    required WorkflowContext context,
    required Set<String> dependencies,
    BaseNode? node,
  }) {
    if (dependencies.isEmpty) {
      return context.input;
    }
    if (dependencies.length == 1 && node is! JoinNode) {
      return context.outputs[dependencies.single];
    }
    return <String, Object?>{
      for (final String dependency in dependencies)
        dependency: context.outputs[dependency],
    };
  }
}

class _QueuedTrigger {
  _QueuedTrigger({required this.input, this.branch});

  final Object? input;
  final String? branch;
}

class _InFlightNodeTask {
  _InFlightNodeTask(this.name, Future<_NodeRunResult> taskFuture) {
    future = taskFuture.then(
      (_NodeRunResult result) {
        outcome = _TaskOutcome.success(result);
        return outcome!;
      },
      onError: (Object error, StackTrace stackTrace) {
        outcome = _TaskOutcome.failure(name, error, stackTrace);
        return outcome!;
      },
    );
  }

  final String name;
  _TaskOutcome? outcome;
  late final Future<_TaskOutcome> future;

  bool get isDone => outcome != null;
}

WorkflowResult? _rehydratedResultForContext(
  Workflow workflow,
  InvocationContext context,
) {
  final bool hasUserFunctionResponse = context.session.events.any(
    (Event event) =>
        event.invocationId == context.invocationId &&
        event.author == 'user' &&
        event.getFunctionResponses().isNotEmpty,
  );
  if (!context.isResumable && !hasUserFunctionResponse) {
    return null;
  }
  final String rootPath = _workflowRootPath(workflow, context);
  final bool hasWorkflowEvents = context.session.events.any((Event event) {
    return event.invocationId == context.invocationId &&
        _isWorkflowNodePath(event.nodeInfo.path, rootPath);
  });
  if (!hasWorkflowEvents) {
    return null;
  }
  return workflow.rehydrateResultFromEvents(
    context.session.events,
    invocationId: context.invocationId,
    workflowPath: rootPath,
  );
}

