/// Workflow replay and resume state reconstruction helpers.
library;

import '../agents/base_agent.dart';
import '../agents/context.dart';
import '../events/event.dart';
import '../events/interrupts.dart';
import '../events/node_path_builder.dart';
import '../events/rewind_events.dart';
import '../types/content.dart';
import 'workflow.dart';

/// ReplayManager - unified orchestrator for event rehydration, interception, and sequence barriers.
class ReplayManager {
  /// Creates a replay manager.
  ReplayManager();

  ReplaySequenceBarrier? _sequenceBarrier;
  final Map<String, ReplaySequenceBarrier> _parentSequenceBarriers =
      <String, ReplaySequenceBarrier>{};
  final Map<String, List<Event>> _eventsByParent = <String, List<Event>>{};
  final Map<String, List<Event>> _transitiveEventsByParent =
      <String, List<Event>>{};
  final Map<String, String> _fcToParent = <String, String>{};
  List<Event> _liveEvents = <Event>[];
  int _indexedEventCount = 0;
  Event? _indexedLastEvent;
  String? _indexedInvocationId;

  /// Sequence barrier for deterministic replay ordering.
  ReplaySequenceBarrier? get sequenceBarrier => _sequenceBarrier;

  bool _inScope(Event event) {
    return _indexedInvocationId == null ||
        _indexedInvocationId!.isEmpty ||
        event.invocationId == _indexedInvocationId;
  }

  bool _indexedPrefixIsIntact(List<Event> events) {
    if (_indexedEventCount > events.length) {
      return false;
    }
    if (_indexedEventCount == 0) {
      return true;
    }
    return identical(events[_indexedEventCount - 1], _indexedLastEvent);
  }

  void _recordIndexedThrough(List<Event> events) {
    _indexedEventCount = events.length;
    _indexedLastEvent = events.isEmpty ? null : events.last;
  }

  List<Event> _ensureIndex(Context ctx) {
    final List<Event> rawEvents = ctx.invocationContext.session.events;
    final String invocationId = ctx.invocationContext.invocationId;
    if (_indexedEventCount > 0 &&
        _indexedInvocationId == invocationId &&
        _indexedPrefixIsIntact(rawEvents)) {
      final List<Event> delta = rawEvents.sublist(_indexedEventCount);
      final bool hasNewRewind = delta.any(
        (Event ev) => ev.actions.rewindBeforeInvocationId != null,
      );
      if (!hasNewRewind) {
        if (delta.isNotEmpty) {
          _liveEvents.addAll(delta.where(_inScope));
          _indexEvents(delta);
          _recordIndexedThrough(rawEvents);
        }
        return _liveEvents;
      }
    }

    _indexedInvocationId = invocationId;
    _buildEventIndex(applyRewinds(rawEvents));
    _recordIndexedThrough(rawEvents);
    return _liveEvents;
  }

  /// Returns indexed events for the active invocation, if any.
  List<Event>? indexedInvocationEvents(Context ctx) {
    _ensureIndex(ctx);
    return List<Event>.unmodifiable(_liveEvents);
  }

  void _buildEventIndex(List<Event> events) {
    _eventsByParent.clear();
    _transitiveEventsByParent.clear();
    _fcToParent.clear();
    _liveEvents = events.where(_inScope).toList();
    _indexEvents(events);
  }

  void _indexEvents(List<Event> events) {
    for (final Event event in events) {
      if (event.author == 'user') {
        if (_inScope(event)) {
          _indexUserEvent(event, _fcToParent);
        }
        continue;
      }

      final String path = event.nodeInfo.path;
      if (path.isEmpty) {
        if (event.errorCode != null && _inScope(event)) {
          // Routes pathless error seals to the owning interrupt's parent.
          _indexEventByResponseIds(event, _fcToParent);
        }
        continue;
      }

      final String parentPath = parentNodePath(path);

      if (_inScope(event)) {
        _addEventToIndex(parentPath, event);
      }

      // Track interrupts to route future user responses and error seals.
      for (final String fid in extractEventInterruptIds(event)) {
        _fcToParent[fid] = parentPath;
      }
    }
  }

