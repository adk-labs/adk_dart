/// Resumption decision helpers for LLM flows and agent routing.
library;

import '../../agents/invocation_context.dart';
import '../../events/event.dart';
import '../../events/interrupts.dart';
import '../../events/node_path_builder.dart';
import '../../types/content.dart';
import '../../utils/function_call_names.dart';

/// What the flow should do with the events it resumed from.
enum ResumeAction {
  /// Nothing outstanding; proceed to the LLM call.
  continueFlow,

  /// A tool call is still unanswered; stop without emitting anything.
  pause,

  /// A tool call was never executed; run the calls on [ResumeDecision.event].
  replayCalls,
}

/// How the router or flow should handle a function call and its answer.
enum ResumeRoute {
  /// Router: run the agent that authored the call.
  routeToAuthor,

  /// Flow: re-dispatch the call event.
  replayCalls,

  /// Flow: fresh LLM step; router: normal scan.
  continueFlow,
}

/// The action to take, and the event it applies to.
class ResumeDecision {
  /// Creates a resume decision.
  const ResumeDecision(this.action, [this.event]);

  /// Chosen resume action.
  final ResumeAction action;

  /// Event associated with [ResumeAction.replayCalls], if any.
  final Event? event;

  /// Returns [event] for [ResumeAction.replayCalls], throwing if missing.
  Event replayEvent() {
    final Event? target = event;
    if (target == null) {
      throw StateError('$action decision carries no event to replay');
    }
    return target;
  }
}

bool _branchCarriesCall(String? branch, List<FunctionCall> functionCalls) {
  if (branch == null || branch.isEmpty) {
    return false;
  }
  final Set<String> runIds = BranchPath.fromString(branch).runIds;
  for (final FunctionCall fc in functionCalls) {
    if (fc.id != null && runIds.contains(fc.id)) {
      return true;
    }
  }
  return false;
}

bool _pauseLeftCallsUnanswered(
  InvocationContext invocationContext,
  List<Event> events,
) {
  final List<Event> pauseEvents = <Event>[];
  for (int i = 0; i < events.length - 1; i += 1) {
    if (invocationContext.shouldPauseInvocation(events[i])) {
      pauseEvents.add(events[i]);
    }
  }
  if (pauseEvents.isEmpty) {
    return false;
  }
  final Set<String> awaited = <String>{};
  for (final Event ev in pauseEvents) {
    for (final FunctionCall fc in ev.getFunctionCalls()) {
      if (fc.id != null && fc.id!.isNotEmpty) {
        awaited.add(fc.id!);
      }
    }
    awaited.addAll(extractEventInterruptIds(ev));
  }
  if (awaited.isEmpty) {
    return false;
  }
  final Set<String> answered = <String>{};
  for (final Event ev in events) {
    for (final FunctionResponse fr in ev.getFunctionResponses()) {
      if (fr.id != null && fr.id!.isNotEmpty) {
        answered.add(fr.id!);
      }
    }
  }
  return !answered.containsAll(awaited);
}

Event? _findTargetCallEvent(
  List<Event> events,
  Map<String, Object?> toolsDict,
  String agentName,
) {
  for (int i = events.length - 2; i >= 0; i -= 1) {
    final Event ev = events[i];
    if (ev.author != agentName) {
      continue;
    }
    final List<FunctionCall> calls = ev.getFunctionCalls();
    if (calls.isNotEmpty &&
        calls.any((FunctionCall fc) => toolsDict.containsKey(fc.name))) {
      return ev;
    }
  }
  return null;
}

