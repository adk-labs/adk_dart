/// Session event compaction interfaces and summarizer implementations.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;

import '../agents/abort_signal.dart';
import '../agents/base_agent.dart';
import '../agents/llm_agent.dart';
import '../events/event.dart';
import '../events/event_actions.dart';
import '../events/rewind_events.dart';
import '../flows/llm_flows/contents.dart' as contents_flow;
import '../models/gemini_llm_connection.dart';
import '../sessions/base_session_service.dart';
import '../sessions/session.dart';
import '../telemetry/tracing.dart' as tracing;
import '../types/content.dart';
import '../utils/function_call_names.dart';
import 'app.dart';
import 'base_events_summarizer.dart';
import 'llm_event_summarizer.dart';

final Expando<bool> _autoCreatedSummarizers = Expando<bool>(
  '_adk_auto_created_compaction_summarizer',
);

void _ensureCompactionSummarizer({
  required EventsCompactionConfig config,
  BaseAgent? agent,
  String? agentName,
}) {
  if (config.summarizer != null) {
    return;
  }
  if (agent != null &&
      agent is! LlmAgent &&
      (agentName == null || agentName.isEmpty)) {
    throw ArgumentError(
      'No BaseEventsSummarizer provided and root agent is not an LlmAgent.',
    );
  }
  if (agent is LlmAgent) {
    final LlmEventSummarizer summarizer = LlmEventSummarizer(
      llm: agent.canonicalModel,
    );
    _autoCreatedSummarizers[summarizer] = true;
    config.summarizer = summarizer;
  }
}

/// Whether [config] has token-threshold compaction parameters configured.
bool hasTokenThresholdConfig(EventsCompactionConfig? config) {
  return config != null &&
      config.tokenThreshold != null &&
      config.eventRetentionSize != null;
}

/// Whether [config] has sliding-window compaction parameters configured.
bool hasSlidingWindowConfig(EventsCompactionConfig? config) {
  return config != null &&
      config.compactionInterval > 0 &&
      config.overlapSize >= 0;
}

Set<String> _eventFunctionCallIds(Event event) {
  return event
      .getFunctionCalls()
      .map((FunctionCall call) => call.id)
      .whereType<String>()
      .toSet();
}

Set<String> _eventFunctionResponseIds(Event event) {
  return event
      .getFunctionResponses()
      .map((FunctionResponse response) => response.id)
      .whereType<String>()
      .toSet();
}

Set<String> _eventResolvedResponseIds(Event event) {
  final Set<String> pendingInEvent = <String>{
    ...event.actions.requestedToolConfirmations.keys,
    ...event.actions.requestedAuthConfigs.keys,
  };
  return _eventFunctionResponseIds(event).difference(pendingInEvent);
}

const Set<String> _syntheticHitlToolNames = clientFunctionCallNames;

/// Returns function-call IDs opened in [events] that can never be answered.
Set<String> _provablyDeadCallIds(
  List<Event> events, {
  required List<Event> allEvents,
  required String? newestInvocationId,
}) {
  final Set<String> protectedIds = <String>{};
  final Set<String> answeredIds = <String>{};

  for (final Event event in allEvents) {
    final bool isNewestOrUnscoped =
        event.invocationId.isEmpty || event.invocationId == newestInvocationId;
    final Set<String>? longRunningIds = event.longRunningToolIds;
    if (longRunningIds != null && longRunningIds.isNotEmpty) {
      if (isNewestOrUnscoped) {
        protectedIds.addAll(longRunningIds);
      } else {
        final Set<String> syntheticHitlIds = event
            .getFunctionCalls()
            .where(
              (FunctionCall fc) =>
                  fc.id != null &&
                  fc.id!.isNotEmpty &&
                  _syntheticHitlToolNames.contains(fc.name),
            )
            .map((FunctionCall fc) => fc.id!)
            .toSet();
        protectedIds.addAll(longRunningIds.difference(syntheticHitlIds));
      }
    }
    if (isNewestOrUnscoped) {
      protectedIds.addAll(event.actions.requestedToolConfirmations.keys);
      protectedIds.addAll(event.actions.requestedAuthConfigs.keys);
    }
    answeredIds.addAll(_eventResolvedResponseIds(event));
  }

  final Set<String> deadIds = <String>{};
  for (final Event event in events) {
    if (newestInvocationId != null &&
        newestInvocationId.isNotEmpty &&
        event.invocationId == newestInvocationId) {
      continue;
    }
    for (final String callId in _eventFunctionCallIds(event)) {
      if (!protectedIds.contains(callId) && !answeredIds.contains(callId)) {
        deadIds.add(callId);
      }
    }
  }
  return deadIds;
}

