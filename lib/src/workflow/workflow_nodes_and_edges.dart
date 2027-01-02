part of 'workflow.dart';

/// Base class for node-based workflow units.
abstract class BaseNode {
  /// Creates a workflow node.
  BaseNode({
    required this.name,
    this.description = '',
    List<String>? dependsOn,
    this.rerunOnResume = false,
    this.waitForOutput = false,
    this.retryConfig,
    this.timeout,
    this.outputSchema,
  }) : dependsOn = dependsOn ?? const <String>[];

  /// Stable node name.
  final String name;

  /// Human-readable node description.
  final String description;

  /// Names of predecessor nodes that must finish before this node runs.
  final List<String> dependsOn;

  /// Whether the node should rerun after resume.
  final bool rerunOnResume;

  /// Whether the workflow should wait for this output before proceeding.
  final bool waitForOutput;

  /// Optional retry configuration.
  ///
  /// For parallel workers ([ParallelWorker] or [Node] subclasses with
  /// `parallelWorker: true`), [retryConfig] applies per item and never retries
  /// a failure of the worker as a whole (such as its [timeout]).
  RetryConfig? retryConfig;

  /// Optional per-attempt timeout.
  final Duration? timeout;

  /// Optional output schema or type hint (such as [Uint8List]) for node output.
  final Object? outputSchema;

  /// Whether this node requires all predecessor nodes to complete before running.
  bool get requiresAllPredecessors => false;

  /// Validates outgoing [edges] originating from this node during graph validation.
  void validateOutgoingEdges(List<Edge> edges) {}

  /// Runs this node with [nodeInput].
  FutureOr<Object?> run(WorkflowContext context, Object? nodeInput);
}

/// Node designed for subclassing.
abstract class Node extends BaseNode {
  /// Creates a subclassable workflow node.
  Node({
    required super.name,
    super.description,
    super.dependsOn,
    bool? rerunOnResume,
    super.waitForOutput,
    super.retryConfig,
    super.timeout,
    super.outputSchema,
    this.parallelWorker = false,
    this.maxParallelWorkers,
  }) : _rerunOnResumeExplicit = rerunOnResume != null,
       _itemRerunOnResume = rerunOnResume ?? false,
       super(rerunOnResume: parallelWorker ? true : (rerunOnResume ?? false)) {
    if (maxParallelWorkers != null && maxParallelWorkers! < 1) {
      throw WorkflowConfigurationError(
        'maxParallelWorkers must be greater than or equal to 1.',
      );
    }
    if (maxParallelWorkers != null && !parallelWorker) {
      throw WorkflowConfigurationError(
        'maxParallelWorkers cannot be set when parallelWorker is false.',
      );
    }
  }

  /// Whether each item in an input list should be executed in parallel.
  final bool parallelWorker;

  /// Optional upper bound on concurrent item executions when [parallelWorker] is true.
  final int? maxParallelWorkers;

  final bool _rerunOnResumeExplicit;
  final bool _itemRerunOnResume;

  /// Whether each item reruns on resume, preserved independently from [parallelWorker].
  bool get itemRerunOnResume => _itemRerunOnResume;

  /// Whether [rerunOnResume] was explicitly specified at construction time.
  bool get hasExplicitRerunOnResume => _rerunOnResumeExplicit;

  /// Resolves the `rerunOnResume` value to pass to a cloned [Node] when
  /// [rerunOnResumeOverride] is not provided, preserving [itemRerunOnResume]
  /// across `parallelWorker` wrapping and unwrapping.
  bool? resolveClonedRerunOnResume({
    bool? rerunOnResumeOverride,
    bool? nextParallelWorker,
  }) {
    if (rerunOnResumeOverride != null) {
      return rerunOnResumeOverride;
    }
    final bool effectiveItem = parallelWorker
        ? _itemRerunOnResume
        : rerunOnResume;
    if (!_rerunOnResumeExplicit) {
      // Keep unset rerunOnResume unmarked when unwrapping or cloning.
      return effectiveItem ? true : null;
    }
    return effectiveItem;
  }
}

/// Function-backed workflow node.
class FunctionNode extends BaseNode {
  /// Creates a function-backed node.
  ///
  /// When [requireConfirmation] is configured (not `null` and not `false`) or
  /// [authConfig] is provided, [rerunOnResume] defaults to `true` and cannot be
  /// `false`.
  FunctionNode({
    required this.function,
    required super.name,
    super.description,
    super.dependsOn,
    bool? rerunOnResume,
    super.waitForOutput,
    super.retryConfig,
    super.timeout,
    super.outputSchema,
    this.requireConfirmation = false,
    this.authConfig,
  }) : super(
         rerunOnResume:
             rerunOnResume ??
             (_hasConfirmationFlag(requireConfirmation) || authConfig != null),
       ) {
    if (requireConfirmation != null &&
        requireConfirmation is! bool &&
        requireConfirmation is! Function) {
      throw WorkflowConfigurationError(
        'requireConfirmation must be a bool or Function.',
      );
    }
    if (_hasConfirmationFlag(requireConfirmation) && rerunOnResume == false) {
      throw WorkflowConfigurationError(
        'FunctionNode with require_confirmation requires '
        'rerun_on_resume=True. The node must rerun after confirmation is '
        'provided.',
      );
    }
    if (authConfig != null && rerunOnResume == false) {
      throw WorkflowConfigurationError(
        'FunctionNode with auth_config requires rerun_on_resume=True. The '
        'node must rerun after credentials are provided.',
      );
    }
  }

  /// Function invoked for this node.
  final WorkflowFunction function;

  /// Whether this node requires user confirmation (`bool` or predicate `Function`).
  final Object? requireConfirmation;

  /// Optional auth configuration required before executing this node.
  final AuthConfig? authConfig;

  @override
  FutureOr<Object?> run(WorkflowContext context, Object? nodeInput) {
    return _executeFunctionNode(this, context, nodeInput);
  }
}

bool _hasConfirmationFlag(Object? requireConfirmation) {
  return requireConfirmation != null && requireConfirmation != false;
}

FutureOr<Object?> _executeFunctionNode(
  FunctionNode node,
  WorkflowContext context,
  Object? nodeInput,
) async {
  bool resumedConfirmation = false;
  if (_hasConfirmationFlag(node.requireConfirmation)) {
    final String interruptId = confirmationInterruptId(context.nodePath);
    final Object? confResponse = context.resumeInputs[interruptId];
    if (confResponse != null) {
      resumedConfirmation = true;
      context.toolConfirmation = _parseWorkflowToolConfirmation(confResponse);
    }
    if (context.toolConfirmation != null) {
      if (context.toolConfirmation!.confirmed != true) {
        return Event(
          invocationId: context.invocationContext?.invocationId ?? '',
          author: node.name,
          output: <String, Object?>{'error': 'This tool call is rejected.'},
        );
      }
    } else {
      final bool needsConfirmation = await _evaluateRequireConfirmation(
        node.requireConfirmation,
        context,
        nodeInput,
      );
      if (needsConfirmation) {
        final Map<String, Object?> payloadArgs = _confirmationArgsFromInput(
          nodeInput,
        );
        return RequestInput(
          interruptId: interruptId,
          message: 'Please approve or reject the tool call ${node.name}().',
          payload: <String, Object?>{
            'tool_name': node.name,
            'args': payloadArgs,
          },
          responseSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'hint': <String, Object?>{'type': 'string'},
              'confirmed': <String, Object?>{'type': 'boolean'},
              'payload': <String, Object?>{},
            },
          },
        );
      }
    }
  }

  final Object? result = await node.function(context, nodeInput);
  if (result == null &&
      (resumedConfirmation ||
          (context.resumeInputs.isNotEmpty &&
              context.invocationContext != null &&
              !node.waitForOutput)) &&
      !context._hasDirectOutput &&
      context.route == null) {
    return Event(
      invocationId: context.invocationContext?.invocationId ?? '',
      author: node.name,
    );
  }
  return result;
}