Event _findAnswerEvent(
  List<Event> events,
  Event callEvent,
  int callIdx,
  Set<String?> callIds,
  Set<String?> callNames,
) {
  const Set<String> hitlNames = <String>{
    requestInputFunctionCallName,
    requestEucFunctionCallName,
  };
  final List<FunctionCall> calls = callEvent.getFunctionCalls();
  for (int i = events.length - 1; i > callIdx; i -= 1) {
    final Event ev = events[i];
    for (final FunctionResponse fr in ev.getFunctionResponses()) {
      if ((fr.id != null && callIds.contains(fr.id)) ||
          (fr.id == null && callNames.contains(fr.name)) ||
          ((hitlNames.contains(fr.name) || ev.author == 'user') &&
              _branchCarriesCall(ev.branch, calls))) {
        return ev;
      }
    }
  }
  return events.last;
}

bool _isSubBranchAnswer(Event answerEvent, Event callEvent) {
  return answerEvent.author == 'user' &&
      _branchCarriesCall(answerEvent.branch, callEvent.getFunctionCalls());
}

bool _needsCallReplay(
  Set<String?> callNames,
  List<FunctionResponse> answers,
  bool fromSubBranch,
) {
  if (callNames.isEmpty) {
    return false;
  }
  return answers.isEmpty ||
      answers.any((FunctionResponse fr) => !callNames.contains(fr.name)) ||
      fromSubBranch;
}

Event? _unexecutedCallsEvent(
  Event callEvent,
  List<Event> laterEvents, {
  bool includeInterruptedCalls = false,
}) {
  if (!includeInterruptedCalls &&
      laterEvents.any(
        (Event ev) =>
            ev.author == callEvent.author &&
            ev.branch == callEvent.branch &&
            ev.content != null,
      )) {
    return null;
  }
  final List<FunctionResponse> responses = <FunctionResponse>[
    for (final Event ev in laterEvents) ...ev.getFunctionResponses(),
  ];
  final Set<(String, String)> answeredCalls = <(String, String)>{
    for (final FunctionResponse fr in responses)
      if (fr.id != null) (fr.id!, fr.name),
  };
  final Map<String, int> answeredNames = <String, int>{};
  for (final FunctionResponse fr in responses) {
    if (fr.id == null) {
      answeredNames[fr.name] = (answeredNames[fr.name] ?? 0) + 1;
    }
  }
  final Set<String> lroIds = includeInterruptedCalls
      ? const <String>{}
      : extractEventInterruptIds(callEvent);

  final Content? content = callEvent.content;
  if (content == null) {
    return null;
  }
  final List<Part> parts = <Part>[];
  bool hasUnexecutedCall = false;
  for (final Part part in content.parts) {
    final FunctionCall? call = part.functionCall;
    if (call == null) {
      parts.add(part);
    } else if ((call.id != null &&
            answeredCalls.contains((call.id!, call.name))) ||
        (call.id != null && lroIds.contains(call.id))) {
      continue;
    } else if ((answeredNames[call.name] ?? 0) > 0) {
      answeredNames[call.name] = answeredNames[call.name]! - 1;
    } else {
      parts.add(part);
      hasUnexecutedCall = true;
    }
  }
  if (!hasUnexecutedCall) {
    return null;
  }
  if (parts.length == content.parts.length) {
    return callEvent;
  }
  return callEvent.copyWith(content: content.copyWith(parts: parts));
}

/// Decides how the router handles a function call and its answer event.
ResumeRoute decideResumeAction(
  Event callEvent,
  Event? answerEvent, {
  required bool isResumable,
}) {
  if (answerEvent == null) {
    return ResumeRoute.continueFlow;
  }
  if (_isSubBranchAnswer(answerEvent, callEvent)) {
    return ResumeRoute.replayCalls;
  }
  if (answerEvent.author == 'user' || isResumable) {
    return ResumeRoute.routeToAuthor;
  }
  return ResumeRoute.continueFlow;
}

