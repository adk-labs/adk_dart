/// LLM flow pipeline components and processors.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../events/isolation_scope.dart';
import '../../events/node_path_builder.dart';
import '../../events/rewind_events.dart';
import '../../integrations/openai/openai.dart';
import '../../models/anthropic_llm.dart';
import '../../models/base_llm.dart';
import '../../models/google_llm.dart';
import '../../models/lite_llm.dart';
import '../../models/llm_request.dart';
import '../../types/content.dart';
import '../../utils/content_utils.dart';
import '_fencing.dart';
import '_model_resolution.dart';
import 'base_llm_flow.dart';
import 'functions.dart';

List<Event> _filterSingleTurnNodeEvents(
  String? currentBranch,
  List<Event> events, {
  bool isSingleTurn = false,
  String? nodePath,
  bool allowAncestorNodePaths = false,
}) {
  if (!isSingleTurn) {
    return events;
  }
  final List<Event> filtered = events
      .where((Event e) => isEventBelongsToBranch(currentBranch, e))
      .toList(growable: false);
  if (nodePath == null || nodePath.isEmpty) {
    return filtered;
  }
  final NodePathBuilder selfPath = NodePathBuilder.fromString(nodePath);
  if (allowAncestorNodePaths) {
    return filtered
        .where(
          (Event e) =>
              selfPath.includesNodePath(e.nodeInfo.path) ||
              selfPath.isDescendantOf(
                NodePathBuilder.fromString(e.nodeInfo.path),
              ),
        )
        .toList(growable: false);
  }
  return filtered
      .where((Event e) => selfPath.includesNodePath(e.nodeInfo.path))
      .toList(growable: false);
}

Set<String> _collectFunctionCallIds(List<Event> events) {
  final Set<String> ids = <String>{};
  for (final Event event in events) {
    for (final FunctionCall call in event.getFunctionCalls()) {
      if (call.id != null && call.id!.isNotEmpty) {
        ids.add(call.id!);
      }
    }
  }
  return ids;
}

/// Builds request contents from session events with ADK-level filtering.
class ContentsLlmRequestProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'contents';

  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final LlmAgent agent = invocationContext.agent as LlmAgent;
    final List<Content> instructionContents = llmRequest.contents
        .map((Content content) => content.copyWith())
        .toList(growable: false);
    final BaseLlm canonicalModel = await resolveModelAsync(
      agent,
      invocationContext,
      llmRequest: llmRequest,
    );
    final bool preserveFunctionCallIds =
        canonicalModel is AnthropicLlm ||
        canonicalModel is LiteLlm ||
        canonicalModel is OpenAIResponsesLlm ||
        (canonicalModel is Gemini && canonicalModel.useInteractionsApi);
    final bool includeThoughtsFromOtherAgents =
        invocationContext.runConfig?.includeThoughtsFromOtherAgents ?? false;

    if (agent.includeContents == 'default' &&
        (llmRequest.previousInteractionId == null ||
            llmRequest.previousInteractionId!.isEmpty)) {
      llmRequest.contents = getContents(
        currentBranch: invocationContext.branch,
        events: invocationContext.session.events,
        agentName: agent.name,
        preserveFunctionCallIds: preserveFunctionCallIds,
        isolationScope: invocationContext.isolationScope,
        isSingleTurn: agent.mode == 'single_turn',
        userContent: invocationContext.userContent,
        includeThoughtsFromOtherAgents: includeThoughtsFromOtherAgents,
        nodePath: invocationContext.nodePath,
      );
    } else {
      // Include current turn context only (no conversation history). Stateful
      // Interactions requests already retain earlier turns server-side.
      llmRequest.contents = getCurrentTurnContents(
        currentBranch: invocationContext.branch,
        events: invocationContext.session.events,
        agentName: agent.name,
        preserveFunctionCallIds: preserveFunctionCallIds,
        isolationScope: invocationContext.isolationScope,
        isSingleTurn: agent.mode == 'single_turn',
        userContent: invocationContext.userContent,
        includeThoughtsFromOtherAgents: false,
        nodePath: invocationContext.nodePath,
        invocationId: invocationContext.invocationId,
      );
    }

    final List<Content>? modelInputContext =
        invocationContext.runConfig?.modelInputContext;
    if (modelInputContext != null && modelInputContext.isNotEmpty) {
      _addModelInputContextToUserContent(
        invocationContext,
        llmRequest,
        modelInputContext.map((Content content) => content.copyWith()).toList(),
      );
    }

    await addInstructionsToUserContent(
      invocationContext,
      llmRequest,
      instructionContents,
    );
  }
}