ToolConfirmation _parseWorkflowToolConfirmation(Object? response) {
  if (response is ToolConfirmation) {
    return response;
  }
  if (response is bool) {
    return ToolConfirmation(confirmed: response);
  }
  if (response is Map) {
    final Object? confirmedValue = response['confirmed'];
    if (confirmedValue != null && confirmedValue is! bool) {
      throw WorkflowDataError(
        'Invalid tool confirmation response: $response',
      );
    }
    final Object? hintValue = response['hint'];
    if (hintValue != null && hintValue is! String) {
      throw WorkflowDataError(
        'Invalid tool confirmation response: $response',
      );
    }
    return ToolConfirmation(
      confirmed: confirmedValue as bool? ?? false,
      hint: hintValue as String?,
      payload: response['payload'],
    );
  }
  throw WorkflowDataError(
    'A tool confirmation response must be a ToolConfirmation payload, '
    'but got ${response.runtimeType}.',
  );
}

Future<bool> _evaluateRequireConfirmation(
  Object? requireConfirmation,
  WorkflowContext context,
  Object? nodeInput,
) async {
  if (requireConfirmation is bool) {
    return requireConfirmation;
  }
  if (requireConfirmation is Function) {
    Object? rawResult;
    if (requireConfirmation is FutureOr<Object?> Function(
      WorkflowContext,
      Object?,
    )) {
      rawResult = await requireConfirmation(context, nodeInput);
    } else if (requireConfirmation is FutureOr<Object?> Function(
      WorkflowContext,
    )) {
      rawResult = await requireConfirmation(context);
    } else if (requireConfirmation is FutureOr<Object?> Function()) {
      rawResult = await requireConfirmation();
    } else {
      try {
        rawResult = await Function.apply(
          requireConfirmation,
          <Object?>[context, nodeInput],
        );
      } on NoSuchMethodError {
        try {
          rawResult = await Function.apply(
            requireConfirmation,
            <Object?>[nodeInput],
          );
        } on NoSuchMethodError {
          rawResult = await Function.apply(requireConfirmation, const <Object?>[]);
        }
      }
    }
    if (rawResult is bool) {
      return rawResult;
    }
    if (rawResult is String) {
      return rawResult.isNotEmpty;
    }
    if (rawResult is num) {
      return rawResult != 0;
    }
    if (rawResult is Iterable) {
      return rawResult.isNotEmpty;
    }
    if (rawResult is Map) {
      return rawResult.isNotEmpty;
    }
    return rawResult != null;
  }
  return false;
}

Map<String, Object?> _confirmationArgsFromInput(Object? nodeInput) {
  if (nodeInput == null || nodeInput is Content) {
    return <String, Object?>{};
  }
  if (nodeInput is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in nodeInput.entries)
        '${entry.key}': _jsonSafeConfirmationValue(entry.value),
    };
  }
  return <String, Object?>{
    'node_input': _jsonSafeConfirmationValue(nodeInput),
  };
}

Object? _jsonSafeConfirmationValue(Object? value) {
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  if (value is List) {
    return value.map(_jsonSafeConfirmationValue).toList(growable: false);
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _jsonSafeConfirmationValue(entry.value),
    };
  }
  try {
    return (value as dynamic).toJson();
  } catch (_) {
    return '$value';
  }
}

/// Convenience wrapper matching Python's `node(...)` helper.
FunctionNode node(
  WorkflowFunction function, {
  required String name,
  String description = '',
  List<String>? dependsOn,
  bool? rerunOnResume,
  bool? waitForOutput,
  RetryConfig? retryConfig,
  Duration? timeout,
  Object? outputSchema,
  Object? requireConfirmation,
  AuthConfig? authConfig,
}) {
  return buildNode(
        function,
        name: name,
        description: description,
        dependsOn: dependsOn,
        rerunOnResume: rerunOnResume,
        waitForOutput: waitForOutput,
        retryConfig: retryConfig,
        timeout: timeout,
        outputSchema: outputSchema,
        requireConfirmation: requireConfirmation,
        authConfig: authConfig,
      )
      as FunctionNode;
}

