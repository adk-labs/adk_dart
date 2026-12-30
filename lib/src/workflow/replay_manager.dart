/// Workflow replay and resume state reconstruction helpers.
library;

import 'dart:collection';

import '../agents/base_agent.dart';
import '../agents/context.dart';
import '../events/event.dart';
import '../events/interrupts.dart';
import '../events/node_path_builder.dart';
import '../events/rewind_events.dart';
import '../types/content.dart';
import '../utils/function_call_names.dart';
import 'workflow.dart';

const List<String> _pathInterruptPrefixes = <String>[
  workflowAuthInterruptPrefix,
  'wf_tool_confirmation:',
];

bool _hasPathInterruptPrefix(String interruptId) {
  for (final String prefix in _pathInterruptPrefixes) {
    if (interruptId.startsWith(prefix)) {
      return true;
    }
  }
  return false;
}

/// Whether [event] is a non-error user reply rather than a synthetic error seal.
bool isUserReply(Event event) =>
    event.author == 'user' && event.errorCode == null;

/// Returns interrupt IDs emitted by [event] that it is allowed to own.
///
/// Only the path encoded in a `wf_auth:` or `wf_tool_confirmation:` ID may
/// emit it.
Set<String> ownedInterruptIds(Event event) {
  final String path = event.nodeInfo.path;
  final Set<String> owned = <String>{};
  for (final String fid in extractEventInterruptIds(event)) {
    if (!_hasPathInterruptPrefix(fid)) {
      owned.add(fid);
      continue;
    }
    final int colon = fid.indexOf(':');
    if (path.isNotEmpty && colon >= 0 && fid.substring(colon + 1) == path) {
      owned.add(fid);
    }
  }
  return owned;
}

/// Whether [event] represents a terminal outcome for workflow replay scanning.
bool isTerminalWorkflowEvent(Event event) {
  return (event.hasOutput && event.output != null) ||
      ((event.nodeInfo.messageAsOutput ?? false) && event.content != null) ||
      event.actions.route != null ||
      event.errorCode != null ||
      ownedInterruptIds(event).isNotEmpty;
}

class _TrackedInterrupt {
  // A scan may group several emitters under a single direct child. Keep each
  // source until sealed so its schema cannot outlive the emitter.
  final Map<String, Map<String, Event>> sources =
      <String, Map<String, Event>>{};
  String? answeredBy; // 'direct' | 'branch' | null
}

/// A matched user reply for a tracked workflow interrupt.
class InterruptReply {
  /// Creates a matched interrupt reply.
  const InterruptReply({
    required this.interruptId,
    required this.owner,
    required this.source,
    required this.response,
  });

  /// The resolved interrupt call ID.
  final String interruptId;

  /// The tracked owner key (full node path in index, child key in scans).
  final String owner;

  /// The emitting event that owns [interruptId].
  final Event source;

  /// The matched function response part from the user event.
  final FunctionResponse response;
}

/// Matches replies and error seals in event order for one view of history.
///
/// Answering retires a wait for branch matching, while direct updates still
/// belong to the same call until a new emission replaces it.
class InterruptTracker {
  /// Creates an empty interrupt tracker.
  InterruptTracker();

  final Map<(String, String), _TrackedInterrupt> _calls =
      <(String, String), _TrackedInterrupt>{};
  final Map<String, _TrackedInterrupt> _latest = <String, _TrackedInterrupt>{};

  _TrackedInterrupt? _lookup(Event event, String fid) {
    return _calls[(event.invocationId, fid)] ?? _latest[fid];
  }

