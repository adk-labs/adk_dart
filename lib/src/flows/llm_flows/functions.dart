/// LLM flow pipeline components and processors.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;

import '../../agents/abort_signal.dart';
import '../../agents/active_streaming_tool.dart';
import '../../agents/base_agent.dart';
import '../../agents/callback_context.dart';
import '../../agents/context.dart';
import '../../agents/invocation_context.dart';
import '../../agents/live_request_queue.dart';
import '../../agents/llm/task/finish_task_tool.dart';
import '../../agents/run_config.dart';
import '../../auth/auth_tool.dart';
import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../plugins/base_plugin.dart';
import '../../sessions/state.dart';
import '../../telemetry/tracing.dart';
import '../../tools/agent_tool.dart';
import '../../tools/base_tool.dart';
import '../../tools/computer_use/computer_use_tool.dart';
import '../../tools/function_tool.dart';
import '../../tools/node_tool.dart';
import '../../tools/tool_confirmation.dart';
import '../../tools/tool_context.dart';
import '../../types/content.dart';
import '../../types/id.dart';
import '../../agents/llm_agent.dart';
import '../../utils/function_call_names.dart';

export '../../utils/function_call_names.dart';

final Expando<Event> _keptFunctionResponseEvents = Expando<Event>(
  '_adk_kept_function_response_event',
);

final Expando<Map<String, (int, Object?)>> _toolStateWrites =
    Expando<Map<String, (int, Object?)>>('_adk_tool_state_writes');

const Object _noStateWrite = Object();

/// Returns whether [event] still carries internal parallel tool state writes.
bool hasTrackedToolStateWrites(Event event) => _toolStateWrites[event] != null;

/// Pops and returns any kept function response event attached to [error].
Event? popKeptFunctionResponseEvent(Object error) {
  try {
    final Event? keptEvent = _keptFunctionResponseEvents[error];
    if (keptEvent != null) {
      _keptFunctionResponseEvents[error] = null;
    }
    return keptEvent;
  } catch (_) {
    return null;
  }
}

/// Generates a new ADK client function-call identifier.
String generateClientFunctionCallId() {
  return newAdkId(prefix: afFunctionCallIdPrefix);
}

/// Populates missing or duplicate function-call IDs on [modelResponseEvent].
void populateClientFunctionCallId(Event modelResponseEvent) {
  final List<FunctionCall> calls = modelResponseEvent.getFunctionCalls();
  if (calls.isEmpty) {
    return;
  }
  final Set<String> seenIds = <String>{};
  for (final FunctionCall call in calls) {
    if (call.id == null || call.id!.isEmpty || seenIds.contains(call.id)) {
      call.id = generateClientFunctionCallId();
    }
    seenIds.add(call.id!);
  }
}

/// Removes ADK-generated client IDs from [content] for backend calls.
void removeClientFunctionCallId(Content? content) {
  if (content == null) {
    return;
  }

  for (final Part part in content.parts) {
    if (part.functionCall?.id?.startsWith(afFunctionCallIdPrefix) == true) {
      part.functionCall!.id = null;
    }
    if (part.functionResponse?.id?.startsWith(afFunctionCallIdPrefix) == true) {
      part.functionResponse!.id = null;
    }
  }
}

/// Returns IDs of long-running tool calls in [functionCalls].
Set<String> getLongRunningFunctionCalls(
  List<FunctionCall> functionCalls,
  Map<String, BaseTool> toolsDict,
) {
  final Set<String> ids = <String>{};
  for (final FunctionCall call in functionCalls) {
    final BaseTool? tool = toolsDict[call.name];
    if (tool != null && tool.isLongRunning && call.id != null) {
      ids.add(call.id!);
    }
  }
  return ids;
}

/// Builds an auth request event from [functionResponseEvent], when needed.
Event? generateAuthEvent(
  InvocationContext invocationContext,
  Event functionResponseEvent,
) {
  if (functionResponseEvent.actions.requestedAuthConfigs.isEmpty) {
    return null;
  }

  final Map<String, AuthConfig> authRequests = <String, AuthConfig>{};
  functionResponseEvent.actions.requestedAuthConfigs.forEach((
    String functionCallId,
    Object authConfig,
  ) {
    if (authConfig is AuthConfig) {
      authRequests[functionCallId] = authConfig;
    }
  });
  if (authRequests.isEmpty) {
    return null;
  }

  return buildAuthRequestEvent(
    invocationContext,
    authRequests,
    role: functionResponseEvent.content?.role,
  );
}

/// Builds an auth request event for [authRequests].
Event buildAuthRequestEvent(
  InvocationContext invocationContext,
  Map<String, AuthConfig> authRequests, {
  String? author,
  String? role,
}) {
  final List<Part> parts = <Part>[];
  final Set<String> longRunningIds = <String>{};

  final Map<String, AuthConfig> deduplicatedRequests = <String, AuthConfig>{};
  final Set<String> seenKeys = <String>{};
  authRequests.forEach((String functionCallId, AuthConfig authConfig) {
    final String key = authConfig.credentialKey;
    if (key.isEmpty) {
      deduplicatedRequests[functionCallId] = authConfig;
    } else if (seenKeys.add(key)) {
      deduplicatedRequests[functionCallId] = authConfig;
    }
  });

  deduplicatedRequests.forEach((String functionCallId, AuthConfig authConfig) {
    final String id = generateClientFunctionCallId();
    longRunningIds.add(id);
    parts.add(
      Part.fromFunctionCall(
        name: requestEucFunctionCallName,
        id: id,
        args: AuthToolArguments(
          functionCallId: functionCallId,
          authConfig: authConfig,
        ).toJson(),
      ),
    );
  });

  return Event(
    invocationId: invocationContext.invocationId,
    author: author ?? invocationContext.agent.name,
    branch: invocationContext.branch,
    content: Content(role: role, parts: parts),
    longRunningToolIds: longRunningIds,
  );
}

/// Builds a tool-confirmation request event, when requested.
Event? generateRequestConfirmationEvent(
  InvocationContext invocationContext,
  Event functionCallEvent,
  Event functionResponseEvent,
) {
  if (functionResponseEvent.actions.requestedToolConfirmations.isEmpty) {
    return null;
  }

  final List<Part> parts = <Part>[];
  final Set<String> longRunningIds = <String>{};
  final List<FunctionCall> calls = functionCallEvent.getFunctionCalls();

  functionResponseEvent.actions.requestedToolConfirmations.forEach((
    String functionCallId,
    Object confirmation,
  ) {
    final FunctionCall? original = calls
        .where((FunctionCall call) => call.id == functionCallId)
        .cast<FunctionCall?>()
        .firstWhere((FunctionCall? call) => call != null, orElse: () => null);
    if (original == null) {
      return;
    }

    final String id = generateClientFunctionCallId();
    longRunningIds.add(id);
    parts.add(
      Part.fromFunctionCall(
        name: requestConfirmationFunctionCallName,
        id: id,
        args: <String, dynamic>{
          'originalFunctionCall': <String, dynamic>{
            'name': original.name,
            if (original.id != null) 'id': original.id,
            'args': Map<String, dynamic>.from(original.args),
          },
          'toolConfirmation': confirmation is ToolConfirmation
              ? confirmation.toJson()
              : confirmation,
        },
      ),
    );
  });

  return Event(
    invocationId: invocationContext.invocationId,
    author: invocationContext.agent.name,
    branch: invocationContext.branch,
    content: Content(role: 'model', parts: parts),
    longRunningToolIds: longRunningIds,
  );
}

/// Handles function calls attached to [functionCallEvent] in live mode.
///
/// Deprecated: `runLive` no longer uses [handleFunctionCallsLive]. Live
/// function calls are launched in background tasks via
/// [launchFunctionCallsLive] instead.
@Deprecated(
  'handleFunctionCallsLive is deprecated: runLive no longer uses it, '
  'there is no replacement outside runLive, and it will be removed in a '
  'future version.',
)
Future<Event?> handleFunctionCallsLive(
  InvocationContext invocationContext,
  Event functionCallEvent,
  Map<String, BaseTool> toolsDict, {
  Set<String>? filters,
  Map<String, ToolConfirmation>? toolConfirmationDict,
}) {
  return handleFunctionCallsAsync(
    invocationContext,
    functionCallEvent,
    toolsDict,
    filters: filters,
    toolConfirmationDict: toolConfirmationDict,
  );
}

/// Handles function calls attached to [functionCallEvent].
Future<Event?> handleFunctionCallsAsync(
  InvocationContext invocationContext,
  Event functionCallEvent,
  Map<String, BaseTool> toolsDict, {
  Set<String>? filters,
  Map<String, ToolConfirmation>? toolConfirmationDict,
}) async {
  if (functionCallEvent.partial == true) {
    return null;
  }
  final List<FunctionCall> calls = functionCallEvent.getFunctionCalls();
  return handleFunctionCallListAsync(
    invocationContext,
    calls,
    toolsDict,
    filters: filters,
    toolConfirmationDict: toolConfirmationDict,
  );
}

class _ParallelToolCallState {
  _ParallelToolCallState(this.call);

  final FunctionCall call;
  BaseTool? startedTool;
  Map<String, dynamic>? startedArgs;
  ToolContext? startedContext;
  bool finished = false;
  bool failed = false;
  bool cancelled = false;
  bool notifiedCancelled = false;
  Event? completedEvent;

  void markStarted(
    BaseTool tool,
    Map<String, dynamic> args,
    ToolContext context,
  ) {
    startedTool = tool;
    startedArgs = args;
    startedContext = context;
  }
}

