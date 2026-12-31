/// Shared helpers for tracking completed isolated task scope runs.
library;

import '../agents/llm/task/finish_task_tool.dart';
import '../types/content.dart';
import 'abort_events.dart';
import 'event.dart';
import 'interrupts.dart';
import 'node_path_builder.dart';

const Set<String> _llmResponseErrorCodes = <String>{
  'FINISH_REASON_UNSPECIFIED',
  'STOP',
  'MAX_TOKENS',
  'SAFETY',
  'RECITATION',
  'LANGUAGE',
  'OTHER',
  'BLOCKLIST',
  'PROHIBITED_CONTENT',
  'SPII',
  'MALFORMED_FUNCTION_CALL',
  'IMAGE_SAFETY',
  'UNEXPECTED_TOOL_CALL',
  'IMAGE_PROHIBITED_CONTENT',
  'NO_IMAGE',
  'IMAGE_RECITATION',
  'IMAGE_OTHER',
  'BLOCKED_REASON_UNSPECIFIED',
  'MODEL_ARMOR',
  'JAILBREAK',
};

bool _isFinishTaskTerminalFr(Event event) {
  for (final FunctionResponse fr in event.getFunctionResponses()) {
    if (fr.name == finishTaskToolName) {
      final Object? result = fr.response['result'];
      return result == finishTaskSuccessResult ||
          result == finishTaskErrorResult ||
          result == 'Task failed.';
    }
  }
  return false;
}

bool _isTerminalEvent(Event event) {
  if (event.hasOutput) {
    return true;
  }
  if ((event.nodeInfo.messageAsOutput ?? false) && event.content != null) {
    return true;
  }
  if (event.actions.route != null) {
    return true;
  }
  if (event.errorCode != null) {
    return true;
  }
  if (isInterruptEvent(event)) {
    return true;
  }
  return false;
}