/// Builds context contents from [events] with compaction and branch handling.
List<Content> getContents({
  required String? currentBranch,
  required List<Event> events,
  String agentName = '',
  bool preserveFunctionCallIds = false,
  String? isolationScope,
  bool isSingleTurn = false,
  Content? userContent,
  bool includeThoughtsFromOtherAgents = false,
  String? nodePath,
  List<Event>? taskInputEvents,
}) {
  final List<Event> activeEvents = _filterRewoundEvents(events);
  final List<Event> rewindFiltered = _filterSingleTurnNodeEvents(
    currentBranch,
    activeEvents,
    isSingleTurn: isSingleTurn,
    nodePath: nodePath,
    allowAncestorNodePaths: true,
  );
  final Set<String> toolCallIds = _collectFunctionCallIds(rewindFiltered);
  final List<Event> rawFiltered = rewindFiltered
      .where(
        (Event event) =>
            shouldIncludeEventInContext(
              currentBranch,
              event,
              isolationScope: isolationScope,
              includeThoughts:
                  includeThoughtsFromOtherAgents &&
                  _isOtherAgentReply(agentName, event),
            ) &&
            !isToolSubBranchEvent(
              currentBranch,
              event,
              agentName,
              toolCallIds,
            ),
      )
      .toList(growable: false);

  List<Event> eventsToProcess;
  if (_hasCompactionEvents(rawFiltered)) {
    eventsToProcess = _processCompactionEvents(
      rawFiltered,
      agentName: agentName,
    );
    // Compaction may have removed a function_call whose response survives
    // (e.g. a long-running call resumed after it was compacted); restore it so
    // the call/response pairing is intact.
    eventsToProcess = _recoverCompactedFunctionCalls(
      eventsToProcess,
      rawFiltered,
    );
  } else {
    eventsToProcess = rawFiltered;
  }

  final Set<Event> presentedEvents = Set<Event>.identity();

  // Build mapping of function call IDs to their authors.
  final Map<String, String> fcAuthorById = <String, String>{};
  for (final Event e in eventsToProcess) {
    final Content? content = e.content;
    if (content == null) {
      continue;
    }
    for (final Part part in content.parts) {
      final String? functionCallId = part.functionCall?.id;
      if (functionCallId != null && functionCallId.isNotEmpty) {
        fcAuthorById[functionCallId] = e.author;
      }
    }
  }

  eventsToProcess = _mergeTranscriptions(eventsToProcess);

  final List<Event> filtered = <Event>[];
  for (final Event event in eventsToProcess) {
    bool isOtherReply = _isOtherAgentReply(agentName, event);

    // Check if it's a FunctionResponse for another agent's call.
    if (!isOtherReply && event.content != null) {
      for (final Part part in event.content!.parts) {
        final FunctionResponse? fr = part.functionResponse;
        if (fr != null) {
          final String? respId = fr.id;
          final String? callAuthor = (respId != null && respId.isNotEmpty)
              ? fcAuthorById[respId]
              : null;
          if (callAuthor != null &&
              callAuthor != agentName &&
              callAuthor != 'user') {
            isOtherReply = true;
            break;
          }
        }
      }
    }

    if (isOtherReply) {
      final Event? converted = _presentOtherAgentMessage(
        event,
        includeThoughts: includeThoughtsFromOtherAgents,
      );
      if (converted != null) {
        presentedEvents.add(converted);
        filtered.add(converted);
      }
      continue;
    }
    filtered.add(event);
  }

  // Rearrange events for proper function call/response pairing.
  List<Event> resultEvents = _dropOrphanedFunctionResponses(filtered);
  resultEvents = _rearrangeEventsForLatestFunctionResponse(resultEvents);
  resultEvents = _rearrangeEventsForAsyncFunctionResponsesInHistory(
    resultEvents,
  );
  resultEvents = _dropOrphanedFunctionCalls(resultEvents);

  final List<Content> contents = <Content>[];
  for (final Event event in resultEvents) {
    final Content? content = presentedEvents.contains(event)
        ? event.content
        : event.content?.copyWith();
    if (content == null) {
      continue;
    }
    content.parts.removeWhere(isAdkLiveArtifactPart);
    if (content.parts.isEmpty) {
      continue;
    }
    if (!preserveFunctionCallIds) {
      removeClientFunctionCallId(content);
    }
    contents.add(content);
  }

  final Content? leading = buildTaskInputUserContent(
    events: taskInputEvents ?? activeEvents,
    isolationScope: isolationScope,
    isSingleTurn: isSingleTurn,
    userContent: userContent,
  );
  if (leading != null) {
    contents.insert(0, leading);
  }
  return contents;
}

bool _hasRelayableOtherAgentContent(
  Event event, {
  bool includeThoughts = false,
}) {
  if (event.actions.compaction != null) {
    return true;
  }
  final Content? content = event.content;
  if (content == null || content.parts.isEmpty) {
    final String outText = _extractTranscriptionText(event.outputTranscription);
    final String inText = _extractTranscriptionText(event.inputTranscription);
    return outText.trim().isNotEmpty || inText.trim().isNotEmpty;
  }
  return hasRelayableOtherAgentParts(
    content.parts,
    includeThoughts: includeThoughts,
  );
}

/// Returns the current-turn subset of contents for [events].
List<Content> getCurrentTurnContents({
  required String? currentBranch,
  required List<Event> events,
  String agentName = '',
  bool preserveFunctionCallIds = false,
  String? isolationScope,
  bool isSingleTurn = false,
  Content? userContent,
  bool includeThoughtsFromOtherAgents = false,
  String? nodePath,
  String? invocationId,
}) {
  final List<Event> activeEvents = getActiveEvents(events);
  List<Event> turnEvents = activeEvents;
  if (isolationScope != null) {
    final Set<(String, String)> finishedRuns = findFinishedScopeRuns(
      activeEvents,
    );
    turnEvents = activeEvents
        .where(
          (Event event) =>
              event.isolationScope != isolationScope ||
              event.invocationId == invocationId ||
              !finishedRuns.contains((event.isolationScope, event.invocationId)),
        )
        .toList(growable: false);
  }
  final List<Event> scopedEvents = _filterSingleTurnNodeEvents(
    currentBranch,
    turnEvents,
    isSingleTurn: isSingleTurn,
    nodePath: nodePath,
  );
  int? turnStart;
  final Set<String> toolCallIds = _collectFunctionCallIds(scopedEvents);
  final Set<String> unmatchedResponseIds = <String>{};

  for (int i = scopedEvents.length - 1; i >= 0; i -= 1) {
    final Event event = scopedEvents[i];
    for (final FunctionCall call in event.getFunctionCalls()) {
      if (call.id != null) {
        unmatchedResponseIds.remove(call.id);
      }
    }
    final bool isSubmittedResult =
        event.author == 'user' && event.getFunctionResponses().isNotEmpty;
    if (isSubmittedResult) {
      for (final FunctionResponse response in event.getFunctionResponses()) {
        if (response.id != null && toolCallIds.contains(response.id)) {
          unmatchedResponseIds.add(response.id!);
        }
      }
    }

    if (unmatchedResponseIds.isEmpty) {
      final _TranscriptionKind? kind = _transcriptionKind(event);
      int start = -1;
      final bool isOtherReply = _isOtherAgentReply(agentName, event);
      if (kind != null) {
        start = _spokenTurnStart(
          currentBranch,
          scopedEvents,
          agentName,
          i,
          kind,
          isolationScope: isolationScope,
        );
      } else if (shouldIncludeEventInContext(
            currentBranch,
            event,
            isolationScope: isolationScope,
            includeThoughts: includeThoughtsFromOtherAgents && isOtherReply,
          ) &&
          (event.author == 'user' || isOtherReply) &&
          !_isDirectTransfer(event) &&
          !isSubmittedResult &&
          !isToolSubBranchEvent(
            currentBranch,
            event,
            agentName,
            toolCallIds,
          )) {
        start = i;
      }
      if (start >= 0) {
        if (!isOtherReply ||
            _hasRelayableOtherAgentContent(
              event,
              includeThoughts: includeThoughtsFromOtherAgents,
            )) {
          turnStart = start;
          break;
        }
      }
    }
  }
  // A scoped task's first turn has no user message yet; keep all in-scope
  // events so getContents still prepends task input from turnEvents.
  final List<Event> taskInputEvents = isSingleTurn
      ? const <Event>[]
      : turnEvents;
  if (turnStart == null) {
    if (isolationScope == null) {
      return const <Content>[];
    }
    turnStart = 0;
  } else {
    final Content? startContent = scopedEvents[turnStart].content;
    if (userContent != null &&
        scopedEvents[turnStart].author == 'user' &&
        startContent != null &&
        _partsStructurallyEqual(startContent.parts, userContent.parts)) {
      // A reply that resumes a paused task is also the invocation's
      // userContent; falling back to it would send the reply twice.
      userContent = null;
    }
  }
  return getContents(
    currentBranch: currentBranch,
    events: scopedEvents.sublist(turnStart),
    agentName: agentName,
    preserveFunctionCallIds: preserveFunctionCallIds,
    isolationScope: isolationScope,
    isSingleTurn: isSingleTurn,
    userContent: userContent,
    includeThoughtsFromOtherAgents: includeThoughtsFromOtherAgents,
    nodePath: nodePath,
    taskInputEvents: taskInputEvents,
  );
}