/// Converts a workflow-compatible object into a [BaseNode].
///
/// Supports existing [BaseNode] instances, [BaseTool] values, [BaseAgent]
/// values, and [WorkflowFunction] callbacks.
///
/// Throws an [UnsupportedError] when overriding an existing node is requested,
/// a [WorkflowConfigurationError] for invalid `requireConfirmation` or
/// `authConfig` settings, and an [ArgumentError] for unsupported values.
BaseNode buildNode(
  Object nodeLike, {
  String? name,
  String description = '',
  List<String>? dependsOn,
  bool? rerunOnResume,
  bool? waitForOutput,
  RetryConfig? retryConfig,
  Duration? timeout,
  Object? outputSchema,
  Object? requireConfirmation,
  AuthConfig? authConfig,
}) {
  if (nodeLike == START) {
    if (_hasConfirmationFlag(requireConfirmation) || authConfig != null) {
      throw WorkflowConfigurationError(
        'require_confirmation and auth_config are not supported on START.',
      );
    }
  }
  if (nodeLike is NodeTool) {
    return buildNode(
      nodeLike.node,
      name: name,
      description: description,
      dependsOn: dependsOn,
      rerunOnResume: rerunOnResume,
      waitForOutput: waitForOutput,
      retryConfig: retryConfig,
      timeout: timeout,
      outputSchema: outputSchema,
      requireConfirmation: requireConfirmation,
      authConfig: authConfig,
    );
  }
  if (nodeLike is BaseNode) {
    if (nodeLike is FunctionNode) {
      final Object? effectiveConfirmation =
          requireConfirmation ?? nodeLike.requireConfirmation;
      final AuthConfig? effectiveAuthConfig = authConfig ?? nodeLike.authConfig;
      if (_hasConfirmationFlag(effectiveConfirmation) &&
          rerunOnResume == false) {
        throw WorkflowConfigurationError(
          'FunctionNode with require_confirmation requires '
          'rerun_on_resume=True. The node must rerun after confirmation is '
          'provided.',
        );
      }
      if (effectiveAuthConfig != null && rerunOnResume == false) {
        throw WorkflowConfigurationError(
          'FunctionNode with auth_config requires rerun_on_resume=True. The '
          'node must rerun after credentials are provided.',
        );
      }
    } else {
      if (_hasConfirmationFlag(requireConfirmation)) {
        throw WorkflowConfigurationError(
          'require_confirmation is only supported on FunctionNode, got '
          '${nodeLike.runtimeType}.',
        );
      }
      if (authConfig != null) {
        throw WorkflowConfigurationError(
          'auth_config is only supported on FunctionNode, got '
          '${nodeLike.runtimeType}.',
        );
      }
      if (nodeLike is ToolNode && rerunOnResume == false) {
        throw WorkflowConfigurationError(
          'ToolNode requires rerun_on_resume=True.',
        );
      }
    }
    if (name == null &&
        description.isEmpty &&
        dependsOn == null &&
        rerunOnResume == null &&
        waitForOutput == null &&
        retryConfig == null &&
        timeout == null &&
        outputSchema == null &&
        authConfig == null &&
        (requireConfirmation == null ||
            (nodeLike is! FunctionNode && requireConfirmation == false))) {
      return nodeLike;
    }
    throw UnsupportedError(
      'Cannot override fields for existing node `${nodeLike.name}`.',
    );
  }
  if (nodeLike is BaseTool) {
    if (_hasConfirmationFlag(requireConfirmation)) {
      throw WorkflowConfigurationError(
        'require_confirmation is only supported on FunctionNode, got '
        '${nodeLike.runtimeType}.',
      );
    }
    if (authConfig != null) {
      throw WorkflowConfigurationError(
        'auth_config is only supported on FunctionNode, got '
        '${nodeLike.runtimeType}.',
      );
    }
    if (rerunOnResume == false) {
      throw WorkflowConfigurationError(
        'ToolNode requires rerun_on_resume=True.',
      );
    }
    return ToolNode(
      tool: nodeLike,
      name: name,
      description: description,
      dependsOn: dependsOn,
      rerunOnResume: rerunOnResume ?? true,
      waitForOutput: waitForOutput ?? false,
      retryConfig: retryConfig,
      timeout: timeout,
      outputSchema: outputSchema,
    );
  }
  if (nodeLike is BaseAgent) {
    if (_hasConfirmationFlag(requireConfirmation)) {
      throw WorkflowConfigurationError(
        'require_confirmation is only supported on FunctionNode, got '
        '${nodeLike.runtimeType}.',
      );
    }
    if (authConfig != null) {
      throw WorkflowConfigurationError(
        'auth_config is only supported on FunctionNode, got '
        '${nodeLike.runtimeType}.',
      );
    }
    if (nodeLike is LlmAgent && nodeLike.parallelWorker) {
      final int? maxParallelWorkers = nodeLike.maxParallelWorkers;
      final LlmAgent innerAgent = nodeLike.clone(
        update: <String, Object?>{
          'parallelWorker': false,
          'maxParallelWorkers': null,
        },
      );
      return ParallelWorker(
        node: innerAgent,
        maxParallelWorkers: maxParallelWorkers,
        retryConfig: retryConfig,
        timeout: timeout,
      );
    }
    final bool agentWaitForOutput =
        waitForOutput ??
        ((nodeLike is LlmAgent && nodeLike.mode == 'task') ||
            (nodeLike is RemoteA2aAgent && nodeLike.mode == 'task'));
    if (nodeLike is RemoteA2aAgent) {
      final bool effectiveRerunOnResume =
          rerunOnResume ?? (nodeLike.parentAgent != null);
      final RemoteA2aAgent targetAgent = nodeLike.parentAgent != null
          ? (nodeLike.clone()..parentAgent = nodeLike.parentAgent)
          : nodeLike;
      return AgentNode(
        agent: targetAgent,
        name: name,
        description: description,
        dependsOn: dependsOn,
        rerunOnResume: effectiveRerunOnResume,
        waitForOutput: agentWaitForOutput,
        retryConfig: retryConfig,
        timeout: timeout,
        outputSchema: outputSchema,
      );
    }
    return AgentNode(
      agent: nodeLike,
      name: name,
      description: description,
      dependsOn: dependsOn,
      rerunOnResume: rerunOnResume,
      waitForOutput: agentWaitForOutput,
      retryConfig: retryConfig,
      timeout: timeout,
      outputSchema: outputSchema,
    );
  }
  if (nodeLike is WorkflowFunction) {
    return FunctionNode(
      function: nodeLike,
      name: name ?? 'function_node',
      description: description,
      dependsOn: dependsOn,
      rerunOnResume: rerunOnResume,
      waitForOutput: waitForOutput ?? false,
      retryConfig: retryConfig,
      timeout: timeout,
      outputSchema: outputSchema,
      requireConfirmation: requireConfirmation ?? false,
      authConfig: authConfig,
    );
  }
  throw ArgumentError.value(
    nodeLike,
    'nodeLike',
    'Expected a BaseNode, BaseTool, BaseAgent, or WorkflowFunction.',
  );
}

/// Wraps [nodeLike] in a [ParallelWorker].
ParallelWorker parallelWorker(
  Object nodeLike, {
  int? maxConcurrency,
  int? maxParallelWorkers,
  RetryConfig? retryConfig,
  Duration? timeout,
}) {
  return ParallelWorker(
    node: nodeLike,
    maxConcurrency: maxConcurrency,
    maxParallelWorkers: maxParallelWorkers,
    retryConfig: retryConfig,
    timeout: timeout,
  );
}

/// Node that passes through aggregated predecessor inputs.
class JoinNode extends BaseNode {
  /// Creates a join node.
  JoinNode({
    required super.name,
    super.description,
    super.dependsOn,
    super.retryConfig,
    super.timeout,
  });

  @override
  bool get requiresAllPredecessors => true;

  @override
  Object? run(WorkflowContext context, Object? nodeInput) => nodeInput;
}

/// Node that runs a wrapped child node for every input item in parallel.
class ParallelWorker extends BaseNode {
  /// Creates a parallel worker node.
  factory ParallelWorker({
    required Object node,
    int? maxConcurrency,
    int? maxParallelWorkers,
    RetryConfig? retryConfig,
    Duration? timeout,
  }) {
    BaseNode wrappedNode = _buildParallelWorkerNode(node);
    if (retryConfig != null) {
      wrappedNode = _withRetryConfig(wrappedNode, retryConfig);
    }
    final int? resolvedLimit = maxParallelWorkers ?? maxConcurrency;
    if (resolvedLimit != null && resolvedLimit < 1) {
      throw WorkflowConfigurationError(
        'maxParallelWorkers must be greater than or equal to 1.',
      );
    }
    return ParallelWorker._(
      wrappedNode: wrappedNode,
      maxParallelWorkers: resolvedLimit,
      timeout: timeout,
    );
  }

  ParallelWorker._({
    required this.wrappedNode,
    required this.maxParallelWorkers,
    super.timeout,
  }) : super(name: wrappedNode.name, rerunOnResume: true);

  /// Wrapped child node.
  final BaseNode wrappedNode;

  /// Maximum worker tasks to run at once.
  ///
  /// `null` means unlimited.
  final int? maxParallelWorkers;

  /// Deprecated alias for [maxParallelWorkers].
  ///
  /// Use [maxParallelWorkers] instead.
  @Deprecated('Use maxParallelWorkers instead.')
  int? get maxConcurrency => maxParallelWorkers;

  @override
  Future<List<Object?>> run(WorkflowContext context, Object? nodeInput) async {
    Object? effectiveInput = nodeInput;
    if (effectiveInput is Content) {
      final String text = _textFromContent(effectiveInput).trim();
      if (text.isNotEmpty) {
        try {
          final Object? decoded = jsonDecode(text);
          effectiveInput = decoded is List ? decoded : text;
        } catch (_) {
          effectiveInput = text;
        }
      }
    }
    final List<Object?> items = effectiveInput is List<Object?>
        ? effectiveInput
        : effectiveInput is List
        ? List<Object?>.from(effectiveInput)
        : <Object?>[effectiveInput];
    if (items.isEmpty) {
      return <Object?>[];
    }

    final List<Object?> results = List<Object?>.filled(items.length, null);
    final int limit = maxParallelWorkers == null || maxParallelWorkers! <= 0
        ? items.length
        : maxParallelWorkers!;
    int nextIndex = 0;
    var cancelRemaining = false;
    var stopScheduling = false;
    Object? firstError;
    StackTrace? firstStackTrace;
    NodeInterruptedError? interruptedError;
    StackTrace? interruptedStackTrace;

    Future<void> worker() async {
      while (true) {
        if (cancelRemaining || stopScheduling) {
          return;
        }
        final int index = nextIndex;
        nextIndex += 1;
        if (index >= items.length) {
          return;
        }
        try {
          results[index] = await context.runNode(
            wrappedNode,
            input: items[index],
            useSubBranch: true,
          );
          if (context.interruptIds.isNotEmpty) {
            stopScheduling = true;
          }
        } on NodeInterruptedError catch (error, stackTrace) {
          stopScheduling = true;
          interruptedError ??= error;
          interruptedStackTrace ??= stackTrace;
          return;
        } catch (error, stackTrace) {
          cancelRemaining = true;
          firstError ??= error;
          firstStackTrace ??= stackTrace;
          Error.throwWithStackTrace(error, stackTrace);
        }
      }
    }

    try {
      await Future.wait(<Future<void>>[
        for (int i = 0; i < limit && i < items.length; i += 1) worker(),
      ], eagerError: true);
    } catch (error, stackTrace) {
      cancelRemaining = true;
      Error.throwWithStackTrace(
        firstError ?? error,
        firstStackTrace ?? stackTrace,
      );
    }
    if (interruptedError != null) {
      Error.throwWithStackTrace(interruptedError!, interruptedStackTrace!);
    }
    return results;
  }
}