  Set<String> _indexEventByResponseIds(
    Event event,
    Map<String, String> fcToParent,
  ) {
    final Set<String> addedParents = <String>{};
    final Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return addedParents;
    }
    for (final Part part in content.parts) {
      final String? frId = part.functionResponse?.id;
      if (frId != null && frId.isNotEmpty && fcToParent.containsKey(frId)) {
        final String parent = fcToParent[frId]!;
        if (addedParents.add(parent)) {
          _addEventToIndex(parent, event);
        }
      }
    }
    return addedParents;
  }

  void _indexUserEvent(Event event, Map<String, String> fcToParent) {
    final Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return;
    }
    final Set<String> addedParents = _indexEventByResponseIds(
      event,
      fcToParent,
    );
    bool matched = addedParents.isNotEmpty;

    if (event.branch != null && event.branch!.isNotEmpty) {
      final Set<String> branchRunIds = BranchPath.fromString(
        event.branch,
      ).orderedRunIds.toSet();
      for (final MapEntry<String, String> entry in fcToParent.entries) {
        if (branchRunIds.contains(entry.key) &&
            addedParents.add(entry.value)) {
          _addEventToIndex(entry.value, event);
          matched = true;
        }
      }
    }

    if (!matched) {
      // General user prompt event: add to root ("")
      _eventsByParent.putIfAbsent('', () => <Event>[]).add(event);
      _transitiveEventsByParent.putIfAbsent('', () => <Event>[]).add(event);
    }
  }

  void _addEventToIndex(String parentPath, Event event) {
    _eventsByParent.putIfAbsent(parentPath, () => <Event>[]).add(event);

    String curr = parentPath;
    while (curr.isNotEmpty) {
      _transitiveEventsByParent.putIfAbsent(curr, () => <Event>[]).add(event);
      curr = parentNodePath(curr);
    }

    _transitiveEventsByParent.putIfAbsent('', () => <Event>[]).add(event);
  }

  /// Retrieves pre-filtered session events relevant to rehydrating a node path.
  List<Event> getEventsForRehydration(Context ctx, String nodePath) {
    if (nodePath.isEmpty) {
      return <Event>[];
    }

    final List<Event> sessionEvents = _ensureIndex(ctx);
    final String parentPath = parentNodePath(nodePath);
    if (parentPath.isEmpty) {
      return sessionEvents;
    }

    final List<Event> nodeEvents =
        _transitiveEventsByParent[parentPath] ?? <Event>[];
    if (nodeEvents.isEmpty) {
      return sessionEvents;
    }

    // Top-level user text prompts live under root key ("").
    final List<Event> rootEvents = _eventsByParent[''] ?? <Event>[];
    final Set<Event> nodeEventIds = Set<Event>.identity()..addAll(nodeEvents);
    final List<Event> userPrompts = rootEvents
        .where((Event e) => e.author == 'user' && !nodeEventIds.contains(e))
        .toList();

    if (userPrompts.isEmpty) {
      return nodeEvents;
    }

    final Set<Event> eventSet = Set<Event>.identity()
      ..addAll(nodeEvents)
      ..addAll(userPrompts);
    return sessionEvents.where(eventSet.contains).toList();
  }

  /// Scans session events for direct child workflow nodes and initializes [sequenceBarrier].
  List<String> scanWorkflowEvents(Context ctx, {String? workflowPath}) {
    _ensureIndex(ctx);
    final String basePath =
        workflowPath ?? ctx.invocationContext.nodePath ?? '';
    final List<Event> transitiveEvents =
        _transitiveEventsByParent[basePath] ?? <Event>[];
    final (List<String> sequence, Set<String> completed) = _scanSequence(
      transitiveEvents,
      ctx,
      basePath,
      strictDirectChild: false,
    );
    _sequenceBarrier = ReplaySequenceBarrier(
      sequence,
      pending: sequence.toSet().difference(completed),
    );
    _parentSequenceBarriers[basePath] = _sequenceBarrier!;
    return sequence;
  }

  /// Ensures a sequence barrier is set up for dynamic nodes under [parentPath].
  ReplaySequenceBarrier prepareParentSequenceBarrier(
    Context ctx,
    String parentPath,
  ) {
    return _parentSequenceBarriers.putIfAbsent(parentPath, () {
      _ensureIndex(ctx);
      final List<Event> events = _eventsByParent[parentPath] ?? <Event>[];
      final (List<String> seq, Set<String> completed) = _scanSequence(
        events,
        ctx,
        parentPath,
        strictDirectChild: true,
      );
      return ReplaySequenceBarrier(
        seq,
        pending: seq.toSet().difference(completed),
      );
    });
  }

  /// Releases a pending (interrupted) replay barrier key so replayed siblings
  /// do not time out waiting for a slow resumed node.
  Future<void> releasePendingSequence(String parentPath, String key) async {
    final ReplaySequenceBarrier? barrier = _parentSequenceBarriers[parentPath];
    if (barrier != null && barrier.pending.contains(key)) {
      barrier.checkAndAdvance(key);
    }
  }

  (List<String>, Set<String>) _scanSequence(
    List<Event> events,
    Context ctx,
    String basePath, {
    required bool strictDirectChild,
  }) {
    final NodePathBuilder basePathBuilder = NodePathBuilder.fromString(
      basePath,
    );
    final List<String> sequence = <String>[];
    final Set<String> completed = <String>{};
    final Map<String, Set<String>> interruptOwners = <String, Set<String>>{};
    final Map<String, Set<String>> openInterrupts = <String, Set<String>>{};
    final String invocationId = ctx.invocationContext.invocationId;

    for (final Event event in events) {
      if (invocationId.isNotEmpty && event.invocationId != invocationId) {
        continue;
      }

      if (event.author == 'user' &&
          event.content != null &&
          event.content!.parts.isNotEmpty) {
        for (final Part part in event.content!.parts) {
          final String? frId = part.functionResponse?.id;
          if (frId != null && frId.isNotEmpty) {
            final Set<String>? directOwners = interruptOwners[frId];
            if (directOwners != null && directOwners.isNotEmpty) {
              if (directOwners.length > 1) {
                throw WorkflowDataError(
                  'Ambiguous interrupt response for call id "$frId": '
                  'multiple nodes claim ownership.',
                );
              }
              interruptOwners.remove(frId);
              for (final String ownerSeg in directOwners) {
                openInterrupts[ownerSeg]?.remove(frId);
              }
            } else if (event.branch != null && event.branch!.isNotEmpty) {
              final Set<String> branchRunIds = BranchPath.fromString(
                event.branch,
              ).orderedRunIds.toSet();
              for (final String intId
                  in interruptOwners.keys
                      .where(branchRunIds.contains)
                      .toList(growable: false)) {
                final Set<String>? segs = interruptOwners[intId];
                if (segs != null && segs.length > 1) {
                  throw WorkflowDataError(
                    'Ambiguous interrupt response for call id "$intId": '
                    'multiple nodes claim ownership.',
                  );
                }
                interruptOwners.remove(intId);
                if (segs != null) {
                  for (final String seg in segs) {
                    openInterrupts[seg]?.remove(intId);
                  }
                }
              }
            }
          }
        }
        continue;
      }

      final String eventNodePath = event.nodeInfo.path;
      if (event.errorCode != null &&
          event.content != null &&
          event.content!.parts.isNotEmpty) {
        for (final Part part in event.content!.parts) {
          final String? frId = part.functionResponse?.id;
          if (frId != null && frId.isNotEmpty) {
            final Set<String>? owners = interruptOwners[frId];
            final Set<String> sealedSegs;
            if (owners == null) {
              sealedSegs = const <String>{};
            } else if (eventNodePath.isNotEmpty) {
              final NodePathBuilder sealBuilder = NodePathBuilder.fromString(
                eventNodePath,
              );
              if (sealBuilder.isDescendantOf(basePathBuilder)) {
                final String sealingSeg = basePathBuilder
                    .getDirectChild(sealBuilder)
                    .leafSegment;
                owners.remove(sealingSeg);
                if (owners.isEmpty) {
                  interruptOwners.remove(frId);
                }
                sealedSegs = <String>{sealingSeg};
              } else {
                sealedSegs = const <String>{};
              }
            } else {
              interruptOwners.remove(frId);
              sealedSegs = owners;
            }
            for (final String ownerSeg in sealedSegs) {
              final Set<String>? openSet = openInterrupts[ownerSeg];
              if (openSet != null) {
                openSet.remove(frId);
                if (openSet.isEmpty &&
                    (eventNodePath.isEmpty || !completed.contains(ownerSeg))) {
                  completed.remove(ownerSeg);
                  sequence.remove(ownerSeg);
                }
              }
            }
          }
        }
      }
      if (eventNodePath.isEmpty) {
        continue;
      }

      final NodePathBuilder eventPathBuilder = NodePathBuilder.fromString(
        eventNodePath,
      );

      if (!eventPathBuilder.isDescendantOf(basePathBuilder)) {
        continue;
      }

      final NodePathBuilder childPath = basePathBuilder.getDirectChild(
        eventPathBuilder,
      );
      if (strictDirectChild && eventPathBuilder != childPath) {
        continue;
      }

      // Only direct child events, events with delegated output for the child,
      // or descendant interrupt events represent terminal outcomes for the child itself.
      final bool isInterrupt = _isInterruptEvent(event);
      final bool isChildEvent =
          eventPathBuilder == childPath ||
          (event.nodeInfo.outputFor?.contains(childPath.toString()) ?? false) ||
          isInterrupt;
      if (!isChildEvent) {
        continue;
      }

      final String segment = childPath.leafSegment;

      if (_isTerminalEvent(event)) {
        final bool hasResult = _eventHasResult(event);
        if (isInterrupt) {
          completed.remove(segment);
          for (final String fid in extractEventInterruptIds(event)) {
            interruptOwners.putIfAbsent(fid, () => <String>{}).add(segment);
            openInterrupts.putIfAbsent(segment, () => <String>{}).add(fid);
          }
        }
        if (event.errorCode != null && !hasResult && !isInterrupt) {
          if (eventPathBuilder == childPath) {
            completed.remove(segment);
            sequence.remove(segment);
          }
          continue;
        }
        if (completed.contains(segment)) {
          continue;
        }
        if (sequence.contains(segment)) {
          sequence.remove(segment);
        }
        sequence.add(segment);
        if (!isInterrupt && hasResult) {
          completed.add(segment);
        }
      }
    }

    return (sequence, completed);
  }

  bool _eventHasResult(Event event) {
    return (event.hasOutput && event.output != null) ||
        ((event.nodeInfo.messageAsOutput ?? false) && event.content != null) ||
        event.actions.route != null ||
        event.actions.transferToAgent != null;
  }

  bool _isInterruptEvent(Event event) => isInterruptEvent(event);

  bool _isTerminalEvent(Event event) {
    return event.isFinalResponse() ||
        event.hasOutput ||
        event.actions.route != null ||
        event.errorCode != null ||
        _isInterruptEvent(event);
  }

  /// Advance sequence barrier if initialized for parentPath.
  void advanceSequence(String parentPath, String key) {
    _parentSequenceBarriers[parentPath]?.checkAndAdvance(key);
  }

  /// Waits for the sequence barrier if initialized for [parentPath].
  Future<void> waitSequence(String parentPath, String key) async {
    await _parentSequenceBarriers[parentPath]?.wait(key);
  }
}