List<Event> _longestSelfContainedPrefix(
  List<Event> events, {
  List<Event>? allEvents,
}) {
  int runPass(Set<String> deadIds) {
    final Set<String> openIds = <String>{};
    int safeLength = 0;
    for (int index = 0; index < events.length; index += 1) {
      final Event event = events[index];
      openIds.removeAll(_eventFunctionResponseIds(event));
      openIds.addAll(_eventFunctionCallIds(event).difference(deadIds));
      openIds.addAll(
        event.actions.requestedToolConfirmations.keys.toSet().difference(
          deadIds,
        ),
      );
      openIds.addAll(
        event.actions.requestedAuthConfigs.keys.toSet().difference(deadIds),
      );
      if (openIds.isEmpty) {
        safeLength = index + 1;
      }
    }
    return safeLength;
  }

  final int safeLength = runPass(const <String>{});
  if (safeLength == events.length) {
    return events;
  }
  if (allEvents == null) {
    return events.take(safeLength).toList(growable: false);
  }
  if (safeLength > 0 &&
      events[safeLength - 1].invocationId != events[safeLength].invocationId) {
    return events.take(safeLength).toList(growable: false);
  }

  String? newestInvocationId;
  for (int i = allEvents.length - 1; i >= 0; i -= 1) {
    final Event event = allEvents[i];
    if (event.invocationId.isNotEmpty && event.actions.compaction == null) {
      newestInvocationId = event.invocationId;
      break;
    }
  }

  final Set<String> deadIds = _provablyDeadCallIds(
    events,
    allEvents: allEvents,
    newestInvocationId: newestInvocationId,
  );
  if (deadIds.isEmpty) {
    return events.take(safeLength).toList(growable: false);
  }

  final int secondPassLength = runPass(deadIds);
  final int finalLength =
      secondPassLength > safeLength ? secondPassLength : safeLength;
  return events.take(finalLength).toList(growable: false);
}

int _safeTokenCompactionSplitIndex({
  required List<Event> candidateEvents,
  required int eventRetentionSize,
}) {
  final int initialSplit = candidateEvents.length - eventRetentionSize;
  if (initialSplit <= 0) {
    return 0;
  }

  final Set<String> unmatchedResponseIds = <String>{};
  int bestSplit = 0;

  for (int i = candidateEvents.length - 1; i >= 0; i -= 1) {
    unmatchedResponseIds.addAll(_eventFunctionResponseIds(candidateEvents[i]));
    unmatchedResponseIds.removeAll(_eventFunctionCallIds(candidateEvents[i]));

    if (unmatchedResponseIds.isEmpty && i <= initialSplit) {
      bestSplit = i;
      break;
    }
  }

  return bestSplit;
}

/// Runs token-threshold compaction when the configured threshold is exceeded.
Future<bool> runCompactionForTokenThresholdConfig({
  required EventsCompactionConfig? config,
  required Session session,
  required BaseSessionService sessionService,
  BaseAgent? agent,
  String? agentName,
  String? currentBranch,
  String? isolationScope,
  AdkAbortSignal? abortSignal,
}) async {
  if (abortSignal?.aborted == true) {
    return false;
  }
  if (!hasTokenThresholdConfig(config) || config == null) {
    return false;
  }
  final String resolvedAgentName =
      (agentName != null && agentName.isNotEmpty)
      ? agentName
      : (agent?.name ?? 'agent');
  final String lookupAgentName = agentName ?? '';

  final List<Event> rewoundEvents = applyRewinds(session.events);
  final List<Event> events = rewoundEvents
      .where((Event e) => e.isolationScope == isolationScope)
      .toList(growable: false);
  final int? promptTokenCount = latestPromptTokenCount(
    events: rewoundEvents,
    currentBranch: currentBranch,
    agentName: lookupAgentName,
    isolationScope: isolationScope,
  );
  if (promptTokenCount == null || promptTokenCount < config.tokenThreshold!) {
    return false;
  }

  final Event? latestCompactionEvent = _latestCompactionEvent(events);
  final double lastCompactedEnd = latestCompactionEndTimestamp(events);
  final List<Event> candidates = events
      .where(
        (Event event) =>
            event.actions.compaction == null &&
            event.timestamp > lastCompactedEnd,
      )
      .toList(growable: false);

  if (candidates.length <= config.eventRetentionSize!) {
    return false;
  }

  final int splitIndex = config.eventRetentionSize == 0
      ? candidates.length
      : _safeTokenCompactionSplitIndex(
          candidateEvents: candidates,
          eventRetentionSize: config.eventRetentionSize!,
        );
  if (splitIndex <= 0) {
    return false;
  }

  List<Event> eventsToCompact = candidates
      .take(splitIndex)
      .map((Event event) => event.copyWith())
      .toList(growable: false);
  eventsToCompact = _longestSelfContainedPrefix(
    eventsToCompact,
    allEvents: events,
  );
  if (eventsToCompact.isEmpty) {
    return false;
  }

  if (latestCompactionEvent != null &&
      latestCompactionEvent.actions.compaction != null) {
    final EventCompaction compaction =
        latestCompactionEvent.actions.compaction!;
    final Event seedEvent = Event(
      timestamp: compaction.startTimestamp,
      author: 'model',
      content: compaction.compactedContent.copyWith(),
      branch: latestCompactionEvent.branch,
      isolationScope: latestCompactionEvent.isolationScope,
      invocationId: Event.newId(),
    );
    eventsToCompact = <Event>[seedEvent, ...eventsToCompact];
  }

  if (!_isRangeWorthCompacting(
    events: events,
    eventsToCompact: eventsToCompact,
  )) {
    return false;
  }

  final List<Event> compactedRange = eventsToCompact;
  eventsToCompact = _withoutToolSubBranchEvents(
    compactedRange,
    events: events,
    currentBranch: currentBranch,
    agentName: lookupAgentName,
  );
  if (eventsToCompact.isEmpty) {
    return false;
  }

  _ensureCompactionSummarizer(
    config: config,
    agent: agent,
    agentName: agentName,
  );

  final Event? compactionEvent = await _createCompactionEventWithTrace(
    session: session,
    config: config,
    events: events,
    eventsToCompact: eventsToCompact,
    compactedRange: compactedRange,
    trigger: 'token_threshold',
    author: resolvedAgentName,
    branch: currentBranch,
    abortSignal: abortSignal,
  );
  if (compactionEvent == null || abortSignal?.aborted == true) {
    return false;
  }
  compactionEvent.isolationScope = isolationScope;
  await sessionService.appendEvent(session: session, event: compactionEvent);
  return true;
}