BaseNode _buildParallelWorkerNode(Object node) {
  if (node == START) {
    throw WorkflowConfigurationError(
      'ParallelWorker cannot wrap a START node.',
    );
  }
  return buildNode(node);
}

/// Returns the effective [RetryConfig] configured on [node], unwrapping
/// [ParallelWorker] and nested [Workflow] agents if needed.
RetryConfig? nodeRetryConfig(BaseNode node) {
  if (node.retryConfig != null) {
    return node.retryConfig;
  }
  if (node is ParallelWorker) {
    return nodeRetryConfig(node.wrappedNode);
  }
  if (node is AgentNode && node.agent is Workflow) {
    return (node.agent as Workflow).retryConfig;
  }
  return null;
}

String? _nullIfEmptyStr(String? value) =>
    (value == null || value.isEmpty) ? null : value;

/// Returns the index in [events] where a resumed single-turn node's transient
/// input event should be inserted, or `null` when no prior node event exists
/// or a matching user input event is already present.
int? _findResumeInputInsertIndex(
  List<Event> events, {
  required String nodePath,
  required String invocationId,
  required String? isolationScope,
  required String? branch,
}) {
  final NodePathBuilder selfPath = NodePathBuilder.fromString(nodePath);
  final String? expectedScope = _nullIfEmptyStr(isolationScope);
  final String? expectedBranch = _nullIfEmptyStr(branch);
  Event? firstEvent;
  for (final Event event in getActiveEvents(events)) {
    final String evPathStr = event.nodeInfo.path;
    if (evPathStr.isEmpty) {
      continue;
    }
    final NodePathBuilder evPath = NodePathBuilder.fromString(evPathStr);
    if (evPath != selfPath && !evPath.isDescendantOf(selfPath)) {
      continue;
    }
    if (event.author == 'user' &&
        evPath == selfPath &&
        event.content != null &&
        event.content!.role == 'user' &&
        event.getFunctionResponses().isEmpty &&
        _nullIfEmptyStr(event.isolationScope) == expectedScope &&
        _nullIfEmptyStr(event.branch) == expectedBranch &&
        (invocationId.isEmpty ||
            event.invocationId.isEmpty ||
            event.invocationId == invocationId)) {
      return null;
    }
    if (invocationId.isNotEmpty && event.invocationId != invocationId) {
      continue;
    }
    firstEvent ??= event;
  }
  if (firstEvent == null) {
    return null;
  }
  for (int i = 0; i < events.length; i++) {
    if (identical(events[i], firstEvent)) {
      return i;
    }
  }
  return null;
}

/// Returns whether [node] has an explicit [RetryConfig] configured directly or on its wrapped worker.
bool hasOwnRetryConfig(BaseNode node) => nodeRetryConfig(node) != null;

/// Returns a copy of [node] with [retryConfig] applied.
BaseNode withRetryConfig(BaseNode node, RetryConfig? retryConfig) =>
    _withRetryConfig(node, retryConfig);

BaseNode _withRetryConfig(BaseNode node, RetryConfig? retryConfig) {
  if (node is FunctionNode) {
    return FunctionNode(
      function: node.function,
      name: node.name,
      description: node.description,
      dependsOn: node.dependsOn,
      rerunOnResume: node.rerunOnResume,
      waitForOutput: node.waitForOutput,
      retryConfig: retryConfig,
      timeout: node.timeout,
      outputSchema: node.outputSchema,
      requireConfirmation: node.requireConfirmation,
    );
  }
  if (node is JoinNode) {
    return JoinNode(
      name: node.name,
      description: node.description,
      dependsOn: node.dependsOn,
      retryConfig: retryConfig,
      timeout: node.timeout,
    );
  }
  if (node is ToolNode) {
    return ToolNode(
      tool: node.tool,
      name: node.name,
      description: node.description,
      dependsOn: node.dependsOn,
      rerunOnResume: node.rerunOnResume,
      waitForOutput: node.waitForOutput,
      retryConfig: retryConfig,
      timeout: node.timeout,
      outputSchema: node.outputSchema,
    );
  }
  if (node is AgentNode) {
    final BaseAgent? previousParent = node.agent.parentAgent;
    BaseAgent clonedAgent;
    if (node.agent is Workflow) {
      clonedAgent = (node.agent as Workflow).clone(
        update: <String, Object?>{'retryConfig': retryConfig},
      );
    } else {
      try {
        clonedAgent = node.agent.clone();
      } on UnsupportedError {
        clonedAgent = node.agent;
      }
    }
    clonedAgent.parentAgent = previousParent;
    node.agent.parentAgent = previousParent;
    return AgentNode(
      agent: clonedAgent,
      name: node.name,
      description: node.description,
      dependsOn: node.dependsOn,
      rerunOnResume: node.rerunOnResume,
      waitForOutput: node.waitForOutput,
      retryConfig: retryConfig,
      timeout: node.timeout,
      outputSchema: node.outputSchema,
    );
  }
  if (node is ParallelWorker) {
    return ParallelWorker._(
      wrappedNode: _withRetryConfig(node.wrappedNode, retryConfig),
      maxParallelWorkers: node.maxParallelWorkers,
      timeout: node.timeout,
    );
  }
  node.retryConfig = retryConfig;
  return node;
}

/// Node that wraps an ADK [BaseTool].
class ToolNode extends BaseNode {
  /// Creates a tool-backed workflow node.
  ToolNode({
    required this.tool,
    String? name,
    super.description,
    super.dependsOn,
    bool? rerunOnResume,
    super.waitForOutput,
    super.retryConfig,
    super.timeout,
    super.outputSchema,
  }) : super(name: name ?? tool.name, rerunOnResume: rerunOnResume ?? true);

  /// Tool executed by this node.
  final BaseTool tool;