/// Handles a list of [functionCalls] and returns a merged response event.
Future<Event?> handleFunctionCallListAsync(
  InvocationContext invocationContext,
  List<FunctionCall> functionCalls,
  Map<String, BaseTool> toolsDict, {
  Set<String>? filters,
  Map<String, ToolConfirmation>? toolConfirmationDict,
}) async {
  if (invocationContext.isAborted) {
    return null;
  }

  final List<FunctionCall> filtered = functionCalls
      .where(
        (FunctionCall call) =>
            filters == null || (call.id != null && filters.contains(call.id)),
      )
      .toList();

  if (filtered.isEmpty) {
    return null;
  }

  final LlmAgent agent = invocationContext.agent as LlmAgent;
  final bool hasTaskDelegation = filtered.any(
    (FunctionCall call) => toolsDict[call.name] is TaskAgentTool,
  );

  final List<Event?> results = <Event?>[];
  if (invocationContext.runConfig?.toolExecutionMode ==
      ToolExecutionMode.sequential) {
    for (final FunctionCall call in filtered) {
      if (invocationContext.isAborted) {
        break;
      }
      try {
        results.add(
          await _executeSingleFunctionCallAsync(
            invocationContext,
            call,
            toolsDict,
            agent,
            toolConfirmation: call.id == null
                ? null
                : toolConfirmationDict?[call.id!],
            ignoreFinishTaskForDelegation: hasTaskDelegation,
          ),
        );
      } catch (error) {
        if (invocationContext.isAborting &&
            invocationContext.liveRequestQueue == null) {
          final List<Event> plainDone = results
              .whereType<Event>()
              .where(_isPlainResult)
              .toList(growable: false);
          if (plainDone.isNotEmpty) {
            invocationContext.recordKeptAbortEvent(
              mergeParallelFunctionResponseEvents(
                plainDone,
                invocationContext.session.state,
              ),
            );
          }
        }
        if (error is AdkAbortException && invocationContext.isAborted) {
          return null;
        }
        rethrow;
      }
    }
  } else {
    final StateWriteSequence stateWriteSequence = StateWriteSequence();
    final List<_ParallelToolCallState> states = filtered
        .map(_ParallelToolCallState.new)
        .toList(growable: false);
    final int? maxWorkers =
        invocationContext.runConfig?.toolThreadPoolConfig?.maxWorkers;
    try {
      if (maxWorkers != null && maxWorkers > 0 && states.length > maxWorkers) {
        final List<Event?> ordered = List<Event?>.filled(states.length, null);
        int nextIndex = 0;
        final List<Future<void>> workers = List<Future<void>>.generate(
          maxWorkers,
          (_) async {
            while (nextIndex < states.length) {
              final int idx = nextIndex++;
              final _ParallelToolCallState state = states[idx];
              try {
                final Event? event = await _executeSingleFunctionCallAsync(
                  invocationContext,
                  state.call,
                  toolsDict,
                  agent,
                  toolConfirmation: state.call.id == null
                      ? null
                      : toolConfirmationDict?[state.call.id!],
                  callState: state,
                  ignoreFinishTaskForDelegation: hasTaskDelegation,
                  stateWriteSequence: stateWriteSequence,
                );
                state.finished = true;
                state.completedEvent = event;
                ordered[idx] = event;
              } catch (error) {
                state.finished = true;
                state.failed = true;
                rethrow;
              }
            }
          },
          growable: false,
        );
        await Future.wait(workers, eagerError: true);
        results.addAll(ordered);
      } else {
        final List<Future<Event?>> tasks = states.map((
          _ParallelToolCallState state,
        ) async {
          try {
            final Event? event = await _executeSingleFunctionCallAsync(
              invocationContext,
              state.call,
              toolsDict,
              agent,
              toolConfirmation: state.call.id == null
                  ? null
                  : toolConfirmationDict?[state.call.id!],
              callState: state,
              ignoreFinishTaskForDelegation: hasTaskDelegation,
              stateWriteSequence: stateWriteSequence,
            );
            state.finished = true;
            state.completedEvent = event;
            return event;
          } catch (error) {
            state.finished = true;
            state.failed = true;
            rethrow;
          }
        }).toList(growable: false);
        results.addAll(await Future.wait(tasks, eagerError: true));
      }
    } catch (error, stackTrace) {
      for (final _ParallelToolCallState state in states) {
        if (!state.finished && !state.failed) {
          state.cancelled = true;
          if (!state.notifiedCancelled &&
              state.startedTool != null &&
              state.startedArgs != null &&
              state.startedContext != null) {
            state.notifiedCancelled = true;
            await notifyToolCancelled(
              invocationContext: invocationContext,
              agent: agent,
              tool: state.startedTool!,
              toolArgs: state.startedArgs!,
              toolContext: state.startedContext!,
            );
          }
        }
      }
      if (invocationContext.isAborting) {
        _recordCompletedPlainResponsesForAbort(invocationContext, states);
      } else {
        final Event? keptEvent = _keepCompletedResponses(
          invocationContext,
          states,
        );
        if (keptEvent != null) {
          try {
            _keptFunctionResponseEvents[error] = keptEvent;
          } catch (_) {}
        }
      }
      if (error is AdkAbortException && invocationContext.isAborted) {
        return null;
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }
  final List<Event> events = results.whereType<Event>().toList(growable: false);

  if (events.isEmpty) {
    return null;
  }

  final Event mergedEvent = mergeParallelFunctionResponseEvents(
    events,
    invocationContext.session.state,
  );
  if (invocationContext.liveRequestQueue == null) {
    final List<Event> plainEvents = events
        .where(_isPlainResult)
        .toList(growable: false);
    if (plainEvents.isNotEmpty) {
      final Event plainEvent = plainEvents.length == events.length
          ? mergedEvent
          : mergeParallelFunctionResponseEvents(
              plainEvents,
              invocationContext.session.state,
            );
      if (invocationContext.isAborting) {
        invocationContext.recordKeptAbortEvent(plainEvent);
      } else if (!identical(plainEvent, mergedEvent)) {
        invocationContext.registerPendingPlainResponse(
          mergedEvent.id,
          plainEvent,
        );
      }
    }
  }
  if (invocationContext.isAborted) {
    return null;
  }
  return mergedEvent;
}

/// Returns the plain-only response subset for [functionResponseEvent], if any.
Event? popPlainResponseEvent(
  InvocationContext invocationContext,
  Event functionResponseEvent,
) {
  if (invocationContext.liveRequestQueue != null) {
    return null;
  }
  final Event? popped = invocationContext.popPendingPlainResponse(
    functionResponseEvent.id,
  );
  if (popped != null) {
    return popped;
  }
  if (_isPlainResult(functionResponseEvent)) {
    return functionResponseEvent;
  }
  return null;
}

void _recordCompletedPlainResponsesForAbort(
  InvocationContext invocationContext,
  List<_ParallelToolCallState> states,
) {
  final Event? keptEvent = _keepCompletedResponses(invocationContext, states);
  if (keptEvent != null) {
    invocationContext.recordKeptAbortEvent(keptEvent);
  }
}

Event? _keepCompletedResponses(
  InvocationContext invocationContext,
  List<_ParallelToolCallState> states,
) {
  if (invocationContext.liveRequestQueue != null) {
    return null;
  }
  final List<Event> completed = <Event>[
    for (final _ParallelToolCallState state in states)
      if (state.finished &&
          !state.failed &&
          !state.cancelled &&
          state.completedEvent != null &&
          _isPlainResult(state.completedEvent!))
        state.completedEvent!,
  ];
  if (completed.isEmpty) {
    return null;
  }
  return mergeParallelFunctionResponseEvents(
    completed,
    invocationContext.session.state,
  );
}

bool _isPlainResult(Event event) {
  final EventActions actions = event.actions;
  if (actions.transferToAgent != null ||
      actions.transferReason != null ||
      actions.escalate != null ||
      actions.requestedAuthConfigs.isNotEmpty ||
      actions.requestedToolConfirmations.isNotEmpty ||
      actions.compaction != null ||
      actions.endOfAgent != null ||
      actions.agentState != null ||
      actions.rewindBeforeInvocationId != null ||
      actions.route != null ||
      actions.setModelResponse != null) {
    return false;
  }
  return !event.getFunctionResponses().any(
    (FunctionResponse response) => response.name == 'finish_task',
  );
}

Future<Event?> _executeSingleFunctionCallAsync(
  InvocationContext invocationContext,
  FunctionCall functionCall,
  Map<String, BaseTool> toolsDict,
  LlmAgent agent, {
  ToolConfirmation? toolConfirmation,
  _ParallelToolCallState? callState,
  bool ignoreFinishTaskForDelegation = false,
  StateWriteSequence? stateWriteSequence,
}) async {
  if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
    return null;
  }

  if (ignoreFinishTaskForDelegation &&
      functionCall.name == finishTaskToolName) {
    final ToolContext ignoredContext = Context(
      invocationContext,
      functionCallId: functionCall.id,
      toolConfirmation: toolConfirmation,
    );
    final BaseTool finishTool =
        toolsDict[functionCall.name] ?? _MissingTool(functionCall.name);
    return _buildResponseEvent(
      tool: finishTool,
      functionResult: <String, dynamic>{
        'error':
            'finish_task was ignored because a task delegation was sent in '
            'the same turn. Call finish_task by itself once the delegated '
            'result is available.',
      },
      toolContext: ignoredContext,
      invocationContext: invocationContext,
    );
  }

  final Map<String, dynamic> functionArgs = Map<String, dynamic>.from(
    functionCall.args,
  );

  final ToolContext toolContext = Context(
    invocationContext,
    functionCallId: functionCall.id,
    toolConfirmation: toolConfirmation,
  );
  if (stateWriteSequence != null) {
    toolContext.state.trackWrites(stateWriteSequence);
  }

  BaseTool tool;
  Exception? toolLookupError;
  if (functionCall.name == 'stop_streaming' &&
      !toolsDict.containsKey('stop_streaming') &&
      functionArgs.containsKey('function_name')) {
    tool = _StopStreamingTool();
  } else {
    try {
      tool = _getTool(functionCall, toolsDict);
    } catch (error) {
      tool = _MissingTool(
        functionCall.name.isEmpty ? '<unnamed>' : functionCall.name,
      );
      toolLookupError = error is Exception
          ? error
          : Exception(error.toString());
    }
  }

  if (toolLookupError == null &&
      invocationContext.liveRequestQueue != null &&
      _isNonBlockingTool(tool)) {
    final String callId = functionCall.id ?? generateClientFunctionCallId();
    final String taskKey = '${tool.name}_$callId';
    invocationContext.activeNonBlockingToolTasks ??= <String, Future<void>>{};

    final Completer<void> taskCompleter = Completer<void>();
    invocationContext.activeNonBlockingToolTasks![taskKey] =
        taskCompleter.future;
    invocationContext.activeBackgroundTools[callId] = ActiveBackgroundTool(
      toolName: tool.name,
      functionCallId: callId,
      task: taskCompleter.future,
    );

    unawaited(() async {
      try {
        final Event? responseEvent = await _runToolExecutionPipeline(
          invocationContext: invocationContext,
          functionCall: functionCall,
          functionArgs: functionArgs,
          tool: tool,
          toolContext: toolContext,
          agent: agent,
        );
        if (responseEvent?.content != null &&
            invocationContext.liveRequestQueue != null) {
          final Content responseContent = responseEvent!.content!.copyWith();
          for (final Part part in responseContent.parts) {
            if (part.functionResponse != null) {
              part.functionResponse!.scheduling = tool.responseScheduling;
            }
          }
          invocationContext.liveRequestQueue!.sendContent(responseContent);
        }
      } catch (_) {
      } finally {
        invocationContext.activeNonBlockingToolTasks?.remove(taskKey);
        invocationContext.activeBackgroundTools.remove(callId);
        if (!taskCompleter.isCompleted) {
          taskCompleter.complete();
        }
      }
    }());

    return null;
  }

  return _runToolExecutionPipeline(
    invocationContext: invocationContext,
    functionCall: functionCall,
    functionArgs: functionArgs,
    tool: tool,
    toolContext: toolContext,
    agent: agent,
    callState: callState,
    toolsDict: toolsDict,
    toolLookupError: toolLookupError,
  );
}

Future<Map<String, dynamic>> _stopStreamingTools(
  InvocationContext invocationContext,
  String functionName,
) async {
  bool stoppedAny = false;
  Object? caughtError;
  StackTrace? caughtStackTrace;

  final List<MapEntry<String, ActiveBackgroundTool>> matchingBackground =
      invocationContext.activeBackgroundTools.entries
          .where(
            (MapEntry<String, ActiveBackgroundTool> entry) =>
                entry.value.toolName == functionName &&
                (entry.value.isGenerator ||
                    entry.value.onCancel != null ||
                    entry.value.task != null) &&
                _backgroundTaskDone[entry.value] != true,
          )
          .toList(growable: false);
  for (final MapEntry<String, ActiveBackgroundTool> entry
      in matchingBackground) {
    stoppedAny = true;
    try {
      await entry.value.onCancel?.call();
    } catch (error, stackTrace) {
      if (error is! AdkAbortException && caughtError == null) {
        caughtError = error;
        caughtStackTrace = stackTrace;
      }
    }
    entry.value.inputStream?.close();
    if (entry.value.task != null) {
      try {
        await Future.any<void>(<Future<void>>[
          entry.value.task!,
          Future<void>.delayed(_liveToolShutdownTimeout),
        ]);
      } catch (error, stackTrace) {
        if (error is! AdkAbortException && caughtError == null) {
          caughtError = error;
          caughtStackTrace = stackTrace;
        }
      }
    }
    invocationContext.activeBackgroundTools.remove(entry.key);
  }

  final Map<String, ActiveStreamingTool>? legacyStreaming =
      invocationContext.activeStreamingTools;
  if (legacyStreaming != null) {
    for (final MapEntry<String, ActiveStreamingTool> entry
        in legacyStreaming.entries.toList(growable: false)) {
      final bool matchesKey =
          entry.key == functionName ||
          entry.key.startsWith('$functionName@') ||
          entry.key.startsWith('${functionName}_');
      if (matchesKey &&
          (entry.value.task != null || entry.value.onCancel != null)) {
        stoppedAny = true;
        try {
          await entry.value.onCancel?.call();
        } catch (error, stackTrace) {
          if (error is! AdkAbortException && caughtError == null) {
            caughtError = error;
            caughtStackTrace = stackTrace;
          }
        }
        entry.value.stream?.close();
        entry.value.task = null;
        entry.value.stream = null;
        entry.value.arguments = null;
        entry.value.onCancel = null;
        legacyStreaming.remove(entry.key);
      }
    }
  }

  if (caughtError != null) {
    Error.throwWithStackTrace(caughtError, caughtStackTrace!);
  }

  if (stoppedAny) {
    return <String, dynamic>{
      'status': 'Successfully stopped streaming function $functionName',
    };
  }
  return <String, dynamic>{
    'status': 'No active streaming function named $functionName found',
  };
}

Future<Event?> _runToolExecutionPipeline({
  required InvocationContext invocationContext,
  required FunctionCall functionCall,
  required Map<String, dynamic> functionArgs,
  required BaseTool tool,
  required ToolContext toolContext,
  required LlmAgent agent,
  _ParallelToolCallState? callState,
  Map<String, BaseTool> toolsDict = const <String, BaseTool>{},
  Exception? toolLookupError,
}) async {
  Map<String, dynamic>? functionResponse = await invocationContext.pluginManager
      .runBeforeToolCallback(
        tool: tool,
        toolArgs: functionArgs,
        toolContext: toolContext,
      );
  if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
    return null;
  }

  Object? rawResult = functionResponse;

  if (functionResponse == null) {
    for (final BeforeToolCallback callback
        in agent.canonicalBeforeToolCallbacks) {
      if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
        return null;
      }
      final Map<String, dynamic>? value =
          await runWithCallbackScope<Map<String, dynamic>?>(
            CallbackInfo(
              type: CallbackType.beforeTool,
              name: resolveCallbackName(callback),
            ),
            () => callback(tool, functionArgs, toolContext),
            callbackContext: toolContext,
          );
      if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
        return null;
      }
      if (value != null) {
        functionResponse = value;
        rawResult = value;
        break;
      }
    }
  }

  if (functionResponse == null && toolLookupError != null) {
    final Map<String, dynamic>? callbackResponse =
        await _runOnToolErrorCallbacks(
          invocationContext: invocationContext,
          agent: agent,
          tool: tool,
          toolArgs: functionArgs,
          toolContext: toolContext,
          error: toolLookupError,
        );
    if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
      return null;
    }
    final Map<String, dynamic> onError =
        callbackResponse ?? _buildToolNotFoundResponse(tool.name, toolsDict);
    return _buildResponseEvent(
      tool: tool,
      functionResult: onError,
      toolContext: toolContext,
      invocationContext: invocationContext,
    );
  }

  if (functionResponse == null) {
    callState?.markStarted(tool, functionArgs, toolContext);
    try {
      if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
        _clearPendingToolInterrupts(toolContext);
        if (!(callState?.notifiedCancelled ?? false)) {
          callState?.notifiedCancelled = true;
          await notifyToolCancelled(
            invocationContext: invocationContext,
            agent: agent,
            tool: tool,
            toolArgs: functionArgs,
            toolContext: toolContext,
          );
        }
        return null;
      }
      final bool requiresConfirmation = await tool.checkRequireConfirmation(
        functionArgs,
        toolContext,
      );
      if (requiresConfirmation == true) {
        final ToolConfirmation? confirmation = toolContext.toolConfirmation;
        if (confirmation == null) {
          toolContext.requestConfirmation(
            hint: tool.getConfirmationHint(functionArgs, toolContext),
          );
          toolContext.actions.skipSummarization = true;
          functionResponse = <String, dynamic>{
            'error':
                'This tool call requires confirmation, please approve or reject.',
          };
        } else if (confirmation.confirmed != true) {
          functionResponse = <String, dynamic>{
            'error': 'This tool call is rejected.',
          };
        }
      }

      if (functionResponse == null) {
        if (invocationContext.liveRequestQueue != null &&
            await _deduplicateOrRestartLiveStreamingTool(
              invocationContext: invocationContext,
              toolName: tool.name,
              functionArgs: functionArgs,
              excludeCallId: functionCall.id,
            )) {
          functionResponse = <String, dynamic>{
            'status':
                'The function is already running and streaming results.',
          };
          rawResult = functionResponse;
        }
      }

      if (functionResponse == null) {
        final Object? result;
        if (functionCall.name == 'stop_streaming' &&
            functionArgs.containsKey('function_name') &&
            (tool is _StopStreamingTool ||
                invocationContext.liveRequestQueue != null ||
                invocationContext.activeBackgroundTools.isNotEmpty ||
                (invocationContext.activeStreamingTools?.isNotEmpty ??
                    false))) {
          final Object? rawFunctionName = functionArgs['function_name'];
          if (rawFunctionName is! String) {
            throw ArgumentError(
              'stop_streaming requires a string function_name.',
            );
          }
          result = await _stopStreamingTools(
            invocationContext,
            rawFunctionName,
          );
        } else {
          result = await _awaitToolRunWithAbort(
            invocationContext,
            () => tool.run(args: functionArgs, toolContext: toolContext),
          );
        }
        if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
          _clearPendingToolInterrupts(toolContext);
          if (!(callState?.notifiedCancelled ?? false)) {
            callState?.notifiedCancelled = true;
            await notifyToolCancelled(
              invocationContext: invocationContext,
              agent: agent,
              tool: tool,
              toolArgs: functionArgs,
              toolContext: toolContext,
            );
          }
          return null;
        }
        if (result is Stream && invocationContext.liveRequestQueue != null) {
          final Map<String, dynamic> pendingStatus = _startLiveStreamingResult(
            invocationContext: invocationContext,
            tool: tool,
            functionCall: functionCall,
            functionArgs: functionArgs,
            stream: result,
          );
          rawResult = pendingStatus;
          functionResponse = pendingStatus;
        } else if (result is FunctionResponse) {
          rawResult = result;
          functionResponse = _normalizeFunctionResult(result.response);
        } else {
          rawResult = result;
          functionResponse =
              (tool.isLongRunning || tool.defersResponse) && result == null
              ? <String, dynamic>{}
              : _normalizeFunctionResult(result);
        }
      }
    } catch (error) {
      _clearPendingToolInterrupts(toolContext);
      if (error is AdkAbortException ||
          invocationContext.isAborted ||
          (callState?.cancelled ?? false)) {
        if (!(callState?.notifiedCancelled ?? false)) {
          callState?.notifiedCancelled = true;
          await notifyToolCancelled(
            invocationContext: invocationContext,
            agent: agent,
            tool: tool,
            toolArgs: functionArgs,
            toolContext: toolContext,
            cancelled: error is Exception ? error : Exception(error.toString()),
          );
        }
        if (callState == null &&
            error is AdkAbortException &&
            invocationContext.isAborted) {
          return null;
        }
        rethrow;
      }
      final Exception exception = error is Exception
          ? error
          : Exception(error.toString());
      final Map<String, dynamic>? handled = await _runOnToolErrorCallbacks(
        invocationContext: invocationContext,
        agent: agent,
        tool: tool,
        toolArgs: functionArgs,
        toolContext: toolContext,
        error: exception,
      );
      if (handled == null) {
        rethrow;
      }
      functionResponse = handled;
      rawResult = handled;
    }
  }

  Map<String, dynamic>? altered = await invocationContext.pluginManager
      .runAfterToolCallback(
        tool: tool,
        toolArgs: functionArgs,
        toolContext: toolContext,
        result: functionResponse,
      );
  if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
    return null;
  }

  if (altered == null) {
    for (final AfterToolCallback callback
        in agent.canonicalAfterToolCallbacks) {
      if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
        return null;
      }
      final Map<String, dynamic>? value =
          await runWithCallbackScope<Map<String, dynamic>?>(
            CallbackInfo(
              type: CallbackType.afterTool,
              name: resolveCallbackName(callback),
            ),
            () => callback(tool, functionArgs, toolContext, functionResponse!),
            callbackContext: toolContext,
          );
      if (invocationContext.isAborted || (callState?.cancelled ?? false)) {
        return null;
      }
      if (value != null) {
        altered = value;
        break;
      }
    }
  }

  if (altered != null) {
    functionResponse = altered;
    rawResult = altered;
  }

  if ((tool.isLongRunning || tool.defersResponse) && functionResponse.isEmpty) {
    return null;
  }

  return _buildResponseEvent(
    tool: tool,
    functionResult: functionResponse,
    toolContext: toolContext,
    invocationContext: invocationContext,
    rawResult: rawResult,
  );
}