/// Runs sliding-window compaction for [app] and [session].
///
/// Yields the sliding-window compaction event, if one is produced. The caller
/// (the runner loop) is responsible for appending it to the session, so that
/// persistence of this event stays at the runtime's synchronization point.
/// The token-threshold fallback still appends internally via [sessionService].
Stream<Event> runCompactionForSlidingWindow({
  required App app,
  required Session session,
  required BaseSessionService sessionService,
  bool skipTokenCompaction = false,
  AdkAbortSignal? abortSignal,
}) {
  return streamCompactionForSlidingWindowConfig(
    config: app.eventsCompactionConfig,
    session: session,
    sessionService: sessionService,
    agent: app.rootAgent,
    skipTokenCompaction: skipTokenCompaction,
    abortSignal: abortSignal,
  );
}

/// Streams sliding-window compaction events for [config] and [session] without
/// appending the sliding-window event to [sessionService].
Stream<Event> streamCompactionForSlidingWindowConfig({
  required EventsCompactionConfig? config,
  required Session session,
  required BaseSessionService sessionService,
  BaseAgent? agent,
  String? agentName,
  String? currentBranch,
  bool skipTokenCompaction = false,
  String? isolationScope,
  AdkAbortSignal? abortSignal,
}) async* {
  if (config == null || abortSignal?.aborted == true) {
    return;
  }
  final String resolvedAgentName =
      (agentName != null && agentName.isNotEmpty)
      ? agentName
      : (agent?.name ?? 'agent');

  if (!skipTokenCompaction) {
    final bool tokenCompacted = await runCompactionForTokenThresholdConfig(
      config: config,
      session: session,
      sessionService: sessionService,
      agent: agent,
      agentName: agentName,
      currentBranch: currentBranch,
      isolationScope: isolationScope,
      abortSignal: abortSignal,
    );
    if (tokenCompacted || abortSignal?.aborted == true) {
      return;
    }
  }

  final Event? compactionEvent = await _buildSlidingWindowCompactionEvent(
    config: config,
    session: session,
    agent: agent,
    agentName: agentName,
    resolvedAgentName: resolvedAgentName,
    currentBranch: currentBranch,
    isolationScope: isolationScope,
    abortSignal: abortSignal,
  );
  if (compactionEvent != null && abortSignal?.aborted != true) {
    yield compactionEvent;
  }
}

/// Runs sliding-window compaction for [config] and [session] and appends any
/// resulting compaction event to [sessionService].
Future<bool> runCompactionForSlidingWindowConfig({
  required EventsCompactionConfig? config,
  required Session session,
  required BaseSessionService sessionService,
  BaseAgent? agent,
  String? agentName,
  String? currentBranch,
  bool skipTokenCompaction = false,
  String? isolationScope,
  AdkAbortSignal? abortSignal,
}) async {
  if (config == null || abortSignal?.aborted == true) {
    return false;
  }
  final String resolvedAgentName =
      (agentName != null && agentName.isNotEmpty)
      ? agentName
      : (agent?.name ?? 'agent');

  if (!skipTokenCompaction) {
    final bool tokenCompacted = await runCompactionForTokenThresholdConfig(
      config: config,
      session: session,
      sessionService: sessionService,
      agent: agent,
      agentName: agentName,
      currentBranch: currentBranch,
      isolationScope: isolationScope,
      abortSignal: abortSignal,
    );
    if (tokenCompacted) {
      return true;
    }
    if (abortSignal?.aborted == true) {
      return false;
    }
  }

  final Event? compactionEvent = await _buildSlidingWindowCompactionEvent(
    config: config,
    session: session,
    agent: agent,
    agentName: agentName,
    resolvedAgentName: resolvedAgentName,
    currentBranch: currentBranch,
    isolationScope: isolationScope,
    abortSignal: abortSignal,
  );
  if (compactionEvent == null || abortSignal?.aborted == true) {
    return false;
  }
  await sessionService.appendEvent(session: session, event: compactionEvent);
  return true;
}

