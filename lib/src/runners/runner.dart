/// Runner implementation that orchestrates agent execution.
library;

import 'dart:async';
import 'dart:developer' as developer;

import '../agents/abort_signal.dart';
import '../agents/base_agent.dart';
import '../agents/invocation_context.dart';
import '../agents/live_request_queue.dart';
import '../agents/llm/task/finish_task_tool.dart';
import '../agents/llm_agent.dart';
import '../agents/managed_agent.dart';
import '../agents/remote_a2a_agent.dart';
import '../agents/run_config.dart';
import '../apps/app.dart';
import '../apps/compaction.dart' as app_compaction;
import '../artifacts/base_artifact_service.dart';
import '../artifacts/in_memory_artifact_service.dart';
import '../errors/invocation_not_found_error.dart';
import '../errors/session_not_found_error.dart';
import '../errors/session_persistence_error.dart';
import '../errors/stale_session_error.dart';
import '../events/abort_events.dart';
import '../events/event.dart';
import '../events/event_actions.dart';
import '../events/internal_metadata.dart';
import '../events/interrupts.dart';
import '../events/node_path_builder.dart';
import '../events/rewind_events.dart';
import '../flows/llm_flows/agent_transfer.dart';
import '../flows/llm_flows/persist_barrier.dart';
import '../flows/llm_flows/functions.dart' as flow_functions;
import '../flows/llm_flows/resume.dart';
import '../memory/base_memory_service.dart';
import '../memory/in_memory_memory_service.dart';
import '../plugins/base_plugin.dart';
import '../plugins/plugin_manager.dart';
import '../sessions/base_session_service.dart';
import '../sessions/buffered_session_service.dart';
import '../sessions/in_memory_session_service.dart';
import '../sessions/session.dart';
import '../tools/base_toolset.dart';
import '../tools/node_tool.dart';
import '../types/content.dart';
import '../utils/debug_output.dart';
import '../utils/function_call_names.dart';
import '../workflow/workflow.dart';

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