void _clearPendingToolInterrupts(ToolContext toolContext) {
  final String? callId = toolContext.functionCallId;
  if (callId == null) {
    return;
  }
  toolContext.actions.requestedToolConfirmations.remove(callId);
  toolContext.actions.requestedAuthConfigs.remove(callId);
}

/// Runs `onToolError` callbacks on tool call cancellation for cleanup.
///
/// Return values are ignored and all callbacks run regardless of responses
/// or exceptions raised by individual callbacks.
Future<void> notifyToolCancelled({
  required InvocationContext invocationContext,
  LlmAgent? agent,
  required BaseTool tool,
  required Map<String, dynamic> toolArgs,
  required ToolContext toolContext,
  Exception? cancelled,
}) async {
  final Exception cancellationError =
      cancelled ?? AdkAbortException(invocationContext.abortSignal?.reason);
  for (final BasePlugin plugin in invocationContext.pluginManager.plugins) {
    try {
      await runWithCallbackScope<Map<String, dynamic>?>(
        CallbackInfo(
          type: CallbackType.onToolError,
          name: CallbackType.onToolError.value,
          pluginName: plugin.name,
        ),
        () => plugin.onToolErrorCallback(
          tool: tool,
          toolArgs: toolArgs,
          toolContext: toolContext,
          error: cancellationError,
        ),
        callbackContext: toolContext,
      );
    } catch (_) {}
  }

  if (agent == null) {
    return;
  }

  for (final OnToolErrorCallback callback
      in agent.canonicalOnToolErrorCallbacks) {
    try {
      await runWithCallbackScope<Map<String, dynamic>?>(
        CallbackInfo(
          type: CallbackType.onToolError,
          name: resolveCallbackName(callback),
        ),
        () => callback(tool, toolArgs, toolContext, cancellationError),
        callbackContext: toolContext,
      );
    } catch (_) {}
  }
}