Future<Event?> _buildSlidingWindowCompactionEvent({
  required EventsCompactionConfig config,
  required Session session,
  required BaseAgent? agent,
  required String? agentName,
  required String resolvedAgentName,
  required String? currentBranch,
  required String? isolationScope,
  AdkAbortSignal? abortSignal,
}) async {
  if (abortSignal?.aborted == true) {
    return null;
  }
  if (!hasSlidingWindowConfig(config)) {
    return null;
  }

  final List<Event> events = applyRewinds(session.events)
      .where((Event e) => e.isolationScope == isolationScope)
      .toList(growable: false);
  if (events.isEmpty) {
    return null;
  }
  final double lastCompactedEnd = latestCompactionEndTimestamp(events);
  final Map<String, double> invocationLatestTimestamps = <String, double>{};
  for (final Event event in events) {
    if (event.invocationId.isNotEmpty && event.actions.compaction == null) {
      final double prev = invocationLatestTimestamps[event.invocationId] ?? 0.0;
      invocationLatestTimestamps[event.invocationId] = math.max(
        prev,
        event.timestamp,
      );
    }
  }

  final List<String> uniqueInvocationIds = invocationLatestTimestamps.keys
      .toList(growable: false);
  final List<String> newInvocationIds = uniqueInvocationIds
      .where(
        (String invId) => invocationLatestTimestamps[invId]! > lastCompactedEnd,
      )
      .toList(growable: false);

  if (newInvocationIds.length < config.compactionInterval) {
    return null;
  }

  final String endInvId = newInvocationIds.last;
  final String firstNewInvId = newInvocationIds.first;
  final int firstNewInvIdx = uniqueInvocationIds.indexOf(firstNewInvId);
  final int startIdx = math.max(0, firstNewInvIdx - config.overlapSize);
  final String startInvId = uniqueInvocationIds[startIdx];

  int lastEventIdx = -1;
  for (int i = events.length - 1; i >= 0; i -= 1) {
    if (events[i].invocationId == endInvId) {
      lastEventIdx = i;
      break;
    }
  }

  List<Event> eventsToCompact = <Event>[];
  if (lastEventIdx != -1) {
    int firstEventStartInvIdx = -1;
    for (int i = 0; i < events.length; i += 1) {
      if (events[i].invocationId == startInvId) {
        firstEventStartInvIdx = i;
        break;
      }
    }
    if (firstEventStartInvIdx != -1 && firstEventStartInvIdx <= lastEventIdx) {
      eventsToCompact = events
          .sublist(firstEventStartInvIdx, lastEventIdx + 1)
          .where((Event e) => e.actions.compaction == null)
          .toList(growable: false);
      eventsToCompact = _longestSelfContainedPrefix(
        eventsToCompact,
        allEvents: events,
      );
    }
  }

  if (eventsToCompact.isEmpty ||
      !_isRangeWorthCompacting(
        events: events,
        eventsToCompact: eventsToCompact,
      )) {
    return null;
  }

  final List<Event> compactedRange = eventsToCompact;
  eventsToCompact = _withoutToolSubBranchEvents(
    compactedRange,
    events: events,
    currentBranch: null,
    agentName: '',
  );
  if (eventsToCompact.isEmpty) {
    return null;
  }

  _ensureCompactionSummarizer(
    config: config,
    agent: agent,
    agentName: agentName,
  );

  final Event? compactionEvent = await _createCompactionEventWithTrace(
    session: session,
    config: config,
    events: events,
    eventsToCompact: eventsToCompact,
    compactedRange: compactedRange,
    trigger: 'sliding_window',
    author: resolvedAgentName,
    branch: currentBranch,
    abortSignal: abortSignal,
  );
  if (compactionEvent == null || abortSignal?.aborted == true) {
    return null;
  }
  if (isolationScope != null) {
    compactionEvent.isolationScope = isolationScope;
  }
  return compactionEvent;
}

Content? _requestContent(Event event) {
  final EventCompaction? compaction = event.actions.compaction;
  if (compaction != null) {
    return compaction.compactedContent;
  }
  return event.content;
}

int _serializedSize(List<Event> events) {
  int total = 0;
  for (final Event event in events) {
    total += _countCharsInContent(_requestContent(event));
  }
  return total;
}

int _promptCharsSaved({
  required List<Event> events,
  required Event compactionEvent,
}) {
  final List<Event> before = contents_flow.processCompactionEvents(events);
  final List<Event> after = contents_flow.processCompactionEvents(<Event>[
    ...events,
    compactionEvent,
  ]);
  return _serializedSize(before) - _serializedSize(after);
}