  @override
  Future<Object?> run(WorkflowContext context, Object? nodeInput) async {
    final FunctionDeclaration? decl = tool.getDeclaration();
    final Map<String, dynamic> args = _toolArgsFromInput(
      nodeInput,
      declaration: decl,
    );
    final InvocationContext invocationContext =
        context.invocationContext ?? _standaloneInvocationContext(name);
    final String callId =
        'workflow-$name-${DateTime.now().microsecondsSinceEpoch}';
    final Context toolContext = Context(
      invocationContext,
      functionCallId: callId,
    );

    if (decl != null) {
      final Object? req = decl.parameters['required'];
      if (req is List) {
        final Map<String, Object?> sessionState =
            invocationContext.session.state;
        for (final Object? p in req) {
          if (p is String &&
              !args.containsKey(p) &&
              sessionState.containsKey(p)) {
            args[p] = sessionState[p];
          }
        }
      }
    }

    // Apply confirmation and auth resume before any plugin callbacks run.
    final String confInterruptId = confirmationInterruptId(context.nodePath);
    final Object? confResponse = context.resumeInputs[confInterruptId];
    if (confResponse != null) {
      final ToolConfirmation parsed = _parseWorkflowToolConfirmation(
        confResponse,
      );
      context.toolConfirmation = parsed;
      toolContext.toolConfirmation = parsed;
    } else if (context.toolConfirmation != null) {
      toolContext.toolConfirmation = context.toolConfirmation;
    }

    final String authId = authInterruptId(context.nodePath);
    if (context.resumeInputs.containsKey(authId)) {
      final Object? authResponse = context.resumeInputs[authId];
      if (authResponse != null) {
        final List<Event> liveEvents = getActiveEvents(
          invocationContext.session.events,
        );
        final bool authConsumed = _isAuthResumeConsumed(
          liveEvents,
          context.nodePath,
          authId,
        );
        final AuthToolArguments? requested = findWorkflowAuthRequestConfig(
          liveEvents,
          authId,
        );
        final AuthConfig? toolAuthConfig = tool is BaseAuthenticatedTool
            ? (tool as BaseAuthenticatedTool).authConfig
            : null;
        final AuthConfig? authConfig;
        if (requested != null) {
          if (toolAuthConfig != null &&
              _matchesToolAuthConfig(requested.authConfig, toolAuthConfig)) {
            authConfig = toolAuthConfig;
          } else {
            authConfig = requested.authConfig;
          }
        } else {
          authConfig = toolAuthConfig;
        }
        if (authConfig == null) {
          throw WorkflowDataError(
            'Cannot resume auth for tool node ${context.nodePath}: '
            'no AuthConfig found for interrupt $authId.',
          );
        }
        final String? expectedOauthState =
            requested?.authConfig.exchangedAuthCredential?.oauth2?.state;
        final AuthConfig? stored = await storeAuthResponse(
          requested: authConfig,
          response: authResponse,
          state: toolContext.state,
          interruptId: authId,
          expectedOauthState: expectedOauthState,
          skipIfExchangeable: authConsumed,
        );
        if (stored == null) {
          throw WorkflowDataError(
            'The auth response is malformed or does not carry back the state '
            'generated for this auth request.',
          );
        }
      }
    }

    Object? result = await invocationContext.pluginManager
        .runBeforeToolCallback(
          tool: tool,
          toolArgs: args,
          toolContext: toolContext,
        );

    final RequestInput? beforeToolConfirmation = _takeRequestedConfirmation(
      context: context,
      toolContext: toolContext,
      invocationContext: invocationContext,
      callId: callId,
      confInterruptId: confInterruptId,
      args: args,
    );
    if (beforeToolConfirmation != null) {
      return beforeToolConfirmation;
    }
    final Event? beforeToolAuth = _takeRequestedAuth(
      context: context,
      toolContext: toolContext,
      invocationContext: invocationContext,
      callId: callId,
      authId: authId,
    );
    if (beforeToolAuth != null) {
      return beforeToolAuth;
    }

    if (result == null) {
      try {
        final bool requiresConfirmation = await tool.checkRequireConfirmation(
          args,
          toolContext,
        );
        if (requiresConfirmation) {
          final ToolConfirmation? confirmation = toolContext.toolConfirmation;
          if (confirmation == null) {
            toolContext.requestConfirmation(
              hint: tool.getConfirmationHint(args, toolContext),
            );
            toolContext.actions.skipSummarization = true;
            result = <String, dynamic>{
              'error':
                  'This tool call requires confirmation, please approve or reject.',
            };
          } else if (confirmation.confirmed != true) {
            result = <String, dynamic>{
              'error': 'This tool call is rejected.',
            };
          }
        }

        result ??= await tool.run(args: args, toolContext: toolContext);

        final RequestInput? requestedConfirmation = _takeRequestedConfirmation(
          context: context,
          toolContext: toolContext,
          invocationContext: invocationContext,
          callId: callId,
          confInterruptId: confInterruptId,
          args: args,
        );
        if (requestedConfirmation != null) {
          return requestedConfirmation;
        }

        final Event? requestedAuth = _takeRequestedAuth(
          context: context,
          toolContext: toolContext,
          invocationContext: invocationContext,
          callId: callId,
          authId: authId,
        );
        if (requestedAuth != null) {
          return requestedAuth;
        }
      } catch (error) {
        toolContext.actions.requestedToolConfirmations.remove(callId);
        toolContext.actions.requestedAuthConfigs.remove(callId);
        final Exception exception = error is Exception
            ? error
            : Exception(error.toString());
        final Map<String, dynamic>? handled = await invocationContext
            .pluginManager
            .runOnToolErrorCallback(
              tool: tool,
              toolArgs: args,
              toolContext: toolContext,
              error: exception,
            );
        if (handled == null) {
          rethrow;
        }
        result = handled;
      }
    }

    final Map<String, dynamic> callbackResult = result is Map<String, dynamic>
        ? result
        : result is Map
        ? Map<String, dynamic>.from(result)
        : <String, dynamic>{'result': result};
    final Map<String, dynamic>? altered = await invocationContext.pluginManager
        .runAfterToolCallback(
          tool: tool,
          toolArgs: args,
          toolContext: toolContext,
          result: callbackResult,
        );
    if (altered != null) {
      result = altered;
    }

    _syncToolContextDeltas(context, toolContext, invocationContext);
    return result;
  }

  void _syncToolContextDeltas(
    WorkflowContext context,
    Context toolContext,
    InvocationContext invocationContext,
  ) {
    if (toolContext.actions.stateDelta.isNotEmpty) {
      context.state.addAll(toolContext.actions.stateDelta);
      if (context.invocationContext == null) {
        invocationContext.session.state.addAll(toolContext.actions.stateDelta);
      }
    }
    if (toolContext.actions.artifactDelta.isNotEmpty) {
      context._eventActions.artifactDelta.addAll(
        toolContext.actions.artifactDelta,
      );
    }
  }