Future<Map<String, dynamic>?> _runOnToolErrorCallbacks({
  required InvocationContext invocationContext,
  required LlmAgent agent,
  required BaseTool tool,
  required Map<String, dynamic> toolArgs,
  required ToolContext toolContext,
  required Exception error,
}) async {
  if (invocationContext.isAborted) {
    return null;
  }

  final Map<String, dynamic>? pluginHandled = await invocationContext
      .pluginManager
      .runOnToolErrorCallback(
        tool: tool,
        toolArgs: toolArgs,
        toolContext: toolContext,
        error: error,
      );
  if (invocationContext.isAborted) {
    return null;
  }
  if (pluginHandled != null) {
    return pluginHandled;
  }

  for (final OnToolErrorCallback callback
      in agent.canonicalOnToolErrorCallbacks) {
    if (invocationContext.isAborted) {
      return null;
    }
    final Map<String, dynamic>? value =
        await runWithCallbackScope<Map<String, dynamic>?>(
          CallbackInfo(
            type: CallbackType.onToolError,
            name: resolveCallbackName(callback),
          ),
          () => callback(tool, toolArgs, toolContext, error),
          callbackContext: toolContext,
        );
    if (invocationContext.isAborted) {
      return null;
    }
    if (value != null) {
      return value;
    }
  }

  return null;
}

/// Resolves [functionCall] to a tool instance from [toolsDict].
BaseTool _getTool(FunctionCall functionCall, Map<String, BaseTool> toolsDict) {
  final BaseTool? tool = toolsDict[functionCall.name];
  if (tool == null) {
    final String available = toolsDict.keys.join(', ');
    throw StateError(
      "Tool '${functionCall.name}' not found. Available tools: $available",
    );
  }
  return tool;
}

Map<String, String> _buildToolNotFoundResponse(
  String toolName,
  Map<String, BaseTool> toolsDict,
) {
  final String available = toolsDict.keys.isEmpty
      ? 'none'
      : toolsDict.keys.join(', ');
  return <String, String>{
    'error':
        'Invoking `$toolName()` failed as no tool with that name is available. '
        'The tools you can call are: $available. You could retry, but it is '
        'IMPORTANT that you only call a tool from that list.',
  };
}

const int _maxMediaContainerDepth = 1;

Part? _asFunctionResponsePart(Object? value) {
  if (value is! Part) {
    return null;
  }
  final InlineData? blob = value.inlineData;
  if (blob != null && blob.mimeType.isNotEmpty) {
    return Part.fromInlineData(
      mimeType: blob.mimeType,
      data: blob.data,
      displayName: blob.displayName,
      partMetadata: value.partMetadata,
    );
  }
  final FileData? file = value.fileData;
  if (file != null &&
      file.fileUri.isNotEmpty &&
      file.mimeType != null &&
      file.mimeType!.isNotEmpty) {
    return Part.fromFileData(
      fileUri: file.fileUri,
      mimeType: file.mimeType,
      displayName: file.displayName,
      partMetadata: value.partMetadata,
    );
  }
  return null;
}

bool _isNonEmptyMediaContainer(Object? value) {
  if (value is Map) {
    return value.isNotEmpty;
  }
  if (value is List) {
    return value.isNotEmpty;
  }
  return value != null;
}

(bool, Object?) _extractMediaFromEntry(
  Object? value,
  List<Part> parts,
  int depth,
) {
  final Part? part = _asFunctionResponsePart(value);
  if (part != null) {
    parts.add(part);
    return (false, null);
  }
  if (depth >= _maxMediaContainerDepth || (value is! Map && value is! List)) {
    return (true, value);
  }
  final (Object? remaining, List<Part>? nestedParts) = _extractMultimodalParts(
    value,
    depth: depth + 1,
  );
  if (nestedParts == null || nestedParts.isEmpty) {
    return (true, value);
  }
  parts.addAll(nestedParts);
  return (_isNonEmptyMediaContainer(remaining), remaining);
}

(Object?, List<Part>?) _extractMultimodalParts(
  Object? functionResult, {
  int depth = 0,
}) {
  final Part? singlePart = _asFunctionResponsePart(functionResult);
  if (singlePart != null) {
    return (<String, dynamic>{}, <Part>[singlePart]);
  }

  final List<Part> parts = <Part>[];
  final Object remaining;
  if (functionResult is Map) {
    final Map<String, dynamic> keptItems = <String, dynamic>{};
    for (final MapEntry<Object?, Object?> entry in functionResult.entries) {
      final (bool keep, Object? kept) = _extractMediaFromEntry(
        entry.value,
        parts,
        depth,
      );
      if (keep) {
        keptItems['${entry.key}'] = kept;
      }
    }
    remaining = keptItems;
  } else if (functionResult is List) {
    final List<Object?> keptValues = <Object?>[];
    for (final Object? value in functionResult) {
      final (bool keep, Object? kept) = _extractMediaFromEntry(
        value,
        parts,
        depth,
      );
      if (keep) {
        keptValues.add(kept);
      }
    }
    remaining = keptValues;
  } else {
    return (functionResult, null);
  }

  if (parts.isEmpty) {
    return (functionResult, null);
  }
  return (
    _isNonEmptyMediaContainer(remaining) ? remaining : <String, dynamic>{},
    parts,
  );
}

/// Builds a user-role function response event from tool execution output.
Event _buildResponseEvent({
  required BaseTool tool,
  required Map<String, dynamic> functionResult,
  required ToolContext toolContext,
  required InvocationContext invocationContext,
  Object? rawResult,
}) {
  Object? effectiveRawResult = rawResult ?? functionResult;
  FunctionResponseScheduling? schedulingOverride;
  if (effectiveRawResult is FunctionResponse) {
    schedulingOverride = effectiveRawResult.scheduling;
    effectiveRawResult = effectiveRawResult.response;
  }

  final Object displayResult = rawResult is FunctionResponse
      ? rawResult.response
      : (rawResult ?? functionResult);

  final (Object? remainingResult, List<Part>? extractedParts) =
      _extractMultimodalParts(effectiveRawResult);
  final Map<String, dynamic> normalizedResult = _normalizeFunctionResult(
    remainingResult,
  );

  List<Part>? responseParts = extractedParts;
  if (responseParts == null && tool is ComputerUseTool) {
    final Part? imagePart = _decodeComputerUseImagePart(tool, normalizedResult);
    if (imagePart != null) {
      responseParts = <Part>[imagePart];
    }
  }

  final Part functionResponsePart = Part.fromFunctionResponse(
    name: tool.name,
    response: normalizedResult,
    id: toolContext.functionCallId,
    parts: responseParts,
  );
  final FunctionResponseScheduling? effectiveScheduling =
      schedulingOverride ?? tool.responseScheduling;
  if (effectiveScheduling != null &&
      functionResponsePart.functionResponse != null) {
    functionResponsePart.functionResponse!.scheduling = effectiveScheduling;
  }

  final List<Part> parts = <Part>[functionResponsePart];

  // When summarization is skipped, ensure a displayable text part is added for
  // AgentTool and NodeTool so their output is not lost in UIs that don't
  // render function responses.
  final bool hasDisplayableResult =
      displayResult != '' &&
      !(displayResult is Map &&
          displayResult.length == 1 &&
          displayResult.containsKey('result') &&
          displayResult['result'] == null);

  if (toolContext.actions.skipSummarization == true &&
      !normalizedResult.containsKey('error') &&
      hasDisplayableResult &&
      (tool is AgentTool || tool is NodeTool)) {
    String resultText;
    if (displayResult is String) {
      resultText = displayResult;
    } else {
      try {
        resultText = jsonEncode(displayResult);
      } catch (_) {
        resultText = '$displayResult';
      }
    }
    parts.add(Part.text(resultText));
  }

  final Event event = Event(
    invocationId: invocationContext.invocationId,
    author: invocationContext.agent.name,
    branch: invocationContext.branch,
    content: Content(role: 'user', parts: parts),
    actions: toolContext.actions,
  );
  final Map<String, (int, Object?)>? trackedWrites = toolContext.state
      .snapshotTrackedWrites();
  if (trackedWrites != null) {
    _toolStateWrites[event] = trackedWrites;
  }
  return event;
}

Part? _decodeComputerUseImagePart(
  BaseTool tool,
  Map<String, dynamic> functionResult,
) {
  if (tool is! ComputerUseTool) {
    return null;
  }
  final Object? imageObject = functionResult['image'];
  if (imageObject is! Map) {
    return null;
  }

  final Map<String, Object?> image = imageObject.map(
    (Object? key, Object? value) => MapEntry('$key', value),
  );
  final Object? encoded = image['data'];
  final Object? mimeType =
      image['mimetype'] ?? image['mimeType'] ?? image['mime_type'];
  if (encoded is! String || encoded.isEmpty || mimeType == null) {
    return null;
  }

  try {
    final List<int> bytes = base64Decode(encoded);
    functionResult.remove('image');
    return Part.fromInlineData(mimeType: '$mimeType', data: bytes);
  } catch (_) {
    return null;
  }
}

Object? _unwrapEnums(Object? value) {
  if (value is Enum) {
    try {
      final Object? enumValue = (value as dynamic).value;
      if (enumValue != null) {
        return _unwrapEnums(enumValue);
      }
    } catch (_) {
      // Enum does not define a `.value` getter; fall back to `.name`.
    }
    return value.name;
  }
  if (value is Map) {
    return <String, dynamic>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${_unwrapEnums(entry.key)}': _unwrapEnums(entry.value),
    };
  }
  if (value is List) {
    return value.map(_unwrapEnums).toList(growable: false);
  }
  return value;
}

Map<String, dynamic> _normalizeFunctionResult(Object? result) {
  final Object? unwrapped = _unwrapEnums(result);
  if (unwrapped is Map<String, dynamic>) {
    return unwrapped;
  }

  if (unwrapped is Map) {
    return Map<String, dynamic>.from(unwrapped);
  }

  return <String, dynamic>{'result': unwrapped};
}