Set<(String, String)> _findFinishedScopeRuns(List<Event> liveEvents) {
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
        nodePathsByRun
            .putIfAbsent(runKey, () => <String>{})
            .add(nodePath);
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
    for (final String fcId
        in fcIdsByRun[runKey] ?? const <String>{}) {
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

/// Finds the active paused task scope `(isolationScope, invocationId)` in [session], if any.
(String, String)? findActiveTaskScope(Session session) =>
    _findActiveTaskScope(session);

(String, String)? _findActiveTaskScope(Session session) {
  if (!session.events.any(
    (Event e) => e.isolationScope != null && e.isolationScope!.isNotEmpty,
  )) {
    return null;
  }
  final List<Event> liveEvents = applyRewinds(session.events);
  final Set<(String, String)> finishedRuns = _findFinishedScopeRuns(liveEvents);
  for (int i = liveEvents.length - 1; i >= 0; i -= 1) {
    final Event event = liveEvents[i];
    if (event.actions.compaction != null) {
      continue;
    }
    final String? scope = event.isolationScope;
    if (scope == null || scope.isEmpty) {
      continue;
    }
    if (!finishedRuns.contains((scope, event.invocationId))) {
      return (scope, event.invocationId);
    }
  }
  return null;
}

/// Best-effort on_run_error notification; never masks the original error.
///
/// on_run_error_callback is notification-only: the triggering [error] is
/// always re-raised by the caller, so any exception from the callback itself
/// is suppressed.
Future<void> _notifyRunError(
  PluginManager pluginManager,
  InvocationContext invocationContext,
  Object error,
) async {
  try {
    await pluginManager.runOnRunErrorCallback(
      invocationContext: invocationContext,
      error: error,
    );
  } catch (_) {
    // Suppress so the original run error propagates.
  }
}

Future<T> _notifyRunErrorOnException<T>(
  InvocationContext invocationContext,
  Future<T> Function() action,
) async {
  try {
    return await action();
  } catch (error) {
    await _notifyRunError(
      invocationContext.pluginManager,
      invocationContext,
      error,
    );
    rethrow;
  }
}

bool _isToolCallOrResponse(Event event) {
  return event.getFunctionCalls().isNotEmpty ||
      event.getFunctionResponses().isNotEmpty;
}

bool _isTranscription(Event event) {
  return event.inputTranscription != null || event.outputTranscription != null;
}

bool _hasNonEmptyTranscriptionText(Object? transcription) {
  if (transcription is Map) {
    final Object? text = transcription['text'];
    if (text is String && text.trim().isNotEmpty) {
      return true;
    }
  }
  if (transcription is String && transcription.trim().isNotEmpty) {
    return true;
  }
  return false;
}

bool _isEmptyEventActions(EventActions actions) {
  return actions.skipSummarization == null &&
      actions.stateDelta.isEmpty &&
      actions.artifactDelta.isEmpty &&
      actions.transferToAgent == null &&
      actions.transferReason == null &&
      actions.route == null &&
      actions.escalate == null &&
      actions.requestedAuthConfigs.isEmpty &&
      actions.requestedToolConfirmations.isEmpty &&
      actions.compaction == null &&
      actions.endOfAgent == null &&
      actions.agentState == null &&
      actions.rewindBeforeInvocationId == null &&
      actions.renderUiWidgets.isEmpty;
}

/// Coordinates session lifecycle, plugins, and agent execution.
///
/// ```dart
/// final runner = Runner(
///   appName: 'my_app',
///   agent: myAgent,
///   sessionService: InMemorySessionService(),
///   autoCreateSession: true,
/// );
///
/// await for (final event in runner.runAsync(
///   userId: 'user_1',
///   sessionId: 'session_1',
///   newMessage: Content.userText('Hello!'),
/// )) {
///   // Process streamed events.
/// }
/// ```
bool _hasAlternateLlmInputSource(
  LlmAgent agent, {
  Map<String, Object?>? stateDelta,
  required RunConfig runConfig,
}) {
  if (agent.includeContents == 'none') {
    return true;
  }
  if (runConfig.modelInputContext != null &&
      runConfig.modelInputContext!.isNotEmpty) {
    return true;
  }
  if (stateDelta != null && stateDelta.isNotEmpty) {
    return true;
  }
  final Object? staticInst = agent.staticInstruction;
  final bool hasStaticInstruction =
      staticInst != null &&
      ((staticInst is String && staticInst.isNotEmpty) ||
          (staticInst is Content && staticInst.parts.isNotEmpty) ||
          (staticInst is! String && staticInst is! Content));
  if (hasStaticInstruction) {
    final Object instruction = agent.instruction;
    if (instruction is Function ||
        (instruction is String && instruction.isNotEmpty)) {
      return true;
    }
  }
  if (agent.canonicalBeforeAgentCallbacks.isNotEmpty ||
      agent.canonicalBeforeModelCallbacks.isNotEmpty) {
    return true;
  }
  return agent.runtimeType != LlmAgent;
}

/// Orchestrates agent execution against session, artifact, memory, and plugin
/// services.
class Runner {
  /// Creates a runner from an [app] or direct [appName]/[agent] pair.
  Runner({
    this.app,
    String? appName,
    BaseAgent? agent,
    List<BasePlugin>? plugins,
    required this.sessionService,
    this.artifactService,
    this.memoryService,
    this.credentialService,
    Duration? pluginCloseTimeout,
    this.autoCreateSession = false,
    this.eventsCompactionConfig,
    this.skipPostInvocationCompaction = false,
  }) : pluginManager = PluginManager(
         plugins: plugins,
         closeTimeout: pluginCloseTimeout ?? const Duration(seconds: 5),
       ) {
    final (_RunnerParams params, List<BasePlugin> resolvedPlugins) =
        _validateRunnerParams(app, appName, agent, plugins);

    this.appName = params.appName;
    this.agent = params.agent;
    contextCacheConfig = params.contextCacheConfig;
    resumabilityConfig = params.resumabilityConfig;
    eventsCompactionConfig ??= app?.eventsCompactionConfig;

    if (app != null) {
      for (final BasePlugin plugin in resolvedPlugins) {
        if (pluginManager.getPlugin(plugin.name) == null) {
          pluginManager.registerPlugin(plugin);
        }
      }
    }
  }

  /// Optional app container used to initialize runner defaults.
  final App? app;

  /// Effective application name used for session lookups.
  late String appName;

  /// Root agent executed by this runner.
  late BaseAgent agent;

  /// Artifact persistence service, if configured.
  final BaseArtifactService? artifactService;

  /// Session service used for reads/writes during execution.
  final BaseSessionService sessionService;

  /// Memory service implementation backing long-term memory operations.
  final BaseMemoryService? memoryService;

  /// Credential service implementation used by auth-aware tools.
  final Object? credentialService;

  /// Plugin manager orchestrating lifecycle and callbacks.
  final PluginManager pluginManager;

  /// Whether missing sessions should be created automatically.
  final bool autoCreateSession;

  /// Optional context-cache configuration forwarded to invocation context.
  Object? contextCacheConfig;

  /// Optional resumability policy for invocation replay/resume.
  ResumabilityConfig? resumabilityConfig;

  /// Optional event compaction configuration for this runner.
  EventsCompactionConfig? eventsCompactionConfig;

  /// Whether to skip post-invocation event compaction after an invocation completes.
  bool skipPostInvocationCompaction;

  (_RunnerParams, List<BasePlugin>) _validateRunnerParams(
    App? app,
    String? appName,
    BaseAgent? agent,
    List<BasePlugin>? plugins,
  ) {
    if (plugins != null && app != null) {
      throw ArgumentError(
        'When app is provided, plugins should not be provided and should '
        'be provided in the app instead.',
      );
    }

    if (app != null) {
      if (agent != null) {
        throw ArgumentError(
          'When app is provided, agent should not be provided.',
        );
      }

      final String resolvedAppName = appName ?? app.name;
      return (
        _RunnerParams(
          appName: resolvedAppName,
          agent: app.rootAgent,
          contextCacheConfig: app.contextCacheConfig,
          resumabilityConfig: app.resumabilityConfig,
        ),
        app.plugins,
      );
    }

    if (appName == null || appName.isEmpty || agent == null) {
      throw ArgumentError(
        'Either app or both appName and agent must be provided.',
      );
    }

    return (
      _RunnerParams(appName: appName, agent: agent),
      plugins ?? <BasePlugin>[],
    );
  }

  Future<Session> _getOrCreateSession({
    required String userId,
    required String sessionId,
    GetSessionConfig? getSessionConfig,
  }) async {
    Session? session = await sessionService.getSession(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      config: getSessionConfig,
    );

    if (session == null) {
      if (!autoCreateSession) {
        throw SessionNotFoundError(
          'Session not found: $sessionId. '
          'Runner appName is "$appName". '
          'To automatically create a session when missing, set autoCreateSession=true.',
        );
      }
      session = await sessionService.createSession(
        appName: appName,
        userId: userId,
        sessionId: sessionId,
      );
    }

    return session;
  }

  /// Convenience wrapper that forwards to [runAsync].
  Stream<Event> run({
    required String userId,
    required String sessionId,
    required Content newMessage,
    Map<String, Object?>? stateDelta,
    RunConfig? runConfig,
    AdkAbortSignal? abortSignal,
  }) {
    return runAsync(
      userId: userId,
      sessionId: sessionId,
      newMessage: newMessage,
      stateDelta: stateDelta,
      runConfig: runConfig,
      abortSignal: abortSignal,
    );
  }

  /// Executes a single invocation and streams emitted events.
  Stream<Event> runAsync({
    required String userId,
    required String sessionId,
    String? invocationId,
    Content? newMessage,
    Map<String, Object?>? stateDelta,
    RunConfig? runConfig,
    bool yieldUserMessage = false,
    AdkAbortSignal? abortSignal,
  }) async* {
    final RunConfig config = runConfig ?? RunConfig();

    if (newMessage != null && newMessage.role != 'user') {
      newMessage = newMessage.copyWith(role: 'user');
    }

    final String missingInputError =
        'Running an agent requires either a new_message or an '
        'invocation_id to resume a previous invocation. '
        'Session: $sessionId, User: $userId';

    final Session session;
    if (agent is LlmAgent) {
      final LlmAgent llmAgent = agent as LlmAgent;
      final bool requiresSessionInput =
          (invocationId == null || invocationId.isEmpty) &&
          newMessage == null &&
          !_hasAlternateLlmInputSource(
            llmAgent,
            stateDelta: stateDelta,
            runConfig: config,
          );
      if (requiresSessionInput && autoCreateSession) {
        final Session? existingSession = await sessionService.getSession(
          appName: appName,
          userId: userId,
          sessionId: sessionId,
          config: config.getSessionConfig,
        );
        if (existingSession == null) {
          throw ArgumentError(missingInputError);
        }
        session = existingSession;
      } else {
        session = await _getOrCreateSession(
          userId: userId,
          sessionId: sessionId,
          getSessionConfig: config.getSessionConfig,
        );
      }
      if (requiresSessionInput &&
          getActiveEvents(session.events).isEmpty &&
          session.state.isEmpty) {
        throw ArgumentError(missingInputError);
      }
    } else if (agent is Workflow) {
      session = await _getOrCreateSession(
        userId: userId,
        sessionId: sessionId,
        getSessionConfig: config.getSessionConfig,
      );
    } else {
      if ((invocationId == null || invocationId.isEmpty) &&
          newMessage == null &&
          autoCreateSession) {
        throw ArgumentError(missingInputError);
      }
      session = await _getOrCreateSession(
        userId: userId,
        sessionId: sessionId,
        getSessionConfig: config.getSessionConfig,
      );
      if ((invocationId == null || invocationId.isEmpty) &&
          newMessage == null) {
        throw ArgumentError(missingInputError);
      }
    }

    final bool isResumable = resumabilityConfigOrDefault;
    if (!isResumable &&
        newMessage == null &&
        agent is! LlmAgent &&
        agent is! Workflow) {
      throw ArgumentError(
        'Running an agent requires newMessage when app is not resumable.',
      );
    }

    InvocationContext context;
    if (!isResumable) {
      final String? resolvedInvocationId = newMessage == null
          ? null
          : _resolveInvocationIdFromFunctionResponses(
              session: session,
              newMessage: newMessage,
              strict: false,
            );
      final String? effectiveInvocationId = resolvedInvocationId ?? invocationId;
      context = await _setupContextForNewInvocation(
        session: session,
        newMessage: newMessage,
        invocationId: effectiveInvocationId,
        stateDelta: stateDelta,
        runConfig: config,
        abortSignal: abortSignal,
      );
    } else {
      final String? resolvedInvocationId = _resolveInvocationId(
        session: session,
        newMessage: newMessage,
        invocationId: invocationId,
      );
      if (resolvedInvocationId == null) {
        context = await _setupContextForNewInvocation(
          session: session,
          newMessage: newMessage,
          stateDelta: stateDelta,
          runConfig: config,
          abortSignal: abortSignal,
        );
      } else {
        context = await _setupContextForResumedInvocation(
          session: session,
          invocationId: resolvedInvocationId,
          newMessage: newMessage,
          stateDelta: stateDelta,
          runConfig: config,
          abortSignal: abortSignal,
        );
        if (context.endOfAgents[context.agent.name] == true) {
          return;
        }
      }
    }

    if (yieldUserMessage) {
      final Object? appended =
          context.privateMetadata.remove('_adk_appended_user_event');
      if (appended is Event) {
        yield appended;
      }
    } else {
      context.privateMetadata.remove('_adk_appended_user_event');
    }

    bool execSucceeded = false;
    yield* _execWithPlugin(
      invocationContext: context,
      session: session,
      execute: (InvocationContext ctx) => ctx.agent.runAsync(ctx),
      isLiveCall: false,
      onNormalCompletion: () {
        execSucceeded = true;
      },
    );

    if (execSucceeded &&
        !skipPostInvocationCompaction &&
        !context.isAborted &&
        context.eventsCompactionConfig != null) {
      // Compaction runs on the success path.
      try {
        await app_compaction.runCompactionForSlidingWindowConfig(
          config: context.eventsCompactionConfig,
          session: context.session,
          sessionService: sessionService,
          agent: agent,
          agentName: '',
          skipTokenCompaction: false,
          abortSignal: context.onAbortSignal,
        );
      } on StaleSessionError {
        developer.log(
          'Discarding stale post-invocation compaction for session '
          '${context.session.id}; a newer turn updated the session while '
          'summarization was running.',
          name: 'adk_dart.runner',
        );
      } catch (error) {
        await _notifyRunError(context.pluginManager, context, error);
        rethrow;
      }
    }
  }

  /// Rewinds session state and artifact versions to before an invocation.
  ///
  /// [runConfig] is retained for backward compatibility; its
  /// `getSessionConfig` is ignored so that the full session history is loaded.
  Future<void> rewindAsync({
    required String userId,
    required String sessionId,
    required String rewindBeforeInvocationId,
    RunConfig? runConfig,
  }) async {
    final Session session = await _getOrCreateSession(
      userId: userId,
      sessionId: sessionId,
    );

    int rewindEventIndex = -1;
    for (int i = 0; i < session.events.length; i += 1) {
      if (session.events[i].invocationId == rewindBeforeInvocationId) {
        rewindEventIndex = i;
        break;
      }
    }

    if (rewindEventIndex == -1) {
      throw InvocationNotFoundError(
        'Invocation ID not found: $rewindBeforeInvocationId',
      );
    }

    final Map<String, Object?> stateDelta = _computeStateDeltaForRewind(
      session,
      rewindEventIndex,
    );
    final Map<String, int> artifactDelta = await _computeArtifactDeltaForRewind(
      session,
      rewindEventIndex,
    );

    final Event rewindEvent = Event(
      invocationId: _newInvocationContextId(),
      author: 'user',
      actions: EventActions(
        rewindBeforeInvocationId: rewindBeforeInvocationId,
        stateDelta: stateDelta,
        artifactDelta: artifactDelta,
      ),
    );

    await sessionService.appendEvent(session: session, event: rewindEvent);
  }

  Map<String, Object?> _computeStateDeltaForRewind(
    Session session,
    int rewindEventIndex,
  ) {
    final Map<String, Object?> stateAtRewindPoint = <String, Object?>{};
    for (int i = 0; i < rewindEventIndex; i += 1) {
      final Map<String, Object?> delta = session.events[i].actions.stateDelta;
      if (delta.isEmpty) {
        continue;
      }
      delta.forEach((String key, Object? value) {
        if (key.startsWith('app:') ||
            key.startsWith('user:') ||
            key.startsWith('temp:')) {
          return;
        }
        if (value == null) {
          stateAtRewindPoint.remove(key);
        } else {
          stateAtRewindPoint[key] = value;
        }
      });
    }

    final Map<String, Object?> rewindStateDelta = <String, Object?>{};
    final Map<String, Object?> currentState = session.state;

    stateAtRewindPoint.forEach((String key, Object? valueAtRewind) {
      if (!currentState.containsKey(key) ||
          currentState[key] != valueAtRewind) {
        rewindStateDelta[key] = valueAtRewind;
      }
    });

    for (int i = rewindEventIndex; i < session.events.length; i += 1) {
      final Map<String, Object?> delta = session.events[i].actions.stateDelta;
      for (final String key in delta.keys) {
        if (key.startsWith('app:') ||
            key.startsWith('user:') ||
            key.startsWith('temp:')) {
          continue;
        }
        if (!stateAtRewindPoint.containsKey(key) &&
            currentState.containsKey(key)) {
          rewindStateDelta[key] = null;
        }
      }
    }

    return rewindStateDelta;
  }

  Future<Map<String, int>> _computeArtifactDeltaForRewind(
    Session session,
    int rewindEventIndex,
  ) async {
    final BaseArtifactService? service = artifactService;
    if (service == null) {
      return <String, int>{};
    }

    final Map<String, int> versionsAtRewindPoint = <String, int>{};
    for (int i = 0; i < rewindEventIndex; i += 1) {
      versionsAtRewindPoint.addAll(session.events[i].actions.artifactDelta);
    }

    final Map<String, int> currentVersions = <String, int>{};
    for (final Event event in session.events) {
      currentVersions.addAll(event.actions.artifactDelta);
    }

    final Map<String, int> rewindArtifactDelta = <String, int>{};

    for (final MapEntry<String, int> entry in currentVersions.entries) {
      final String filename = entry.key;
      final int vn = entry.value;

      if (filename.startsWith('user:')) {
        continue;
      }

      final int? vt = versionsAtRewindPoint[filename];
      if (vt == vn) {
        continue;
      }

      Part artifact;
      Map<String, Object?>? customMetadata;
      if (vt == null) {
        artifact = Part.fromInlineData(
          mimeType: 'application/octet-stream',
          data: <int>[],
        );
      } else {
        final Part? loadedArtifact = await service.loadArtifact(
          appName: appName,
          userId: session.userId,
          sessionId: session.id,
          filename: filename,
          version: vt,
        );
        if (loadedArtifact == null) {
          artifact = Part.fromInlineData(
            mimeType: 'application/octet-stream',
            data: <int>[],
          );
        } else {
          artifact = loadedArtifact;
          ArtifactVersion? artifactVersion;
          try {
            artifactVersion = await service.getArtifactVersion(
              appName: appName,
              userId: session.userId,
              sessionId: session.id,
              filename: filename,
              version: vt,
            );
          } on UnimplementedError {
            artifactVersion = null;
          } on UnsupportedError {
            artifactVersion = null;
          }
          if (artifactVersion != null &&
              artifactVersion.customMetadata.isNotEmpty) {
            customMetadata = artifactVersion.customMetadata;
          }
        }
      }

      final int savedVersion = await service.saveArtifact(
        appName: appName,
        userId: session.userId,
        sessionId: session.id,
        filename: filename,
        artifact: artifact,
        customMetadata: customMetadata,
      );
      rewindArtifactDelta[filename] = savedVersion;
    }

    return rewindArtifactDelta;
  }

  /// Executes live bidirectional agent streaming with [liveRequestQueue].
  Stream<Event> runLive({
    required LiveRequestQueue liveRequestQueue,
    String? userId,
    String? sessionId,
    Session? session,
    RunConfig? runConfig,
    AdkAbortSignal? abortSignal,
  }) async* {
    final RunConfig config = (runConfig ?? RunConfig()).copyWith();
    config.responseModalities ??= <String>['AUDIO'];
    if (agent.subAgents.isNotEmpty) {
      final bool hasAudio =
          config.responseModalities == null ||
          config.responseModalities!.contains('AUDIO');
      if (hasAudio &&
          (config.outputAudioTranscription == null ||
              config.inputAudioTranscription == null)) {
        developer.log(
          'Audio transcription is not configured for a multi-agent runLive '
          'session.',
          name: 'adk_dart.runner',
        );
      }
    }

    if (session == null) {
      if (userId == null || sessionId == null) {
        throw ArgumentError(
          'Either session or both userId and sessionId are required.',
        );
      }
      session = await _getOrCreateSession(
        userId: userId,
        sessionId: sessionId,
        getSessionConfig: config.getSessionConfig,
      );
    }

    final InvocationContext context = _newInvocationContext(
      session,
      liveRequestQueue: liveRequestQueue,
      runConfig: config,
      abortSignal: abortSignal,
    );

    context.agent = _findAgentToRun(context.session, agent);
    if (!identical(context.agent, agent)) {
      _restoreBranchFromHistory(context, context.agent, root: agent);
    }

    yield* _execWithPlugin(
      invocationContext: context,
      session: session,
      execute: (InvocationContext ctx) =>
          _mergeLiveInvocationEvents(ctx, ctx.agent.runLive(ctx)),
      isLiveCall: true,
    );
  }

  Stream<Event> _mergeLiveInvocationEvents(
    InvocationContext ctx,
    Stream<Event> primary,
  ) {
    final StreamController<Event> merged = StreamController<Event>();
    late final StreamSubscription<Event> primarySub;
    StreamSubscription<Event>? bgSub;
    bool primaryDone = false;

    void maybeClose() {
      if (primaryDone && bgSub == null && !merged.isClosed) {
        merged.close();
      }
    }

    bgSub = ctx.liveEventStream.listen(
      (Event event) {
        if (!merged.isClosed) {
          merged.add(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!merged.isClosed) {
          merged.addError(error, stackTrace);
        }
      },
      onDone: () {
        bgSub = null;
        maybeClose();
      },
    );

    primarySub = primary.listen(
      (Event event) {
        if (!merged.isClosed) {
          merged.add(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!merged.isClosed) {
          merged.addError(error, stackTrace);
        }
      },
      onDone: () {
        primaryDone = true;
        ctx.closeLiveEventQueue();
        maybeClose();
      },
    );

    merged.onCancel = () async {
      await primarySub.cancel();
      await bgSub?.cancel();
      bgSub = null;
    };

    return merged.stream;
  }

  /// Runs one or more debug user messages and returns collected events.
  Future<List<Event>> runDebug(
    Object userMessages, {
    String userId = 'debug_user_id',
    String sessionId = 'debug_session_id',
    RunConfig? runConfig,
    bool quiet = false,
    bool verbose = false,
  }) async {
    final RunConfig config = runConfig ?? RunConfig();
    Session? session = await sessionService.getSession(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      config: config.getSessionConfig,
    );

    session ??= await sessionService.createSession(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
    );

    final List<String> messages;
    if (userMessages is String) {
      messages = <String>[userMessages];
    } else if (userMessages is List<String>) {
      messages = List<String>.from(userMessages);
    } else if (userMessages is List) {
      messages = userMessages.map((dynamic item) => '$item').toList();
    } else {
      throw ArgumentError(
        'userMessages must be String or List<String>. Received: ${userMessages.runtimeType}',
      );
    }

    final List<Event> events = <Event>[];
    for (final String message in messages) {
      if (!quiet) {
        // ignore: avoid_print
        print('User > $message');
      }

      await for (final Event event in runAsync(
        userId: userId,
        sessionId: session.id,
        newMessage: Content.userText(message),
        runConfig: config,
      )) {
        if (!quiet) {
          printEvent(event, verbose: verbose);
        }
        events.add(event);
      }
    }

    return events;
  }

  Future<InvocationContext> _setupContextForNewInvocation({
    required Session session,
    required Content? newMessage,
    required RunConfig runConfig,
    String? invocationId,
    Map<String, Object?>? stateDelta,
    AdkAbortSignal? abortSignal,
  }) async {
    bool continuesPausedTask = false;
    String? effectiveInvocationId = invocationId;
    if (effectiveInvocationId == null) {
      final (String, String)? activeScope = _findActiveTaskScope(session);
      if (activeScope != null) {
        effectiveInvocationId = activeScope.$2;
        continuesPausedTask = true;
      }
    }

    final InvocationContext context = _newInvocationContext(
      session,
      invocationId: effectiveInvocationId,
      newMessage: newMessage,
      runConfig: runConfig,
      abortSignal: abortSignal,
    );

    await _notifyRunErrorOnException(context, () async {
      if (newMessage != null) {
        await _handleNewMessage(
          session: session,
          newMessage: newMessage,
          context: context,
          runConfig: runConfig,
          stateDelta: stateDelta,
          continuesPausedTask: continuesPausedTask,
        );
      } else if (stateDelta != null && stateDelta.isNotEmpty) {
        await _appendStateDeltaEvent(context, stateDelta);
      }
    });
    if (context.isAborted) {
      return context;
    }

    context.agent = _findAgentToRun(context.session, agent);
    if (!identical(context.agent, agent)) {
      final Content? responseMessage = context.userContent ?? newMessage;
      final String? frInvocationId = responseMessage == null
          ? null
          : _resolveInvocationIdFromFunctionResponses(
              session: context.session,
              newMessage: responseMessage,
              strict: false,
            );
      _restoreBranchFromHistory(
        context,
        context.agent,
        root: agent,
        invocationId: frInvocationId,
      );
    }
    return context;
  }

  Future<InvocationContext> _setupContextForResumedInvocation({
    required Session session,
    required String invocationId,
    required Content? newMessage,
    required RunConfig runConfig,
    Map<String, Object?>? stateDelta,
    AdkAbortSignal? abortSignal,
  }) async {
    if (!resumabilityConfigOrDefault) {
      throw StateError(
        'invocationId is provided but the app is not resumable.',
      );
    }

    if (session.events.isEmpty) {
      throw StateError('Session ${session.id} has no events to resume.');
    }

    final Content? originalUserContent = _findUserMessageForInvocation(
      session.events,
      invocationId,
    );
    final Content? contextUserContent = originalUserContent ?? newMessage;
    if (contextUserContent == null) {
      throw StateError(
        'No user message available for invocation: $invocationId',
      );
    }

    final InvocationContext context = _newInvocationContext(
      session,
      invocationId: invocationId,
      newMessage: contextUserContent,
      runConfig: runConfig,
      abortSignal: abortSignal,
    );

    await _notifyRunErrorOnException(context, () async {
      if (newMessage != null) {
        await _handleNewMessage(
          session: session,
          newMessage: newMessage,
          context: context,
          runConfig: runConfig,
          stateDelta: stateDelta,
        );
        if (originalUserContent != null) {
          context.userContent = originalUserContent.copyWith();
        }
      } else if (stateDelta != null && stateDelta.isNotEmpty) {
        final Event deltaEvent = await _appendStateDeltaEvent(
          context,
          stateDelta,
        );
        context.privateMetadata['_adk_appended_user_event'] = deltaEvent;
      }
    });
    if (context.isAborted) {
      return context;
    }

    context.populateInvocationAgentStates();
    if (!context.endOfAgents.containsKey(agent.name)) {
      context.agent = _findAgentToRun(context.session, agent);
      if (!identical(context.agent, agent)) {
        _restoreBranchFromHistory(
          context,
          context.agent,
          root: agent,
          invocationId: context.invocationId,
        );
      }
    }

    return context;
  }

  /// Whether this runner should support invocation resumption.
  bool get resumabilityConfigOrDefault {
    return resumabilityConfig?.isResumable ?? false;
  }

  String? _resolveInvocationId({
    required Session session,
    required Content? newMessage,
    required String? invocationId,
  }) {
    if (newMessage == null) {
      return invocationId;
    }
    final List<FunctionResponse> functionResponses =
        _functionResponsesFromContent(newMessage);
    if (functionResponses.isEmpty) {
      return invocationId;
    }
    if (functionResponses.first.id == null ||
        functionResponses.first.id!.isEmpty) {
      throw ArgumentError(
        'Function response id is required to resume an invocation.',
      );
    }
    final String? resolved = _resolveInvocationIdFromFunctionResponses(
      session: session,
      newMessage: newMessage,
      strict: true,
    );
    return resolved ?? invocationId;
  }

  String? _resolveInvocationIdFromFunctionResponses({
    required Session session,
    required Content newMessage,
    bool strict = true,
  }) {
    final List<String> frIds = _functionResponsesFromContent(newMessage)
        .map((FunctionResponse fr) => fr.id)
        .whereType<String>()
        .where((String id) => id.isNotEmpty)
        .toList();
    if (frIds.isEmpty) {
      return null;
    }

    final List<Event> activeEvents = applyRewinds(session.events);
    final Set<String> remainingIds = frIds.toSet();
    final Set<String> invocationIds = <String>{};
    for (int i = activeEvents.length - 1; i >= 0; i -= 1) {
      final Event event = activeEvents[i];
      for (final FunctionCall call in event.getFunctionCalls()) {
        final String? callId = call.id;
        if (callId != null && remainingIds.remove(callId)) {
          invocationIds.add(event.invocationId);
        }
      }
      if (remainingIds.isEmpty) {
        break;
      }
    }

    if (remainingIds.isNotEmpty) {
      if (strict) {
        final String missingId = frIds.firstWhere(remainingIds.contains);
        throw ArgumentError(
          'Function call event not found for function response id: $missingId',
        );
      }
      return null;
    }

    if (invocationIds.length > 1) {
      if (strict) {
        throw ArgumentError(
          'Function responses in a single message must belong to the same '
          'invocation, got: $invocationIds',
        );
      }
      return null;
    }

    return invocationIds.isEmpty ? null : invocationIds.first;
  }

  List<FunctionResponse> _functionResponsesFromContent(Content? content) {
    if (content == null) {
      return const <FunctionResponse>[];
    }
    final List<FunctionResponse> responses = <FunctionResponse>[];
    for (final Part part in content.parts) {
      final FunctionResponse? response = part.functionResponse;
      if (response != null) {
        responses.add(response);
      }
    }
    return responses;
  }

  Content? _findUserMessageForInvocation(
    List<Event> events,
    String invocationId,
  ) {
    for (final Event event in applyRewinds(events)) {
      if (event.invocationId == invocationId &&
          event.author == 'user' &&
          event.content != null &&
          event.content!.parts.isNotEmpty &&
          !event.content!.parts.any((Part p) => p.functionResponse != null)) {
        return event.content!.copyWith();
      }
    }
    return null;
  }

  InvocationContext _newInvocationContext(
    Session session, {
    String? invocationId,
    Content? newMessage,
    LiveRequestQueue? liveRequestQueue,
    RunConfig? runConfig,
    AdkAbortSignal? abortSignal,
  }) {
    return InvocationContext(
      artifactService: artifactService,
      sessionService: sessionService,
      memoryService: memoryService,
      credentialService: credentialService,
      contextCacheConfig: contextCacheConfig,
      invocationId: invocationId ?? _newInvocationContextId(),
      agent: agent,
      session: session,
      userContent: newMessage,
      liveRequestQueue: liveRequestQueue,
      runConfig: runConfig ?? RunConfig(),
      resumabilityConfig: resumabilityConfig,
      eventsCompactionConfig:
          eventsCompactionConfig ?? app?.eventsCompactionConfig,
      abortSignal: abortSignal,
      pluginManager: pluginManager,
    );
  }

  Future<void> _handleNewMessage({
    required Session session,
    required Content newMessage,
    required InvocationContext context,
    required RunConfig runConfig,
    Map<String, Object?>? stateDelta,
    bool continuesPausedTask = false,
  }) async {
    final bool isFunctionResponse = newMessage.parts.any(
      (Part p) => p.functionResponse != null,
    );
    if (!isFunctionResponse &&
        !continuesPausedTask &&
        _findUserMessageForInvocation(session.events, context.invocationId) !=
            null) {
      return;
    }

    // Failures in these setup hooks (on_user_message_callback and the
    final Content? modifiedMessage = await context.pluginManager
        .runOnUserMessageCallback(
          userMessage: newMessage,
          invocationContext: context,
        );

    final Content finalMessage = modifiedMessage ?? newMessage;
    context.userContent = finalMessage;

    final Event? appended = await _appendNewMessageToSession(
      session: session,
      newMessage: finalMessage,
      context: context,
      saveInputBlobsAsArtifacts: runConfig.saveInputBlobsAsArtifacts,
      stateDelta: stateDelta,
    );
    if (appended != null) {
      context.privateMetadata['_adk_appended_user_event'] = appended;
    }
  }

  Future<Event?> _appendNewMessageToSession({
    required Session session,
    required Content newMessage,
    required InvocationContext context,
    bool saveInputBlobsAsArtifacts = false,
    Map<String, Object?>? stateDelta,
  }) async {
    if (newMessage.parts.isEmpty) {
      throw ArgumentError('No parts in the newMessage.');
    }
    // Reject user-authored function calls: they would bypass the LLM and
    // directly execute arbitrary registered tools.
    if (newMessage.parts.any((Part part) => part.functionCall != null)) {
      throw ArgumentError('User message cannot contain function calls.');
    }

    if (saveInputBlobsAsArtifacts && artifactService != null) {
      for (int i = 0; i < newMessage.parts.length; i += 1) {
        final Part part = newMessage.parts[i];
        if (part.inlineData == null) {
          continue;
        }
        final String fileName = 'artifact_${context.invocationId}_$i';
        await artifactService!.saveArtifact(
          appName: appName,
          userId: session.userId,
          sessionId: session.id,
          filename: fileName,
          artifact: part,
        );
        newMessage.parts[i] = Part.text(
          'Uploaded file: $fileName. It is saved into artifacts',
        );
      }
    }

    final Event event = Event(
      invocationId: context.invocationId,
      author: 'user',
      isolationScope: context.isolationScope,
      content: newMessage,
      actions: stateDelta == null
          ? EventActions()
          : EventActions(stateDelta: stateDelta),
    );
    if (event.isolationScope == null) {
      final (String, String)? activeScope = _findActiveTaskScope(session);
      if (activeScope != null) {
        event.isolationScope = activeScope.$1;
      }
    }

    _applyRunConfigCustomMetadata(event, context.runConfig);

    context.stampEventBranchContext(event);

    await _appendEventWithPersistBarrier(
      context,
      event,
      allowWhenAborted: true,
    );
    return event;
  }

  Future<Event> _appendStateDeltaEvent(
    InvocationContext context,
    Map<String, Object?> stateDelta,
  ) async {
    final Event event = Event(
      invocationId: context.invocationId,
      author: 'user',
      isolationScope: context.isolationScope,
      actions: EventActions(stateDelta: stateDelta),
    );
    if (event.isolationScope == null) {
      final (String, String)? activeScope = _findActiveTaskScope(
        context.session,
      );
      if (activeScope != null) {
        event.isolationScope = activeScope.$1;
      }
    }

    _applyRunConfigCustomMetadata(event, context.runConfig);

    context.stampEventBranchContext(event);

    await _appendEventWithPersistBarrier(
      context,
      event,
      allowWhenAborted: true,
    );
    return event;
  }

  bool _isStaleWriteError(Object error) {
    return error is StaleSessionError ||
        (error is SessionPersistenceError && error.cause is StaleSessionError);
  }

  /// Flushes pending buffered writes for the session in [invocationContext]
  /// before abort sealing inspects session history.
  Future<void> flushSessionForAbortSeal(
    InvocationContext invocationContext,
  ) async {
    final Session session = invocationContext.session;
    if (session.id.trim().isEmpty || !sessionService.supportsSessionFlush) {
      return;
    }
    if (sessionService is BufferedSessionService &&
        sessionService.runtimeType == BufferedSessionService) {
      await (sessionService as BufferedSessionService).flushLiveSession(
        session,
      );
      return;
    }
    await sessionService.flushSession(
      appName: session.appName,
      userId: session.userId,
      sessionId: session.id,
    );
  }

  Future<List<Event>> _synthesizeAbortEventsIfNeeded(
    InvocationContext context, {
    Set<String> keepOpen = const <String>{},
    bool flushSession = true,
  }) async {
    if (context.abortEventSynthesized) {
      return <Event>[];
    }
    context.abortEventSynthesized = true;
    if (flushSession) {
      try {
        await flushSessionForAbortSeal(context);
      } on AdkAbortException {
        context.abortEventSynthesized = false;
        rethrow;
      }
    }
    final List<Event> keptEvents = context.drainKeptAbortEvents();
    final List<Event> abortEvents = buildAbortEvents(
      context.session.events,
      invocationId: context.invocationId,
      rootAgentName: agent.name,
      branch: context.branch,
      keepOpen: keepOpen,
      keptEvents: keptEvents,
    );
    final List<Event> persistedEvents = <Event>[];
    for (final Event abortEvent in abortEvents) {
      _applyRunConfigCustomMetadata(abortEvent, context.runConfig);
      final Event? modified = await context.pluginManager.runOnEventCallback(
        invocationContext: context,
        event: abortEvent,
      );
      final Event outputEvent = _buildOutputEvent(
        originalEvent: abortEvent,
        modifiedEvent: modified,
        runConfig: context.runConfig,
      );
      try {
        await sessionService.appendEvent(
          session: context.session,
          event: outputEvent,
        );
      } catch (error) {
        if (_isStaleWriteError(error)) {
          developer.log(
            'Skipping abort seal for invocation ${context.invocationId}; a '
            'newer turn updated the session before abort cleanup completed.',
            name: 'adk_dart.runner',
          );
          break;
        }
        rethrow;
      }
      persistedEvents.add(outputEvent);
    }
    return persistedEvents;
  }

  Future<List<Event>> _sealAbortedInvocation(
    InvocationContext invocationContext, {
    bool preserveGuardedCalls = false,
  }) async {
    if (invocationContext.abortEventSynthesized) {
      return <Event>[];
    }
    try {
      await flushSessionForAbortSeal(invocationContext);
      final Set<String> keepOpen = preserveGuardedCalls
          ? guardedCallIds(invocationContext)
          : const <String>{};
      return await _synthesizeAbortEventsIfNeeded(
        invocationContext,
        keepOpen: keepOpen,
        flushSession: false,
      );
    } catch (error, stackTrace) {
      if (_isStaleWriteError(error)) {
        developer.log(
          'Skipping abort seal for invocation ${invocationContext.invocationId}; a '
          'newer turn updated the session before abort cleanup completed.',
          name: 'adk_dart.runner',
        );
        return <Event>[];
      }
      developer.log(
        'Failed to seal aborted invocation ${invocationContext.invocationId}.',
        name: 'adk_dart.runner',
        level: 1000,
        error: error,
        stackTrace: stackTrace,
      );
      return <Event>[];
    }
  }

  Stream<Event> _execWithPlugin({
    required InvocationContext invocationContext,
    required Session session,
    required Stream<Event> Function(InvocationContext context) execute,
    required bool isLiveCall,
    void Function()? onNormalCompletion,
  }) async* {
    // Buffer produced events so the error handler wraps only production (the
    // before_run callback, early-exit, and the main execution loop), not the
    // consumer-side yield. Failures here notify on_run_error_callback once and
    // re-raise; the notification is best-effort and never masks the error.
    final Completer<void> produceDone = Completer<void>();
    bool produceFailed = false;
    bool streamCancelledExternally = false;
    bool explicitAbortBeforeCancel = invocationContext.isAborted;

    bool shouldPreserveGuardedCalls() {
      final bool explicitAbort =
          (invocationContext.abortSignal?.aborted ?? false) ||
          explicitAbortBeforeCancel ||
          (!streamCancelledExternally && invocationContext.isAborted);
      return !explicitAbort;
    }

    late final StreamController<Event> output;
    output = StreamController<Event>(
      onCancel: () async {
        if (!produceDone.isCompleted) {
          explicitAbortBeforeCancel = invocationContext.isAborted;
          streamCancelledExternally = true;
          invocationContext.markAborted();
          await produceDone.future;
        }
      },
    );

    Future<void> produce() async {
      try {
        final Content? earlyExit = await invocationContext.pluginManager
            .runBeforeRunCallback(invocationContext: invocationContext);

        if (earlyExit != null) {
          final Event rawEarlyExit = Event(
            invocationId: invocationContext.invocationId,
            author: 'model',
            branch: invocationContext.branch,
            isolationScope: invocationContext.isolationScope,
            content: earlyExit,
          );
          _applyRunConfigCustomMetadata(
            rawEarlyExit,
            invocationContext.runConfig,
          );
          final Event? modified = await invocationContext.pluginManager
              .runOnEventCallback(
                invocationContext: invocationContext,
                event: rawEarlyExit,
              );
          final Event outputEvent = _buildOutputEvent(
            originalEvent: rawEarlyExit,
            modifiedEvent: modified,
            runConfig: invocationContext.runConfig,
          );
          if (outputEvent.partial != true &&
              _shouldAppendEvent(outputEvent, isLiveCall)) {
            await _appendEventWithPersistBarrier(
              invocationContext,
              outputEvent,
              allowWhenAborted: true,
            );
          }
          output.add(outputEvent);
        } else {
          PersistBarrier.enable(invocationContext);
          final List<({Event event, String? barrierEventId})> bufferedEvents =
              <({Event event, String? barrierEventId})>[];
          bool isTranscribing = false;

          if (!invocationContext.isAborted) {
            await for (final Event event in execute(invocationContext)) {
              if (invocationContext.isAborted) {
                break;
              }
              event.isolationScope ??= invocationContext.isolationScope;
              _applyRunConfigCustomMetadata(event, invocationContext.runConfig);
              final Event? modified = await invocationContext.pluginManager
                  .runOnEventCallback(
                    invocationContext: invocationContext,
                    event: event,
                  );
              if (invocationContext.isAborted) {
                break;
              }
              final Event outputEvent = _buildOutputEvent(
                originalEvent: event,
                modifiedEvent: modified,
                runConfig: invocationContext.runConfig,
              );

              if (isLiveCall) {
                if (outputEvent.partial == true && _isTranscription(outputEvent)) {
                  isTranscribing = true;
                }

                if (isTranscribing && _isToolCallOrResponse(outputEvent)) {
                  bufferedEvents.add((
                    event: outputEvent,
                    barrierEventId: event.id,
                  ));
                  continue;
                }

                if (outputEvent.partial != true) {
                  if (_isTranscription(outputEvent) &&
                      (_hasNonEmptyTranscriptionText(
                            outputEvent.inputTranscription,
                          ) ||
                          _hasNonEmptyTranscriptionText(
                            outputEvent.outputTranscription,
                          ))) {
                    isTranscribing = false;
                    if (_shouldAppendEvent(outputEvent, isLiveCall)) {
                      await _appendEventWithPersistBarrier(
                        invocationContext,
                        outputEvent,
                        barrierEventId: event.id,
                      );
                      if (invocationContext.isAborted) {
                        break;
                      }
                    } else {
                      PersistBarrier.markPersisted(invocationContext, event.id);
                    }

                    for (final buffered in bufferedEvents) {
                      if (invocationContext.isAborted) {
                        break;
                      }
                      if (_shouldAppendEvent(buffered.event, isLiveCall)) {
                        await _appendEventWithPersistBarrier(
                          invocationContext,
                          buffered.event,
                          barrierEventId: buffered.barrierEventId,
                        );
                        if (invocationContext.isAborted) {
                          break;
                        }
                      } else {
                        PersistBarrier.markPersisted(
                          invocationContext,
                          buffered.barrierEventId,
                        );
                      }
                      output.add(buffered.event);
                    }
                    bufferedEvents.clear();
                  } else if (_shouldAppendEvent(outputEvent, isLiveCall)) {
                    await _appendEventWithPersistBarrier(
                      invocationContext,
                      outputEvent,
                      barrierEventId: event.id,
                    );
                    if (invocationContext.isAborted) {
                      break;
                    }
                  } else {
                    PersistBarrier.markPersisted(invocationContext, event.id);
                  }
                } else {
                  PersistBarrier.markPersisted(invocationContext, event.id);
                }
              } else if (outputEvent.partial != true &&
                  _shouldAppendEvent(outputEvent, isLiveCall)) {
                await _appendEventWithPersistBarrier(
                  invocationContext,
                  outputEvent,
                  barrierEventId: event.id,
                );
                if (invocationContext.isAborted) {
                  break;
                }
              } else {
                PersistBarrier.markPersisted(invocationContext, event.id);
              }

              if (invocationContext.isAborted) {
                break;
              }
              output.add(outputEvent);
            }
          }

          if (isLiveCall &&
              bufferedEvents.isNotEmpty &&
              !invocationContext.isAborted) {
            for (final buffered in bufferedEvents) {
              if (invocationContext.isAborted) {
                break;
              }
              if (_shouldAppendEvent(buffered.event, isLiveCall)) {
                await _appendEventWithPersistBarrier(
                  invocationContext,
                  buffered.event,
                  barrierEventId: buffered.barrierEventId,
                );
              }
              output.add(buffered.event);
            }
            bufferedEvents.clear();
          }

          if (!isLiveCall && invocationContext.isAborted) {
            final bool preserveGuardedCalls = shouldPreserveGuardedCalls();
            final List<Event> abortEvents = preserveGuardedCalls
                ? await _sealAbortedInvocation(
                    invocationContext,
                    preserveGuardedCalls: true,
                  )
                : await _synthesizeAbortEventsIfNeeded(
                    invocationContext,
                    keepOpen: const <String>{},
                    flushSession: true,
                  );
            for (final Event abortEvent in abortEvents) {
              output.add(abortEvent);
            }
          }
        }
      } catch (error) {
        // Notify plugins BEFORE abort sealing, matching Python lifecycle order.
        await _notifyRunError(
          invocationContext.pluginManager,
          invocationContext,
          error,
        );
        if (!isLiveCall && invocationContext.isAborted) {
          await _sealAbortedInvocation(
            invocationContext,
            preserveGuardedCalls: shouldPreserveGuardedCalls(),
          );
        }
        rethrow;
      }
    }

    // Drive production and forward events as they arrive. Errors from the
    // producer surface through the stream after on_run_error notification.
    unawaited(
      produce().then(
        (_) {
          if (!produceDone.isCompleted) {
            produceDone.complete();
          }
          return output.close();
        },
        onError: (Object error, StackTrace stackTrace) {
          produceFailed = true;
          if (!produceDone.isCompleted) {
            produceDone.complete();
          }
          output.addError(error, stackTrace);
          return output.close();
        },
      ),
    );

    bool streamCompletedNormally = false;
    bool shouldRunAfterRun = false;
    try {
      yield* output.stream;
      streamCompletedNormally = !streamCancelledExternally && !produceFailed;
    } finally {
      final bool wasAborted =
          invocationContext.isAborted || streamCancelledExternally;
      final bool preserveBeforeDrain = shouldPreserveGuardedCalls();
      if (!produceDone.isCompleted &&
          (!streamCompletedNormally || wasAborted)) {
        invocationContext.markAborted();
        await produceDone.future;
      }
      final bool finalPreserveGuardedCalls =
          (streamCancelledExternally && !explicitAbortBeforeCancel)
          ? preserveBeforeDrain
          : shouldPreserveGuardedCalls();
      if (!isLiveCall && wasAborted) {
        await _sealAbortedInvocation(
          invocationContext,
          preserveGuardedCalls: finalPreserveGuardedCalls,
        );
      }
      shouldRunAfterRun =
          !produceFailed && (streamCompletedNormally || wasAborted);
      if (!streamCompletedNormally && shouldRunAfterRun) {
        try {
          await invocationContext.pluginManager.runAfterRunCallback(
            invocationContext: invocationContext,
          );
        } catch (error) {
          await _notifyRunError(
            invocationContext.pluginManager,
            invocationContext,
            error,
          );
          if (!streamCancelledExternally) {
            rethrow;
          }
        }
      }
    }

    if (streamCompletedNormally && shouldRunAfterRun) {
      // Step: run the after_run callbacks. A failure here
      // (e.g. an after_run plugin raising, surfaced by PluginManager as a
      // PluginManagerException) is still an unhandled runner error, so notify
      // on_run_error_callback once and re-raise. on_run_error is
      // notification-only, so there is no recursive notification.
      try {
        await invocationContext.pluginManager.runAfterRunCallback(
          invocationContext: invocationContext,
        );
      } catch (error) {
        await _notifyRunError(
          invocationContext.pluginManager,
          invocationContext,
          error,
        );
        rethrow;
      }
      onNormalCompletion?.call();
    }
  }

  Future<void> _appendEventWithPersistBarrier(
    InvocationContext context,
    Event event, {
    String? barrierEventId,
    bool allowWhenAborted = false,
  }) async {
    if (!allowWhenAborted && context.isAborted) {
      return;
    }
    try {
      await sessionService.appendEvent(session: context.session, event: event);
      PersistBarrier.markPersisted(context, event.id);
      if (barrierEventId != event.id) {
        PersistBarrier.markPersisted(context, barrierEventId);
      }
    } catch (error, stackTrace) {
      PersistBarrier.markFailed(context, event.id, error, stackTrace);
      if (barrierEventId != event.id) {
        PersistBarrier.markFailed(context, barrierEventId, error, stackTrace);
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Event _buildOutputEvent({
    required Event originalEvent,
    required Event? modifiedEvent,
    required RunConfig? runConfig,
  }) {
    if (modifiedEvent == null) {
      return originalEvent;
    }

    final Map<String, Object?> internal =
        internalMetadata(originalEvent.customMetadata);
    final Map<String, dynamic>? baseMetadata =
        modifiedEvent.customMetadata == null
            ? (originalEvent.customMetadata == null
                  ? null
                  : Map<String, dynamic>.from(originalEvent.customMetadata!))
            : Map<String, dynamic>.from(modifiedEvent.customMetadata!);
    final Map<String, dynamic>? effectiveMetadata = internal.isEmpty
        ? baseMetadata
        : <String, dynamic>{
            ...(baseMetadata ?? <String, dynamic>{}),
            ...internal,
          };

    final bool useModifiedNodeInfo = !modifiedEvent.nodeInfo.isEmpty;
    final Event outputEvent = originalEvent.copyWith(
      author: modifiedEvent.author.isEmpty
          ? originalEvent.author
          : modifiedEvent.author,
      actions: _isEmptyEventActions(modifiedEvent.actions)
          ? originalEvent.actions.copyWith()
          : modifiedEvent.actions.copyWith(),
      nodeInfo: useModifiedNodeInfo
          ? modifiedEvent.nodeInfo.copyWith()
          : originalEvent.nodeInfo.copyWith(),
      longRunningToolIds: modifiedEvent.longRunningToolIds == null
          ? (originalEvent.longRunningToolIds == null
                ? null
                : Set<String>.from(originalEvent.longRunningToolIds!))
          : Set<String>.from(modifiedEvent.longRunningToolIds!),
      branch: modifiedEvent.branch ?? originalEvent.branch,
      isolationScope:
          modifiedEvent.isolationScope ?? originalEvent.isolationScope,
      modelVersion: modifiedEvent.modelVersion ?? originalEvent.modelVersion,
      content: modifiedEvent.content?.copyWith() ?? originalEvent.content,
      partial: modifiedEvent.partial ?? originalEvent.partial,
      turnComplete: modifiedEvent.turnComplete ?? originalEvent.turnComplete,
      finishReason: modifiedEvent.finishReason ?? originalEvent.finishReason,
      errorCode: modifiedEvent.errorCode ?? originalEvent.errorCode,
      errorMessage: modifiedEvent.errorMessage ?? originalEvent.errorMessage,
      interrupted: modifiedEvent.interrupted ?? originalEvent.interrupted,
      customMetadata: effectiveMetadata,
      usageMetadata: modifiedEvent.usageMetadata ?? originalEvent.usageMetadata,
      cacheCreationTokenCount:
          modifiedEvent.cacheCreationTokenCount ??
          originalEvent.cacheCreationTokenCount,
      inputTranscription:
          modifiedEvent.inputTranscription ?? originalEvent.inputTranscription,
      outputTranscription:
          modifiedEvent.outputTranscription ??
          originalEvent.outputTranscription,
      avgLogprobs: modifiedEvent.avgLogprobs ?? originalEvent.avgLogprobs,
      logprobsResult:
          modifiedEvent.logprobsResult ?? originalEvent.logprobsResult,
      cacheMetadata: modifiedEvent.cacheMetadata ?? originalEvent.cacheMetadata,
      citationMetadata:
          modifiedEvent.citationMetadata ?? originalEvent.citationMetadata,
      groundingMetadata:
          modifiedEvent.groundingMetadata ?? originalEvent.groundingMetadata,
      urlContextMetadata:
          modifiedEvent.urlContextMetadata ?? originalEvent.urlContextMetadata,
      interactionId: modifiedEvent.interactionId ?? originalEvent.interactionId,
      environmentId: modifiedEvent.environmentId ?? originalEvent.environmentId,
      liveSessionId: modifiedEvent.liveSessionId ?? originalEvent.liveSessionId,
      liveSessionResumptionUpdate:
          modifiedEvent.liveSessionResumptionUpdate ??
          originalEvent.liveSessionResumptionUpdate,
      goAway: modifiedEvent.goAway ?? originalEvent.goAway,
      voiceActivity: modifiedEvent.voiceActivity ?? originalEvent.voiceActivity,
    );
    if (modifiedEvent.hasOutput) {
      outputEvent.output = modifiedEvent.output;
    }
    _applyRunConfigCustomMetadata(outputEvent, runConfig);
    return outputEvent;
  }

  BaseAgent _resolveTaskDelegator(BaseAgent candidate, BaseAgent rootAgent) {
    BaseAgent delegator = candidate;
    BaseAgent? current = candidate;
    while (current != null &&
        !identical(current, rootAgent) &&
        current.parentAgent != null) {
      final String? mode = switch (current) {
        LlmAgent(:final String? mode) => mode,
        ManagedAgent(:final String? mode) => mode,
        RemoteA2aAgent(:final String? mode) => mode,
        _ => null,
      };
      if (mode == 'task' || mode == 'single_turn') {
        delegator = current.parentAgent!;
      }
      current = current.parentAgent;
    }
    return delegator;
  }

  BaseAgent? _resolveResumedAgent(
    BaseAgent rootAgent,
    Event callEvent,
    List<Event> events,
  ) {
    final Map<String, OpenInterrupt> openInterrupts = indexOpenInterrupts(
      events.sublist(0, events.length - 1),
    );
    final List<FunctionResponse> frs = events.last.getFunctionResponses();
    if (frs.isNotEmpty && frs.first.id != null) {
      final OpenInterrupt? interrupt = openInterrupts[frs.first.id!];
      if (interrupt != null) {
        for (final String candidateAuthor in interrupt.allAuthors) {
          final BaseAgent? resumed = rootAgent.findAgent(candidateAuthor);
          if (resumed != null) {
            return resumed;
          }
        }
      }
    }
    if (callEvent.author.isNotEmpty) {
      final BaseAgent? resumed = rootAgent.findAgent(callEvent.author);
      if (resumed != null) {
        return resumed;
      }
    }
    if (callEvent.branch == null || callEvent.branch!.isEmpty) {
      return null;
    }
    final Set<String> runIds = <String>{
      for (final String rid in BranchPath.fromString(callEvent.branch).runIds)
        if (int.tryParse(rid) == null) rid,
    };
    if (runIds.isEmpty) {
      return null;
    }
    for (int i = events.length - 1; i >= 0; i -= 1) {
      final Event ev = events[i];
      if (ev.author.isEmpty) {
        continue;
      }
      if (ev.getFunctionCalls().any(
        (FunctionCall fc) => fc.id != null && runIds.contains(fc.id),
      )) {
        final BaseAgent? resumed = rootAgent.findAgent(ev.author);
        if (resumed != null) {
          return resumed;
        }
      }
    }
    return null;
  }

  String? _findStaticNodePath(
    BaseAgent root,
    BaseAgent target, [
    String prefix = '',
  ]) {
    final String currentPath = prefix.isEmpty
        ? root.name
        : '$prefix/${root.name}';
    if (identical(root, target)) {
      return currentPath;
    }
    for (final BaseAgent sub in root.subAgents) {
      final String? found = _findStaticNodePath(sub, target, currentPath);
      if (found != null) {
        return found;
      }
    }
    return null;
  }

  void _restoreBranchFromHistory(
    InvocationContext invocationContext,
    BaseAgent node, {
    required BaseAgent root,
    String? invocationId,
  }) {
    final List<Event> liveEvents = applyRewinds(
      invocationContext.session.events,
    );
    final String? expectedStaticPath = _findStaticNodePath(root, node);
    final Set<String> toolCallIds = <String>{
      for (final Event ev in liveEvents)
        for (final FunctionCall fc in ev.getFunctionCalls())
          if (fc.id != null && fc.id!.isNotEmpty) fc.id!,
    };
    for (int i = liveEvents.length - 1; i >= 0; i -= 1) {
      final Event event = liveEvents[i];
      if (invocationId != null && event.invocationId != invocationId) {
        continue;
      }
      if (event.branch == null || event.branch!.isEmpty) {
        continue;
      }
      if (BranchPath.isToolBranch(event.branch!, node.name, toolCallIds)) {
        continue;
      }
      bool matched = false;
      if (expectedStaticPath != null &&
          expectedStaticPath.isNotEmpty &&
          event.nodeInfo.path.isNotEmpty) {
        final String eventStaticPath = NodePathBuilder.fromString(
          event.nodeInfo.path,
        ).staticPath;
        if (eventStaticPath == expectedStaticPath) {
          matched = true;
        }
      } else if (event.author == node.name || event.nodeInfo.name == node.name) {
        matched = true;
      }
      if (matched) {
        invocationContext.branch = event.branch;
        break;
      }
    }
  }

  BaseAgent _findAgentToRun(Session session, BaseAgent rootAgent) {
    if (rootAgent is Workflow) {
      return rootAgent;
    }

    final List<Event> filteredEvents = applyRewinds(session.events);
    Event? lastNonUserEvent;
    for (final Event ev in filteredEvents.reversed) {
      if (ev.author != 'user') {
        lastNonUserEvent = ev;
        break;
      }
    }

    final Event? matchingFunctionCall =
        filteredEvents.isNotEmpty &&
            !isAbortEvent(filteredEvents.last) &&
            !(lastNonUserEvent != null && isAbortEvent(lastNonUserEvent))
        ? flow_functions.findMatchingFunctionCall(filteredEvents)
        : null;
    if (matchingFunctionCall != null &&
        matchingFunctionCall.author.isNotEmpty) {
      final Event answerEvent = filteredEvents.last;
      final ResumeRoute route = decideResumeAction(
        matchingFunctionCall,
        answerEvent,
        isResumable: resumabilityConfigOrDefault,
      );
      if (route == ResumeRoute.routeToAuthor ||
          route == ResumeRoute.replayCalls) {
        final BaseAgent? resumed = _resolveResumedAgent(
          rootAgent,
          matchingFunctionCall,
          filteredEvents,
        );
        if (resumed != null) {
          return _resolveTaskDelegator(resumed, rootAgent);
        }
      }
    }

    for (final Event event in filteredEvents.reversed) {
      if (event.author == 'user' || isAbortEvent(event)) {
        continue;
      }
      if (event.actions.agentState != null ||
          event.actions.endOfAgent == true) {
        continue;
      }
      if (event.errorCode != null &&
          event.errorCode!.isNotEmpty &&
          (event.content == null || event.content!.parts.isEmpty)) {
        continue;
      }

      final String? targetName = event.actions.transferToAgent;
      if (targetName != null && targetName.isNotEmpty) {
        final BaseAgent? source = rootAgent.findAgent(event.author);
        if (source is LlmAgent) {
          for (final BaseAgent target in getTransferTargets(source)) {
            if (target.name == targetName &&
                _isTransferableAcrossAgentTree(target)) {
              return _resolveTaskDelegator(target, rootAgent);
            }
          }
        }
      }

      if (event.author == rootAgent.name) {
        return rootAgent;
      }

      final BaseAgent? candidate = rootAgent.findSubAgent(event.author);
      if (candidate == null) {
        continue;
      }

      if (_isTransferableAcrossAgentTree(candidate)) {
        return _resolveTaskDelegator(candidate, rootAgent);
      }
    }

    return rootAgent;
  }

  bool _isTransferableAcrossAgentTree(BaseAgent agentToRun) {
    BaseAgent? current = agentToRun;
    while (current != null) {
      if (current is! LlmAgent) {
        return false;
      }
      if (current.disallowTransferToParent) {
        return false;
      }
      current = current.parentAgent;
    }
    return true;
  }

  bool _shouldAppendEvent(Event event, bool isLiveCall) {
    if (!isLiveCall) {
      return true;
    }
    if (_isLiveModelMediaEventWithInlineData(event)) {
      return false;
    }
    return true;
  }

  bool _isLiveModelMediaEventWithInlineData(Event event) {
    final Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return false;
    }
    for (final Part part in content.parts) {
      final InlineData? inlineData = part.inlineData;
      if (inlineData != null && _isMediaMimeType(inlineData.mimeType)) {
        return true;
      }
    }
    return false;
  }

  bool _isMediaMimeType(String mimeType) {
    final String lower = mimeType.toLowerCase();
    return lower.startsWith('audio/') ||
        lower.startsWith('video/') ||
        lower.startsWith('image/');
  }

  void _applyRunConfigCustomMetadata(Event event, RunConfig? runConfig) {
    if (runConfig?.customMetadata == null ||
        runConfig!.customMetadata!.isEmpty) {
      return;
    }

    final Map<String, dynamic>? sanitized =
        withoutInternalMetadata(runConfig.customMetadata);
    if (sanitized == null || sanitized.isEmpty) {
      return;
    }

    event.customMetadata = <String, dynamic>{
      ...sanitized,
      ...(event.customMetadata ?? <String, dynamic>{}),
    };
  }

  Set<BaseToolset> _collectToolsets(
    BaseAgent agent, [
    Set<Object>? visited,
  ]) {
    final Set<Object> seen = visited ?? Set<Object>.identity();
    if (!seen.add(agent)) {
      return <BaseToolset>{};
    }
    final Set<BaseToolset> toolsets = <BaseToolset>{};

    if (agent is LlmAgent) {
      for (final Object tool in agent.tools) {
        if (tool is BaseToolset) {
          toolsets.add(tool);
        } else if (tool is NodeTool) {
          toolsets.addAll(_collectNodeToolsets(tool.node, seen));
        } else if (tool is BaseAgent) {
          toolsets.addAll(_collectToolsets(tool, seen));
        } else if (tool is BaseNode) {
          toolsets.addAll(_collectNodeToolsets(tool, seen));
        }
      }
    }

    if (agent is Workflow) {
      for (final BaseNode node in agent.nodes) {
        toolsets.addAll(_collectNodeToolsets(node, seen));
      }
    }

    for (final BaseAgent subAgent in agent.subAgents) {
      toolsets.addAll(_collectToolsets(subAgent, seen));
    }

    return toolsets;
  }

  Set<BaseToolset> _collectNodeToolsets(BaseNode node, Set<Object> seen) {
    if (!seen.add(node)) {
      return <BaseToolset>{};
    }
    final Set<BaseToolset> toolsets = <BaseToolset>{};
    if (node is AgentNode) {
      toolsets.addAll(_collectToolsets(node.agent, seen));
    } else if (node is ToolNode) {
      final Object tool = node.tool;
      if (tool is BaseToolset) {
        toolsets.add(tool);
      } else if (tool is NodeTool) {
        toolsets.addAll(_collectNodeToolsets(tool.node, seen));
      }
    } else if (node is ParallelWorker) {
      toolsets.addAll(_collectNodeToolsets(node.wrappedNode, seen));
    }
    return toolsets;
  }

  Future<void> _cleanupToolsets(
    Set<BaseToolset> toolsets, {
    bool ignoreErrors = true,
  }) async {
    Object? firstError;
    StackTrace? firstStackTrace;
    for (final BaseToolset toolset in toolsets) {
      try {
        await toolset.close().timeout(const Duration(seconds: 10));
      } on TimeoutException {
        developer.log(
          'Toolset ${toolset.runtimeType} cleanup timed out',
          name: 'adk_dart.runner',
        );
      } catch (error, stackTrace) {
        developer.log(
          'Error closing toolset ${toolset.runtimeType}: $error',
          name: 'adk_dart.runner',
          error: error,
          stackTrace: stackTrace,
        );
        if (!ignoreErrors && firstError == null) {
          firstError = error;
          firstStackTrace = stackTrace;
        }
      }
    }
    if (!ignoreErrors && firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }

  /// Closes toolsets, plugin manager resources, and flushes the session service.
  Future<void> close() async {
    await _cleanupToolsets(_collectToolsets(agent), ignoreErrors: true);

    Object? firstError;
    StackTrace? firstStackTrace;
    try {
      await pluginManager.close();
    } catch (error, stackTrace) {
      firstError = error;
      firstStackTrace = stackTrace;
    } finally {
      try {
        await sessionService.flush();
      } catch (error, stackTrace) {
        if (firstError == null) {
          firstError = error;
          firstStackTrace = stackTrace;
        }
      }
    }

    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStackTrace!);
    }
  }
}

/// Runner wired with in-memory session and artifact services.
///
/// ```dart
/// final runner = InMemoryRunner(agent: myAgent);
/// final session = await runner.sessionService.createSession(
///   appName: runner.appName,
///   userId: 'user_1',
/// );
///
/// await for (final event in runner.runAsync(
///   userId: 'user_1',
///   sessionId: session.id,
///   newMessage: Content.userText('Hello!'),
/// )) {
///   // Process streamed events.
/// }
/// ```
class InMemoryRunner extends Runner {
  /// Creates an in-memory runner.
  InMemoryRunner({
    super.agent,
    String? appName,
    super.plugins,
    super.app,
    super.pluginCloseTimeout,
    super.autoCreateSession = false,
    super.eventsCompactionConfig,
    super.skipPostInvocationCompaction = false,
  }) : super(
         appName: app == null ? (appName ?? 'InMemoryRunner') : appName,
         artifactService: InMemoryArtifactService(),
         sessionService: InMemorySessionService(),
         memoryService: InMemoryMemoryService(),
       );
}

class _RunnerParams {
  _RunnerParams({
    required this.appName,
    required this.agent,
    this.contextCacheConfig,
    this.resumabilityConfig,
  });

  final String appName;
  final BaseAgent agent;
  final Object? contextCacheConfig;
  final ResumabilityConfig? resumabilityConfig;
}

String _newInvocationContextId() {
  return 'invocation_${DateTime.now().microsecondsSinceEpoch}';
}

/// Returns the IDs of function calls that an open interrupt still waits on.
///
/// Includes each open interrupt's own call ID, the original call ID that a
/// confirmation (`adk_request_confirmation`) or credential
/// (`adk_request_credential`) request was raised for, and the ancestor call IDs
/// on the branch where the interrupt was raised.
Set<String> guardedCallIds(InvocationContext invocationContext) {
  final List<Event> events = <Event>[
    for (final Event event in invocationContext.session.events)
      if (event.invocationId == invocationContext.invocationId) event,
  ];
  final Map<String, OpenInterrupt> openIds = indexOpenInterrupts(events);
  if (openIds.isEmpty) {
    return const <String>{};
  }
  final Set<String> guarded = Set<String>.from(openIds.keys);
  for (final Event event in events) {
    for (final FunctionCall fc in event.getFunctionCalls()) {
      final String? callId = fc.id;
      if (callId == null || !openIds.containsKey(callId)) {
        continue;
      }
      if (event.branch != null && event.branch!.isNotEmpty) {
        guarded.addAll(BranchPath.fromString(event.branch).orderedRunIds);
      }
      if (fc.name == requestConfirmationFunctionCallName) {
        final Object? original = fc.args['originalFunctionCall'];
        if (original is Map) {
          final Object? origId = original['id'];
          if (origId is String && origId.isNotEmpty) {
            guarded.add(origId);
          }
        }
      } else if (fc.name == requestEucFunctionCallName) {
        final Object? origId = fc.args['functionCallId'];
        if (origId is String && origId.isNotEmpty) {
          guarded.add(origId);
        }
      }
    }
  }
  return Set<String>.unmodifiable(guarded);
}