  RequestInput? _takeRequestedConfirmation({
    required WorkflowContext context,
    required Context toolContext,
    required InvocationContext invocationContext,
    required String callId,
    required String confInterruptId,
    required Map<String, dynamic> args,
  }) {
    final Object? requestedConfirmation =
        toolContext.actions.requestedToolConfirmations.remove(callId);
    if (requestedConfirmation == null) {
      return null;
    }
    final ToolConfirmation? conf = requestedConfirmation is ToolConfirmation
        ? requestedConfirmation
        : null;
    final Map<String, Object?> payload = <String, Object?>{
      'tool_name': tool.name,
      'args': args,
      if (conf?.payload != null) 'confirmation_payload': conf!.payload,
    };
    _syncToolContextDeltas(context, toolContext, invocationContext);
    return RequestInput(
      interruptId: confInterruptId,
      message:
          (conf?.hint?.isNotEmpty == true ? conf!.hint : null) ??
          'Please approve or reject the tool call ${tool.name}().',
      payload: payload,
      responseSchema: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'hint': <String, Object?>{'type': 'string'},
          'confirmed': <String, Object?>{'type': 'boolean'},
          'payload': <String, Object?>{},
        },
      },
    );
  }

  Event? _takeRequestedAuth({
    required WorkflowContext context,
    required Context toolContext,
    required InvocationContext invocationContext,
    required String callId,
    required String authId,
  }) {
    final Object? requestedAuth = toolContext.actions.requestedAuthConfigs
        .remove(callId);
    if (requestedAuth == null) {
      return null;
    }
    final AuthConfig? authConfig = requestedAuth is AuthConfig
        ? requestedAuth
        : (requestedAuth is AuthHandler ? requestedAuth.authConfig : null);
    if (authConfig == null) {
      return null;
    }
    final Event authEvent = _createWorkflowAuthRequestEvent(
      invocationContext: invocationContext,
      authConfig: authConfig,
      interruptId: authId,
      state: toolContext.state,
      author: name,
    );
    _syncToolContextDeltas(context, toolContext, invocationContext);
    return authEvent;
  }

  static String? _oauth2ClientId(AuthConfig authConfig) {
    for (final AuthCredential? cred in <AuthCredential?>[
      authConfig.exchangedAuthCredential,
      authConfig.rawAuthCredential,
    ]) {
      if (cred != null && cred.oauth2 != null) {
        return cred.oauth2!.clientId;
      }
    }
    return null;
  }

  static bool _matchesToolAuthConfig(
    AuthConfig requested,
    AuthConfig toolAuthConfig,
  ) {
    if (requested.credentialKey != toolAuthConfig.credentialKey) {
      return false;
    }
    if (requested.authScheme != toolAuthConfig.authScheme) {
      return false;
    }
    return _oauth2ClientId(requested) == _oauth2ClientId(toolAuthConfig);
  }

  static bool _isAuthResumeConsumed(
    List<Event> events,
    String nodePath,
    String interruptId,
  ) {
    int? lastAuthReqIdx;
    for (int idx = 0; idx < events.length; idx += 1) {
      final Event event = events[idx];
      final String eventPath = event.nodeInfo.path;
      if (eventPath != nodePath) {
        continue;
      }
      final Set<String>? longRunningIds = event.longRunningToolIds;
      if (longRunningIds == null || !longRunningIds.contains(interruptId)) {
        continue;
      }
      if (event.getFunctionCalls().any(
        (FunctionCall fc) =>
            fc.id == interruptId && fc.name == requestEucFunctionCallName,
      )) {
        lastAuthReqIdx = idx;
      }
    }
    if (lastAuthReqIdx == null) {
      return false;
    }

    bool sawAuthResponse = false;
    for (final Event event in events.sublist(lastAuthReqIdx + 1)) {
      if (event.author == 'user') {
        if (event.getFunctionResponses().any(
          (FunctionResponse fr) => fr.id == interruptId,
        )) {
          sawAuthResponse = true;
        }
        continue;
      }
      if (!sawAuthResponse) {
        continue;
      }
      final String eventPath = event.nodeInfo.path;
      final Set<String>? longRunningIds = event.longRunningToolIds;
      if (eventPath != nodePath ||
          longRunningIds == null ||
          longRunningIds.isEmpty) {
        continue;
      }
      if (event.getFunctionCalls().any(
        (FunctionCall fc) =>
            fc.id != null && longRunningIds.contains(fc.id),
      )) {
        return true;
      }
    }
    return false;
  }
}

/// Node that wraps an ADK [BaseAgent].
class AgentNode extends BaseNode {
  /// Creates an agent-backed workflow node.
  AgentNode({
    required BaseAgent agent,
    String? name,
    super.description,
    super.dependsOn,
    bool? rerunOnResume,
    super.waitForOutput,
    super.retryConfig,
    super.timeout,
    super.outputSchema,
  }) : agent = _agentWithPropagatedRetry(agent, retryConfig),
       super(name: name ?? agent.name, rerunOnResume: rerunOnResume ?? true);

  static BaseAgent _agentWithPropagatedRetry(
    BaseAgent agent,
    RetryConfig? retryConfig,
  ) {
    if (agent is Workflow &&
        retryConfig != null &&
        agent.retryConfig != retryConfig) {
      final BaseAgent? previousParent = agent.parentAgent;
      final Workflow cloned = agent.clone(
        update: <String, Object?>{'retryConfig': retryConfig},
      );
      cloned.parentAgent = previousParent;
      agent.parentAgent = previousParent;
      return cloned;
    }
    return agent;
  }

  /// Agent executed by this node.
  final BaseAgent agent;