/// Merges multiple parallel function response events into one event.
Event mergeParallelFunctionResponseEvents(
  List<Event> functionResponseEvents, [
  Map<String, dynamic>? sessionState,
]) {
  if (functionResponseEvents.isEmpty) {
    throw ArgumentError('No function response events provided.');
  }

  if (functionResponseEvents.length == 1) {
    final Event single = functionResponseEvents.first;
    _toolStateWrites[single] = null;
    return single;
  }

  final Event base = functionResponseEvents.first;
  final List<Part> mergedParts = <Part>[];
  final EventActions mergedActions = EventActions();

  for (final Event event in functionResponseEvents) {
    final Content? content = event.content;
    if (content != null) {
      mergedParts.addAll(content.parts.map((Part part) => part.copyWith()));
    }

    _deepMergeStateDelta(mergedActions.stateDelta, event.actions.stateDelta);
    mergedActions.artifactDelta.addAll(event.actions.artifactDelta);
    mergedActions.requestedAuthConfigs.addAll(
      event.actions.requestedAuthConfigs,
    );
    mergedActions.requestedToolConfirmations.addAll(
      event.actions.requestedToolConfirmations,
    );
    mergedActions.renderUiWidgets.addAll(
      event.actions.renderUiWidgets.map((widget) => widget.copyWith()),
    );

    if (event.actions.transferToAgent != null) {
      mergedActions.transferToAgent = event.actions.transferToAgent;
    }
    if (event.actions.transferReason != null) {
      mergedActions.transferReason = event.actions.transferReason;
    }
    if (event.actions.escalate != null) {
      mergedActions.escalate = event.actions.escalate;
    }
    if (event.actions.skipSummarization != null) {
      mergedActions.skipSummarization = event.actions.skipSummarization;
    }
    if (event.actions.compaction != null) {
      mergedActions.compaction = event.actions.compaction;
    }
    if (event.actions.endOfAgent != null) {
      mergedActions.endOfAgent = event.actions.endOfAgent;
    }
    if (event.actions.agentState != null) {
      mergedActions.agentState = Map<String, Object?>.from(
        event.actions.agentState!,
      );
    }
    if (event.actions.rewindBeforeInvocationId != null) {
      mergedActions.rewindBeforeInvocationId =
          event.actions.rewindBeforeInvocationId;
    }
    if (event.actions.route != null) {
      mergedActions.route = event.actions.route;
    }
    if (event.actions.setModelResponse != null) {
      mergedActions.setModelResponse = event.actions.setModelResponse;
    }
  }

  final Event merged = Event(
    invocationId: base.invocationId,
    author: base.author,
    branch: base.branch,
    content: Content(role: 'user', parts: mergedParts),
    actions: mergedActions,
    liveSessionId: base.liveSessionId,
  );

  _applyLatestStateWrites(merged, functionResponseEvents, sessionState);

  merged.timestamp = base.timestamp;
  return merged;
}

Object? _latestScalarStateWrite(String key, List<Event> writers) {
  (int, Object?)? latestWrite;
  for (final Event event in writers) {
    final (int, Object?)? write = _toolStateWrites[event]?[key];
    if (write == null || !identical(write.$2, event.actions.stateDelta[key])) {
      return _noStateWrite;
    }
    if (latestWrite == null || write.$1 > latestWrite.$1) {
      latestWrite = write;
    }
  }
  if (latestWrite == null ||
      latestWrite.$2 is Map ||
      latestWrite.$2 is List) {
    return _noStateWrite;
  }
  return latestWrite.$2;
}

void _applyLatestStateWrites(
  Event mergedEvent,
  List<Event> functionResponseEvents,
  Map<String, dynamic>? sessionState,
) {
  final Map<String, Object?> mergedDelta = mergedEvent.actions.stateDelta;
  final Map<String, Object?> latestWrites = <String, Object?>{};
  for (final String key in mergedDelta.keys) {
    final List<Event> writers = <Event>[
      for (final Event event in functionResponseEvents)
        if (event.actions.stateDelta.containsKey(key)) event,
    ];
    if (writers.length < 2) {
      continue;
    }
    final Object? latest = sessionState?[key];
    if ((latest is Map || latest is List) &&
        writers.any(
          (Event event) => identical(event.actions.stateDelta[key], latest),
        )) {
      latestWrites[key] = latest;
      continue;
    }
    final Object? scalarWrite = _latestScalarStateWrite(key, writers);
    if (!identical(scalarWrite, _noStateWrite)) {
      latestWrites[key] = scalarWrite;
    }
  }
  if (latestWrites.isNotEmpty) {
    _deepMergeStateDelta(mergedDelta, latestWrites);
  }
  _toolStateWrites[mergedEvent] = null;
}

bool _areValuesEqual(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      return false;
    }
    for (int i = 0; i < a.length; i += 1) {
      if (!_areValuesEqual(a[i], b[i])) {
        return false;
      }
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) {
      return false;
    }
    for (final Object? key in a.keys) {
      if (!b.containsKey(key) || !_areValuesEqual(a[key], b[key])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

void _deepMergeStateDelta(
  Map<String, Object?> target,
  Map<String, Object?> source,
) {
  source.forEach((String key, Object? value) {
    if (key == 'temp:_adk_grounding_metadata') {
      target[key] = value;
      return;
    }
    final Object? existing = target[key];
    if (existing is Map && value is Map) {
      final Map<String, Object?> nested = existing.map(
        (Object? nestedKey, Object? nestedValue) =>
            MapEntry('$nestedKey', nestedValue),
      );
      _deepMergeStateDelta(
        nested,
        value.map(
          (Object? nestedKey, Object? nestedValue) =>
              MapEntry('$nestedKey', nestedValue),
        ),
      );
      target[key] = nested;
      return;
    }
    target[key] = value;
  });
}

/// Finds the originating function-call event for the latest response event.
Event? findMatchingFunctionCall(List<Event> events) {
  if (events.isEmpty) {
    return null;
  }

  final Event last = events.last;
  final List<FunctionResponse> responses = last.getFunctionResponses();
  if (responses.isEmpty) {
    return null;
  }

  final String? functionCallId = responses.first.id;
  if (functionCallId == null) {
    return null;
  }

  for (int i = events.length - 2; i >= 0; i -= 1) {
    final Event event = events[i];
    for (final FunctionCall call in event.getFunctionCalls()) {
      if (call.id == functionCallId) {
        return event;
      }
    }
  }

  return null;
}

/// Placeholder tool used to surface missing-tool errors through callbacks.
class _MissingTool extends BaseTool {
  _MissingTool(String toolName)
    : super(name: toolName, description: 'Tool not found');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) {
    throw StateError('Tool not found: $name');
  }
}

/// Built-in synthetic tool for `stop_streaming` calls in live mode.
class _StopStreamingTool extends BaseTool {
  _StopStreamingTool()
    : super(
        name: 'stop_streaming',
        description: 'Stops an active streaming function call.',
      );

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) {
    final Object? rawFunctionName = args['function_name'];
    if (rawFunctionName is! String) {
      throw ArgumentError('stop_streaming requires a string function_name.');
    }
    return _stopStreamingTools(
      toolContext.invocationContext,
      rawFunctionName,
    );
  }
}

bool _isNonBlockingTool(BaseTool? tool) {
  if (tool == null) {
    return false;
  }
  if (tool.behavior != null) {
    return tool.behavior == ToolBehavior.nonBlocking;
  }
  return tool.responseScheduling != null;
}

Future<bool> _deduplicateOrRestartLiveStreamingTool({
  required InvocationContext invocationContext,
  required String toolName,
  required Map<String, dynamic> functionArgs,
  String? excludeCallId,
}) async {
  for (final MapEntry<String, ActiveBackgroundTool> entry
      in invocationContext.activeBackgroundTools.entries.toList(
        growable: false,
      )) {
    if (excludeCallId != null && entry.key == excludeCallId) {
      continue;
    }
    final ActiveBackgroundTool active = entry.value;
    if (active.toolName != toolName || !active.isGenerator) {
      continue;
    }
    if (active.arguments != null &&
        _areValuesEqual(active.arguments, functionArgs)) {
      return true;
    }
    try {
      await active.onCancel?.call();
    } catch (_) {}
    active.inputStream?.close();
    invocationContext.activeBackgroundTools.remove(entry.key);
  }

  final Map<String, ActiveStreamingTool>? legacy =
      invocationContext.activeStreamingTools;
  if (legacy != null) {
    final ActiveStreamingTool? existing = legacy[toolName];
    if (existing != null &&
        existing.arguments != null &&
        (existing.task != null ||
            existing.stream != null ||
            existing.onCancel != null)) {
      if (_areValuesEqual(existing.arguments, functionArgs)) {
        return true;
      }
      try {
        await existing.onCancel?.call();
      } catch (_) {}
      existing.stream?.close();
      existing.task = null;
      existing.stream = null;
      existing.arguments = null;
      existing.onCancel = null;
      legacy.remove(toolName);
    }
  }
  return false;
}

Map<String, dynamic> _startLiveStreamingResult({
  required InvocationContext invocationContext,
  required BaseTool tool,
  required FunctionCall functionCall,
  required Map<String, dynamic> functionArgs,
  required Stream<Object?> stream,
}) {
  final String callId = functionCall.id ?? generateClientFunctionCallId();
  final Map<String, dynamic> argsCopy = Map<String, dynamic>.from(functionArgs);
  final Completer<void> doneCompleter = Completer<void>();
  StreamSubscription<Object?>? subscription;

  Future<void> cancelStream() async {
    final StreamSubscription<Object?>? sub = subscription;
    subscription = null;
    if (sub != null) {
      await sub.cancel();
    }
    if (!doneCompleter.isCompleted) {
      doneCompleter.complete();
    }
  }

  final ActiveBackgroundTool backgroundEntry = ActiveBackgroundTool(
    toolName: tool.name,
    functionCallId: callId,
    task: doneCompleter.future,
    isGenerator: true,
    arguments: argsCopy,
    onCancel: cancelStream,
  );
  invocationContext.activeBackgroundTools[callId] = backgroundEntry;

  final Map<String, ActiveStreamingTool> streamingMap =
      invocationContext.activeStreamingTools ??=
          <String, ActiveStreamingTool>{};
  final ActiveStreamingTool streamingEntry = ActiveStreamingTool(
    task: doneCompleter.future,
    arguments: argsCopy,
    onCancel: cancelStream,
  );
  streamingMap[tool.name] = streamingEntry;

  subscription = stream.listen(
    (Object? item) {
      if (invocationContext.isAborted ||
          invocationContext.liveRequestQueue == null) {
        unawaited(cancelStream());
        return;
      }
      // Events emitted by streaming tools are caller-only and not forwarded to
      // the model's LiveRequestQueue (adk-kotlin 0ee2f30b).
      if (item is Event) {
        return;
      }
      final FunctionResponseScheduling? schedulingOverride =
          item is FunctionResponse ? item.scheduling : null;
      final Object? itemPayload = item is FunctionResponse
          ? item.response
          : item;
      final Part part = Part.fromFunctionResponse(
        name: tool.name,
        id: callId,
        response: _normalizeFunctionResult(itemPayload),
      );
      final FunctionResponseScheduling? effectiveScheduling =
          schedulingOverride ?? tool.responseScheduling;
      if (effectiveScheduling != null && part.functionResponse != null) {
        part.functionResponse!.scheduling = effectiveScheduling;
      }
      final Content content = Content(
        role: 'user',
        parts: <Part>[part],
      );
      invocationContext.liveRequestQueue!.sendContent(content, partial: true);
    },
    onError: (Object _) {
      if (!invocationContext.isAborted &&
          invocationContext.liveRequestQueue != null) {
        final Part errorPart = Part.fromFunctionResponse(
          name: tool.name,
          id: callId,
          response: <String, dynamic>{
            'error': 'Invoking `${tool.name}()` failed with an internal error.',
          },
        );
        if (tool.responseScheduling != null &&
            errorPart.functionResponse != null) {
          errorPart.functionResponse!.scheduling = tool.responseScheduling;
        }
        invocationContext.liveRequestQueue!.sendContent(
          Content(role: 'user', parts: <Part>[errorPart]),
          partial: false,
        );
      }
      invocationContext.activeBackgroundTools.remove(callId);
      if (identical(streamingMap[tool.name], streamingEntry)) {
        streamingMap.remove(tool.name);
      }
      if (!doneCompleter.isCompleted) {
        doneCompleter.complete();
      }
    },
    onDone: () {
      invocationContext.activeBackgroundTools.remove(callId);
      if (identical(streamingMap[tool.name], streamingEntry)) {
        streamingMap.remove(tool.name);
      }
      if (!doneCompleter.isCompleted) {
        doneCompleter.complete();
      }
    },
    cancelOnError: false,
  );

  return <String, dynamic>{
    'status': 'The function is running asynchronously and streaming results.',
  };
}