/// Recovered child scan state from event history for replay interception.
class ChildScanState {
  /// Creates a recovered child scan state.
  ChildScanState({
    this.runId = '1',
    this.output,
    this.hasOutput = false,
    this.route,
    Set<String>? interruptIds,
    Set<String>? resolvedIds,
    Map<String, Object?>? resolvedResponses,
    this.errorCode,
    this.transferToAgent,
    this.finishedAfterResume = false,
  }) : interruptIds = interruptIds ?? <String>{},
       resolvedIds = resolvedIds ?? <String>{},
       resolvedResponses = resolvedResponses ?? <String, Object?>{};

  /// Run identifier for this node run.
  final String runId;

  /// Recovered node output, if any.
  final Object? output;

  /// Whether [output] was explicitly recorded.
  final bool hasOutput;

  /// Recovered route, if any.
  final Object? route;

  /// Interrupt IDs emitted by this run.
  final Set<String> interruptIds;

  /// Interrupt IDs resolved by user responses.
  final Set<String> resolvedIds;

  /// Resolved user responses keyed by interrupt ID.
  final Map<String, Object?> resolvedResponses;

  /// Error code if the run failed in a prior turn.
  final String? errorCode;

  /// Target agent name if a transfer was emitted.
  final String? transferToAgent;