  @override
  Future<Object?> run(WorkflowContext context, Object? nodeInput) async {
    // As a node in a workflow, LlmAgent defaults to single_turn mode (or chat
    // when attached as a sub-agent or declaring sub-agents) and suppresses prior
    // conversation contents unless the user explicitly configured includeContents.
    // Never mutate the shared agent instance in place.
    // Matches adk-python _llm_agent_wrapper.run_llm_agent_as_node.
    BaseAgent effectiveAgent = agent;
    if (agent is LlmAgent) {
      final LlmAgent llmAgent = agent as LlmAgent;
      final String effectiveMode =
          llmAgent.mode ??
          ((llmAgent.parentAgent != null || llmAgent.subAgents.isNotEmpty)
              ? 'chat'
              : 'single_turn');
      if (effectiveMode != 'task' &&
          effectiveMode != 'single_turn' &&
          effectiveMode != 'chat') {
        throw WorkflowConfigurationError(
          "LlmAgent as node only supports task, single_turn, and chat mode, "
          "but agent '${llmAgent.name}' has mode='$effectiveMode'.",
        );
      }
      final String effectiveIncludeContents =
          (effectiveMode == 'single_turn' &&
              llmAgent.includeContents == 'default')
          ? 'none'
          : llmAgent.includeContents;
      if (llmAgent.mode == null ||
          effectiveIncludeContents != llmAgent.includeContents) {
        final BaseAgent? previousParent = llmAgent.parentAgent;
        effectiveAgent = llmAgent.clone(
          update: <String, Object?>{
            'mode': effectiveMode,
            'includeContents': effectiveIncludeContents,
          },
        )..parentAgent = previousParent;
      }
    }

    // Enforce the node input boundary against the agent's input schema before
    // wrapping the payload into Content. Matches upstream's strict validation
    // for LlmAgent workflow nodes.
    Object? validatedInput = nodeInput;
    if (effectiveAgent is LlmAgent) {
      validatedInput = validateNodeData(
        effectiveAgent.inputSchema,
        nodeInput,
      );
    }

    final InvocationContext parentContext =
        context.invocationContext ?? _standaloneInvocationContext(name);
    final bool isResuming = context.resumeInputs.isNotEmpty;
    final Content? userContent;
    if (effectiveAgent is LlmAgent) {
      if ((effectiveAgent.mode == 'task' ||
              effectiveAgent.mode == 'single_turn') &&
          validatedInput != null &&
          !isResuming) {
        userContent = _contentFromNodeInput(validatedInput);
      } else if (effectiveAgent.mode == 'single_turn' &&
          parentContext.isolationScope != null) {
        userContent = null;
      } else {
        userContent = parentContext.userContent;
      }
    } else {
      userContent = (validatedInput == null || isResuming)
          ? null
          : _contentFromNodeInput(validatedInput);
    }
    final String? nodeKey = context._currentNodeKey;
    final bool collectNestedWorkflowEvents =
        effectiveAgent is Workflow &&
        nodeKey != null &&
        context.invocationContext != null;
    final String? currentNodePath =
        nodeKey != null && context.invocationContext != null
        ? _nodePathForOutputKey(parentContext, nodeKey)
        : null;
    final String? ownerPath = collectNestedWorkflowEvents
        ? currentNodePath
        : null;
    final String? nodeBranch =
        ownerPath ??
        (nodeKey != null ? context.nodeStates[nodeKey]?.branch : null) ??
        parentContext.branch;
    final bool isSingleTurnLlm =
        effectiveAgent is LlmAgent && effectiveAgent.mode == 'single_turn';
    final InvocationContext agentContext = parentContext.copyWith(
      agent: effectiveAgent,
      userContent: userContent,
      branch: nodeBranch,
      nodePath: currentNodePath ?? parentContext.nodePath,
    )..userContent = userContent;
    if (isSingleTurnLlm) {
      agentContext.liveRequestQueue = null;
    }

    final String? effectiveNodePath =
        currentNodePath ??
        ((parentContext.nodePath?.isNotEmpty ?? false)
            ? parentContext.nodePath
            : null);
    Event? injectedInputEvent;
    bool restoredInputOnResume = false;
    if (isSingleTurnLlm && userContent != null && !isResuming) {
      injectedInputEvent = Event(
        invocationId: agentContext.invocationId,
        author: 'user',
        content: userContent.copyWith(role: 'user'),
        branch: nodeBranch,
        isolationScope: agentContext.isolationScope,
        nodeInfo: effectiveNodePath != null
            ? NodeInfo(path: effectiveNodePath)
            : null,
      );
      addUnstoredEvent(agentContext.session, injectedInputEvent);
    } else if (isSingleTurnLlm && isResuming && effectiveNodePath != null) {
      for (final Event sessionEvent in agentContext.session.events) {
        if (sessionEvent.author == 'user' &&
            sessionEvent.nodeInfo.isEmpty &&
            sessionEvent.getFunctionResponses().any(
              (FunctionResponse fr) =>
                  fr.id != null && context.resumeInputs.containsKey(fr.id),
            )) {
          sessionEvent.nodeInfo = NodeInfo(path: effectiveNodePath);
        }
      }
      if (validatedInput != null) {
        final int? insertIndex = _findResumeInputInsertIndex(
          agentContext.session.events,
          nodePath: effectiveNodePath,
          invocationId: agentContext.invocationId,
          isolationScope: agentContext.isolationScope,
          branch: nodeBranch,
        );
        if (insertIndex != null) {
          final Content restoredContent = _contentFromNodeInput(validatedInput);
          injectedInputEvent = Event(
            invocationId: agentContext.invocationId,
            author: 'user',
            content: restoredContent.copyWith(role: 'user'),
            branch: nodeBranch,
            isolationScope: agentContext.isolationScope,
            nodeInfo: NodeInfo(path: effectiveNodePath),
            timestamp: agentContext.session.events[insertIndex].timestamp,
          );
          addUnstoredEvent(
            agentContext.session,
            injectedInputEvent,
            index: insertIndex,
          );
          restoredInputOnResume = true;
        }
      }
    }

    final List<Event> nestedEvents = <Event>[];
    final List<Event> addedIntraNodeEvents = <Event>[];
    final bool isTaskMode =
        (effectiveAgent is LlmAgent && effectiveAgent.mode == 'task') ||
        (effectiveAgent is RemoteA2aAgent && effectiveAgent.mode == 'task');
    final bool isLive =
        agentContext.liveRequestQueue != null && !isSingleTurnLlm;
    final Set<String> taskSubagentToolNames = <String>{
      if (effectiveAgent is LlmAgent && effectiveAgent.mode == 'task')
        for (final Object tool in effectiveAgent.tools)
          if (tool is TaskAgentTool) tool.name,
    };
    Map<String, dynamic>? pendingFinishArgs;
    String? pendingFinishCallId;
    String? rejectedFinishCallId;
    bool hasFinishedTaskOutput = false;
    Object? finishedTaskOutput;
    bool pausedOnInterrupt = false;
    Event? lastInterruptEvent;

    Event? finalEvent;
    try {
      final Stream<Event> eventStream = isLive
          ? effectiveAgent.runLive(agentContext)
          : effectiveAgent.runAsync(agentContext);
      await for (final Event event in eventStream) {
        if (effectiveAgent is! Workflow) {
          if (currentNodePath != null && event.nodeInfo.isEmpty) {
            event.nodeInfo = NodeInfo(path: currentNodePath);
          }
          if (event.partial != true &&
              !agentContext.session.events.any(
                (Event existing) => existing.id == event.id,
              )) {
            final Event unstoredCopy = event.copyWith();
            addUnstoredEvent(agentContext.session, unstoredCopy);
            addedIntraNodeEvents.add(unstoredCopy);
          }
          PersistBarrier.markPersisted(agentContext, event.id);
          if (event.actions.stateDelta.isNotEmpty) {
            context._eventActions.stateDelta.addAll(event.actions.stateDelta);
          }
          if (event.actions.artifactDelta.isNotEmpty) {
            context._eventActions.artifactDelta.addAll(
              event.actions.artifactDelta,
            );
          }
        }
        _mergeStateDelta(agentContext.session, event.actions.stateDelta);
        if (isInterruptEvent(event)) {
          lastInterruptEvent = event;
        }
        if (hasFinishedTaskOutput) {
          // A sibling tool's pause request would strand the finished result.
          if (event.getFunctionCalls().isNotEmpty) {
            break;
          }
          // Let remaining non-call events (and agent/plugin after callbacks) run.
          continue;
        }
        if (isTaskMode) {
          final List<FunctionCall> calls = event.getFunctionCalls();
          final bool hasTaskSubagentCall = calls.any(
            (FunctionCall call) => taskSubagentToolNames.contains(call.name),
          );
          for (final FunctionCall call in calls) {
            if (call.name == finishTaskToolName) {
              if (!hasTaskSubagentCall) {
                pendingFinishArgs = Map<String, dynamic>.from(call.args);
                pendingFinishCallId = call.id;
              } else {
                rejectedFinishCallId = call.id;
              }
            }
          }
          for (final FunctionResponse response in event.getFunctionResponses()) {
            if (response.name == finishTaskToolName) {
              if (rejectedFinishCallId != null &&
                  response.id == rejectedFinishCallId) {
                response.response = <String, dynamic>{
                  'error':
                      'Cannot call finish_task in the same turn as a '
                      'task sub-agent tool call. Call finish_task after '
                      'the sub-agent result is available.',
                };
                // The rejected finish_task does not end the turn.
                event.actions.skipSummarization = null;
                rejectedFinishCallId = null;
                continue;
              }
              if (pendingFinishCallId == null ||
                  response.id == pendingFinishCallId) {
                if (response.response['result'] == finishTaskErrorResult ||
                    (event.errorMessage != null &&
                        event.errorMessage!.isNotEmpty)) {
                  return <String, Object?>{
                    'error': event.errorMessage ?? finishTaskErrorResult,
                  };
                }
                if (response.response['result'] == finishTaskSuccessResult &&
                    (pendingFinishArgs != null || event.hasOutput)) {
                  final Object? outputSchema = effectiveAgent is LlmAgent
                      ? effectiveAgent.outputSchema
                      : effectiveAgent is RemoteA2aAgent
                      ? effectiveAgent.outputSchema
                      : null;
                  final Object? taskOutput = event.hasOutput
                      ? event.output
                      : _extractTaskOutput(outputSchema, pendingFinishArgs!);
                  if (effectiveAgent is LlmAgent &&
                      effectiveAgent.outputKey != null &&
                      taskOutput != null) {
                    context.state[effectiveAgent.outputKey!] = taskOutput;
                    agentContext.session.state[effectiveAgent.outputKey!] =
                        taskOutput;
                  }
                  finishedTaskOutput = taskOutput;
                  hasFinishedTaskOutput = true;
                  // A live session does not end on its own, and a transfer in
                  // the same turn runs at the parent; close the run here.
                  if (isLive ||
                      (event.actions.transferToAgent != null &&
                          event.actions.transferToAgent!.isNotEmpty)) {
                    return finishedTaskOutput;
                  }
                  continue;
                }
              }
            }
          }
        }
        final bool isCandidateFinalEvent =
            !_isNonAnswerSingleTurnModelEvent(
              event,
              effectiveAgent,
              isSingleTurnLlm,
            ) &&
            (event.isFinalResponse() ||
                (event.partial != true &&
                    event.getFunctionCalls().isEmpty &&
                    event.getFunctionResponses().isEmpty &&
                    (event.hasOutput ||
                        event.nodeInfo.messageAsOutput == true ||
                        _isUnpromotedErrorEvent(event))));
        if (isCandidateFinalEvent &&
            event.actions.endOfAgent == null &&
            event.actions.agentState == null) {
          if (effectiveAgent is! Workflow ||
              (event.nodeInfo.outputFor?.contains(
                    _workflowRootPath(effectiveAgent),
                  ) ??
                  false)) {
            finalEvent = event;
          }
        }
        if (collectNestedWorkflowEvents) {
          Event rewritten = _rewriteNestedWorkflowEvent(
            event,
            nestedWorkflow: effectiveAgent,
            ownerPath: ownerPath!,
          );
          final String? workflowRoot = context._workflowRoot;
          if (context._currentNodeIsTerminal &&
              workflowRoot != null &&
              workflowRoot.isNotEmpty &&
              (rewritten.nodeInfo.outputFor?.contains(ownerPath) ?? false) &&
              !(rewritten.nodeInfo.outputFor?.contains(workflowRoot) ??
                  false)) {
            rewritten = rewritten.copyWith(
              nodeInfo: rewritten.nodeInfo.copyWith(
                outputFor: <String>[
                  ...rewritten.nodeInfo.outputFor!,
                  workflowRoot,
                ],
              ),
            );
          }
          if (context._onEvent != null) {
            context._liveEmittedNodeKeys.add(nodeKey);
            context._emitEvent(rewritten);
          } else {
            nestedEvents.add(rewritten);
          }
        }
      }

      if (collectNestedWorkflowEvents && nestedEvents.isNotEmpty) {
        context._nodeEvents[nodeKey] = nestedEvents;
      }

      if (hasFinishedTaskOutput) {
        return finishedTaskOutput;
      }

      if (finalEvent == null) {
        if (lastInterruptEvent != null) {
          pausedOnInterrupt = true;
          agentContext.session.events.removeWhere(
            (Event e) => e.id == lastInterruptEvent!.id,
          );
          addedIntraNodeEvents.removeWhere(
            (Event e) => e.id == lastInterruptEvent!.id,
          );
          return lastInterruptEvent;
        }
        return null;
      }
      if (isSingleTurnLlm) {
        // A single_turn agent runs its transfer target inline, so the target's
        // reply is already this node's output. Clear any residual transfer so
        // downstream scheduling does not run the target again.
        finalEvent.actions.transferToAgent = null;
      }
      final Object? finalOutput = _outputFromAgentEvent(finalEvent);
      if (effectiveAgent is LlmAgent &&
          effectiveAgent.outputKey != null &&
          finalOutput != null) {
        context.state[effectiveAgent.outputKey!] = finalOutput;
        agentContext.session.state[effectiveAgent.outputKey!] = finalOutput;
      }
      if (finalOutput == null && _isUnpromotedErrorEvent(finalEvent)) {
        agentContext.session.events.removeWhere(
          (Event e) => e.id == finalEvent!.id,
        );
        addedIntraNodeEvents.removeWhere(
          (Event e) => e.id == finalEvent!.id,
        );
        return finalEvent;
      }
      return finalOutput;
    } catch (_) {
      if (effectiveAgent is Workflow) {
        context._failedInWorkflowChild = true;
      }
      rethrow;
    } finally {
      if (injectedInputEvent != null &&
          (!pausedOnInterrupt || restoredInputOnResume)) {
        removeUnstoredEvent(agentContext.session, injectedInputEvent);
      }
      if (!pausedOnInterrupt) {
        if (isSingleTurnLlm && addedIntraNodeEvents.isNotEmpty) {
          for (final Event added in addedIntraNodeEvents) {
            removeUnstoredEvent(agentContext.session, added);
          }
        }
      }
    }
  }
}