Future<Object?> _awaitToolRunWithAbort(
  InvocationContext invocationContext,
  FutureOr<Object?> Function() action,
) {
  final AdkAbortSignal signal = invocationContext.onAbortSignal;
  if (signal.aborted || invocationContext.isAborted) {
    return Future<Object?>.error(AdkAbortException(signal.reason));
  }
  final Completer<Object?> completer = Completer<Object?>();
  void onAbort(Object? reason) {
    if (!completer.isCompleted) {
      completer.completeError(AdkAbortException(reason));
    }
  }

  signal.addListener(onAbort);
  Future<Object?>.sync(action).then(
    (Object? value) {
      signal.removeListener(onAbort);
      if (!completer.isCompleted) {
        completer.complete(value);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      signal.removeListener(onAbort);
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
  );
  return completer.future;
}

/// Default timeout for waiting on running non-streaming tool calls when a live
/// run ends normally.
const Duration defaultLiveToolFinishTimeout = Duration(seconds: 10);

const Duration _liveToolShutdownTimeout = Duration(seconds: 1);

final Expando<bool> _backgroundTaskDone = Expando<bool>(
  'ActiveBackgroundTool.done',
);

/// FIFO event queue used to collect finished live background tool responses.
class LiveFunctionResponseQueue {
  final Queue<Event> _items = Queue<Event>();
  final Queue<Completer<Event>> _getWaiters = Queue<Completer<Event>>();
  Completer<void>? _itemAvailable;

  /// Whether there are no queued function response events.
  bool get isEmpty => _items.isEmpty;

  /// Whether at least one function response event is queued.
  bool get isNotEmpty => _items.isNotEmpty;

  /// Number of queued function response events.
  int get length => _items.length;

  /// Enqueues [event] at the tail of the queue without awaiting.
  void putNowait(Event event) {
    while (_getWaiters.isNotEmpty) {
      final Completer<Event> waiter = _getWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(event);
        return;
      }
    }
    _items.addLast(event);
    final Completer<void>? available = _itemAvailable;
    if (available != null && !available.isCompleted) {
      _itemAvailable = null;
      available.complete();
    }
  }

  /// Re-queues [event] at the front of the queue to preserve completion order.
  void putFrontNowait(Event event) {
    while (_getWaiters.isNotEmpty) {
      final Completer<Event> waiter = _getWaiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(event);
        return;
      }
    }
    _items.addFirst(event);
    final Completer<void>? available = _itemAvailable;
    if (available != null && !available.isCompleted) {
      _itemAvailable = null;
      available.complete();
    }
  }

  /// Removes and returns the next queued [Event] synchronously.
  Event getNowait() {
    if (_items.isEmpty) {
      throw StateError('LiveFunctionResponseQueue is empty.');
    }
    return _items.removeFirst();
  }

  /// Awaits and removes the next [Event] in FIFO order.
  Future<Event> get() {
    if (_items.isNotEmpty) {
      return Future<Event>.value(_items.removeFirst());
    }
    final Completer<Event> waiter = Completer<Event>();
    _getWaiters.addLast(waiter);
    return waiter.future;
  }

  /// Completes when at least one item is present in the queue without popping.
  Future<void> waitForItem() {
    if (_items.isNotEmpty) {
      return Future<void>.value();
    }
    return (_itemAvailable ??= Completer<void>()).future;
  }
}

/// Whether [tool] is a live streaming function tool (`Stream`-returning).
bool isLiveStreamingTool(BaseTool? tool) {
  return tool is FunctionTool && tool.isStreamingFunction;
}

LiveRequestQueue? _newLiveInputStream(BaseTool? tool) {
  if (tool is FunctionTool && tool.acceptsInputStream) {
    return LiveRequestQueue();
  }
  return null;
}

Map<String, dynamic> _pendingStreamingResponse() {
  return <String, dynamic>{
    'status':
        'The function is running asynchronously and the results are pending.',
  };
}

Event _buildLiveInternalErrorResponseEvent({
  required InvocationContext invocationContext,
  required String toolName,
  required String functionCallId,
  required String? liveSessionId,
  FunctionResponseScheduling? scheduling,
}) {
  final String resolvedName = toolName.isEmpty ? '<unnamed>' : toolName;
  final Part part = Part.fromFunctionResponse(
    name: resolvedName,
    id: functionCallId,
    response: <String, dynamic>{
      'error': 'Invoking `$resolvedName()` failed with an internal error.',
    },
  );
  if (scheduling != null && part.functionResponse != null) {
    part.functionResponse!.scheduling = scheduling;
  }
  return Event(
    invocationId: invocationContext.invocationId,
    author: invocationContext.agent.name,
    branch: invocationContext.branch,
    content: Content(role: 'user', parts: <Part>[part]),
    liveSessionId: liveSessionId,
  );
}

void _applyResponseScheduling(Event event, BaseTool tool) {
  if (tool.responseScheduling == null || event.content == null) {
    return;
  }
  for (final Part part in event.content!.parts) {
    if (part.functionResponse != null) {
      part.functionResponse!.scheduling = tool.responseScheduling;
    }
  }
}

Future<Object?> _awaitLiveToolRunWithAbort(
  InvocationContext invocationContext,
  AdkAbortSignal callAbortSignal,
  FutureOr<Object?> Function() action,
) {
  final AdkAbortSignal parentSignal = invocationContext.onAbortSignal;
  if (parentSignal.aborted || invocationContext.isAborted) {
    return Future<Object?>.error(AdkAbortException(parentSignal.reason));
  }
  if (callAbortSignal.aborted) {
    return Future<Object?>.error(AdkAbortException(callAbortSignal.reason));
  }

  final Completer<Object?> completer = Completer<Object?>();
  void onAbort(Object? reason) {
    if (!completer.isCompleted) {
      completer.completeError(AdkAbortException(reason));
    }
  }

  parentSignal.addListener(onAbort);
  callAbortSignal.addListener(onAbort);
  Future<Object?>.sync(action).then(
    (Object? value) {
      parentSignal.removeListener(onAbort);
      callAbortSignal.removeListener(onAbort);
      if (!completer.isCompleted) {
        completer.complete(value);
      }
    },
    onError: (Object error, StackTrace stackTrace) {
      parentSignal.removeListener(onAbort);
      callAbortSignal.removeListener(onAbort);
      if (!completer.isCompleted) {
        completer.completeError(error, stackTrace);
      }
    },
  );
  return completer.future;
}

Future<Map<String, dynamic>?> _runLiveBeforeToolCallbacks({
  required InvocationContext invocationContext,
  required LlmAgent agent,
  required BaseTool tool,
  required Map<String, dynamic> functionArgs,
  required ToolContext toolContext,
  required bool Function() isCancelled,
}) async {
  final Map<String, dynamic>? pluginBefore = await invocationContext
      .pluginManager
      .runBeforeToolCallback(
        tool: tool,
        toolArgs: functionArgs,
        toolContext: toolContext,
      );
  if (isCancelled()) {
    return null;
  }
  if (pluginBefore != null) {
    return pluginBefore;
  }

  for (final BeforeToolCallback callback
      in agent.canonicalBeforeToolCallbacks) {
    if (isCancelled()) {
      return null;
    }
    final Map<String, dynamic>? value =
        await runWithCallbackScope<Map<String, dynamic>?>(
          CallbackInfo(
            type: CallbackType.beforeTool,
            name: resolveCallbackName(callback),
          ),
          () => callback(tool, functionArgs, toolContext),
          callbackContext: toolContext,
        );
    if (isCancelled()) {
      return null;
    }
    if (value != null) {
      return value;
    }
  }
  return null;
}

Future<Map<String, dynamic>?> _runLiveAfterToolCallbacks({
  required InvocationContext invocationContext,
  required LlmAgent agent,
  required BaseTool tool,
  required Map<String, dynamic> functionArgs,
  required ToolContext toolContext,
  required Map<String, dynamic> functionResponse,
  required bool Function() isCancelled,
}) async {
  final Map<String, dynamic>? pluginAfter = await invocationContext
      .pluginManager
      .runAfterToolCallback(
        tool: tool,
        toolArgs: functionArgs,
        toolContext: toolContext,
        result: functionResponse,
      );
  if (isCancelled()) {
    return null;
  }
  if (pluginAfter != null) {
    return pluginAfter;
  }

  for (final AfterToolCallback callback in agent.canonicalAfterToolCallbacks) {
    if (isCancelled()) {
      return null;
    }
    final Map<String, dynamic>? value =
        await runWithCallbackScope<Map<String, dynamic>?>(
          CallbackInfo(
            type: CallbackType.afterTool,
            name: resolveCallbackName(callback),
          ),
          () => callback(tool, functionArgs, toolContext, functionResponse),
          callbackContext: toolContext,
        );
    if (isCancelled()) {
      return null;
    }
    if (value != null) {
      return value;
    }
  }
  return functionResponse;
}