  /// Records owned interrupt IDs emitted by [event] under [owner].
  ///
  /// Returns `(ownedIds, replacedOwners)` where `replacedOwners` lists prior
  /// owners whose answered waits were superseded by a re-emission.
  (Set<String>, List<String>) record(Event event, String? owner) {
    final Set<String> ids = ownedInterruptIds(event);
    final List<String> replaced = <String>[];
    final String emitterPath = event.nodeInfo.path;
    for (final String fid in ids) {
      final (String, String) key = (event.invocationId, fid);
      _TrackedInterrupt? call = _calls[key];
      if (call != null && call.answeredBy != null) {
        replaced.addAll(call.sources.keys);
        _calls.remove(key);
        call = null;
      }
      // An out-of-scope ID still suppresses fallback to an enclosing branch.
      final _TrackedInterrupt active = _calls.putIfAbsent(
        key,
        _TrackedInterrupt.new,
      );
      _latest[fid] = active;
      if (owner != null) {
        active.sources.putIfAbsent(owner, () => <String, Event>{})[emitterPath] =
            event;
      }
    }
    return (ids, replaced);
  }

  /// Matches user function responses in [event] against tracked waits.
  ///
  /// Returns `null` for a general root prompt (no part matched any tracked
  /// call), or an empty list for a stale/out-of-scope/sealed branch reply.
  List<InterruptReply>? replies(Event event, {bool historyOnly = false}) {
    final Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return null;
    }
    final List<InterruptReply> matchedReplies = <InterruptReply>[];
    bool matched = false;
    for (final Part part in content.parts) {
      final FunctionResponse? fr = part.functionResponse;
      final String? frId = fr?.id;
      if (fr == null || frId == null || frId.isEmpty) {
        continue;
      }
      // Match each part separately. A duplicate direct response must not fall
      // through to an enclosing interrupt named in its branch.
      final List<String> candidateIds = _lookup(event, frId) != null
          ? <String>[frId]
          : BranchPath.fromString(event.branch).orderedRunIds;
      for (final String fid in candidateIds) {
        final _TrackedInterrupt? call = _lookup(event, fid);
        if (call == null) {
          continue;
        }
        matched = true;
        if (call.sources.isEmpty ||
            (fid != frId &&
                (call.answeredBy != null || _hasPathInterruptPrefix(fid)))) {
          continue;
        }
        final MapEntry<String, Map<String, Event>> firstEntry =
            call.sources.entries.first;
        final String owner = firstEntry.key;
        final Map<String, Event> ownerSources = firstEntry.value;
        // Track prior turns for routing without validating unrelated history.
        if (!historyOnly &&
            (call.sources.length > 1 || ownerSources.length > 1)) {
          final List<String> paths = <String>[
            for (final Map<String, Event> sourceMap in call.sources.values)
              ...sourceMap.keys,
          ]..sort();
          throw WorkflowDataError(
            "Ambiguous interrupt id '$fid': multiple active nodes $paths "
            'are waiting on it.',
          );
        }
        call.answeredBy = fid == frId ? 'direct' : 'branch';
        if (historyOnly) {
          continue;
        }
        final Event source = ownerSources.values.first;
        matchedReplies.add(
          InterruptReply(
            interruptId: fid,
            owner: owner,
            source: source,
            response: fr,
          ),
        );
      }
    }
    return matched ? matchedReplies : null;
  }

  /// Seals unanswered waits matching error response IDs in [event].
  ///
  /// Returns `(interruptId, owner)` pairs whose last emitter was sealed.
  List<(String, String)> seal(Event event, String path) {
    final Content? content = event.content;
    if (_calls.isEmpty || content == null || content.parts.isEmpty) {
      return const <(String, String)>[];
    }
    final List<(String, String)> closed = <(String, String)>[];
    final NodePathBuilder? scope = path.isNotEmpty
        ? NodePathBuilder.fromString(path)
        : null;
    for (final Part part in content.parts) {
      final FunctionResponse? fr = part.functionResponse;
      final String? frId = fr?.id;
      if (fr == null || frId == null || frId.isEmpty) {
        continue;
      }
      final _TrackedInterrupt? call = _calls[(event.invocationId, frId)];
      if (call == null) {
        continue;
      }
      // The outer call can still be aborted after a sub-branch answered,
      // but only until it receives its own direct response.
      if (call.answeredBy != null &&
          (path.isNotEmpty || call.answeredBy == 'direct')) {
        continue;
      }
      for (final String owner in call.sources.keys.toList(growable: false)) {
        final Map<String, Event> ownerSources = call.sources[owner]!;
        if (scope != null) {
          for (final String emitter in ownerSources.keys.toList(
            growable: false,
          )) {
            if (emitter.isNotEmpty && scope.includesNodePath(emitter)) {
              ownerSources.remove(emitter);
            }
          }
          if (ownerSources.isNotEmpty) {
            continue;
          }
        }
        call.sources.remove(owner);
        closed.add((frId, owner));
      }
      // Keep the ID until reuse: a late reply is not a general prompt.
    }
    return closed;
  }
}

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
  InterruptTracker _interrupts = InterruptTracker();
  final Set<String> _sealedParents = <String>{};
  List<Event> _rootUserPrompts = <Event>[];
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
    _interrupts = InterruptTracker();
    _sealedParents.clear();
    _rootUserPrompts = <Event>[];
    _liveEvents = events.where(_inScope).toList();
    _indexEvents(events);
  }

  void _indexEvents(List<Event> events) {
    // Only advertise a valid prefix after the whole batch succeeds. A rejected
    // ambiguous reply must not leave partial state for a corrected retry.
    _recordIndexedThrough(const <Event>[]);
    for (final Event event in events) {
      final bool inScope = _inScope(event);
      if (isUserReply(event)) {
        final List<InterruptReply>? replies = _interrupts.replies(
          event,
          historyOnly: !inScope,
        );
        final Content? content = event.content;
        if (!inScope || content == null || content.parts.isEmpty) {
          continue;
        }
        if (replies == null) {
          _rootUserPrompts.add(event);
          _addEventToIndex('', event);
        } else {
          for (final InterruptReply reply in replies) {
            _addEventToIndex(parentNodePath(reply.owner), event);
          }
        }
        continue;
      }

      final String path = event.nodeInfo.path;
      if (path.isNotEmpty && inScope) {
        _addEventToIndex(parentNodePath(path), event);
      }
      if (event.errorCode != null) {
        for (final (_, String owner) in _interrupts.seal(event, path)) {
          if (inScope) {
            _addEventToIndex(parentNodePath(owner), event);
            // Only barriers between the emitter and seal need nested waits.
            String curr = owner;
            while (curr.isNotEmpty && curr != path) {
              curr = parentNodePath(curr);
              _sealedParents.add(curr);
            }
          }
        }
      }
      // A pathless call has no parent bucket. Track it so that a later
      // response isn't treated as a general user prompt.
      final (_, List<String> replaced) = _interrupts.record(
        event,
        path.isNotEmpty ? path : null,
      );
      // A batched response can reach the old bucket through another ID. That
      // scan must see the re-emission before it can process the response.
      for (final String previous in replaced) {
        if (inScope) {
          _addEventToIndex(parentNodePath(previous), event);
        }
      }
    }
  }

  void _addEventToIndex(String parentPath, Event event) {
    // An event routed to several parents (a reused interrupt ID) reaches their
    // shared ancestor buckets once per parent; keep one copy per bucket.
    void appendUnique(List<Event> bucket) {
      if (bucket.isEmpty || !identical(bucket.last, event)) {
        bucket.add(event);
      }
    }

    appendUnique(_eventsByParent.putIfAbsent(parentPath, () => <Event>[]));

    String curr = parentPath;
    while (curr.isNotEmpty) {
      appendUnique(
        _transitiveEventsByParent.putIfAbsent(curr, () => <Event>[]),
      );
      curr = parentNodePath(curr);
    }

    appendUnique(_transitiveEventsByParent.putIfAbsent('', () => <Event>[]));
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

    // General root user prompts live in `_rootUserPrompts`, keeping replies
    // routed to top-level emitters out of descendant rehydration streams.
    if (_rootUserPrompts.isEmpty) {
      return nodeEvents;
    }

    final Set<Event> nodeEventIds = Set<Event>.identity()..addAll(nodeEvents);
    final List<Event> userPrompts = _rootUserPrompts
        .where((Event e) => !nodeEventIds.contains(e))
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

  /// Ensure a sequence barrier is set up for dynamic nodes under parentPath.
  ReplaySequenceBarrier prepareParentSequenceBarrier(
    Context ctx,
    String parentPath,
  ) {
    return _parentSequenceBarriers.putIfAbsent(parentPath, () {
      _ensureIndex(ctx);
      final List<Event> events = _sealedParents.contains(parentPath)
          ? (_transitiveEventsByParent[parentPath] ?? <Event>[])
          : (_eventsByParent[parentPath] ?? <Event>[]);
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
    final LinkedHashSet<String> sequence = LinkedHashSet<String>();
    final Set<String> completed = <String>{};
    final InterruptTracker interrupts = InterruptTracker();
    final Map<String, Set<String>> openInterrupts = <String, Set<String>>{};
    final String invocationId = ctx.invocationContext.invocationId;

    for (final Event event in events) {
      if (invocationId.isNotEmpty && event.invocationId != invocationId) {
        continue;
      }

      if (isUserReply(event)) {
        for (final InterruptReply reply
            in interrupts.replies(event) ?? const <InterruptReply>[]) {
          openInterrupts[reply.owner]?.remove(reply.interruptId);
        }
        continue;
      }

      final String eventNodePath = event.nodeInfo.path;
      final NodePathBuilder eventPathBuilder = NodePathBuilder.fromString(
        eventNodePath,
      );
      final bool belowBase = eventPathBuilder.isDescendantOf(basePathBuilder);
      if (event.errorCode != null) {
        for (final (String fid, String owner) in interrupts.seal(
          event,
          eventNodePath,
        )) {
          openInterrupts[owner]?.remove(fid);
          if (!belowBase) {
            completed.remove(owner);
          }
          if ((openInterrupts[owner]?.isEmpty ?? true) &&
              !completed.contains(owner)) {
            sequence.remove(owner);
          }
        }
      }

      if (!belowBase) {
        interrupts.record(event, null);
        continue;
      }

      final NodePathBuilder childPath = basePathBuilder.getDirectChild(
        eventPathBuilder,
      );
      final String segment = childPath.leafSegment;
      final (Set<String> interruptIds, _) = interrupts.record(event, segment);
      if (interruptIds.isNotEmpty) {
        openInterrupts
            .putIfAbsent(segment, () => <String>{})
            .addAll(interruptIds);
      }
      // Nested waits can invalidate a slot but cannot place a dynamic child.
      if (strictDirectChild && eventPathBuilder != childPath) {
        continue;
      }

      // Only direct child events, events with delegated output for the child,
      // or descendant interrupt events represent terminal outcomes for the child itself.
      final bool isInterrupt = interruptIds.isNotEmpty;
      final bool isChildEvent =
          eventPathBuilder == childPath ||
          (event.nodeInfo.outputFor?.contains(childPath.toString()) ?? false) ||
          isInterrupt;
      if (!isChildEvent) {
        continue;
      }

      if (_isTerminalEvent(event)) {
        final bool hasResult = _eventHasResult(event);
        if (isInterrupt) {
          completed.remove(segment);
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
        sequence.remove(segment);
        sequence.add(segment);
        if (!isInterrupt && hasResult) {
          completed.add(segment);
        }
      }
    }

    return (sequence.toList(), completed);
  }

  bool _eventHasResult(Event event) {
    return (event.hasOutput && event.output != null) ||
        ((event.nodeInfo.messageAsOutput ?? false) && event.content != null) ||
        event.actions.route != null ||
        event.actions.transferToAgent != null;
  }

  bool _isTerminalEvent(Event event) => isTerminalWorkflowEvent(event);

  /// Advance sequence barrier if initialized for parentPath.
  void advanceSequence(String parentPath, String key) {
    _parentSequenceBarriers[parentPath]?.checkAndAdvance(key);
  }

  /// Wait for sequence barrier if initialized for parentPath.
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