  /// Whether the node already reran after resume and finished.
  final bool finishedAfterResume;
}

/// Current in-memory state of a dynamic or static node run.
class DynamicNodeRun {
  /// Creates a dynamic node run state.
  DynamicNodeRun({
    NodeState? state,
    this.recoveredState,
    this.isStatic = false,
    this.output,
    this.route,
    this.transferToAgent,
  }) : state = state ?? NodeState();

  /// Node execution state.
  final NodeState state;

  /// Recovered state from event history, if any.
  final ChildScanState? recoveredState;

  /// Whether this run represents a static graph node.
  final bool isStatic;

  /// Cached output of the run.
  Object? output;

  /// Cached route of the run.
  Object? route;

  /// Cached transfer target of the run.
  String? transferToAgent;
}

/// Decision returned by [checkInterception].
class InterceptionResult {
  /// Creates an interception result.
  InterceptionResult({
    required this.shouldRun,
    this.output,
    this.route,
    Set<String>? interrupts,
    this.resumeInputs,
    this.transferToAgent,
  }) : interrupts = interrupts ?? <String>{};

  /// Whether the node should be executed natively.
  final bool shouldRun;

  /// Whether live node execution should be skipped.
  bool get shouldSkipExecution => !shouldRun;

  /// The cached output to fast-forward or auto-complete with.
  final Object? output;