Future<void> _pumpLiveStreamResult({
  required InvocationContext invocationContext,
  required BaseTool tool,
  required String callId,
  required Map<String, dynamic> functionArgs,
  required Stream<Object?> stream,
  required bool Function() isCancelled,
  required void Function(Future<void> Function()? cancelFn) setStreamCanceller,
  LiveFunctionResponseQueue? functionResponseQueue,
}) async {
  final LiveRequestQueue? liveRequestQueue = invocationContext.liveRequestQueue;
  if (liveRequestQueue == null) {
    throw StateError('Streaming tools require a live request queue.');
  }

  final Completer<void> streamDone = Completer<void>();
  StreamSubscription<Object?>? subscription;

  final Map<String, ActiveStreamingTool> streamingMap =
      invocationContext.activeStreamingTools ??=
          <String, ActiveStreamingTool>{};
  late final ActiveStreamingTool legacyEntry;

  Future<void> cancelStream() async {
    final StreamSubscription<Object?>? sub = subscription;
    subscription = null;
    if (identical(streamingMap[tool.name], legacyEntry)) {
      streamingMap.remove(tool.name);
    }
    if (sub != null) {
      await sub.cancel();
    }
    if (!streamDone.isCompleted) {
      streamDone.complete();
    }
  }

  legacyEntry = ActiveStreamingTool(
    task: streamDone.future,
    arguments: Map<String, dynamic>.from(functionArgs),
    onCancel: cancelStream,
  );
  streamingMap[tool.name] = legacyEntry;
  setStreamCanceller(cancelStream);

  subscription = stream.listen(
    (Object? item) {
      if (isCancelled() || invocationContext.liveRequestQueue == null) {
        unawaited(cancelStream());
        return;
      }
      // Events emitted by streaming tools are caller-only and not forwarded to
      // the model's LiveRequestQueue.
      if (item is Event) {
        if (functionResponseQueue != null) {
          final Content? adjustedContent = item.content?.copyWith(role: 'user');
          functionResponseQueue.putNowait(
            item.copyWith(
              invocationId: invocationContext.invocationId,
              author: item.author.isNotEmpty
                  ? item.author
                  : invocationContext.agent.name,
              branch: '${tool.name}@$callId',
              content: adjustedContent,
            ),
          );
        }
        return;
      }
      final FunctionResponseScheduling? schedulingOverride =
          item is FunctionResponse ? item.scheduling : null;
      final Object? itemPayload = item is FunctionResponse
          ? item.response
          : item;
      final Part part = Part.fromFunctionResponse(
        name: tool.name,
        id: callId,
        response: _normalizeFunctionResult(itemPayload),
      );
      final FunctionResponseScheduling? effectiveScheduling =
          schedulingOverride ?? tool.responseScheduling;
      if (effectiveScheduling != null && part.functionResponse != null) {
        part.functionResponse!.scheduling = effectiveScheduling;
      }
      final Content content = Content(role: 'user', parts: <Part>[part]);
      invocationContext.liveRequestQueue!.sendContent(content, partial: true);
    },
    onError: (Object error, StackTrace stackTrace) {
      if (identical(streamingMap[tool.name], legacyEntry)) {
        streamingMap.remove(tool.name);
      }
      setStreamCanceller(null);
      if (!streamDone.isCompleted) {
        if (isCancelled()) {
          streamDone.complete();
        } else {
          streamDone.completeError(error, stackTrace);
        }
      }
    },
    onDone: () {
      if (identical(streamingMap[tool.name], legacyEntry)) {
        streamingMap.remove(tool.name);
      }
      setStreamCanceller(null);
      if (!streamDone.isCompleted) {
        streamDone.complete();
      }
    },
    cancelOnError: true,
  );

  if (isCancelled()) {
    await cancelStream();
    return;
  }
  await streamDone.future;
}

/// Runs one live [functionCall] in its own background task and pushes its
/// finished [Event] onto [functionResponseQueue].
void launchFunctionCallLive({
  required InvocationContext invocationContext,
  required FunctionCall functionCall,
  required Map<String, BaseTool> toolsDict,
  required LlmAgent agent,
  required LiveFunctionResponseQueue functionResponseQueue,
  String? liveSessionId,
}) {
  final String toolName = functionCall.name;
  final String callId =
      (functionCall.id != null && functionCall.id!.isNotEmpty)
      ? functionCall.id!
      : generateClientFunctionCallId();
  functionCall.id ??= callId;

  final Map<String, dynamic> functionArgs = Map<String, dynamic>.from(
    functionCall.args,
  );
  bool callCancelled = false;
  final AdkAbortSignal callAbortSignal = AdkAbortSignal();
  Future<void> Function()? cancelActiveStream;

  bool isCancelled() =>
      callCancelled || callAbortSignal.aborted || invocationContext.isAborted;

  Future<void> onCancel() async {
    callCancelled = true;
    callAbortSignal.abort('Live background tool call cancelled');
    final Future<void> Function()? streamCancel = cancelActiveStream;
    cancelActiveStream = null;
    if (streamCancel != null) {
      await streamCancel();
    }
  }

  final BaseTool? knownTool = toolsDict[toolName];
  final bool staticIsStreaming = isLiveStreamingTool(knownTool);
  final LiveRequestQueue? inputStream = staticIsStreaming
      ? _newLiveInputStream(knownTool)
      : null;

  final Completer<void> taskCompleter = Completer<void>();
  ActiveBackgroundTool currentEntry = ActiveBackgroundTool(
    toolName: toolName,
    functionCallId: callId,
    task: taskCompleter.future,
    isGenerator: staticIsStreaming,
    inputStream: inputStream,
    arguments: Map<String, dynamic>.from(functionArgs),
    onCancel: onCancel,
  );
  _backgroundTaskDone[currentEntry] = false;
  invocationContext.activeBackgroundTools[callId] = currentEntry;

  unawaited(() async {
    final int spanStartUnixNano = DateTime.now().microsecondsSinceEpoch * 1000;
    BaseTool? resolvedToolForSpan;
    bool pendingResponseEmitted = false;

    void recordLiveToolSpan(
      BaseTool spanTool,
      Event? responseEvent, {
      Object? error,
      String? errorType,
    }) {
      tracer.inSpan('execute_tool ${spanTool.name}', (TraceSpanRecord span) {
        span.startTimeUnixNano = spanStartUnixNano;
        span.endTimeUnixNano = DateTime.now().microsecondsSinceEpoch * 1000;
        traceToolCall(
          spanTool,
          functionArgs,
          responseEvent,
          error: error,
          errorType: errorType,
          span: span,
        );
      });
    }

    try {
      final ToolContext toolContext = Context(
        invocationContext,
        functionCallId: callId,
      );

      BaseTool tool;
      try {
        if (toolName == 'stop_streaming' &&
            !toolsDict.containsKey('stop_streaming') &&
            functionArgs.containsKey('function_name')) {
          tool = _StopStreamingTool();
        } else {
          tool = _getTool(functionCall, toolsDict);
        }
        resolvedToolForSpan = tool;
      } catch (error) {
        if (isCancelled()) {
          return;
        }
        final Exception exception = error is Exception
            ? error
            : Exception(error.toString());
        final BaseTool missing = _MissingTool(toolName);
        final Map<String, dynamic>? callbackResponse =
            await _runOnToolErrorCallbacks(
              invocationContext: invocationContext,
              agent: agent,
              tool: missing,
              toolArgs: functionArgs,
              toolContext: toolContext,
              error: exception,
            );
        if (isCancelled()) {
          return;
        }
        final Map<String, dynamic> onError =
            callbackResponse ??
            _buildToolNotFoundResponse(missing.name, toolsDict);
        final Event missingEvent = _buildResponseEvent(
          tool: missing,
          functionResult: onError,
          toolContext: toolContext,
          invocationContext: invocationContext,
        )..liveSessionId = liveSessionId;
        recordLiveToolSpan(
          missing,
          missingEvent,
          error: callbackResponse == null ? exception : null,
          errorType: callbackResponse != null
              ? missing.detectErrorInResponse(onError)
              : null,
        );
        functionResponseQueue.putNowait(missingEvent);
        return;
      }

      if (isLiveStreamingTool(tool)) {
        Map<String, dynamic>? functionResponse =
            await _runLiveBeforeToolCallbacks(
              invocationContext: invocationContext,
              agent: agent,
              tool: tool,
              functionArgs: functionArgs,
              toolContext: toolContext,
              isCancelled: isCancelled,
            );
        if (isCancelled()) {
          return;
        }

        bool shouldStartStream = false;
        Object? rawResult = functionResponse;
        if (functionResponse == null) {
          final bool requiresConfirmation = await tool.checkRequireConfirmation(
            functionArgs,
            toolContext,
          );
          if (isCancelled()) {
            return;
          }
          if (requiresConfirmation) {
            final ToolConfirmation? confirmation = toolContext.toolConfirmation;
            if (confirmation == null) {
              toolContext.requestConfirmation(
                hint: tool.getConfirmationHint(functionArgs, toolContext),
              );
              toolContext.actions.skipSummarization = true;
              functionResponse = <String, dynamic>{
                'error':
                    'This tool call requires confirmation, please approve or reject.',
              };
            } else if (confirmation.confirmed != true) {
              functionResponse = <String, dynamic>{
                'error': 'This tool call is rejected.',
              };
            }
          }
        }

        if (functionResponse == null) {
          if (invocationContext.liveRequestQueue != null &&
              await _deduplicateOrRestartLiveStreamingTool(
                invocationContext: invocationContext,
                toolName: tool.name,
                functionArgs: functionArgs,
                excludeCallId: callId,
              )) {
            functionResponse = <String, dynamic>{
              'status': 'The function is already running and streaming results.',
            };
            rawResult = functionResponse;
          }
        }

        if (functionResponse == null) {
          shouldStartStream = true;
          functionResponse = _pendingStreamingResponse();
          rawResult = functionResponse;
        }

        final Map<String, dynamic>? finalPendingResponse =
            await _runLiveAfterToolCallbacks(
              invocationContext: invocationContext,
              agent: agent,
              tool: tool,
              functionArgs: functionArgs,
              toolContext: toolContext,
              functionResponse: functionResponse,
              isCancelled: isCancelled,
            );
        if (isCancelled() || finalPendingResponse == null) {
          return;
        }

        final Event pendingEvent = _buildResponseEvent(
          tool: tool,
          functionResult: finalPendingResponse,
          toolContext: toolContext,
          invocationContext: invocationContext,
          rawResult: identical(finalPendingResponse, functionResponse)
              ? rawResult
              : finalPendingResponse,
        )..liveSessionId = liveSessionId;
        _applyResponseScheduling(pendingEvent, tool);
        recordLiveToolSpan(
          tool,
          pendingEvent,
          errorType: tool.detectErrorInResponse(finalPendingResponse),
        );
        pendingResponseEmitted = true;
        functionResponseQueue.putNowait(pendingEvent);

        if (shouldStartStream && !isCancelled()) {
          final LiveRequestQueue? liveRequestQueue =
              invocationContext.liveRequestQueue;
          if (liveRequestQueue == null) {
            throw StateError('Streaming tools require a live request queue.');
          }
          final Object? streamOrPayload = await _awaitLiveToolRunWithAbort(
            invocationContext,
            callAbortSignal,
            () => tool.run(args: functionArgs, toolContext: toolContext),
          );
          if (isCancelled()) {
            return;
          }
          if (streamOrPayload is Stream) {
            await _pumpLiveStreamResult(
              invocationContext: invocationContext,
              tool: tool,
              callId: callId,
              functionArgs: functionArgs,
              stream: streamOrPayload,
              isCancelled: isCancelled,
              setStreamCanceller: (Future<void> Function()? fn) {
                cancelActiveStream = fn;
              },
              functionResponseQueue: functionResponseQueue,
            );
          } else {
            final Part part = Part.fromFunctionResponse(
              name: tool.name,
              id: callId,
              response: _normalizeFunctionResult(streamOrPayload),
            );
            if (tool.responseScheduling != null &&
                part.functionResponse != null) {
              part.functionResponse!.scheduling = tool.responseScheduling;
            }
            liveRequestQueue.sendContent(
              Content(role: 'user', parts: <Part>[part]),
              partial: false,
            );
          }
        }
        return;
      }

      // Non-streaming tool execution path (also handles dynamic Stream returns).
      Map<String, dynamic>? functionResponse =
          await _runLiveBeforeToolCallbacks(
            invocationContext: invocationContext,
            agent: agent,
            tool: tool,
            functionArgs: functionArgs,
            toolContext: toolContext,
            isCancelled: isCancelled,
          );
      if (isCancelled()) {
        return;
      }

      Object? rawResult = functionResponse;
      Stream<Object?>? dynamicStream;

      if (functionResponse == null) {
        try {
          if (isCancelled()) {
            _clearPendingToolInterrupts(toolContext);
            await notifyToolCancelled(
              invocationContext: invocationContext,
              agent: agent,
              tool: tool,
              toolArgs: functionArgs,
              toolContext: toolContext,
            );
            return;
          }

          final bool requiresConfirmation = await tool.checkRequireConfirmation(
            functionArgs,
            toolContext,
          );
          if (requiresConfirmation) {
            final ToolConfirmation? confirmation = toolContext.toolConfirmation;
            if (confirmation == null) {
              toolContext.requestConfirmation(
                hint: tool.getConfirmationHint(functionArgs, toolContext),
              );
              toolContext.actions.skipSummarization = true;
              functionResponse = <String, dynamic>{
                'error':
                    'This tool call requires confirmation, please approve or reject.',
              };
            } else if (confirmation.confirmed != true) {
              functionResponse = <String, dynamic>{
                'error': 'This tool call is rejected.',
              };
            }
          }

          if (functionResponse == null) {
            final Object? result;
            if (toolName == 'stop_streaming' &&
                functionArgs.containsKey('function_name')) {
              final Object? rawFunctionName = functionArgs['function_name'];
              if (rawFunctionName is! String) {
                throw ArgumentError(
                  'stop_streaming requires a string function_name.',
                );
              }
              result = await _stopStreamingTools(
                invocationContext,
                rawFunctionName,
              );
            } else {
              result = await _awaitLiveToolRunWithAbort(
                invocationContext,
                callAbortSignal,
                () => tool.run(args: functionArgs, toolContext: toolContext),
              );
            }

            if (isCancelled()) {
              _clearPendingToolInterrupts(toolContext);
              await notifyToolCancelled(
                invocationContext: invocationContext,
                agent: agent,
                tool: tool,
                toolArgs: functionArgs,
                toolContext: toolContext,
              );
              return;
            }

            if (result is Stream) {
              if (invocationContext.liveRequestQueue != null &&
                  await _deduplicateOrRestartLiveStreamingTool(
                    invocationContext: invocationContext,
                    toolName: tool.name,
                    functionArgs: functionArgs,
                    excludeCallId: callId,
                  )) {
                functionResponse = <String, dynamic>{
                  'status':
                      'The function is already running and streaming results.',
                };
                rawResult = functionResponse;
              } else {
                dynamicStream = result;
                currentEntry = ActiveBackgroundTool(
                  toolName: toolName,
                  functionCallId: callId,
                  task: taskCompleter.future,
                  isGenerator: true,
                  inputStream: inputStream,
                  arguments: Map<String, dynamic>.from(functionArgs),
                  onCancel: onCancel,
                );
                _backgroundTaskDone[currentEntry] = false;
                invocationContext.activeBackgroundTools[callId] = currentEntry;
                functionResponse = _pendingStreamingResponse();
                rawResult = functionResponse;
              }
            } else {
              rawResult = result;
              functionResponse =
                  (tool.isLongRunning || tool.defersResponse) && result == null
                  ? <String, dynamic>{}
                  : _normalizeFunctionResult(result);
            }
          }
        } catch (error) {
          _clearPendingToolInterrupts(toolContext);
          if (error is AdkAbortException || isCancelled()) {
            await notifyToolCancelled(
              invocationContext: invocationContext,
              agent: agent,
              tool: tool,
              toolArgs: functionArgs,
              toolContext: toolContext,
              cancelled: error is Exception
                  ? error
                  : Exception(error.toString()),
            );
            return;
          }
          final Exception exception = error is Exception
              ? error
              : Exception(error.toString());
          final Map<String, dynamic>? handled = await _runOnToolErrorCallbacks(
            invocationContext: invocationContext,
            agent: agent,
            tool: tool,
            toolArgs: functionArgs,
            toolContext: toolContext,
            error: exception,
          );
          if (handled == null) {
            rethrow;
          }
          functionResponse = handled;
          rawResult = handled;
        }
      }

      final Map<String, dynamic>? finalResponse =
          await _runLiveAfterToolCallbacks(
            invocationContext: invocationContext,
            agent: agent,
            tool: tool,
            functionArgs: functionArgs,
            toolContext: toolContext,
            functionResponse: functionResponse,
            isCancelled: isCancelled,
          );
      if (isCancelled() || finalResponse == null) {
        return;
      }

      if ((tool.isLongRunning || tool.defersResponse) &&
          finalResponse.isEmpty &&
          dynamicStream == null) {
        recordLiveToolSpan(tool, null);
        return;
      }

      final Event responseEvent = _buildResponseEvent(
        tool: tool,
        functionResult: finalResponse,
        toolContext: toolContext,
        invocationContext: invocationContext,
        rawResult: identical(finalResponse, functionResponse)
            ? rawResult
            : finalResponse,
      )..liveSessionId = liveSessionId;
      _applyResponseScheduling(responseEvent, tool);
      recordLiveToolSpan(
        tool,
        responseEvent,
        errorType: tool.detectErrorInResponse(finalResponse),
      );
      pendingResponseEmitted = true;
      functionResponseQueue.putNowait(responseEvent);

      if (dynamicStream != null && !isCancelled()) {
        await _pumpLiveStreamResult(
          invocationContext: invocationContext,
          tool: tool,
          callId: callId,
          functionArgs: functionArgs,
          stream: dynamicStream,
          isCancelled: isCancelled,
          setStreamCanceller: (Future<void> Function()? fn) {
            cancelActiveStream = fn;
          },
          functionResponseQueue: functionResponseQueue,
        );
      }
    } catch (error, stackTrace) {
      if (isCancelled() || error is AdkAbortException) {
        return;
      }
      // Avoid crashing stateful live sessions when tools fail. Instead, log and
      // emit an error response so that the failure isn't silent.
      developer.log(
        'Error running live function call $toolName ($callId): $error',
        name: 'adk_dart.live_caller',
        error: error,
        stackTrace: stackTrace,
      );
      final Event errorEvent = _buildLiveInternalErrorResponseEvent(
        invocationContext: invocationContext,
        toolName: toolName,
        functionCallId: callId,
        liveSessionId: liveSessionId,
        scheduling: toolsDict[toolName]?.responseScheduling,
      );
      if (!pendingResponseEmitted) {
        recordLiveToolSpan(
          resolvedToolForSpan ?? _MissingTool(toolName),
          errorEvent,
          error: error,
        );
        functionResponseQueue.putNowait(errorEvent);
      } else if (invocationContext.liveRequestQueue != null &&
          errorEvent.content != null) {
        invocationContext.liveRequestQueue!.sendContent(
          errorEvent.content!,
          partial: false,
        );
      } else {
        functionResponseQueue.putNowait(errorEvent);
      }
    } finally {
      if (identical(
        invocationContext.activeBackgroundTools[callId],
        currentEntry,
      )) {
        invocationContext.activeBackgroundTools.remove(callId);
      }
      inputStream?.close();
      _backgroundTaskDone[currentEntry] = true;
      if (!taskCompleter.isCompleted) {
        taskCompleter.complete();
      }
    }
  }());
}