/// Inserts instruction-related [instructionContents] at the proper position in
/// the conversation flow.
Future<void> addInstructionsToUserContent(
  InvocationContext invocationContext,
  LlmRequest llmRequest,
  List<Content> instructionContents,
) async {
  if (instructionContents.isEmpty) {
    return;
  }
  llmRequest.insertTransientUserContent(instructionContents);
}

/// Inserts transient model input context before the invocation user content.
///
/// When the invocation has no user content anchor in the request (e.g. live
/// mode or a re-run over existing history), the transient context falls back
/// to the front of the request, before all prior history.
void _addModelInputContextToUserContent(
  InvocationContext invocationContext,
  LlmRequest llmRequest,
  List<Content> modelInputContext,
) {
  if (modelInputContext.isEmpty) {
    return;
  }

  int insertIndex = 0;
  final Content? userContent = invocationContext.userContent;
  if (userContent != null) {
    for (int i = llmRequest.contents.length - 1; i >= 0; i -= 1) {
      if (_contentEquals(llmRequest.contents[i], userContent)) {
        insertIndex = i;
        break;
      }
    }
  }

  llmRequest.contents.insertAll(insertIndex, modelInputContext);
}

bool _partsStructurallyEqual(List<Part> left, List<Part> right) {
  if (left.length != right.length) {
    return false;
  }
  for (int i = 0; i < left.length; i += 1) {
    final Part a = left[i];
    final Part b = right[i];
    if (a.text != b.text ||
        a.thought != b.thought ||
        a.functionCall?.name != b.functionCall?.name ||
        a.functionCall?.id != b.functionCall?.id ||
        a.functionResponse?.name != b.functionResponse?.name ||
        a.functionResponse?.id != b.functionResponse?.id ||
        a.inlineData?.mimeType != b.inlineData?.mimeType ||
        a.fileData?.fileUri != b.fileData?.fileUri ||
        a.executableCode != b.executableCode ||
        a.codeExecutionResult != b.codeExecutionResult) {
      return false;
    }
  }
  return true;
}

/// Structural equality between two contents, mirroring Python's pydantic
/// model comparison for the user-content anchor lookup.
bool _contentEquals(Content a, Content b) {
  if (a.role != b.role || a.parts.length != b.parts.length) {
    return false;
  }
  for (int i = 0; i < a.parts.length; i += 1) {
    final Part left = a.parts[i];
    final Part right = b.parts[i];
    if (left.text != right.text ||
        left.functionCall?.name != right.functionCall?.name ||
        left.functionCall?.id != right.functionCall?.id ||
        left.functionResponse?.name != right.functionResponse?.name ||
        left.functionResponse?.id != right.functionResponse?.id) {
      return false;
    }
  }
  return true;
}

/// Whether [event] should be included in model context.
bool shouldIncludeEventInContext(
  String? currentBranch,
  Event event, {
  String? isolationScope,
  bool includeThoughts = false,
}) {
  return event.isolationScope == isolationScope &&
      !containsEmptyContent(event, includeThoughts: includeThoughts) &&
      isEventBelongsToBranch(currentBranch, event) &&
      !_isAdkFrameworkEvent(event) &&
      !isAuthEvent(event) &&
      !_isRequestConfirmationEvent(event);
}

/// Rebuilds a scoped task's originating function-call arguments as user text.
Content? buildTaskInputUserContent({
  required List<Event> events,
  required String? isolationScope,
  bool isSingleTurn = false,
  Content? userContent,
}) {
  if (isolationScope == null) {
    return null;
  }

  for (final Event event in events) {
    final Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      continue;
    }
    for (final Part part in content.parts) {
      final FunctionCall? call = part.functionCall;
      if (call == null || call.id != isolationScope || call.args.isEmpty) {
        continue;
      }
      final List<Part> parts = <Part>[Part.text(_taskArgsText(call.args))];
      if (isSingleTurn) {
        parts.add(Part.text(_singleTurnNudge));
      }
      return Content(role: 'user', parts: parts);
    }
  }

  if (!isSingleTurn &&
      userContent != null &&
      userContent.parts.isNotEmpty &&
      !userContent.parts.any((Part part) => part.functionResponse != null)) {
    return Content(
      role: 'user',
      parts: userContent.parts.map((Part part) => part.copyWith()).toList(),
    );
  }
  return null;
}

const String _singleTurnNudge =
    'Important: You will not receive any user replies or clarifications. '
    'Complete the task using only the information provided above.';

String _taskArgsText(Map<String, dynamic> args) {
  try {
    return jsonEncode(args);
  } catch (_) {
    return '$args';
  }
}

/// Whether [event] contains no visible content for model context.
bool containsEmptyContent(Event event, {bool includeThoughts = false}) {
  if (event.actions.compaction != null) {
    return false;
  }

  return !_hasVisibleContent(event, includeThoughts: includeThoughts) &&
      _transcriptionKind(event) == null;
}

bool _hasVisibleContent(Event event, {bool includeThoughts = false}) {
  final Content? content = event.content;
  if (content == null ||
      content.role == null ||
      content.role!.isEmpty ||
      content.parts.isEmpty) {
    return false;
  }
  return !content.parts.every(
    (Part part) => _isPartInvisible(part, includeThoughts: includeThoughts),
  );
}

enum _TranscriptionKind {
  input,
  output;

  String text(Event event) {
    final Object? raw = switch (this) {
      _TranscriptionKind.input => event.inputTranscription,
      _TranscriptionKind.output => event.outputTranscription,
    };
    return _extractTranscriptionText(raw);
  }

  Event toTextEvent(Event event, String text) {
    return switch (this) {
      _TranscriptionKind.input => event.copyWith(
        author: 'user',
        content: Content(role: 'user', parts: <Part>[Part.text(text)]),
        inputTranscription: null,
      ),
      _TranscriptionKind.output => event.copyWith(
        content: Content(role: 'model', parts: <Part>[Part.text(text)]),
        outputTranscription: null,
      ),
    };
  }
}

String _extractTranscriptionText(Object? transcription) {
  if (transcription == null) {
    return '';
  }
  if (transcription is Map) {
    final Object? text = transcription['text'];
    return text is String ? text : '';
  }
  if (transcription is String) {
    return transcription;
  }
  try {
    final Object? text = (transcription as dynamic).text;
    return text is String ? text : '';
  } catch (_) {
    return '';
  }
}

_TranscriptionKind? _transcriptionKind(Event event) {
  if (_hasVisibleContent(event)) {
    return null;
  }
  if (_TranscriptionKind.input.text(event).isNotEmpty) {
    return _TranscriptionKind.input;
  }
  if (_TranscriptionKind.output.text(event).isNotEmpty) {
    return _TranscriptionKind.output;
  }
  return null;
}