int _removablePromptChars({
  required List<Event> events,
  required List<Event> eventsToCompact,
}) {
  if (eventsToCompact.isEmpty) {
    return 0;
  }
  double startTs = eventsToCompact.first.timestamp;
  double endTs = eventsToCompact.first.timestamp;
  for (final Event event in eventsToCompact) {
    if (event.timestamp < startTs) {
      startTs = event.timestamp;
    }
    if (event.timestamp > endTs) {
      endTs = event.timestamp;
    }
  }
  final Event weightlessSummary = Event(
    invocationId: '',
    author: 'agent',
    actions: EventActions(
      compaction: EventCompaction(
        startTimestamp: startTs,
        endTimestamp: endTs,
        compactedContent: Content(role: 'model', parts: <Part>[]),
      ),
    ),
  );
  return _promptCharsSaved(events: events, compactionEvent: weightlessSummary);
}

/// Returns surviving `(eventIndex, startTimestamp, endTimestamp)` compaction
/// ranges in original event order.
///
/// A containing range supersedes its contained ranges; identical ranges keep
/// the latest event.
List<(int, double, double)> getCompactionRanges(List<Event> events) {
  final List<(int, double, double)> ranges = <(int, double, double)>[];
  final List<(int, double, double)> comparable = <(int, double, double)>[];
  final Set<int> retained = <int>{};
  for (int index = 0; index < events.length; index += 1) {
    final EventCompaction? compaction = events[index].actions.compaction;
    if (compaction == null) {
      continue;
    }
    final double start = compaction.startTimestamp;
    final double end = compaction.endTimestamp;
    final (int, double, double) item = (index, start, end);
    ranges.appendRangeItem(item);
    if (start.isNaN || end.isNaN) {
      // NaN bounds neither contain another range nor are contained by one.
      retained.add(index);
    } else {
      comparable.add(item);
    }
  }

  comparable.sort(((int, double, double) a, (int, double, double) b) {
    final int startCmp = a.$2.compareTo(b.$2);
    if (startCmp != 0) {
      return startCmp;
    }
    final int endCmp = b.$3.compareTo(a.$3);
    if (endCmp != 0) {
      return endCmp;
    }
    return b.$1.compareTo(a.$1);
  });

  double? maxEnd;
  for (final (int index, double _, double end) in comparable) {
    if (maxEnd == null || end > maxEnd) {
      retained.add(index);
      maxEnd = end;
    }
  }
  return <(int, double, double)>[
    for (final (int, double, double) item in ranges)
      if (retained.contains(item.$1)) item,
  ];
}

extension on List<(int, double, double)> {
  void appendRangeItem((int, double, double) item) => add(item);
}

Event? _latestCompactionEvent(List<Event> events) {
  final List<(int, double, double)> ranges = getCompactionRanges(events);
  return ranges.isEmpty ? null : events[ranges.last.$1];
}

int _previousSummaryChars(List<Event> events) {
  final Event? latest = _latestCompactionEvent(events);
  if (latest == null) {
    return 0;
  }
  return _serializedSize(<Event>[latest]);
}

bool _isRangeWorthCompacting({
  required List<Event> events,
  required List<Event> eventsToCompact,
}) {
  return _removablePromptChars(
        events: events,
        eventsToCompact: eventsToCompact,
      ) >
      _previousSummaryChars(events);
}

