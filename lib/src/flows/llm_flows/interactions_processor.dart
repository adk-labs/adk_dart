/// LLM flow pipeline components and processors.
library;

import 'dart:developer' as developer;

import '../../agents/base_agent.dart';
import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../agents/run_config.dart';
import '../../events/event.dart';
import '../../events/rewind_events.dart';
import '../../models/google_llm.dart';
import '../../models/llm_request.dart';
import '_model_resolution.dart';
import 'base_llm_flow.dart';

/// Extracts previous interaction id for stateful interaction APIs.
class InteractionsRequestProcessor extends BaseLlmRequestProcessor {
  String? _lastTierWarningInvocationId;

  @override
  String get name => 'interactions';

  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final BaseAgent agent = invocationContext.agent;
    final Object? model = agent is LlmAgent
        ? await resolveModelAsync(
            agent,
            invocationContext,
            llmRequest: llmRequest,
          )
        : null;

    // Only process if using Gemini with interactions API.
    if (model is! Gemini || !model.useInteractionsApi) {
      _warnIfServiceTierUnusable(invocationContext);
      return;
    }

    final RunConfig? runConfig = invocationContext.runConfig;
    if (runConfig != null &&
        runConfig.serviceTier != null &&
        runConfig.serviceTier!.isNotEmpty) {
      llmRequest.serviceTier = runConfig.serviceTier;
    }

    final (String? previousInteractionId, _) = findPreviousInteractionState(
      events: invocationContext.session.events,
      agentName: agent.name,
      currentBranch: invocationContext.branch,
    );
    if (previousInteractionId != null && previousInteractionId.isNotEmpty) {
      llmRequest.previousInteractionId = previousInteractionId;
    }
  }

  void _warnIfServiceTierUnusable(InvocationContext invocationContext) {
    final RunConfig? runConfig = invocationContext.runConfig;
    if (runConfig == null ||
        runConfig.serviceTier == null ||
        runConfig.serviceTier!.isEmpty) {
      return;
    }
    if (_lastTierWarningInvocationId == invocationContext.invocationId) {
      return;
    }
    _lastTierWarningInvocationId = invocationContext.invocationId;
    developer.log(
      "runConfig.serviceTier='${runConfig.serviceTier}' has no effect for "
      "agent ${invocationContext.agent.name}: its model does not use the "
      'interactions API, which is the only path with a serving tier. '
      'Set useInteractionsApi=true on the model to apply the tier.',
      name: 'adk_dart.flows',
      level: 900,
    );
  }
}

/// Scans events in reverse to find the most recent (interactionId, environmentId) for [agentName].
(String?, String?) findPreviousInteractionState({
  required List<Event> events,
  required String agentName,
  required String? currentBranch,
}) {
  final List<Event> activeEvents = getActiveEvents(events);
  for (int i = activeEvents.length - 1; i >= 0; i -= 1) {
    final Event event = activeEvents[i];
    if (!_isEventInBranch(currentBranch, event)) {
      continue;
    }
    final String? interactionId = event.interactionId;
    if (event.author == agentName &&
        interactionId != null &&
        interactionId.isNotEmpty) {
      return (interactionId, event.environmentId);
    }
  }
  return (null, null);
}

bool _isEventInBranch(String? currentBranch, Event event) {
  if (currentBranch == null || currentBranch.isEmpty) {
    return event.branch == null || event.branch!.isEmpty;
  }
  return event.branch == currentBranch ||
      event.branch == null ||
      event.branch!.isEmpty;
}