  /// The cached route to fast-forward with.
  final Object? route;

  /// Unresolved interrupts if the node should stay WAITING.
  final Set<String> interrupts;

  /// Resolved responses to feed into the node if it is rerun.
  final Map<String, Object?>? resumeInputs;

  /// Target agent name if fast-forwarding same-turn transfer.
  final String? transferToAgent;
}

/// Whether a `waitForOutput` node with no recorded outcome runs again.
///
/// Mirrors `_reruns_while_waiting` in Python ADK `_replay_interceptor.py`:
/// only nodes with `rerunOnResume == true` or agent nodes (`BaseAgent` /
/// [AgentNode]) rerun while waiting without an outcome; plain nodes with
/// `waitForOutput == true` stay waiting until a predecessor triggers them.
bool rerunsWhileWaiting(Object node) {
  if (node is BaseAgent) {
    return true;
  }
  if (node is AgentNode) {
    return node.rerunOnResume || true;
  }
  if (node is BaseNode) {
    return node.rerunOnResume;
  }
  final dynamic dyn = node;
  try {
    final Object? v = dyn.rerunOnResume ?? dyn.rerun_on_resume;
    if (v is bool) {
      return v;
    }
  } catch (_) {}
  return false;
}

bool _nodeRerunOnResume(Object node) {
  if (node is BaseNode) {
    return node.rerunOnResume;
  }
  if (node is BaseAgent) {
    return true;
  }
  final dynamic dyn = node;
  try {
    final Object? v = dyn.rerunOnResume ?? dyn.rerun_on_resume;
    if (v is bool) {
      return v;
    }
  } catch (_) {}
  return false;
}

bool _nodeWaitForOutput(Object node) {
  if (node is BaseNode) {
    return node.waitForOutput;
  }
  final dynamic dyn = node;
  try {
    final Object? v = dyn.waitForOutput ?? dyn.wait_for_output;
    if (v is bool) {
      return v;
    }
  } catch (_) {}
  return false;
}