/// Launches every function call in [functionCallEvent] in its own background
/// task and queues each call's response event onto [functionResponseQueue] as
/// it finishes.
void launchFunctionCallsLive(
  InvocationContext invocationContext,
  Event functionCallEvent,
  Map<String, BaseTool> toolsDict,
  LiveFunctionResponseQueue functionResponseQueue,
) {
  if (functionCallEvent.partial == true) {
    return;
  }
  final BaseAgent baseAgent = invocationContext.agent;
  if (baseAgent is! LlmAgent) {
    return;
  }
  for (final FunctionCall functionCall
      in functionCallEvent.getFunctionCalls()) {
    launchFunctionCallLive(
      invocationContext: invocationContext,
      functionCall: functionCall,
      toolsDict: toolsDict,
      agent: baseAgent,
      functionResponseQueue: functionResponseQueue,
      liveSessionId: functionCallEvent.liveSessionId,
    );
  }
}

/// Deprecated alias for [waitForToolCallsToFinish].
@Deprecated('Use waitForToolCallsToFinish instead.')
Future<void> waitForLiveToolCalls(
  InvocationContext invocationContext, {
  Duration timeout = defaultLiveToolFinishTimeout,
}) {
  return waitForToolCallsToFinish(invocationContext, timeout: timeout);
}

/// Waits up to [timeout] for running non-streaming background tool calls on
/// [invocationContext] to finish.
///
/// Streaming calls (`isGenerator == true`) run until stopped, so they are not
/// waited for. Calls still running after [timeout] are logged and left for
/// [stopBackgroundToolTasks] to cancel.
Future<void> waitForToolCallsToFinish(
  InvocationContext invocationContext, {
  Duration timeout = defaultLiveToolFinishTimeout,
}) async {
  final List<ActiveBackgroundTool> running = <ActiveBackgroundTool>[
    for (final ActiveBackgroundTool active
        in invocationContext.activeBackgroundTools.values)
      if (!active.isGenerator &&
          active.task != null &&
          _backgroundTaskDone[active] != true)
        active,
  ];
  if (running.isEmpty) {
    return;
  }

  final Completer<void> timeoutCompleter = Completer<void>();
  final Timer timer = Timer(timeout, () {
    if (!timeoutCompleter.isCompleted) {
      timeoutCompleter.complete();
    }
  });
  try {
    await Future.any<void>(<Future<void>>[
      Future.wait<void>(
        running.map(
          (ActiveBackgroundTool active) =>
              active.task!.then<void>((_) {}, onError: (Object _) {}),
        ),
      ),
      timeoutCompleter.future,
    ]);
  } finally {
    timer.cancel();
  }

  final List<ActiveBackgroundTool> stillRunning = <ActiveBackgroundTool>[
    for (final ActiveBackgroundTool active in running)
      if (invocationContext.activeBackgroundTools.containsKey(
            active.functionCallId,
          ) &&
          _backgroundTaskDone[active] != true)
        active,
  ];
  if (stillRunning.isNotEmpty) {
    final String summary = stillRunning
        .map(
          (ActiveBackgroundTool a) => '${a.toolName} (${a.functionCallId})',
        )
        .join(', ');
    developer.log(
      'Tool calls still running after ${timeout.inMilliseconds / 1000.0} '
      'seconds will be cancelled: $summary',
      name: 'adk_dart.live_flow',
      level: 900,
    );
  }
}

/// Cancels all running background tool tasks registered on [invocationContext].
Future<void> stopBackgroundToolTasks(
  InvocationContext invocationContext,
) async {
  final List<ActiveBackgroundTool> activeTools = invocationContext
      .activeBackgroundTools
      .values
      .toList(growable: false);
  if (activeTools.isEmpty) {
    return;
  }
  for (final ActiveBackgroundTool active in activeTools) {
    try {
      await active.onCancel?.call();
    } catch (_) {}
    active.inputStream?.close();
  }
  final List<Future<void>> tasks = <Future<void>>[
    for (final ActiveBackgroundTool active in activeTools)
      if (active.task != null && _backgroundTaskDone[active] != true)
        active.task!.then<void>((_) {}, onError: (Object _) {}),
  ];
  if (tasks.isNotEmpty) {
    final Timer shutdownTimer = Timer(_liveToolShutdownTimeout, () {});
    try {
      await Future.any<void>(<Future<void>>[
        Future.wait<void>(tasks),
        Future<void>.delayed(_liveToolShutdownTimeout),
      ]);
    } finally {
      shutdownTimer.cancel();
    }
  }
  invocationContext.activeBackgroundTools.clear();
}