Future<T?> _awaitWithAbort<T>(
  Future<T> future,
  AdkAbortSignal? abortSignal,
) async {
  if (abortSignal == null) {
    return future;
  }
  if (abortSignal.aborted) {
    unawaited(future.then((_) {}, onError: (Object _, StackTrace _) {}));
    return null;
  }
  final Completer<T?> completer = Completer<T?>();
  void onAbort(Object? _) {
    if (!completer.isCompleted) {
      completer.complete(null);
    }
  }

  abortSignal.addListener(onAbort);
  unawaited(
    future.then(
      (T value) {
        abortSignal.removeListener(onAbort);
        if (!completer.isCompleted) {
          completer.complete(value);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        abortSignal.removeListener(onAbort);
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
    ),
  );
  return completer.future;
}

List<Event> _withoutToolSubBranchEvents(
  List<Event> eventsToCompact, {
  required List<Event> events,
  required String? currentBranch,
  required String agentName,
}) {
  final Set<String> toolCallIds = <String>{};
  for (final Event event in events) {
    for (final FunctionCall call in event.getFunctionCalls()) {
      final String? id = call.id;
      if (id != null && id.isNotEmpty) {
        toolCallIds.add(id);
      }
    }
  }
  return <Event>[
    for (final Event event in eventsToCompact)
      if (!_isFilteredToolSubBranchEvent(
        event,
        currentBranch: currentBranch,
        agentName: agentName,
        toolCallIds: toolCallIds,
      ))
        event,
  ];
}

bool _isFilteredToolSubBranchEvent(
  Event event, {
  required String? currentBranch,
  required String agentName,
  required Set<String> toolCallIds,
}) {
  final String? branch = event.branch;
  if (currentBranch != null &&
      currentBranch.isNotEmpty &&
      branch != null &&
      branch.isNotEmpty &&
      branch != currentBranch &&
      !branch.startsWith('$currentBranch.') &&
      !currentBranch.startsWith('$branch.')) {
    return contents_flow.isToolSubBranchEvent(null, event, '', toolCallIds);
  }
  return contents_flow.isToolSubBranchEvent(
    currentBranch,
    event,
    agentName,
    toolCallIds,
  );
}

void _widenToCompactedRange(
  Event compactionEvent, {
  required List<Event> summarized,
  required List<Event> compactedRange,
}) {
  final EventCompaction? compaction = compactionEvent.actions.compaction;
  if (compaction == null || summarized.isEmpty || compactedRange.isEmpty) {
    return;
  }
  if (compaction.startTimestamp == summarized.first.timestamp) {
    compaction.startTimestamp = compactedRange.first.timestamp;
  }
  if (compaction.endTimestamp == summarized.last.timestamp) {
    compaction.endTimestamp = compactedRange.last.timestamp;
  }
}

Future<Event?> _createCompactionEventWithTrace({
  required Session session,
  required EventsCompactionConfig config,
  required List<Event> events,
  required List<Event> eventsToCompact,
  List<Event>? compactedRange,
  required String trigger,
  required String author,
  String? branch,
  AdkAbortSignal? abortSignal,
}) {
  return tracing.tracer.inSpanAsync<Event?>(
    'compact_events $trigger',
    (tracing.TraceSpanRecord span) async {
      if (abortSignal?.aborted == true) {
        return null;
      }
      final Object? rawSummarizer = config.summarizer;
      if (rawSummarizer is BaseEventsSummarizer) {
        try {
          final Event? summarizedEvent = await _awaitWithAbort<Event?>(
            rawSummarizer.maybeSummarizeEvents(events: eventsToCompact),
            abortSignal,
          );
          if (abortSignal?.aborted == true) {
            return null;
          }
          if (summarizedEvent != null) {
            if (compactedRange != null && compactedRange.isNotEmpty) {
              _widenToCompactedRange(
                summarizedEvent,
                summarized: eventsToCompact,
                compactedRange: compactedRange,
              );
            }
            final int charsSaved = _promptCharsSaved(
              events: events,
              compactionEvent: summarizedEvent,
            );
            span.setAttributes(<String, Object?>{
              ..._buildCompactionResultAttributes(summarizedEvent),
              'gen_ai.compaction.prompt_chars_saved': charsSaved,
            });
          }
          return summarizedEvent;
        } catch (error, stackTrace) {
          if (abortSignal?.aborted == true) {
            return null;
          }
          if (_autoCreatedSummarizers[rawSummarizer] == true &&
              error is StateError) {
            // Fall through to deterministic fallback summary when the default
            // LLM model is used offline without an API key configured.
          } else {
            developer.log(
              'Failed to compact events ($trigger); skipping compaction: $error',
              name: 'adk_dart.compaction',
              error: error,
              stackTrace: stackTrace,
            );
            return null;
          }
        }
      }

      final Content? compacted = await _awaitWithAbort<Content?>(
        _summarizeEventsOrNull(
          eventsToCompact,
          summarizer: rawSummarizer,
        ),
        abortSignal,
      );
      if (compacted == null || abortSignal?.aborted == true) {
        return null;
      }
      final Event compactionEvent = Event(
        invocationId: 'compaction_${DateTime.now().microsecondsSinceEpoch}',
        author: author,
        branch: branch,
        actions: EventActions(
          skipSummarization: true,
          compaction: EventCompaction(
            startTimestamp: eventsToCompact.first.timestamp,
            endTimestamp: eventsToCompact.last.timestamp,
            compactedContent: compacted,
          ),
        ),
      );
      if (compactedRange != null && compactedRange.isNotEmpty) {
        _widenToCompactedRange(
          compactionEvent,
          summarized: eventsToCompact,
          compactedRange: compactedRange,
        );
      }
      final int charsSaved = _promptCharsSaved(
        events: events,
        compactionEvent: compactionEvent,
      );
      span.setAttributes(<String, Object?>{
        ..._buildCompactionResultAttributes(compactionEvent),
        'gen_ai.compaction.prompt_chars_saved': charsSaved,
      });
      return compactionEvent;
    },
    attributes: _buildCompactionAttributes(
      sessionId: session.id,
      trigger: trigger,
      summarizerType: _summarizerType(config.summarizer),
      eventCount: eventsToCompact.length,
      tokenThreshold: config.tokenThreshold,
      eventRetentionSize: config.eventRetentionSize,
      compactionInterval: config.compactionInterval,
      overlapSize: config.overlapSize,
    ),
  );
}

Map<String, Object?> _buildCompactionAttributes({
  required String sessionId,
  required String trigger,
  required String summarizerType,
  required int eventCount,
  int? tokenThreshold,
  int? eventRetentionSize,
  int? compactionInterval,
  int? overlapSize,
}) {
  final Map<String, Object?> attributes = <String, Object?>{
    'gen_ai.operation.name': 'compact_events',
    'gen_ai.conversation.id': sessionId,
    'gen_ai.compaction.trigger': trigger,
    'gen_ai.compaction.summarizer_type': summarizerType,
    'gen_ai.compaction.event_count': eventCount,
    'gen_ai.compaction.compaction_interval': compactionInterval,
    'gen_ai.compaction.overlap_size': overlapSize,
  };
  if (tokenThreshold != null) {
    attributes['gen_ai.compaction.token_threshold'] = tokenThreshold;
  }
  if (eventRetentionSize != null) {
    attributes['gen_ai.compaction.event_retention_size'] = eventRetentionSize;
  }
  return attributes;
}

Map<String, Object?> _buildCompactionResultAttributes(Event event) {
  final EventCompaction? compaction = event.actions.compaction;
  if (compaction == null) {
    return const <String, Object?>{};
  }
  return <String, Object?>{
    'gen_ai.compaction.result_event_id': event.id,
    'gen_ai.compaction.start_timestamp': compaction.startTimestamp,
    'gen_ai.compaction.end_timestamp': compaction.endTimestamp,
  };
}

String _summarizerType(Object? summarizer) {
  if (summarizer == null) {
    return 'default';
  }
  return summarizer.runtimeType.toString();
}

int? _estimatePromptTokenCount({
  required List<Event> events,
  required String? currentBranch,
  required String agentName,
  String? isolationScope,
}) {
  final List<Content> effectiveContents = contents_flow.getContents(
    currentBranch: currentBranch,
    events: events,
    agentName: agentName,
    isolationScope: isolationScope,
  );
  int totalChars = 0;
  for (final Content content in effectiveContents) {
    totalChars += _countCharsInContent(content);
  }
  if (totalChars <= 0) {
    return null;
  }
  return totalChars ~/ 4;
}

// Returns events before [start] needed to pair `FunctionResponse` events at or after [start].
List<Event> _earlierCallsAnsweredBy(List<Event> events, int start) {
  final Set<String> callIdsFromStart = <String>{};
  final Set<String> unmatchedRespIds = <String>{};
  for (int i = start; i < events.length; i += 1) {
    final Event event = events[i];
    callIdsFromStart.addAll(_eventFunctionCallIds(event));
    for (final String respId in _eventFunctionResponseIds(event)) {
      if (!callIdsFromStart.contains(respId)) {
        unmatchedRespIds.add(respId);
      }
    }
  }
  if (unmatchedRespIds.isEmpty) {
    return const <Event>[];
  }

  final Set<int> neededIndices = <int>{};
  final Set<String> siblingCallIds = <String>{};
  for (int i = start - 1; i >= 0; i -= 1) {
    final Set<String> callIds = _eventFunctionCallIds(events[i]);
    final Set<String> matched = callIds.intersection(unmatchedRespIds);
    if (matched.isNotEmpty) {
      neededIndices.add(i);
      siblingCallIds.addAll(callIds);
      unmatchedRespIds.removeAll(matched);
      if (unmatchedRespIds.isEmpty) {
        break;
      }
    }
  }
  if (neededIndices.isEmpty) {
    return const <Event>[];
  }

  for (int i = 0; i < start; i += 1) {
    if (neededIndices.contains(i)) {
      continue;
    }
    if (_eventFunctionResponseIds(events[i]).intersection(siblingCallIds).isNotEmpty) {
      neededIndices.add(i);
    }
  }

  final List<int> sortedIndices = neededIndices.toList()..sort();
  return <Event>[for (final int idx in sortedIndices) events[idx]];
}

/// Returns the latest prompt token count estimate from [events].
int? latestPromptTokenCount({
  required List<Event> events,
  required String? currentBranch,
  required String agentName,
  String? isolationScope,
}) {
  final List<Event> scopedEvents = events
      .where((Event e) => e.isolationScope == isolationScope)
      .toList(growable: false);
  for (int i = scopedEvents.length - 1; i >= 0; i -= 1) {
    final Event event = scopedEvents[i];
    if (event.actions.compaction != null) {
      // Counts at or before a summarization describe a prompt it replaced.
      break;
    }
    if (agentName.isNotEmpty && event.author != agentName) {
      continue;
    }
    final int? found = _extractPromptTokenCount(event.usageMetadata);
    if (found != null) {
      final List<Event> trailingSlice = <Event>[
        ..._earlierCallsAnsweredBy(scopedEvents, i),
        ...scopedEvents.sublist(i),
      ];
      final int trailingEstimate =
          _estimatePromptTokenCount(
            events: trailingSlice,
            currentBranch: currentBranch,
            agentName: agentName,
            isolationScope: isolationScope,
          ) ??
          0;
      return found + trailingEstimate;
    }
  }

  return _estimatePromptTokenCount(
    events: events,
    currentBranch: currentBranch,
    agentName: agentName,
    isolationScope: isolationScope,
  );
}

/// Counts characters in [content] for prompt-size estimation.
///
/// Dart's [jsonEncode] emits non-ASCII Unicode characters natively (matching
/// Python's `json.dumps(..., ensure_ascii=False)`), so CJK/Cyrillic/Greek tool
/// args and responses are not inflated into 6-character `\uXXXX` escapes.
int _countCharsInContent(Content? content) {
  if (content == null || content.parts.isEmpty) {
    return 0;
  }
  int totalChars = 0;
  for (final Part part in content.parts) {
    final String? text = part.text;
    if (text != null && text.isNotEmpty) {
      totalChars += text.length;
    }
    final FunctionCall? call = part.functionCall;
    if (call != null) {
      totalChars += call.name.length;
      if (call.args.isNotEmpty) {
        try {
          totalChars += jsonEncode(call.args).length;
        } catch (_) {
          totalChars += call.args.toString().length;
        }
      }
    }
    final FunctionResponse? resp = part.functionResponse;
    if (resp != null) {
      totalChars += resp.name.length;
      if (resp.response.isNotEmpty) {
        try {
          totalChars += jsonEncode(resp.response).length;
        } catch (_) {
          totalChars += resp.response.toString().length;
        }
      }
    }
  }
  return totalChars;
}

/// Returns the latest end timestamp among compaction events.
double latestCompactionEndTimestamp(List<Event> events) {
  double latestEnd = 0.0;
  int latestIndex = -1;
  for (int i = 0; i < events.length; i += 1) {
    final EventCompaction? compaction = events[i].actions.compaction;
    if (compaction == null) {
      continue;
    }
    if (i >= latestIndex && compaction.endTimestamp > latestEnd) {
      latestIndex = i;
      latestEnd = compaction.endTimestamp;
    }
  }
  return latestEnd;
}

Future<Content?> _summarizeEventsOrNull(
  List<Event> events, {
  Object? summarizer,
}) async {
  if (summarizer is Function) {
    try {
      final Object? result = Function.apply(summarizer, <Object>[events]);
      final Object? resolved = result is Future ? await result : result;
      if (resolved == null) {
        return null;
      }
      final Content? content = _toContent(resolved);
      if (content != null) {
        return content;
      }
    } catch (error, stackTrace) {
      developer.log(
        'Summarizer failed during event compaction; skipping compaction: $error',
        name: 'adk_dart.compaction',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }
  return summarizeEvents(events, summarizer: summarizer);
}

/// Summarizes [events] using [summarizer] or fallback default summarization.
Future<Content> summarizeEvents(
  List<Event> events, {
  Object? summarizer,
}) async {
  if (summarizer is Function) {
    try {
      final Object? result = Function.apply(summarizer, <Object>[events]);
      final Object? resolved = result is Future ? await result : result;
      final Content? content = _toContent(resolved);
      if (content != null) {
        return content;
      }
    } catch (_) {
      // Fall back to default summarization.
    }
  }
  return _defaultSummary(events);
}

Content _defaultSummary(List<Event> events) {
  final List<String> lines = <String>[];
  for (final Event event in events) {
    final Content? content = event.content;
    if (content == null) {
      continue;
    }
    for (final Part part in content.parts) {
      if (part.text != null && part.text!.trim().isNotEmpty) {
        lines.add('[${event.author}] ${part.text!.trim()}');
      } else if (part.functionCall != null) {
        lines.add('[${event.author}] called ${part.functionCall!.name}');
      } else if (part.functionResponse != null) {
        lines.add('[${event.author}] ${part.functionResponse!.name} responded');
      }
      if (lines.length >= 12) {
        break;
      }
    }
    if (lines.length >= 12) {
      break;
    }
  }

  final String summaryText = lines.isEmpty
      ? 'Compacted ${events.length} events.'
      : 'Compacted ${events.length} events:\n${lines.join('\n')}';
  return Content.modelText(summaryText);
}

Content? _toContent(Object? value) {
  if (value is Content) {
    return value.copyWith();
  }
  if (value is String) {
    return Content.modelText(value);
  }
  return null;
}

int? _extractPromptTokenCount(Object? usageMetadata) {
  if (usageMetadata is GeminiUsageMetadata) {
    return usageMetadata.initialPromptTokenCount ??
        usageMetadata.promptTokenCount;
  }
  if (usageMetadata is Map) {
    // On multi-hop continuations, prompt_token_count totals input tokens across
    // all hops; initial_prompt_token_count reports the first hop's prompt size
    // and falls back to prompt_token_count on single-hop responses.
    final Object? raw =
        usageMetadata['initialPromptTokenCount'] ??
        usageMetadata['initial_prompt_token_count'] ??
        usageMetadata['promptTokenCount'] ??
        usageMetadata['prompt_token_count'];
    if (raw is int) {
      return raw;
    }
    if (raw is num) {
      return raw.toInt();
    }
    if (raw is String) {
      return int.tryParse(raw);
    }
  }
  return null;
}