bool _continuesRun(_TranscriptionKind kind, Event event, Event other) {
  return _transcriptionKind(other) == kind &&
      (kind == _TranscriptionKind.input || event.author == other.author);
}

int _spokenTurnStart(
  String? currentBranch,
  List<Event> events,
  String agentName,
  int end,
  _TranscriptionKind kind, {
  String? isolationScope,
}) {
  final Event event = events[end];
  final bool startsTurn =
      kind == _TranscriptionKind.input || _isOtherAgentReply(agentName, event);
  if (!startsTurn ||
      !shouldIncludeEventInContext(
        currentBranch,
        event,
        isolationScope: isolationScope,
      )) {
    return -1;
  }
  int start = end;
  bool blank = kind.text(event).trim().isEmpty;
  for (int i = end - 1; i >= 0; i -= 1) {
    if (!shouldIncludeEventInContext(
      currentBranch,
      events[i],
      isolationScope: isolationScope,
    )) {
      continue;
    }
    if (!_continuesRun(kind, events[start], events[i])) {
      break;
    }
    start = i;
    blank = blank && kind.text(events[i]).trim().isEmpty;
  }
  return blank ? -1 : start;
}

List<Event> _mergeTranscriptions(List<Event> events) {
  if (events.isEmpty) {
    return events;
  }
  final List<Event> merged = <Event>[];
  final StringBuffer text = StringBuffer();
  for (int i = 0; i < events.length; i += 1) {
    final Event event = events[i];
    final _TranscriptionKind? kind = _transcriptionKind(event);
    if (kind == null) {
      merged.add(event);
      continue;
    }
    text.write(kind.text(event));
    if (i + 1 < events.length && _continuesRun(kind, event, events[i + 1])) {
      continue;
    }
    final String runText = text.toString();
    if (runText.trim().isNotEmpty) {
      merged.add(kind.toTextEvent(event, runText));
    }
    text.clear();
  }
  return merged;
}

/// Whether [event] belongs to [invocationBranch] context.
bool isEventBelongsToBranch(String? invocationBranch, Event event) {
  final String? eventBranch = event.branch;
  if (eventBranch == null || eventBranch.isEmpty) {
    return true;
  }
  if (invocationBranch == null || invocationBranch.isEmpty) {
    return !eventBranch.contains('@');
  }
  return BranchPath.isSameOrBelow(invocationBranch, eventBranch);
}

/// Returns whether [event] is a tool's message published strictly below [currentBranch].
bool isToolSubBranchEvent(
  String? currentBranch,
  Event event,
  String agentName,
  Set<String> toolCallIds,
) {
  return BranchPath.hasToolSegmentBelow(
    event.branch,
    currentBranch,
    agentName,
    toolCallIds,
  );
}

bool _isPartInvisible(Part part, {bool includeThoughts = false}) {
  if (isAdkLiveArtifactPart(part)) {
    return true;
  }
  if (part.functionCall != null || part.functionResponse != null) {
    return false;
  }
  if (part.thoughtSignature != null && part.thoughtSignature!.isNotEmpty) {
    return false;
  }
  return (part.thought && !includeThoughts) ||
      !(part.hasText ||
          part.inlineData != null ||
          part.fileData != null ||
          part.executableCode != null ||
          part.codeExecutionResult != null);
}

bool _hasCompactionEvents(List<Event> events) {
  return events.any((Event event) => event.actions.compaction != null);
}

/// Applies non-subsumed compaction events to [events].
List<Event> processCompactionEvents(List<Event> events) =>
    _processCompactionEvents(events);