/// Evaluates whether a node's execution should be intercepted based on history.
///
/// Mirrors `check_interception` in Python ADK
/// `src/google/adk/workflow/utils/_replay_interceptor.py`.
InterceptionResult checkInterception({
  required Object node,
  ChildScanState? recovered,
  DynamicNodeRun? currentRun,
}) {
  // Case 1: Same-turn completed, failed, or waiting interception.
  if (currentRun != null && !currentRun.isStatic) {
    if (currentRun.state.status == NodeStatus.completed ||
        currentRun.state.status == NodeStatus.succeeded) {
      return InterceptionResult(
        shouldRun: false,
        output: currentRun.output,
        route: currentRun.route,
        transferToAgent: currentRun.transferToAgent,
      );
    }
    if (currentRun.state.status == NodeStatus.failed) {
      return InterceptionResult(
        shouldRun: true,
        resumeInputs: recovered?.resolvedResponses,
      );
    }
    if (currentRun.state.status == NodeStatus.waiting &&
        currentRun.state.interrupts.isNotEmpty) {
      return InterceptionResult(
        shouldRun: false,
        interrupts: currentRun.state.interrupts.toSet(),
      );
    }
  }

  if (recovered == null) {
    return InterceptionResult(shouldRun: true);
  }

  if (node is Workflow) {
    return InterceptionResult(
      shouldRun: true,
      resumeInputs: recovered.resolvedResponses,
    );
  }

  final bool rerunOnResume = _nodeRerunOnResume(node);
  final bool waitForOutput = _nodeWaitForOutput(node);
  final Set<String> unresolved = recovered.interruptIds.difference(
    recovered.resolvedIds,
  );

  bool shouldRun = false;
  Object? output;
  Object? route;
  Set<String> interrupts = <String>{};
  Map<String, Object?>? resumeInputs;

  if (unresolved.isNotEmpty) {
    // Case 2: Cross-turn unresolved interrupts remain.
    if (rerunOnResume && recovered.resolvedIds.isNotEmpty) {
      final bool hasResult =
          recovered.output != null ||
          recovered.hasOutput ||
          recovered.route != null ||
          recovered.transferToAgent != null;
      if (recovered.finishedAfterResume && (hasResult || !waitForOutput)) {
        output = recovered.output;
        route = recovered.route;
      } else {
        shouldRun = true;
        resumeInputs = recovered.resolvedResponses;
      }
    } else {
      interrupts = unresolved;
    }
  } else if (recovered.errorCode != null) {
    // Case 3: Cross-turn failed in a prior turn.
    shouldRun = true;
    resumeInputs = recovered.resolvedResponses;
  } else if (recovered.route != null ||
      recovered.output != null ||
      recovered.hasOutput ||
      recovered.transferToAgent != null) {
    // Case 4: Cross-turn successfully completed in a prior turn (fast-forward).
    output = recovered.output;
    route = recovered.route;
  } else if (recovered.interruptIds.isNotEmpty) {
    // Case 5: Cross-turn all prior interrupts are resolved, but no output yet.
    if (!rerunOnResume) {
      final Map<String, Object?> childResumeInputs =
          recovered.resolvedResponses;
      if (childResumeInputs.length == 1) {
        output = childResumeInputs.values.first;
      } else {
        output = Map<String, Object?>.from(childResumeInputs);
      }
    } else if (recovered.finishedAfterResume && !waitForOutput) {
      shouldRun = false;
    } else {
      shouldRun = true;
      resumeInputs = recovered.resolvedResponses;
    }
  } else {
    // Case 6: Cross-turn no events, or events contain no output, route, or interrupts.
    if (waitForOutput && rerunsWhileWaiting(node)) {
      shouldRun = true;
      resumeInputs = recovered.resolvedResponses;
    } else if (rerunOnResume) {
      if (recovered.finishedAfterResume) {
        shouldRun = false;
      } else {
        shouldRun = true;
        resumeInputs = recovered.resolvedResponses;
      }
    } else {
      shouldRun = currentRun != null && !currentRun.isStatic;
    }
  }

  return InterceptionResult(
    shouldRun: shouldRun,
    output: output,
    route: route,
    interrupts: interrupts,
    resumeInputs: resumeInputs,
    transferToAgent: recovered.transferToAgent,
  );
}