/// Directed workflow edge.
class Edge {
  /// Creates a workflow edge.
  Edge({required Object fromNode, required Object toNode, this.route})
    : fromNode = _nodeName(fromNode),
      toNode = _nodeName(toNode);

  /// Source node name or [START].
  final String fromNode;

  /// Destination node name.
  final String toNode;

  /// Optional route value.
  final Object? route;
}

/// Compiled workflow graph of [nodes] and directed [edges].
class Graph {
  /// Creates a workflow graph from [nodes] and [edges].
  Graph({required List<BaseNode> nodes, List<Edge> edges = const <Edge>[]})
    : nodes = List<BaseNode>.unmodifiable(nodes),
      edges = List<Edge>.unmodifiable(edges);

  /// Creates a workflow graph from [nodes] and [edges].
  factory Graph.fromEdgeItems({
    required List<BaseNode> nodes,
    required List<Edge> edges,
  }) {
    return Graph(nodes: nodes, edges: edges);
  }

  /// Nodes contained in this graph.
  final List<BaseNode> nodes;

  /// Directed edges between [nodes].
  final List<Edge> edges;

  Set<String> _terminalNodes = <String>{};

  /// Names of terminal nodes computed by [validateGraph].
  Set<String> get terminalNodes => Set<String>.unmodifiable(_terminalNodes);

  /// Validates graph structure, reachability from [START], and terminal nodes.
  void validateGraph() {
    _validateStaticGraphEdges(nodes, edges);

    final Map<String, BaseNode> byName = <String, BaseNode>{
      for (final BaseNode node in nodes) node.name: node,
    };

    for (final Edge edge in edges) {
      if (edge.fromNode != START && !byName.containsKey(edge.fromNode)) {
        throw GraphValidationError(
          'Graph validation failed. Unknown edge source node "${edge.fromNode}".',
        );
      }
      if (!byName.containsKey(edge.toNode)) {
        throw GraphValidationError(
          'Graph validation failed. Unknown edge target node "${edge.toNode}".',
        );
      }
    }

    final Map<String, List<String>> adj = <String, List<String>>{
      START: <String>[],
      for (final BaseNode node in nodes) node.name: <String>[],
    };
    for (final Edge edge in edges) {
      adj[edge.fromNode]?.add(edge.toNode);
    }

    final Set<String> reachable = <String>{START};
    final List<String> queue = <String>[START];
    while (queue.isNotEmpty) {
      final String current = queue.removeAt(0);
      for (final String next in adj[current] ?? const <String>[]) {
        if (reachable.add(next)) {
          queue.add(next);
        }
      }
    }

    for (final BaseNode node in nodes) {
      if (!reachable.contains(node.name)) {
        throw GraphValidationError(
          'Graph validation failed. Node "${node.name}" is unreachable from START.',
        );
      }
    }

    final Set<String> nonTerminal = <String>{};
    for (final Edge edge in edges) {
      if (edge.fromNode != START) {
        nonTerminal.add(edge.fromNode);
      }
    }
    for (final BaseNode node in nodes) {
      nonTerminal.addAll(node.dependsOn);
    }
    _terminalNodes = <String>{
      for (final BaseNode node in nodes)
        if (!nonTerminal.contains(node.name)) node.name,
    };
  }
}

bool _isNonAnswerSingleTurnModelEvent(
  Event event,
  BaseAgent effectiveAgent,
  bool isSingleTurnLlm,
) {
  if (!isSingleTurnLlm ||
      effectiveAgent is! LlmAgent ||
      effectiveAgent.outputSchema != null) {
    return false;
  }
  if (event.partial == true ||
      event.hasOutput ||
      _isUnpromotedErrorEvent(event)) {
    return false;
  }
  if (event.getFunctionCalls().isNotEmpty ||
      event.getFunctionResponses().isNotEmpty) {
    return false;
  }
  final List<Part>? parts = event.content?.parts;
  if (parts == null || parts.isEmpty) {
    return true;
  }
  final bool hasAnswerText = parts.any(
    (Part part) => !part.thought && (part.text?.isNotEmpty ?? false),
  );
  final bool hasAnswerMedia = parts.any(
    (Part part) =>
        !part.thought && (part.inlineData != null || part.fileData != null),
  );
  return !hasAnswerText && !hasAnswerMedia;
}