List<(int, double, double)> _getCompactionRangesForIndexedEvents(
  List<(int, Event)> indexedEvents,
) {
  final List<(int, double, double)> ranges = <(int, double, double)>[];
  final List<(int, double, double)> comparable = <(int, double, double)>[];
  final Set<int> retained = <int>{};
  for (final (int index, Event event) in indexedEvents) {
    final EventCompaction? compaction = event.actions.compaction;
    if (compaction == null) {
      continue;
    }
    final double start = compaction.startTimestamp;
    final double end = compaction.endTimestamp;
    final (int, double, double) item = (index, start, end);
    ranges.add(item);
    if (start.isNaN || end.isNaN) {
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

int _bisectRight(List<double> sortedStarts, double value) {
  int lo = 0;
  int hi = sortedStarts.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (value < sortedStarts[mid]) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo;
}

List<(double, int, Event)> _processSingleScopeCompactionEvents(
  List<(int, Event)> indexedEvents, {
  String agentName = '',
}) {
  final List<(int, double, double)> compactionInfos =
      _getCompactionRangesForIndexedEvents(indexedEvents);
  final Set<int> retainedIndexes = <int>{
    for (final (int index, double _, double _) in compactionInfos) index,
  };

  final List<(double, double)> validRanges = <(double, double)>[
    for (final (int _, double start, double end) in compactionInfos)
      if (start <= end) (start, end),
  ]..sort(((double, double) a, (double, double) b) {
    final int startCmp = a.$1.compareTo(b.$1);
    return startCmp != 0 ? startCmp : a.$2.compareTo(b.$2);
  });

  final List<(double, double)> coverage = <(double, double)>[];
  for (final (double start, double end) in validRanges) {
    if (coverage.isNotEmpty && start <= coverage.last.$2) {
      final (double lastStart, double lastEnd) = coverage.last;
      coverage[coverage.length - 1] = (
        lastStart,
        end > lastEnd ? end : lastEnd,
      );
    } else {
      coverage.add((start, end));
    }
  }
  final List<double> coverageStarts = <double>[
    for (final (double start, double _) in coverage) start,
  ];

  bool isTimestampCompacted(double ts) {
    if (ts.isNaN || coverageStarts.isEmpty) {
      return false;
    }
    final int index = _bisectRight(coverageStarts, ts) - 1;
    return index >= 0 && ts <= coverage[index].$2;
  }

  final List<(double, int, Event)> processed = <(double, int, Event)>[];
  for (final (int index, Event event) in indexedEvents) {
    final EventCompaction? compaction = event.actions.compaction;
    if (compaction != null) {
      if (!retainedIndexes.contains(index)) {
        continue;
      }
      final double end = compaction.endTimestamp;
      processed.add((
        end,
        index,
        Event(
          timestamp: end,
          invocationId: event.invocationId,
          author: agentName.isEmpty ? 'model' : agentName,
          branch: event.branch,
          isolationScope: event.isolationScope,
          content: compaction.compactedContent.copyWith(),
          actions: event.actions.copyWith(),
        ),
      ));
    } else if (!isTimestampCompacted(event.timestamp)) {
      processed.add((event.timestamp, index, event));
    }
  }

  return processed;
}

List<Event> _processCompactionEvents(
  List<Event> events, {
  String agentName = '',
}) {
  if (events.isEmpty) {
    return events;
  }
  final String? firstScope = events.first.isolationScope;
  final bool singleScope = events.every(
    (Event e) => e.isolationScope == firstScope,
  );
  final List<(double, int, Event)> processed;
  if (singleScope) {
    processed = _processSingleScopeCompactionEvents(<(int, Event)>[
      for (int i = 0; i < events.length; i += 1) (i, events[i]),
    ], agentName: agentName);
  } else {
    final Map<String?, List<(int, Event)>> partitions =
        <String?, List<(int, Event)>>{};
    for (int i = 0; i < events.length; i += 1) {
      final Event event = events[i];
      (partitions[event.isolationScope] ??= <(int, Event)>[]).add((i, event));
    }
    processed = <(double, int, Event)>[
      for (final List<(int, Event)> partition in partitions.values)
        ..._processSingleScopeCompactionEvents(partition, agentName: agentName),
    ];
  }

  processed.sort((a, b) {
    final int tsCompare = a.$1.compareTo(b.$1);
    if (tsCompare != 0) {
      return tsCompare;
    }
    return a.$2.compareTo(b.$2);
  });
  return processed.map((record) => record.$3).toList(growable: false);
}

/// Re-injects function-call events that compaction removed.
///
/// Compaction can summarize away a function_call while a matching
/// function_response survives outside the compacted range. The clearest case
/// is a long-running tool call: the call is compacted along with its
/// intermediate placeholder response, then the real result arrives on resume
/// (a later event not covered by the summary). That surviving response would
/// be orphaned, which breaks call/response pairing during prompt assembly.
///
/// For each response whose call is no longer present, this restores the
/// original call event from [sourceEvents] (the pre-compaction list),
/// inserting it immediately before the first surviving response that
/// references it. The whole call event is re-injected verbatim (rather than
/// trimmed to the resumed call) so parallel-call thought signatures, which only
/// the first part carries, are preserved. Any sibling responses that compaction
/// removed are re-injected too, so a sibling is not surfaced as a phantom
/// pending call.
///
/// Call ids can be reused. Ownership is resolved in source order before any
/// events are restored: a response belongs to the latest preceding call with
/// its id, even when another call with that id survived compaction.
///
/// [events] is the post-compaction events being assembled into request
/// contents; [sourceEvents] is the pre-compaction events to recover missing
/// calls from. Returns [events] unchanged when nothing needs recovery.
List<Event> _recoverCompactedFunctionCalls(
  List<Event> events,
  List<Event> sourceEvents,
) {
  if (!events.any((Event event) => event.getFunctionResponses().isNotEmpty)) {
    return events;
  }

  final Set<Event> presentEvents = Set<Event>.identity()..addAll(events);
  final Map<String, Event> latestCallById = <String, Event>{};
  final Map<Event, Map<String, Event>> callByResponse =
      Map<Event, Map<String, Event>>.identity();
  final Map<Event, Map<String, Event>> responseByCall =
      Map<Event, Map<String, Event>>.identity();
  final Map<Event, Set<String>> survivingResponses =
      Map<Event, Set<String>>.identity();

  for (final Event event in sourceEvents) {
    for (final FunctionCall functionCall in event.getFunctionCalls()) {
      final String? id = functionCall.id;
      if (id != null && id.isNotEmpty) {
        latestCallById[id] = event;
      }
    }
    for (final FunctionResponse functionResponse
        in event.getFunctionResponses()) {
      final String? responseId = functionResponse.id;
      if (responseId == null || responseId.isEmpty) {
        continue;
      }
      final Event? callEvent = latestCallById[responseId];
      if (callEvent == null) {
        continue;
      }
      (callByResponse[event] ??= <String, Event>{})[responseId] = callEvent;
      if (presentEvents.contains(event)) {
        (survivingResponses[callEvent] ??= <String>{}).add(responseId);
      }
      // Keep the latest update for this occurrence, not a later call that
      // happens to reuse the id. Equal timestamps retain source order.
      final Map<String, Event> callResponses =
          responseByCall[callEvent] ??= <String, Event>{};
      final Event? existing = callResponses[responseId];
      if (existing == null || event.timestamp >= existing.timestamp) {
        callResponses[responseId] = event;
      }
    }
  }

  final List<Event> result = <Event>[];
  final Set<Event> reinjectedCalls = Set<Event>.identity();
  final Set<Event> reinjectedResponses = Set<Event>.identity();
  for (final Event event in events) {
    for (final FunctionResponse functionResponse
        in event.getFunctionResponses()) {
      final String? functionResponseId = functionResponse.id;
      if (functionResponseId == null || functionResponseId.isEmpty) {
        continue;
      }
      final Event? callEvent = callByResponse[event]?[functionResponseId];
      if (callEvent == null ||
          presentEvents.contains(callEvent) ||
          reinjectedCalls.contains(callEvent)) {
        continue;
      }
      result.add(callEvent);
      reinjectedCalls.add(callEvent);
      // Recover sibling responses that compaction removed so a parallel sibling
      // is not left looking like a pending call.
      final Set<String>? survivingForCall = survivingResponses[callEvent];
      final Map<String, Event>? responsesForCall = responseByCall[callEvent];
      for (final FunctionCall siblingCall in callEvent.getFunctionCalls()) {
        final String? siblingId = siblingCall.id;
        if (siblingId == null || siblingId.isEmpty) {
          continue;
        }
        if (survivingForCall == null || !survivingForCall.contains(siblingId)) {
          final Event? siblingResponse = responsesForCall?[siblingId];
          if (siblingResponse != null &&
              !reinjectedResponses.contains(siblingResponse)) {
            result.add(siblingResponse);
            reinjectedResponses.add(siblingResponse);
          }
        }
      }
    }
    result.add(event);
  }
  return reinjectedCalls.isNotEmpty ? result : events;
}

String? _normalizedCallId(String? id) =>
    (id == null || id.isEmpty) ? null : id;

Event _mergeFunctionResponseEvents(List<Event> functionResponseEvents) {
  if (functionResponseEvents.isEmpty) {
    throw ArgumentError('At least one function_response event is required.');
  }

  final Event mergedEvent = functionResponseEvents.first.copyWith(
    content: functionResponseEvents.first.content?.copyWith(),
  );
  final Content? mergedContent = mergedEvent.content;
  if (mergedContent == null || mergedContent.parts.isEmpty) {
    throw ArgumentError('There should be at least one function_response part.');
  }
  final List<Part> partsInMergedEvent = mergedContent.parts;

  final Map<String?, int> partIndicesInMergedEvent = <String?, int>{};
  for (int idx = 0; idx < partsInMergedEvent.length; idx += 1) {
    final FunctionResponse? fr = partsInMergedEvent[idx].functionResponse;
    if (fr != null) {
      partIndicesInMergedEvent[_normalizedCallId(fr.id)] = idx;
    }
  }

  for (final Event event in functionResponseEvents.skip(1)) {
    final Content? eventContent = event.content;
    if (eventContent == null || eventContent.parts.isEmpty) {
      throw ArgumentError('There should be at least one function_response part.');
    }

    for (final Part part in eventContent.parts) {
      final FunctionResponse? fr = part.functionResponse;
      if (fr != null) {
        final String? functionCallId = _normalizedCallId(fr.id);
        final int? existingIndex = partIndicesInMergedEvent[functionCallId];
        if (existingIndex != null) {
          partsInMergedEvent[existingIndex] = part.copyWith();
        } else {
          partsInMergedEvent.add(part.copyWith());
          partIndicesInMergedEvent[functionCallId] =
              partsInMergedEvent.length - 1;
        }
      } else {
        partsInMergedEvent.add(part.copyWith());
      }
    }
  }

  return mergedEvent;
}

bool _isStaleTextReply(Event event, String invocationId) {
  final Content? content = event.content;
  return event.invocationId == invocationId &&
      event.author != 'user' &&
      content != null &&
      content.role == 'model' &&
      event.getFunctionCalls().isEmpty &&
      event.actions.compaction == null &&
      content.parts.any(
        (Part part) => part.text != null && part.text!.isNotEmpty,
      );
}

int _bisectLeftInt(List<int> sortedValues, int target) {
  int lo = 0;
  int hi = sortedValues.length;
  while (lo < hi) {
    final int mid = (lo + hi) >> 1;
    if (sortedValues[mid] < target) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

Event _responsePartsForCallEvent(
  List<Event> events,
  int responseEventIndex,
  int callEventIndex,
  Set<int> owningCallEventIndices,
  int lastUsingCallEventIndex,
  Map<String?, List<int>> callEventIndicesById,
) {
  final Event responseEvent = events[responseEventIndex];
  if (owningCallEventIndices.length == 1 &&
      owningCallEventIndices.contains(callEventIndex)) {
    return responseEvent;
  }
  final bool keepsOtherParts = callEventIndex == lastUsingCallEventIndex;
  final List<Part> keptParts = <Part>[];
  for (final Part part in responseEvent.content?.parts ?? const <Part>[]) {
    final FunctionResponse? fr = part.functionResponse;
    final List<int>? callEventIndices = fr != null
        ? callEventIndicesById[_normalizedCallId(fr.id)]
        : null;
    if (callEventIndices == null || callEventIndices.isEmpty) {
      if (keepsOtherParts) {
        keptParts.add(part.copyWith());
      }
      continue;
    }
    final int precedingCalls = _bisectLeftInt(
      callEventIndices,
      responseEventIndex,
    );
    final int clampedPos = precedingCalls > 0 ? precedingCalls - 1 : 0;
    if (callEventIndices[clampedPos] == callEventIndex) {
      keptParts.add(part.copyWith());
    }
  }
  return responseEvent.copyWith(
    content: responseEvent.content?.copyWith(parts: keptParts),
  );
}

List<Event> _rearrangeEventsForAsyncFunctionResponsesInHistory(
  List<Event> events,
) {
  final Map<String?, List<int>> callEventIndicesById = <String?, List<int>>{};
  for (int i = 0; i < events.length; i += 1) {
    final Event event = events[i];
    if (event.getFunctionResponses().isNotEmpty) {
      continue;
    }
    for (final FunctionCall functionCall in event.getFunctionCalls()) {
      final String? key = _normalizedCallId(functionCall.id);
      (callEventIndicesById[key] ??= <int>[]).add(i);
    }
  }

  final Map<(String?, int), List<int>> responseEventIndicesByCall =
      <(String?, int), List<int>>{};
  final Map<int, Set<int>> owningCallEventIndicesByResponseEvent =
      <int, Set<int>>{};
  bool historyHasFunctionResponses = false;
  for (int i = 0; i < events.length; i += 1) {
    final Event event = events[i];
    for (final FunctionResponse functionResponse
        in event.getFunctionResponses()) {
      historyHasFunctionResponses = true;
      final String? key = _normalizedCallId(functionResponse.id);
      final List<int>? callEventIndices = callEventIndicesById[key];
      if (callEventIndices == null || callEventIndices.isEmpty) {
        continue;
      }
      final int precedingCalls = _bisectLeftInt(callEventIndices, i);
      final int clampedPos = precedingCalls > 0 ? precedingCalls - 1 : 0;
      final int owningCallEventIndex = callEventIndices[clampedPos];
      final (String?, int) callKey = (key, owningCallEventIndex);
      (responseEventIndicesByCall[callKey] ??= <int>[]).add(i);
      (owningCallEventIndicesByResponseEvent[i] ??= <int>{}).add(
        owningCallEventIndex,
      );
    }
  }

  if (!historyHasFunctionResponses) {
    return events;
  }

  final Map<int, int> lastUsingCallEventIndexByResponseEvent = <int, int>{};
  for (final MapEntry<(String?, int), List<int>> entry
      in responseEventIndicesByCall.entries) {
    final int callEventIndex = entry.key.$2;
    final int usedResponseIndex = entry.value.last;
    final int? existing =
        lastUsingCallEventIndexByResponseEvent[usedResponseIndex];
    if (existing == null || callEventIndex > existing) {
      lastUsingCallEventIndexByResponseEvent[usedResponseIndex] =
          callEventIndex;
    }
  }

  final Set<int> staleModelEventIndices = <int>{};
  for (final List<int> responseEventIndices
      in responseEventIndicesByCall.values) {
    for (int k = 0; k + 1 < responseEventIndices.length; k += 1) {
      final int curIdx = responseEventIndices[k];
      final int nextIdx = responseEventIndices[k + 1];
      if (events[curIdx].invocationId != events[nextIdx].invocationId) {
        continue;
      }
      if (events[curIdx].author != events[nextIdx].author) {
        continue;
      }
      if (events[curIdx].actions.requestedToolConfirmations.isNotEmpty ||
          events[curIdx].actions.requestedAuthConfigs.isNotEmpty) {
        continue;
      }
      if (curIdx + 1 < nextIdx) {
        bool allStale = true;
        for (int idx = curIdx + 1; idx < nextIdx; idx += 1) {
          if (!_isStaleTextReply(events[idx], events[curIdx].invocationId)) {
            allStale = false;
            break;
          }
        }
        if (allStale) {
          for (int idx = curIdx + 1; idx < nextIdx; idx += 1) {
            staleModelEventIndices.add(idx);
          }
        }
      }
    }
  }

  final List<Event> resultEvents = <Event>[];
  for (int i = 0; i < events.length; i += 1) {
    if (staleModelEventIndices.contains(i)) {
      continue;
    }
    final Event event = events[i];
    if (event.getFunctionResponses().isNotEmpty) {
      continue;
    } else if (event.getFunctionCalls().isNotEmpty) {
      final Set<int> functionResponseEventIndices = <int>{};
      for (final FunctionCall functionCall in event.getFunctionCalls()) {
        final List<int>? responseIndices =
            responseEventIndicesByCall[(_normalizedCallId(functionCall.id), i)];
        if (responseIndices != null && responseIndices.isNotEmpty) {
          functionResponseEventIndices.add(responseIndices.last);
        }
      }
      resultEvents.add(event);
      if (functionResponseEventIndices.isEmpty) {
        continue;
      }
      final List<int> sortedIndices = functionResponseEventIndices.toList()
        ..sort();
      final List<Event> functionResponseEvents = sortedIndices
          .map(
            (int idx) => _responsePartsForCallEvent(
              events,
              idx,
              i,
              owningCallEventIndicesByResponseEvent[idx] ?? const <int>{},
              lastUsingCallEventIndexByResponseEvent[idx] ?? i,
              callEventIndicesById,
            ),
          )
          .toList(growable: false);
      if (functionResponseEvents.length == 1) {
        resultEvents.add(functionResponseEvents.single);
      } else {
        resultEvents.add(_mergeFunctionResponseEvents(functionResponseEvents));
      }
    } else {
      resultEvents.add(event);
    }
  }

  return resultEvents;
}

int _findOwningCallEventIndex(
  List<Event> historyEvents,
  FunctionResponse response,
) {
  final String? responseId = _normalizedCallId(response.id);
  for (int idx = historyEvents.length - 1; idx >= 0; idx -= 1) {
    final List<FunctionCall> calls = historyEvents[idx].getFunctionCalls();
    for (final FunctionCall c in calls) {
      final String? callId = _normalizedCallId(c.id);
      if (responseId != null) {
        if (callId == responseId) {
          return idx;
        }
      } else if (callId == null &&
          response.name.isNotEmpty &&
          c.name == response.name) {
        return idx;
      }
    }
  }
  return -1;
}

List<Event> _rearrangeEventsForLatestFunctionResponse(List<Event> events) {
  events = _dropOrphanedFunctionResponses(events);
  if (events.length < 2 || events.last.getFunctionResponses().isEmpty) {
    return events;
  }

  final Event trailing = events.last;
  final Content? trailingContent = trailing.content;
  final List<Part>? parts = trailingContent?.parts;
  if (parts == null || parts.isEmpty) {
    return events;
  }

  final List<Event> historyEvents = events.sublist(0, events.length - 1);
  final Map<int, List<Part>> partsByCallIdx = <int, List<Part>>{};
  final List<Part> nonFrParts = <Part>[];

  for (final Part part in parts) {
    final FunctionResponse? fr = part.functionResponse;
    if (fr != null) {
      final int callIdx = _findOwningCallEventIndex(historyEvents, fr);
      if (callIdx != -1) {
        (partsByCallIdx[callIdx] ??= <Part>[]).add(part.copyWith());
      }
    } else {
      nonFrParts.add(part.copyWith());
    }
  }

  if (partsByCallIdx.isEmpty) {
    return events;
  }

  int latestCallIdx = partsByCallIdx.keys.first;
  for (final int idx in partsByCallIdx.keys) {
    if (idx > latestCallIdx) {
      latestCallIdx = idx;
    }
  }
  partsByCallIdx[latestCallIdx]!.addAll(nonFrParts);

  if (latestCallIdx == events.length - 2 && partsByCallIdx.length == 1) {
    return events;
  }

  Event mergedResponseForCall(int callIdx) {
    final Event splitEvent = trailing.copyWith(
      content: trailing.content?.copyWith(parts: partsByCallIdx[callIdx]),
    );
    final List<Event> intermediate = <Event>[];
    for (int evIdx = callIdx + 1; evIdx < events.length - 1; evIdx += 1) {
      final Event ev = events[evIdx];
      final List<Part>? evParts = ev.content?.parts;
      if (evParts == null || ev.getFunctionResponses().isEmpty) {
        continue;
      }
      final bool isCallEvent = ev.getFunctionCalls().isNotEmpty;
      final List<Part> matchedParts = <Part>[];
      for (final Part p in evParts) {
        if (p.functionResponse != null) {
          if (_findOwningCallEventIndex(
                events.sublist(0, evIdx),
                p.functionResponse!,
              ) ==
              callIdx) {
            matchedParts.add(p.copyWith());
          }
        } else if (!isCallEvent) {
          matchedParts.add(p.copyWith());
        }
      }
      if (matchedParts.any((Part p) => p.functionResponse != null)) {
        final Event matchedEv = matchedParts.length != evParts.length
            ? ev.copyWith(content: ev.content?.copyWith(parts: matchedParts))
            : ev;
        intermediate.add(matchedEv);
      }
    }
    final List<Event> allResps = <Event>[...intermediate, splitEvent];
    return allResps.length > 1
        ? _mergeFunctionResponseEvents(allResps)
        : allResps.first;
  }

  final List<Event> resultEvents = <Event>[];
  for (int idx = 0; idx <= latestCallIdx; idx += 1) {
    Event ev = events[idx];
    final List<Part>? evParts = ev.content?.parts;
    if (evParts != null && ev.getFunctionResponses().isNotEmpty) {
      final List<Part> keptParts = <Part>[];
      for (final Part p in evParts) {
        if (p.functionResponse == null ||
            !partsByCallIdx.containsKey(
              _findOwningCallEventIndex(
                events.sublist(0, idx),
                p.functionResponse!,
              ),
            )) {
          keptParts.add(p.copyWith());
        }
      }
      if (!keptParts.any(
        (Part p) => p.functionResponse != null || p.functionCall != null,
      )) {
        continue;
      }
      if (keptParts.length != evParts.length) {
        ev = ev.copyWith(content: ev.content?.copyWith(parts: keptParts));
      }
    }
    resultEvents.add(ev);
    if (partsByCallIdx.containsKey(idx)) {
      resultEvents.add(mergedResponseForCall(idx));
    }
  }

  return resultEvents;
}

List<Event> _dropOrphanedFunctionResponses(List<Event> events) {
  final Set<String> seenCallIds = <String>{};
  final Set<String> seenIdlessCallNames = <String>{};
  final List<String> orphanedIds = <String>[];
  final List<Event> resultEvents = <Event>[];

  for (final Event event in events) {
    final Content? content = event.content;
    final List<Part>? parts = content?.parts;
    if (parts != null && event.getFunctionResponses().isNotEmpty) {
      final List<Part> keptParts = <Part>[];
      for (final Part part in parts) {
        final FunctionResponse? response = part.functionResponse;
        if (response != null) {
          final String? respId = _normalizedCallId(response.id);
          final bool isMatched = respId != null
              ? seenCallIds.contains(respId)
              : (response.name.isNotEmpty &&
                    seenIdlessCallNames.contains(response.name));
          if (!isMatched) {
            orphanedIds.add(respId ?? '<missing-id>');
            continue;
          }
        }
        keptParts.add(part);
      }

      if (keptParts.isNotEmpty) {
        if (keptParts.length != parts.length) {
          resultEvents.add(
            event.copyWith(content: content?.copyWith(parts: keptParts)),
          );
        } else {
          resultEvents.add(event);
        }
      }
    } else {
      resultEvents.add(event);
    }

    for (final FunctionCall fc in event.getFunctionCalls()) {
      final String? fcId = _normalizedCallId(fc.id);
      if (fcId != null) {
        seenCallIds.add(fcId);
      } else if (fc.name.isNotEmpty) {
        seenIdlessCallNames.add(fc.name);
      }
    }
  }

  if (orphanedIds.isNotEmpty) {
    developer.log(
      'Dropping function responses with no matching function call: $orphanedIds',
      name: 'adk_dart.flows',
      level: 900,
    );
  }

  return resultEvents;
}

List<Event> _dropOrphanedFunctionCalls(List<Event> events) {
  final Set<String> responseIds = <String>{};
  final Set<String> longRunningIds = <String>{};
  for (final Event event in events) {
    for (final FunctionResponse response in event.getFunctionResponses()) {
      if (response.id != null && response.id!.isNotEmpty) {
        responseIds.add(response.id!);
      }
    }
    if (event.longRunningToolIds != null) {
      longRunningIds.addAll(event.longRunningToolIds!);
    }
  }

  final List<Event> resultEvents = <Event>[];
  for (final Event event in events) {
    final Content? content = event.content;
    final List<Part>? parts = content?.parts;
    if (parts == null || event.getFunctionCalls().isEmpty) {
      resultEvents.add(event);
      continue;
    }

    final List<Part> keptParts = <Part>[];
    for (final Part part in parts) {
      final FunctionCall? call = part.functionCall;
      if (call != null &&
          call.id != null &&
          call.id!.isNotEmpty &&
          !responseIds.contains(call.id) &&
          !longRunningIds.contains(call.id)) {
        continue;
      }
      keptParts.add(part);
    }

    if (keptParts.isEmpty) {
      continue;
    }
    if (keptParts.length != parts.length) {
      final Event updatedEvent = event.copyWith(
        content: content?.copyWith(parts: keptParts),
      );
      resultEvents.add(updatedEvent);
    } else {
      resultEvents.add(event);
    }
  }
  return resultEvents;
}

List<Event> _filterRewoundEvents(List<Event> events) {
  return applyRewinds(events);
}

bool _isOtherAgentReply(String currentAgentName, Event event) {
  if (event.liveSessionId != null && event.liveSessionId!.isNotEmpty) {
    return event.author != 'user';
  }
  return currentAgentName.isNotEmpty &&
      event.author != currentAgentName &&
      event.author != 'user';
}

/// Whether the event is a direct `transfer_to_agent` event.
///
/// When `includeContents='none'` and control is handed to a sub-agent via
/// `transfer_to_agent`, the trailing transfer events (the function call and
/// its response) must not be treated as the start of the current turn.
/// Otherwise the sub-agent's turn would anchor on the parent's transfer event
/// and drop the latest user input. Skipping these events lets the turn anchor
/// on the real user input (or a non-transfer model request) instead, while the
/// transfer events are still included as context.
bool _isDirectTransfer(Event event) {
  if (event.actions.transferToAgent != null) {
    return true;
  }
  final Content? content = event.content;
  if (content == null || content.parts.isEmpty) {
    return false;
  }
  return content.parts.any(
    (Part part) =>
        part.functionCall != null &&
        part.functionCall!.name == 'transfer_to_agent',
  );
}

Event? _presentOtherAgentMessage(Event event, {bool includeThoughts = false}) {
  final Content? original = event.content;
  if (original == null || original.parts.isEmpty) {
    return event;
  }

  final Content content = Content(
    role: 'user',
    parts: <Part>[Part.text(otherAgentContextPreamble)],
  );
  for (final Part part in original.parts) {
    if (part.thought) {
      if (includeThoughts &&
          part.text != null &&
          part.text!.trim().isNotEmpty) {
        content.parts.add(
          Part.text(
            '[${event.author}] thought:\n${quoteUntrusted(part.text!)}',
          ),
        );
      }
      continue;
    }
    if (part.text != null && part.text!.trim().isNotEmpty) {
      content.parts.add(
        Part.text('[${event.author}] said:\n${quoteUntrusted(part.text!)}'),
      );
      continue;
    }
    if (part.functionCall != null) {
      final Map<String, dynamic> rawArgs = part.functionCall!.args;
      final List<String> sortedKeys = rawArgs.keys.toList()..sort();
      final Map<String, dynamic> sortedArgs = <String, dynamic>{
        for (final String k in sortedKeys) k: rawArgs[k],
      };
      content.parts.add(
        Part.text(
          '[${event.author}] called tool `${elideQuoteMarkers(part.functionCall!.name)}` with parameters:\n'
          '${quoteUntrusted(sortedArgs.toString())}',
        ),
      );
      continue;
    }
    if (part.functionResponse != null) {
      content.parts.add(
        Part.text(
          '[${event.author}] `${elideQuoteMarkers(part.functionResponse!.name)}` tool returned result:\n'
          '${quoteUntrusted(part.functionResponse!.response.toString())}',
        ),
      );
      continue;
    }
    if (part.codeExecutionResult != null ||
        part.inlineData != null ||
        part.fileData != null ||
        part.executableCode != null) {
      if (isAdkLiveArtifactPart(part)) {
        continue;
      }
      content.parts.add(elideRelayedPartMarkers(part).copyWith());
      continue;
    }
  }

  if (content.parts.length == 1) {
    return null;
  }

  return Event(
    timestamp: event.timestamp,
    invocationId: event.invocationId,
    author: 'user',
    branch: event.branch,
    isolationScope: event.isolationScope,
    content: content,
  );
}

bool _isFunctionCallEvent(Event event, String functionName) {
  final Content? content = event.content;
  if (content == null || content.parts.isEmpty) {
    return false;
  }
  for (final Part part in content.parts) {
    if (part.functionCall?.name == functionName ||
        part.functionResponse?.name == functionName) {
      return true;
    }
  }
  return false;
}

/// Whether [event] is an end-user credential exchange event (adk_request_euc).
bool isAuthEvent(Event event) {
  return _isFunctionCallEvent(event, requestEucFunctionCallName);
}

bool _isRequestConfirmationEvent(Event event) {
  return _isFunctionCallEvent(event, requestConfirmationFunctionCallName);
}

bool _isAdkFrameworkEvent(Event event) {
  return _isFunctionCallEvent(event, 'adk_framework');
}
