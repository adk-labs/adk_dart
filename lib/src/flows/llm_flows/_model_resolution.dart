/// Unified async model resolution and per-step request cache binding helpers.
library;

import 'dart:async';

import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../agents/readonly_context.dart';
import '../../models/base_llm.dart';
import '../../models/llm_request.dart';

final Object _currentLlmRequestZoneKey = Object();

/// Whether [agent] supplies a model via async or sync accessors.
bool suppliesModel(Object agent, {bool live = false}) {
  if (agent is LlmAgent) {
    return true;
  }
  final dynamic dyn = agent;
  if (live) {
    try {
      dyn.canonicalLiveModelAsync;
      return true;
    } on NoSuchMethodError {
      // Fall through to sync accessor check.
    }
    try {
      dyn.canonicalLiveModel;
      return true;
    } on NoSuchMethodError {
      return false;
    }
  }
  try {
    dyn.canonicalModelAsync;
    return true;
  } on NoSuchMethodError {
    // Fall through to sync accessor check.
  }
  try {
    dyn.canonicalModel;
    return true;
  } on NoSuchMethodError {
    return false;
  }
}

/// Resolves the model an agent should call for [invocationContext].
///
/// When [llmRequest] is provided, the resolved model is cached on it keyed by
/// [live] mode and guarded by [agent] identity so repeated lookups inside a
/// single request assembly/call step reuse the same instance.
Future<BaseLlm> resolveModelAsync(
  LlmAgent agent,
  InvocationContext invocationContext, {
  bool live = false,
  LlmRequest? llmRequest,
}) async {
  final StepModelCache? cache = LlmRequest.getModelCache(llmRequest);
  if (cache != null) {
    final BaseLlm? cached = cache.get(agent, live: live);
    if (cached != null) {
      return cached;
    }
  }
  final ReadonlyContext ctx = ReadonlyContext(invocationContext);
  final BaseLlm model = live
      ? await agent.canonicalLiveModelAsync(ctx)
      : await agent.canonicalModelAsync(ctx);
  cache?.put(agent, live: live, model: model);
  return model;
}

/// Whether [context] carries an active conformance replay config.
bool hasConformanceReplayConfig(InvocationContext context) {
  return context.session.state['_adk_replay_config'] is Map;
}

/// Returns the [LlmRequest] bound to [context] in the current zone, if any.
LlmRequest? currentBoundLlmRequest(InvocationContext context) {
  final Object? bound = Zone.current[_currentLlmRequestZoneKey];
  if (bound is (InvocationContext, LlmRequest) &&
      identical(bound.$1, context)) {
    return bound.$2;
  }
  return null;
}

/// Runs [body] with [llmRequest] bound to [context] in a child [Zone] so
/// single-argument `_getLlm(context)` overrides still hit the per-step cache.
Future<BaseLlm> runWithBoundLlmRequest(
  InvocationContext context,
  LlmRequest llmRequest,
  Future<BaseLlm> Function() body,
) {
  return runZoned(
    body,
    zoneValues: <Object?, Object?>{
      _currentLlmRequestZoneKey: (context, llmRequest),
    },
  );
}