/// Returns `(isolationScope, invocationId)` pairs that have finished in
/// [liveEvents].
Set<(String, String)> findFinishedScopeRuns(List<Event> liveEvents) {
  final Set<String> abortedInvocations = <String>{
    for (final Event event in liveEvents)
      if (isAbortEvent(event)) event.invocationId,
  };
  final Map<String, Set<String>> invocationsByScope = <String, Set<String>>{};
  final Map<(String, String), Set<String>> fcIdsByRun =
      <(String, String), Set<String>>{};
  final Map<(String, String), Set<String>> nodePathsByRun =
      <(String, String), Set<String>>{};
  final Map<String, Set<String>> callInvocations = <String, Set<String>>{};
  final List<(int, String, String?, String)> answers =
      <(int, String, String?, String)>[];

  for (int index = 0; index < liveEvents.length; index += 1) {
    final Event event = liveEvents[index];
    if (event.actions.compaction != null || event.partial == true) {
      continue;
    }
    final String? scope = event.isolationScope;
    final String nodePath = event.nodeInfo.path;
    final (String, String)? runKey = (scope != null && scope.isNotEmpty)
        ? (scope, event.invocationId)
        : null;
    if (runKey != null) {
      invocationsByScope
          .putIfAbsent(scope!, () => <String>{})
          .add(event.invocationId);
      if (nodePath.isNotEmpty) {
        nodePathsByRun.putIfAbsent(runKey, () => <String>{}).add(nodePath);
      }
    }
    for (final FunctionCall fc in event.getFunctionCalls()) {
      final String? fcId = fc.id;
      if (fcId != null && fcId.isNotEmpty) {
        if (runKey != null) {
          fcIdsByRun.putIfAbsent(runKey, () => <String>{}).add(fcId);
        }
        callInvocations
            .putIfAbsent(fcId, () => <String>{})
            .add(event.invocationId);
      }
    }
    for (final FunctionResponse fr in event.getFunctionResponses()) {
      final String? frId = fr.id;
      if (frId != null && frId.isNotEmpty && frId != scope) {
        final String? childPath = fr.name.isNotEmpty
            ? joinNodePath(nodePath, fr.name, frId)
            : null;
        answers.add((index, frId, childPath, event.invocationId));
      }
    }
  }

  final Map<(String, String), Set<(String, String)>> runsBelow =
      <(String, String), Set<(String, String)>>{};
  for (final MapEntry<(String, String), Set<String>> entry
      in nodePathsByRun.entries) {
    final (String, String) runKey = entry.key;
    final String inv = runKey.$2;
    for (final String path in entry.value) {
      String? ancestor = parentNodePath(path);
      while (ancestor != null && ancestor.isNotEmpty) {
        runsBelow
            .putIfAbsent((ancestor, inv), () => <(String, String)>{})
            .add(runKey);
        ancestor = parentNodePath(ancestor);
      }
    }
  }

  List<(String, String)> runsOf(String scope) {
    final Set<String>? invs = invocationsByScope[scope];
    if (invs == null || invs.isEmpty) {
      return const <(String, String)>[];
    }
    return <(String, String)>[for (final String inv in invs) (scope, inv)];
  }

  final Map<(String, String), int> closedBefore = <(String, String), int>{};
  final List<((String, String), int)> worklist = <((String, String), int)>[];
  for (final (int index, String frId, String? childPath, String answerInv)
      in answers) {
    for (final (String, String) runKey in runsOf(frId)) {
      worklist.add((runKey, index));
    }
    if (childPath != null && childPath.isNotEmpty) {
      final Set<String> invs = <String>{
        ...?callInvocations[frId],
        answerInv,
      };
      for (final String inv in invs) {
        for (final (String, String) runKey
            in runsBelow[(childPath, inv)] ?? const <(String, String)>{}) {
          worklist.add((runKey, index));
        }
      }
    }
  }

  while (worklist.isNotEmpty) {
    final ((String, String) runKey, int idx) = worklist.removeLast();
    final int? prevIdx = closedBefore[runKey];
    if (prevIdx != null && idx <= prevIdx) {
      continue;
    }
    closedBefore[runKey] = idx;
    for (final String fcId in fcIdsByRun[runKey] ?? const <String>{}) {
      for (final (String, String) childRun in runsOf(fcId)) {
        worklist.add((childRun, idx));
      }
    }
    final String inv = runKey.$2;
    for (final String path in nodePathsByRun[runKey] ?? const <String>{}) {
      for (final (String, String) childRun
          in runsBelow[(path, inv)] ?? const <(String, String)>{}) {
        worklist.add((childRun, idx));
      }
    }
  }

  final Set<(String, String)> permanentlyFinishedRuns = <(String, String)>{};
  final Set<(String, String)> completedOrErroredRuns = <(String, String)>{};
  for (int index = 0; index < liveEvents.length; index += 1) {
    final Event event = liveEvents[index];
    if (event.actions.compaction != null) {
      continue;
    }
    final String? scope = event.isolationScope;
    if (scope == null || scope.isEmpty) {
      continue;
    }
    final (String, String) runKey = (scope, event.invocationId);
    if (abortedInvocations.contains(event.invocationId) ||
        index < (closedBefore[runKey] ?? -1)) {
      permanentlyFinishedRuns.add(runKey);
      continue;
    }
    if (_isFinishTaskTerminalFr(event)) {
      permanentlyFinishedRuns.add(runKey);
      continue;
    }

    final bool hasTerminalNodeOutcome =
        event.hasOutput ||
        (event.nodeInfo.messageAsOutput ?? false) ||
        event.actions.route != null ||
        (event.finishReason == null &&
            !_llmResponseErrorCodes.contains(event.errorCode));
    if (_isTerminalEvent(event) &&
        !isInterruptEvent(event) &&
        hasTerminalNodeOutcome) {
      completedOrErroredRuns.add(runKey);
    } else if ((event.content != null && event.partial != true) ||
        _isTerminalEvent(event)) {
      completedOrErroredRuns.remove(runKey);
    }
  }
  return <(String, String)>{
    ...permanentlyFinishedRuns,
    ...completedOrErroredRuns,
  };
}