/// Decides how a flow continues from multi-event branch history [events].
ResumeDecision decideResume(
  InvocationContext invocationContext,
  List<Event> events,
  Map<String, Object?> toolsDict,
) {
  final bool pausedByLast =
      invocationContext.isResumable &&
      invocationContext.shouldPauseInvocation(events.last);
  if (invocationContext.isResumable &&
      !pausedByLast &&
      _pauseLeftCallsUnanswered(invocationContext, events)) {
    return const ResumeDecision(ResumeAction.pause);
  }

  bool pause = pausedByLast;
  final Event? callEvent = _findTargetCallEvent(
    events,
    toolsDict,
    invocationContext.agent.name,
  );
  if (callEvent != null) {
    final int callIdx = events.indexWhere(
      (Event ev) => identical(ev, callEvent),
    );
    final List<FunctionCall> calls = callEvent.getFunctionCalls();
    final Set<String?> callNames = <String?>{
      for (final FunctionCall fc in calls) fc.name,
    };
    final Set<String> lroIds = <String>{
      for (int i = callIdx; i < events.length; i += 1)
        ...extractEventInterruptIds(events[i]),
    };
    final Set<String?> callIds = <String?>{
      for (final FunctionCall fc in calls) fc.id,
      ...lroIds,
    };
    final Event answerEvent = _findAnswerEvent(
      events,
      callEvent,
      callIdx,
      callIds,
      callNames,
    );

    final List<Event> laterEvents = events.sublist(callIdx + 1);
    final Set<String> answeredIds = <String>{
      for (final Event ev in laterEvents)
        for (final FunctionResponse fr in ev.getFunctionResponses())
          if (fr.id != null) fr.id!,
    };

    final bool fromSubBranch = _isSubBranchAnswer(answerEvent, callEvent);
    final List<FunctionResponse> answers = answerEvent.getFunctionResponses();
    final bool lroUnanswered =
        lroIds.isNotEmpty && lroIds.intersection(answeredIds).isEmpty;
    final Set<String> nonNullCallIds = callIds.whereType<String>().toSet();
    final bool callUnanswered =
        nonNullCallIds.isNotEmpty &&
        nonNullCallIds.intersection(answeredIds).isEmpty &&
        !answers.any((FunctionResponse fr) => callNames.contains(fr.name));

    if (!fromSubBranch && (lroUnanswered || callUnanswered)) {
      pause = invocationContext.isResumable;
    } else if (_needsCallReplay(callNames, answers, fromSubBranch)) {
      final Event? unexecuted = _unexecutedCallsEvent(
        callEvent,
        laterEvents,
        includeInterruptedCalls: true,
      );
      if (unexecuted != null) {
        return ResumeDecision(ResumeAction.replayCalls, unexecuted);
      }
    } else if (lroIds.difference(answeredIds).isEmpty) {
      final Event? unexecuted = _unexecutedCallsEvent(callEvent, laterEvents);
      if (unexecuted != null) {
        return ResumeDecision(ResumeAction.replayCalls, unexecuted);
      }
    }
  }

  return ResumeDecision(pause ? ResumeAction.pause : ResumeAction.continueFlow);
}

/// Decides how a flow's next step resumes from current branch events.
ResumeDecision decideStepResume(
  InvocationContext invocationContext,
  Map<String, Object?> toolsDict,
) {
  final List<Event> events = invocationContext.getEvents(
    currentInvocation: true,
    currentBranch: true,
  );
  if (events.isEmpty) {
    return const ResumeDecision(ResumeAction.continueFlow);
  }

  if (events.length > 1) {
    final ResumeDecision decision = decideResume(
      invocationContext,
      events,
      toolsDict,
    );
    if (decision.action == ResumeAction.pause ||
        decision.action == ResumeAction.replayCalls) {
      return decision;
    }
  }

  if (invocationContext.isResumable &&
      events.last.partial != true &&
      events.last.getFunctionCalls().isNotEmpty &&
      events.last.author == invocationContext.agent.name) {
    return ResumeDecision(ResumeAction.replayCalls, events.last);
  }

  return const ResumeDecision(ResumeAction.continueFlow);
}
