/// LLM flow pipeline components and processors.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:developer' as developer;

import '../../agents/abort_signal.dart';
import '../../agents/base_agent.dart';
import '../../agents/callback_context.dart';
import '../../agents/context.dart';
import '../../agents/invocation_context.dart';
import '../../agents/live_request_queue.dart';
import '../../agents/llm_agent.dart';
import '../../agents/readonly_context.dart';
import '../../agents/run_config.dart';
import '../../auth/auth_credential.dart';
import '../../auth/auth_handler.dart';
import '../../auth/auth_tool.dart';
import '../../auth/credential_manager.dart';
import '../../events/event.dart';
import '../../events/event_actions.dart';
import '../../features/_feature_registry.dart';
import '../../live/cascade_live_connection.dart' show LiveTranscription;
import '../../live/context_updater.dart';
import '../../models/base_llm.dart';
import '../../models/base_llm_connection.dart';
import '../../models/conformance_replay_llm.dart';
import '../../plugins/base_plugin.dart';
import '../../plugins/conformance/conformance_recordings_schema.dart';
import '../../platform/time.dart';
import '../../models/llm_request.dart';
import '../../models/llm_response.dart';
import '../../tools/base_tool.dart';
import '../../tools/base_toolset.dart';
import '../../tools/tool_context.dart';
import '../../types/content.dart';
import '_model_resolution.dart';
import 'agent_transfer.dart';
import 'audio_cache_manager.dart';
import 'contents.dart' show addInstructionsToUserContent;
import 'functions.dart' as flow_functions;
import 'instructions.dart' show labelDynamicInstruction;
import 'output_schema_processor.dart' as output_schema;
import 'persist_barrier.dart';
import 'resume.dart';

Future<bool> _routesIntoContents(
  InvocationContext invocationContext, [
  LlmRequest? llmRequest,
]) async {
  if (invocationContext.liveRequestQueue != null) {
    return false;
  }
  final RunConfig? runConfig = invocationContext.runConfig;
  if (runConfig != null && runConfig.supportCfc) {
    return false;
  }
  final BaseAgent agent = invocationContext.agent;
  if (agent is LlmAgent && suppliesModel(agent)) {
    final BaseLlm model = await resolveModelAsync(
      agent,
      invocationContext,
      llmRequest: llmRequest,
    );
    return model.supportsDynamicInstructionRouting;
  }
  return true;
}

/// Finalizes and resolves tool-contributed dynamic instructions on [llmRequest].
Future<void> finalizeDynamicInstructions(
  InvocationContext invocationContext,
  LlmRequest llmRequest,
) async {
  if (llmRequest.dynamicInstructions.isEmpty) {
    return;
  }

  final String combinedText = llmRequest.dynamicInstructions.join('\n\n');

  // Check routing support first: isFeatureEnabled warns while experimental.
  if (await _routesIntoContents(invocationContext, llmRequest) &&
      isFeatureEnabled(FeatureName.dynamicInstructionRouting)) {
    final Content instructionContent = Content(
      role: 'user',
      parts: <Part>[Part.text(labelDynamicInstruction(combinedText))],
    );
    await addInstructionsToUserContent(
      invocationContext,
      llmRequest,
      <Content>[instructionContent],
    );
  } else {
    llmRequest.appendInstructions(<String>[combinedText]);
  }

  llmRequest.clearDynamicInstructions();
}

/// Request processor that folds tool-contributed dynamic instructions into the
/// request after tools have been resolved.
class DynamicInstructionsLlmRequestProcessor extends BaseLlmRequestProcessor {
  /// Creates a dynamic instructions request processor.
  DynamicInstructionsLlmRequestProcessor();

  @override
  String get name => 'dynamic_instructions';

  @override
  Stream<Event> runAsync(
    InvocationContext context,
    LlmRequest request,
  ) async* {
    await finalizeDynamicInstructions(context, request);
  }
}

class _ToolsetAuthLlmRequestProcessor extends BaseLlmRequestProcessor {
  _ToolsetAuthLlmRequestProcessor(this._flow);

  final BaseLlmFlow _flow;

  @override
  String get name => 'toolset_auth';

  @override
  Stream<Event> runAsync(
    InvocationContext context,
    LlmRequest request,
  ) => _flow._resolveToolsetAuth(context);
}

class _AgentToolsLlmRequestProcessor extends BaseLlmRequestProcessor {
  _AgentToolsLlmRequestProcessor(this._flow);

  final BaseLlmFlow _flow;

  @override
  String get name => 'agent_tools';

  @override
  Stream<Event> runAsync(
    InvocationContext context,
    LlmRequest request,
  ) async* {
    await _flow._processAgentTools(context, request);
  }
}

/// Contract for preprocessing a model request into emitted events.
abstract class BaseLlmRequestProcessor {
  /// Stable identifier for this processor within a flow's request pipeline.
  ///
  /// Defaults to `''` for anonymous processors (which cannot be looked up by
  /// name), while mapping built-in processors that are defined outside this
  /// library.
  String get name => switch (runtimeType.toString()) {
    'AuthLlmRequestProcessor' => 'auth',
    'RequestConfirmationLlmRequestProcessor' => 'request_confirmation',
    'IdentityLlmRequestProcessor' => 'identity',
    'CompactionRequestProcessor' => 'compaction',
    'OutputSchemaRequestProcessor' => 'output_schema',
    _ => '',
  };

  /// Runs the processor with [context] and mutable [request].
  Stream<Event> runAsync(InvocationContext context, LlmRequest request);
}

/// Contract for postprocessing a model response into emitted events.
abstract class BaseLlmResponseProcessor {
  /// Stable identifier for this processor within `responseProcessors`.
  String get name => '';

  /// Runs the processor with [context] and [response].
  Stream<Event> runAsync(InvocationContext context, LlmResponse response);
}

const int _defaultMaxReconnectAttempts = 5;

class _LiveReconnectRequested implements Exception {
  _LiveReconnectRequested([this.reason]);

  final Object? reason;
}

class _LiveSessionRestartRequested implements Exception {
  const _LiveSessionRestartRequested();
}

class _MergedLiveStreamEntry {
  _MergedLiveStreamEntry(this.event, this.handled);

  final Event event;
  final Completer<void> handled;
}

class _MergedLiveEntryQueue {
  final Queue<_MergedLiveStreamEntry?> _entries =
      Queue<_MergedLiveStreamEntry?>();
  Completer<void>? _waiter;

  void push(_MergedLiveStreamEntry? entry) {
    _entries.addLast(entry);
    final Completer<void>? waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) {
      _waiter = null;
      waiter.complete();
    }
  }

  Future<_MergedLiveStreamEntry?> pop() async {
    while (_entries.isEmpty) {
      await (_waiter ??= Completer<void>()).future;
    }
    return _entries.removeFirst();
  }
}

/// Core LLM flow coordinator for request/response processing and tool loops.
class BaseLlmFlow {
  /// Creates a base LLM flow.
  BaseLlmFlow();

  /// Request processors applied before model generation.
  final List<BaseLlmRequestProcessor> requestProcessors =
      <BaseLlmRequestProcessor>[];

  /// Tool-resolution request processors run immediately after [requestProcessors].
  late final List<BaseLlmRequestProcessor> toolRequestProcessors =
      <BaseLlmRequestProcessor>[
        _ToolsetAuthLlmRequestProcessor(this),
        _AgentToolsLlmRequestProcessor(this),
        DynamicInstructionsLlmRequestProcessor(),
      ];

  /// Response processors applied after model generation.
  final List<BaseLlmResponseProcessor> responseProcessors =
      <BaseLlmResponseProcessor>[];

  List<List<BaseLlmRequestProcessor>> _requestProcessorLists() {
    return <List<BaseLlmRequestProcessor>>[
      requestProcessors,
      toolRequestProcessors,
    ];
  }

  /// Returns the request processors configured on this flow in execution order.
  Iterable<BaseLlmRequestProcessor> iterRequestProcessors() =>
      _iterRequestProcessors();

  Iterable<BaseLlmRequestProcessor> _iterRequestProcessors() sync* {
    for (final List<BaseLlmRequestProcessor> processors
        in _requestProcessorLists()) {
      yield* processors;
    }
  }

  (List<BaseLlmRequestProcessor>, int) _locateRequestProcessor(String name) {
    if (name.isEmpty) {
      throw ArgumentError.value(
        name,
        'name',
        'Processor name must be non-empty; anonymous processors cannot be '
            'looked up by name.',
      );
    }

    final List<(List<BaseLlmRequestProcessor>, int)> matches =
        <(List<BaseLlmRequestProcessor>, int)>[];
    for (final List<BaseLlmRequestProcessor> processors
        in _requestProcessorLists()) {
      for (int i = 0; i < processors.length; i += 1) {
        if (processors[i].name == name) {
          matches.add((processors, i));
        }
      }
    }

    if (matches.isEmpty) {
      final List<String> available =
          _iterRequestProcessors()
              .map((BaseLlmRequestProcessor p) => p.name)
              .where((String n) => n.isNotEmpty)
              .toList()
            ..sort();
      throw ArgumentError.value(
        name,
        'name',
        "No request processor named '$name'. Available names: $available.",
      );
    }

    if (matches.length > 1) {
      throw ArgumentError.value(
        name,
        'name',
        "Found ${matches.length} request processors named '$name'; the name "
            'is ambiguous.',
      );
    }

    return matches.first;
  }

  void _rejectDuplicateName(BaseLlmRequestProcessor processor) {
    if (processor.name.isNotEmpty &&
        _iterRequestProcessors().any(
          (BaseLlmRequestProcessor p) => p.name == processor.name,
        )) {
      throw ArgumentError(
        "A request processor named '${processor.name}' already exists; "
        'cannot insert duplicate name.',
      );
    }
  }

  /// Returns the request processor with [name].
  BaseLlmRequestProcessor getRequestProcessor(String name) {
    final (List<BaseLlmRequestProcessor> processors, int index) =
        _locateRequestProcessor(name);
    return processors[index];
  }

  /// Replaces the named request processor in-place and returns the old one.
  BaseLlmRequestProcessor replaceRequestProcessor(
    String name,
    BaseLlmRequestProcessor replacement,
  ) {
    final (List<BaseLlmRequestProcessor> processors, int index) =
        _locateRequestProcessor(name);
    if (replacement.name != name) {
      _rejectDuplicateName(replacement);
    }
    final BaseLlmRequestProcessor oldProcessor = processors[index];
    processors[index] = replacement;
    return oldProcessor;
  }

  /// Inserts [processor] immediately before [targetName].
  void insertRequestProcessorBefore(
    String targetName,
    BaseLlmRequestProcessor processor,
  ) {
    final (List<BaseLlmRequestProcessor> processors, int index) =
        _locateRequestProcessor(targetName);
    _rejectDuplicateName(processor);
    processors.insert(index, processor);
  }

  /// Inserts [processor] immediately after [targetName].
  void insertRequestProcessorAfter(
    String targetName,
    BaseLlmRequestProcessor processor,
  ) {
    final (List<BaseLlmRequestProcessor> processors, int index) =
        _locateRequestProcessor(targetName);
    _rejectDuplicateName(processor);
    processors.insert(index + 1, processor);
  }

  /// Removes and returns the named request processor.
  BaseLlmRequestProcessor removeRequestProcessor(String name) {
    final (List<BaseLlmRequestProcessor> processors, int index) =
        _locateRequestProcessor(name);
    return processors.removeAt(index);
  }

  /// Cache manager used for live audio blob handling.
  final AudioCacheManager audioCacheManager = AudioCacheManager();

  /// Realtime cache manager used for live audio and media blob handling.
  RealtimeCacheManager get realtimeCacheManager => audioCacheManager;

  /// Maximum time a normally ending live run waits for running non-streaming
  /// tool calls to finish before cancelling them.
  Duration liveToolFinishTimeout = flow_functions.defaultLiveToolFinishTimeout;

  /// Optional delay before closing the parent connection on live agent handoff.
  Duration liveTransferAgentDelay = Duration.zero;

  /// Optional delay before ending a live run on `task_completed`.
  Duration liveTaskCompletionDelay = Duration.zero;

  /// Merges live [modelEvents] and [functionResponseQueue] into a single
  /// backpressured stream without reading ahead or losing queued responses on
  /// connection drop or reconnect.
  Stream<Event> mergeFunctionResponses(
    Stream<Event> modelEvents,
    flow_functions.LiveFunctionResponseQueue functionResponseQueue,
  ) async* {
    final _MergedLiveEntryQueue merged = _MergedLiveEntryQueue();
    final StreamIterator<Event> modelIterator = StreamIterator<Event>(
      modelEvents,
    );
    final Completer<void> stopAllSignal = Completer<void>();
    final Completer<void> stopFunctionSignal = Completer<void>();
    bool stopAll = false;
    bool stopFunction = false;
    bool modelIteratorCancelled = false;
    bool modelPumpDone = false;
    Object? modelPumpError;
    StackTrace? modelPumpStackTrace;

    Future<void> cancelModelIteratorOnce() {
      if (modelIteratorCancelled) {
        return Future<void>.value();
      }
      modelIteratorCancelled = true;
      return modelIterator.cancel();
    }

    Future<void> stopFunctionPumpOnce(Future<void> functionPumpFuture) async {
      stopFunction = true;
      if (!stopFunctionSignal.isCompleted) {
        stopFunctionSignal.complete();
      }
      await functionPumpFuture;
    }

    final Future<void> modelPumpFuture = () async {
      try {
        while (!stopAll) {
          final bool hasNext = await modelIterator.moveNext();
          if (!hasNext || stopAll) {
            break;
          }
          final Completer<void> handled = Completer<void>();
          merged.push(_MergedLiveStreamEntry(modelIterator.current, handled));
          await Future.any<void>(<Future<void>>[
            handled.future,
            stopAllSignal.future,
          ]);
        }
      } catch (error, stackTrace) {
        if (!stopAll) {
          modelPumpError = error;
          modelPumpStackTrace = stackTrace;
        }
      } finally {
        modelPumpDone = true;
        merged.push(null);
        await cancelModelIteratorOnce();
      }
    }();

    final Future<void> functionPumpFuture = () async {
      while (!stopAll && !stopFunction) {
        if (functionResponseQueue.isEmpty) {
          await Future.any<void>(<Future<void>>[
            functionResponseQueue.waitForItem(),
            stopFunctionSignal.future,
            stopAllSignal.future,
          ]);
          if (stopAll || stopFunction) {
            break;
          }
          if (functionResponseQueue.isEmpty) {
            continue;
          }
        }
        final Event result = functionResponseQueue.getNowait();
        final Completer<void> handled = Completer<void>();
        merged.push(_MergedLiveStreamEntry(result, handled));
        try {
          await Future.any<void>(<Future<void>>[
            handled.future,
            stopFunctionSignal.future,
            stopAllSignal.future,
          ]);
        } finally {
          if (!handled.isCompleted) {
            functionResponseQueue.putFrontNowait(result);
          }
        }
        if (!handled.isCompleted) {
          break;
        }
      }
    }();

    try {
      while (true) {
        final _MergedLiveStreamEntry? entry = await merged.pop();
        if (entry == null || modelPumpDone) {
          break;
        }
        try {
          yield entry.event;
        } finally {
          if (!entry.handled.isCompleted) {
            entry.handled.complete();
          }
        }
        await Future<void>.delayed(Duration.zero);
      }

      await stopFunctionPumpOnce(functionPumpFuture);
      if (modelPumpError == null) {
        while (functionResponseQueue.isNotEmpty) {
          yield functionResponseQueue.getNowait();
        }
      } else {
        Error.throwWithStackTrace(modelPumpError!, modelPumpStackTrace!);
      }
    } finally {
      stopAll = true;
      stopFunction = true;
      if (!stopFunctionSignal.isCompleted) {
        stopFunctionSignal.complete();
      }
      if (!stopAllSignal.isCompleted) {
        stopAllSignal.complete();
      }
      await cancelModelIteratorOnce();
      await Future.wait<void>(<Future<void>>[
        modelPumpFuture,
        functionPumpFuture,
      ]);
    }
  }

  /// Runs the flow in live mode when a live queue is available.
  Stream<Event> runLive(InvocationContext context) async* {
    if (context.isAborted) {
      return;
    }

    final LiveRequestQueue? liveQueue = context.liveRequestQueue;
    if (liveQueue == null) {
      await for (final Event event in runAsync(context)) {
        yield event;
      }
      return;
    }

    final LlmRequest request = LlmRequest();
    final BaseLlm llm = await _getFlowLlm(context, request);
    if (!_supportsLiveConnect(llm)) {
      try {
        await for (final Event event in _runLiveFallback(context, liveQueue)) {
          yield event;
        }
      } finally {
        context.liveRequestQueue?.close();
        await flow_functions.stopBackgroundToolTasks(context);
      }
      return;
    }

    final flow_functions.LiveFunctionResponseQueue functionResponseQueue =
        flow_functions.LiveFunctionResponseQueue();
    bool keepLiveQueueOpen = false;

    Stream<Event> finishInFlightCalls() async* {
      await flow_functions.waitForToolCallsToFinish(
        context,
        timeout: liveToolFinishTimeout,
      );
      while (functionResponseQueue.isNotEmpty) {
        yield functionResponseQueue.getNowait();
      }
    }

    try {
      try {
        await for (final Event event in _preprocessAsync(
          context,
          request,
          live: true,
        )) {
          if (context.isAborted) {
            return;
          }
          yield event;
        }
        if (context.endInvocation || context.isAborted) {
          return;
        }
        if (context.agent is LlmAgent) {
          request.model = hasConformanceReplayConfig(context)
              ? (await resolveModelAsync(
                  context.agent as LlmAgent,
                  context,
                  live: true,
                  llmRequest: request,
                )).model
              : llm.model;
        }

        int reconnectAttempts = 0;
        while (true) {
          _applyLiveSessionResumptionHandle(context, request);
          _applyLiveInitialHistoryConfig(context, request);

          final BaseLlmConnection connection;
          try {
            connection = _connectLive(llm, request);
          } on UnimplementedError {
            if (reconnectAttempts > 0) {
              rethrow;
            }
            await for (final Event event in _runLiveFallback(
              context,
              liveQueue,
            )) {
              yield event;
            }
            return;
          }
          final Completer<void> stopSending = Completer<void>();
          Future<void>? sendTask;
          Future<void>? closeTask;
          bool closedByClient = false;

          Future<void> closeConnectionOnce() {
            closeTask ??= connection.close();
            return closeTask!;
          }

          try {
            if (request.contents.isNotEmpty &&
                !_hasLiveSessionResumptionHandle(context)) {
              await connection.sendHistory(
                request.contents
                    .map((Content content) => content.copyWith())
                    .toList(growable: false),
              );
            }

            // Shared so the receive loop can report turn ends to the send loop.
            final ContextUpdater contextUpdater = ContextUpdater(
              flow: this,
              llmConnection: connection,
              invocationContext: context,
              llmRequest: request,
            );

            sendTask = _sendToModel(
              connection,
              context,
              request,
              contextUpdater: contextUpdater,
              closeConnection: closeConnectionOnce,
              cancelSignal: stopSending.future,
              onTerminalClose: () {
                closedByClient = true;
              },
              onBlockedEvent: functionResponseQueue.putNowait,
            );
            // Prevent unhandled-zone-error crashes while _receiveFromModel runs;
            // _cancelAndDrainSendTask still awaits and rethrows sendTask errors.
            unawaited(sendTask.then<void>((_) {}, onError: (_, _) {}));

            final StreamIterator<Event> mergedIterator = StreamIterator<Event>(
              mergeFunctionResponses(
                _receiveFromModel(
                  connection,
                  context,
                  request,
                  contextUpdater: contextUpdater,
                ),
                functionResponseQueue,
              ),
            );
            bool mergedCancelled = false;
            Future<void> cancelMergedOnce() {
              if (mergedCancelled) {
                return Future<void>.value();
              }
              mergedCancelled = true;
              return mergedIterator.cancel();
            }

            try {
              while (await mergedIterator.moveNext()) {
                final Event event = mergedIterator.current;
                if (context.isAborted) {
                  await cancelMergedOnce();
                  return;
                }
                reconnectAttempts = 0;
                yield event;

                if (event.getFunctionCalls().isNotEmpty &&
                    event.partial != true) {
                  flow_functions.launchFunctionCallsLive(
                    context,
                    event,
                    request.toolsDict,
                    functionResponseQueue,
                  );
                }

                if (event.getFunctionResponses().isNotEmpty &&
                    event.content != null) {
                  context.liveRequestQueue?.sendContent(
                    event.content!.copyWith(),
                  );
                }

                final String? transferToAgent = event.actions.transferToAgent;
                if (transferToAgent != null && transferToAgent.isNotEmpty) {
                  await cancelMergedOnce();
                  await flow_functions.stopBackgroundToolTasks(context);
                  while (functionResponseQueue.isNotEmpty) {
                    yield functionResponseQueue.getNowait();
                  }
                  if (liveTransferAgentDelay > Duration.zero) {
                    await Future<void>.delayed(liveTransferAgentDelay);
                  } else {
                    await Future<void>.delayed(Duration.zero);
                  }
                  if (!stopSending.isCompleted) {
                    stopSending.complete();
                  }
                  if (sendTask != null) {
                    try {
                      await sendTask;
                    } catch (_) {}
                    sendTask = null;
                  }
                  await closeConnectionOnce();

                  final BaseAgent agentToRun = _getAgentToRun(
                    context,
                    transferToAgent,
                    allowSelfTransfer: true,
                  );
                  final InvocationContext childContext =
                      _createLiveTransferContext(context);
                  keepLiveQueueOpen = true;
                  await for (final Event childEvent in agentToRun.runLive(
                    childContext,
                  )) {
                    if (context.isAborted || childContext.isAborted) {
                      return;
                    }
                    yield childEvent;
                  }
                  return;
                }

                if (event.getFunctionResponses().any(
                  (FunctionResponse fr) => fr.name == 'task_completed',
                )) {
                  await cancelMergedOnce();
                  if (liveTaskCompletionDelay > Duration.zero) {
                    await Future<void>.delayed(liveTaskCompletionDelay);
                  } else {
                    await Future<void>.delayed(Duration.zero);
                    await Future<void>.delayed(Duration.zero);
                  }
                  while (functionResponseQueue.isNotEmpty) {
                    yield functionResponseQueue.getNowait();
                  }
                  if (!stopSending.isCompleted) {
                    stopSending.complete();
                  }
                  keepLiveQueueOpen = true;
                  return;
                }
              }
            } finally {
              await cancelMergedOnce();
            }

            if (closedByClient) {
              yield* finishInFlightCalls();
              return;
            }
            yield* finishInFlightCalls();
            return;
          } on _LiveSessionRestartRequested {
            if (!stopSending.isCompleted) {
              stopSending.complete();
            }
            if (sendTask != null) {
              try {
                await sendTask;
              } catch (_) {}
              sendTask = null;
            }
            await closeConnectionOnce();
            await flow_functions.stopBackgroundToolTasks(context);
            while (functionResponseQueue.isNotEmpty) {
              yield functionResponseQueue.getNowait();
            }
            final InvocationContext restartContext = _createLiveTransferContext(
              context,
            );
            keepLiveQueueOpen = true;
            await for (final Event restartedEvent in runLive(restartContext)) {
              if (context.isAborted || restartContext.isAborted) {
                return;
              }
              yield restartedEvent;
            }
            return;
          } on _LiveReconnectRequested {
            if (context.isAborted) {
              return;
            }
            if (!_canRetryLiveConnection(context, reconnectAttempts)) {
              rethrow;
            }
            reconnectAttempts += 1;
          } on RecoverableLiveConnectionException catch (error, stackTrace) {
            if (context.isAborted) {
              return;
            }
            if (!_canRetryLiveConnection(context, reconnectAttempts)) {
              Error.throwWithStackTrace(error, stackTrace);
            }
            reconnectAttempts += 1;
          } finally {
            try {
              await _cancelAndDrainSendTask(sendTask, stopSending);
            } finally {
              sendTask = null;
              await closeConnectionOnce();
            }
          }
        }
      } catch (error, stackTrace) {
        while (functionResponseQueue.isNotEmpty) {
          yield functionResponseQueue.getNowait();
        }
        Error.throwWithStackTrace(error, stackTrace);
      }
    } finally {
      if (!keepLiveQueueOpen) {
        context.liveRequestQueue?.close();
      }
      await flow_functions.stopBackgroundToolTasks(context);
    }
  }

  bool _supportsLiveConnect(BaseLlm llm) {
    final dynamic dynamicLlm = llm;
    try {
      final Object? connectMethod = dynamicLlm.connect;
      return connectMethod is Function;
    } on NoSuchMethodError {
      return false;
    }
  }

  BaseLlmConnection _connectLive(BaseLlm llm, LlmRequest request) {
    final dynamic dynamicLlm = llm;
    final Object? value = dynamicLlm.connect(request);
    if (value is! BaseLlmConnection) {
      throw StateError(
        'Model `${llm.runtimeType}` returned an invalid live connection.',
      );
    }
    return value;
  }

  Stream<Event> _runLiveFallback(
    InvocationContext context,
    LiveRequestQueue liveQueue,
  ) async* {
    while (true) {
      if (context.isAborted) {
        return;
      }
      final LiveRequest liveRequest = await liveQueue.get();
      _fanOutLiveRequest(context, liveRequest);

      if (liveRequest.close) {
        break;
      }

      if (liveRequest.activityStart != null) {
        yield _buildLiveSignalEvent(context, 'live_activity_start');
      } else if (liveRequest.activityEnd != null) {
        yield _buildLiveSignalEvent(context, 'live_activity_end');
      } else if (liveRequest.blob != null) {
        final Event blobEvent = await _handleLiveBlob(
          context,
          liveRequest.blob!,
        );
        yield blobEvent;
      }

      Content? content = liveRequest.content;
      if (content == null || content.parts.isEmpty) {
        continue;
      }

      content = _normalizeLiveContentRole(content);
      content = await _appendLiveUserContent(context, content);

      final InvocationContext turnContext = context.copyWith(
        userContent: content.copyWith(),
      );
      await for (final Event event in runAsync(turnContext)) {
        if (context.isAborted || turnContext.isAborted) {
          return;
        }
        _maybeUpdateLiveSessionResumptionHandle(context, event.customMetadata);
        yield event;
      }

      if (turnContext.endInvocation) {
        context.endInvocation = true;
        break;
      }
    }
  }

  /// Screens live user [content] with before-model callbacks on a copy of
  /// [request] so callbacks cannot mutate the live session request's config or
  /// tools.
  Future<Event?> screenLiveUserContent(
    InvocationContext context,
    Content content,
    LlmRequest request,
  ) => _screenLiveUserContent(context, content, request);

  Future<Event?> _screenLiveUserContent(
    InvocationContext context,
    Content content,
    LlmRequest request,
  ) async {
    if (context.agent is! LlmAgent) {
      return null;
    }
    final LlmRequest callbackRequest = LlmRequest(
      model: request.model,
      contents: <Content>[content.copyWith()],
      config: copyRequestScopedFields(request.config),
      liveConnectConfig: request.liveConnectConfig.copyWith(),
      toolsDict: Map<String, BaseTool>.from(request.toolsDict),
      cacheConfig: request.cacheConfig,
      cacheMetadata: request.cacheMetadata,
      cacheableContentsTokenCount: request.cacheableContentsTokenCount,
      previousInteractionId: request.previousInteractionId,
      isManagedAgent: request.isManagedAgent,
      serviceTier: request.serviceTier,
      dynamicInstructions: request.dynamicInstructions,
      hasStaticInstruction: request.hasStaticInstruction,
      staticInstructionPrefixEndIndex: request.staticInstructionPrefixEndIndex,
    );
    final Event callbackResponseEvent = Event(
      id: Event.newId(),
      invocationId: context.invocationId,
      author: context.agent.name,
      branch: context.branch,
    );
    final LlmResponse? blockedResponse = await _handleBeforeModelCallback(
      context,
      callbackRequest,
      callbackResponseEvent,
    );
    if (blockedResponse != null) {
      final Event blockedEvent = _finalizeModelResponseEvent(
        callbackRequest,
        blockedResponse,
        callbackResponseEvent,
      )..turnComplete = true;
      return blockedEvent;
    }
    return null;
  }

  static ({String? text, bool finished}) _extractTranscriptionInfo(
    Object? raw,
  ) {
    if (raw == null) {
      return (text: null, finished: false);
    }
    if (raw is Map) {
      final Object? rawText = raw['text'];
      return (
        text: rawText is String ? rawText : null,
        finished: raw['finished'] == true,
      );
    }
    try {
      final dynamic dynamicRaw = raw;
      String? text;
      bool finished = false;
      try {
        final Object? rawText = dynamicRaw.text;
        if (rawText is String) {
          text = rawText;
        }
      } catch (_) {}
      try {
        finished = dynamicRaw.finished == true;
      } catch (_) {}
      return (text: text, finished: finished);
    } catch (_) {
      return (text: null, finished: false);
    }
  }

  Future<void> _cancelAndDrainSendTask(
    Future<void>? sendTask,
    Completer<void> stopSending,
  ) async {
    if (!stopSending.isCompleted) {
      stopSending.complete();
    }
    if (sendTask == null) {
      return;
    }
    await sendTask;
  }

  Future<void> _sendToModel(
    BaseLlmConnection connection,
    InvocationContext context,
    LlmRequest request, {
    ContextUpdater? contextUpdater,
    required Future<void> Function() closeConnection,
    required Future<void> cancelSignal,
    void Function()? onTerminalClose,
    void Function(Event event)? onBlockedEvent,
  }) async {
    bool canceled = false;
    cancelSignal.whenComplete(() => canceled = true);
    while (true) {
      if (context.isAborted || canceled) {
        return;
      }
      final LiveRequestQueue? liveQueue = context.liveRequestQueue;
      if (liveQueue == null) {
        return;
      }

      final LiveRequest? liveRequest = await liveQueue.getWithCancel(
        cancelSignal,
      );
      if (liveRequest == null || canceled) {
        return;
      }
      _fanOutLiveRequest(context, liveRequest);

      await Future<void>.delayed(Duration.zero);
      if (context.isAborted) {
        return;
      }

      final Content? rawContent = liveRequest.content;
      final bool hasNonPartialUserContent =
          !liveRequest.close &&
          !liveRequest.partial &&
          rawContent != null &&
          rawContent.parts.isNotEmpty &&
          !rawContent.parts.every((Part part) => part.functionResponse != null);
      final bool hasRealtimeInput =
          liveRequest.activityStart != null ||
          liveRequest.activityEnd != null ||
          liveRequest.audioStreamEnd ||
          liveRequest.blob != null;
      if (liveRequest.stateDelta != null &&
          liveRequest.stateDelta!.isNotEmpty &&
          (!hasNonPartialUserContent || hasRealtimeInput)) {
        await context.sessionService.appendEvent(
          session: context.session,
          event: Event(
            invocationId: context.invocationId,
            author: 'user',
            branch: context.branch,
            isolationScope: context.isolationScope,
            actions: EventActions(
              stateDelta: Map<String, Object?>.from(liveRequest.stateDelta!),
            ),
          ),
        );
      }

      if (liveRequest.close) {
        onTerminalClose?.call();
        await closeConnection();
        return;
      }

      if (!hasNonPartialUserContent || hasRealtimeInput) {
        await contextUpdater?.updateContext();
      }

      if (liveRequest.activityStart != null) {
        await connection.sendRealtime(
          RealtimeBlob(
            mimeType: 'application/vnd.adk.activity_start',
            data: const <int>[],
          ),
        );
      } else if (liveRequest.activityEnd != null) {
        await connection.sendRealtime(
          RealtimeBlob(
            mimeType: 'application/vnd.adk.activity_end',
            data: const <int>[],
          ),
        );
      } else if (liveRequest.audioStreamEnd) {
        await connection.sendRealtime(
          RealtimeBlob(
            mimeType: 'application/vnd.adk.audio_stream_end',
            data: const <int>[],
          ),
        );
      } else if (liveRequest.blob != null) {
        final RealtimeBlob realtimeBlob = _coerceRealtimeBlob(
          liveRequest.blob!,
        );
        if (context.runConfig?.saveLiveBlob == true) {
          audioCacheManager.cacheRealtimeBlob(
            context,
            InlineData(
              mimeType: realtimeBlob.mimeType,
              data: List<int>.from(realtimeBlob.data),
            ),
          );
        }
        await connection.sendRealtime(realtimeBlob);
      }

      Content? content = liveRequest.content;
      if (content == null || content.parts.isEmpty) {
        continue;
      }
      // Reject user-authored function calls: they would bypass the LLM and
      // directly execute arbitrary registered tools.
      if (content.parts.any((Part part) => part.functionCall != null)) {
        throw ArgumentError('User message cannot contain function calls.');
      }
      final bool isOnlyFunctionResponses =
          content.parts.isNotEmpty &&
          content.parts.every((Part part) => part.functionResponse != null);
      content = _normalizeLiveContentRole(content);
      if (!liveRequest.partial) {
        content = await _appendLiveUserContent(
          context,
          content,
          stateDelta: hasRealtimeInput ? null : liveRequest.stateDelta,
        );
        await contextUpdater?.updateContext();
      }
      if (!isOnlyFunctionResponses) {
        final Event? blockedEvent = await _screenLiveUserContent(
          context,
          content,
          request,
        );
        if (blockedEvent != null) {
          onBlockedEvent?.call(blockedEvent);
          continue;
        }
      }
      await connection.sendContent(
        content.copyWith(),
        partial: liveRequest.partial,
      );
    }
  }

  Stream<Event> _receiveFromModel(
    BaseLlmConnection connection,
    InvocationContext context,
    LlmRequest request, {
    ContextUpdater? contextUpdater,
  }) async* {
    String turnOutputTranscription = '';
    await for (final LlmResponse response in connection.receive()) {
      if (context.isAborted) {
        return;
      }
      _updateLiveSessionResumptionHandle(
        context,
        response.liveSessionResumptionUpdate,
      );
      _maybeUpdateLiveSessionResumptionHandle(context, response.customMetadata);
      final bool reconnectRequested = response.goAway != null;
      if (response.turnComplete == true || response.interrupted == true) {
        turnOutputTranscription = '';
        // Marked here because the session saves the turn's end later.
        contextUpdater?.markTurnEnded();
      }

      final Event modelResponseEvent = Event(
        id: Event.newId(),
        invocationId: context.invocationId,
        author:
            response.inputTranscription != null ||
                response.content?.role == 'user'
            ? 'user'
            : context.agent.name,
        branch: context.branch,
      );

      if (response.outputTranscription != null) {
        final ({String? text, bool finished}) outInfo =
            _extractTranscriptionInfo(response.outputTranscription);
        if (outInfo.finished) {
          turnOutputTranscription = '';
        } else if (outInfo.text != null && outInfo.text!.isNotEmpty) {
          turnOutputTranscription += outInfo.text!;
        }

        if (turnOutputTranscription.isNotEmpty && context.agent is LlmAgent) {
          final LlmResponse callbackLlmResponse = response.copyWith(
            outputTranscription: LiveTranscription(
              text: turnOutputTranscription,
              finished: false,
            ),
          );
          final LlmResponse? blockedResponse = await _handleAfterModelCallback(
            context,
            callbackLlmResponse,
            modelResponseEvent,
          );
          if (blockedResponse != null &&
              !identical(blockedResponse, callbackLlmResponse)) {
            final Event blockedOutputEvent = _finalizeModelResponseEvent(
              request,
              blockedResponse,
              modelResponseEvent,
            )..turnComplete = true;
            yield blockedOutputEvent;
            throw const _LiveSessionRestartRequested();
          }
        }
      }

      await for (final Event event in _postprocessLive(
        context,
        request,
        response,
        modelResponseEvent,
      )) {
        if (context.isAborted) {
          return;
        }
        if ((context.runConfig?.saveLiveBlob ?? false) &&
            event.content?.parts.isNotEmpty == true &&
            event.content!.parts.first.inlineData != null &&
            event.content!.parts.first.inlineData!.mimeType.startsWith(
              'audio/',
            )) {
          audioCacheManager.cacheAudio(
            context,
            event.content!.parts.first.inlineData!.copyWith(),
            cacheType: 'output',
          );
        }
        yield event;
      }

      if (response.inputTranscription != null && context.agent is LlmAgent) {
        final ({String? text, bool finished}) inInfo =
            _extractTranscriptionInfo(response.inputTranscription);
        if (inInfo.finished && inInfo.text != null && inInfo.text!.isNotEmpty) {
          final Content spokenContent = Content(
            role: 'user',
            parts: <Part>[Part.text(inInfo.text!)],
          );
          final Event? blockedEvent = await _screenLiveUserContent(
            context,
            spokenContent,
            request,
          );
          if (blockedEvent != null) {
            yield blockedEvent;
            throw const _LiveSessionRestartRequested();
          }
        }
      }

      if (reconnectRequested) {
        throw _LiveReconnectRequested(response.goAway);
      }
    }
  }

  Stream<Event> _postprocessLive(
    InvocationContext context,
    LlmRequest request,
    LlmResponse response,
    Event modelResponseEvent,
  ) async* {
    await for (final Event event in _postprocessRunProcessorsAsync(
      context,
      response,
    )) {
      if (context.isAborted) {
        return;
      }
      yield event;
    }

    if (context.isAborted) {
      return;
    }

    if (response.content == null &&
        response.errorCode == null &&
        response.interrupted != true &&
        response.turnComplete != true &&
        response.inputTranscription == null &&
        response.outputTranscription == null &&
        response.usageMetadata == null &&
        response.liveSessionResumptionUpdate == null &&
        response.goAway == null &&
        response.groundingMetadata == null &&
        response.voiceActivity == null) {
      return;
    }

    if (response.liveSessionResumptionUpdate != null ||
        response.goAway != null) {
      yield modelResponseEvent.copyWith(
        liveSessionResumptionUpdate: response.liveSessionResumptionUpdate,
        goAway: response.goAway,
        liveSessionId: response.liveSessionId,
      );
      if (response.content == null &&
          response.errorCode == null &&
          response.interrupted != true &&
          response.turnComplete != true &&
          response.inputTranscription == null &&
          response.outputTranscription == null &&
          response.usageMetadata == null &&
          response.groundingMetadata == null) {
        return;
      }
    }

    if (response.inputTranscription != null) {
      modelResponseEvent.inputTranscription = response.inputTranscription;
      modelResponseEvent.partial = response.partial;
      yield modelResponseEvent;
      return;
    }

    if (response.outputTranscription != null) {
      modelResponseEvent.outputTranscription = response.outputTranscription;
      modelResponseEvent.partial = response.partial;
      yield modelResponseEvent;
      return;
    }

    final bool isBargeIn =
        response.interrupted == true && response.turnComplete != true;
    if (context.runConfig?.saveLiveBlob == true && !isBargeIn) {
      final List<Event> flushed = await handleControlEventFlush(
        context,
        response,
      );
      if (flushed.isNotEmpty) {
        for (final Event event in flushed) {
          yield event;
        }
      }
    }

    final Event finalized = _finalizeModelResponseEvent(
      request,
      response,
      modelResponseEvent,
    );
    if (context.isAborted) {
      return;
    }
    yield finalized;

    if (context.runConfig?.saveLiveBlob == true && isBargeIn) {
      final List<Event> flushed = await handleControlEventFlush(
        context,
        response,
      );
      if (flushed.isNotEmpty) {
        for (final Event event in flushed) {
          yield event;
        }
      }
    }
  }

  void _fanOutLiveRequest(InvocationContext context, LiveRequest liveRequest) {
    final Set<LiveRequestQueue> targetStreams = <LiveRequestQueue>{};
    final activeStreams = context.activeStreamingTools;
    if (activeStreams != null) {
      for (final dynamic activeStream in activeStreams.values) {
        final LiveRequestQueue? stream = activeStream.stream;
        if (stream != null && !identical(stream, context.liveRequestQueue)) {
          targetStreams.add(stream);
        }
      }
    }
    for (final ActiveBackgroundTool active
        in context.activeBackgroundTools.values) {
      final LiveRequestQueue? stream = active.inputStream;
      if (stream != null && !identical(stream, context.liveRequestQueue)) {
        targetStreams.add(stream);
      }
    }

    for (final LiveRequestQueue stream in targetStreams) {
      stream.send(liveRequest);
    }
  }

  Content _normalizeLiveContentRole(Content content) {
    if (content.role != 'user') {
      return content.copyWith(role: 'user');
    }
    return content;
  }

  RealtimeBlob _coerceRealtimeBlob(Object blob) {
    if (blob is RealtimeBlob) {
      return RealtimeBlob(
        mimeType: blob.mimeType,
        data: List<int>.from(blob.data),
      );
    }
    if (blob is InlineData) {
      return RealtimeBlob(
        mimeType: blob.mimeType,
        data: List<int>.from(blob.data),
      );
    }
    if (blob is List<int>) {
      return RealtimeBlob(
        mimeType: 'application/octet-stream',
        data: List<int>.from(blob),
      );
    }
    if (blob is Map) {
      final Object? rawMimeType = blob['mimeType'] ?? blob['mime_type'];
      final Object? rawData = blob['data'];
      if (rawMimeType is String && rawData is List<int>) {
        return RealtimeBlob(
          mimeType: rawMimeType,
          data: List<int>.from(rawData),
        );
      }
      if (rawMimeType is String && rawData is List) {
        final List<int> bytes = <int>[];
        for (final Object? item in rawData) {
          if (item is! int) {
            throw ArgumentError.value(
              blob,
              'blob',
              'Realtime blob map data must contain bytes.',
            );
          }
          bytes.add(item);
        }
        return RealtimeBlob(mimeType: rawMimeType, data: bytes);
      }
    }

    throw ArgumentError.value(
      blob,
      'blob',
      'Unsupported live realtime blob payload.',
    );
  }

  void _applyLiveSessionResumptionHandle(
    InvocationContext context,
    LlmRequest request,
  ) {
    final String? handle = context.liveSessionResumptionHandle;
    if (handle == null || handle.isEmpty) {
      return;
    }

    final Object? sessionResumption =
        request.liveConnectConfig.sessionResumption;
    final Map<String, Object?> mutable = sessionResumption is Map
        ? sessionResumption.map(
            (Object? key, Object? value) =>
                MapEntry<String, Object?>('$key', value),
          )
        : <String, Object?>{};
    mutable['handle'] = handle;
    request.liveConnectConfig.sessionResumption = mutable;
  }

  void _applyLiveInitialHistoryConfig(
    InvocationContext context,
    LlmRequest request,
  ) {
    if (request.contents.isEmpty || _hasLiveSessionResumptionHandle(context)) {
      return;
    }

    final Object? historyConfig =
        request.liveConnectConfig.historyConfig ??
        context.runConfig?.historyConfig;
    if (historyConfig != null && historyConfig is! Map) {
      return;
    }

    final Map<String, Object?> mutable = historyConfig is Map
        ? historyConfig.map(
            (Object? key, Object? value) =>
                MapEntry<String, Object?>('$key', value),
          )
        : <String, Object?>{};
    const List<String> initialHistoryKeys = <String>[
      'initial_history_in_client_content',
      'initialHistoryInClientContent',
    ];
    if (!initialHistoryKeys.any(mutable.containsKey)) {
      mutable['initial_history_in_client_content'] = true;
    }
    request.liveConnectConfig.historyConfig = mutable;
  }

  InvocationContext _createLiveTransferContext(InvocationContext context) {
    final InvocationContext childContext = context.copyWith(
      runConfig: _copyRunConfigWithoutSessionResumptionHandle(
        context.runConfig,
      ),
    );
    childContext.liveSessionResumptionHandle = null;
    childContext.activeBackgroundTools = <String, ActiveBackgroundTool>{};
    childContext.activeStreamingTools = null;
    childContext.activeNonBlockingToolTasks = null;
    return childContext;
  }

  RunConfig? _copyRunConfigWithoutSessionResumptionHandle(RunConfig? config) {
    if (config == null) {
      return null;
    }
    return config.copyWith(
      sessionResumption: _removeSessionResumptionHandle(
        config.sessionResumption,
      ),
    );
  }

  Object? _removeSessionResumptionHandle(Object? sessionResumption) {
    if (sessionResumption is Map) {
      final Map<String, Object?> mutable = sessionResumption.map(
        (Object? key, Object? value) =>
            MapEntry<String, Object?>('$key', value),
      );
      mutable.remove('handle');
      return mutable;
    }
    return sessionResumption;
  }

  bool _hasLiveSessionResumptionHandle(InvocationContext context) {
    final String? handle = context.liveSessionResumptionHandle;
    return handle != null && handle.isNotEmpty;
  }

  bool _canRetryLiveConnection(
    InvocationContext context,
    int reconnectAttempts,
  ) {
    final bool clientClosed = context.liveRequestQueue?.closed ?? false;
    if (clientClosed) {
      return false;
    }
    return _hasLiveSessionResumptionHandle(context) &&
        reconnectAttempts < _defaultMaxReconnectAttempts;
  }

  void _updateLiveSessionResumptionHandle(
    InvocationContext context,
    Object? update,
  ) {
    if (update == null) {
      return;
    }
    if (update is String && update.isNotEmpty) {
      context.liveSessionResumptionHandle = update;
      return;
    }
    if (update is Map) {
      final Object? handle =
          update['new_handle'] ?? update['newHandle'] ?? update['handle'];
      if (handle is String && handle.isNotEmpty) {
        context.liveSessionResumptionHandle = handle;
      }
      return;
    }
    try {
      final dynamic dynamicUpdate = update;
      Object? handle;
      try {
        handle = dynamicUpdate.newHandle;
      } catch (_) {
        try {
          handle = dynamicUpdate.new_handle;
        } catch (_) {
          handle = dynamicUpdate.handle;
        }
      }
      if (handle is String && handle.isNotEmpty) {
        context.liveSessionResumptionHandle = handle;
      }
    } catch (_) {
      // Update object does not expose a handle property.
    }
  }

  void _maybeUpdateLiveSessionResumptionHandle(
    InvocationContext context,
    Map<String, dynamic>? metadata,
  ) {
    if (metadata == null || metadata.isEmpty) {
      return;
    }

    final Object? update =
        metadata['live_session_resumption_update'] ??
        metadata['liveSessionResumptionUpdate'];
    if (update != null) {
      _updateLiveSessionResumptionHandle(context, update);
      return;
    }

    final Object? topLevelHandle =
        metadata['new_handle'] ?? metadata['newHandle'] ?? metadata['handle'];
    if (topLevelHandle is String && topLevelHandle.isNotEmpty) {
      context.liveSessionResumptionHandle = topLevelHandle;
    }
  }

  Event _buildLiveSignalEvent(InvocationContext context, String signal) {
    return Event(
      invocationId: context.invocationId,
      author: 'user',
      branch: context.branch,
      content: Content(role: 'user', parts: <Part>[Part.text(signal)]),
    );
  }

  Future<Event> _handleLiveBlob(InvocationContext context, Object blob) async {
    final String blobText = blob is List<int>
        ? '[binary:${blob.length}]'
        : '$blob';
    final bool saveBlob = context.runConfig?.saveLiveBlob ?? false;
    if (!saveBlob || context.artifactService == null) {
      return Event(
        invocationId: context.invocationId,
        author: 'user',
        branch: context.branch,
        content: Content(
          role: 'user',
          parts: <Part>[Part.text('live_blob:$blobText')],
        ),
      );
    }

    final String filename =
        '_adk_live/live_blob_${DateTime.now().microsecondsSinceEpoch}.txt';
    final int version = await context.saveArtifact(
      filename: filename,
      artifact: Part.text(blobText),
    );

    return Event(
      invocationId: context.invocationId,
      author: 'user',
      branch: context.branch,
      content: Content(
        role: 'user',
        parts: <Part>[Part.text('Saved live blob as artifact: $filename')],
      ),
      actions: EventActions(artifactDelta: <String, int>{filename: version}),
    );
  }

  Future<Content> _appendLiveUserContent(
    InvocationContext context,
    Content content, {
    Map<String, Object?>? stateDelta,
  }) async {
    final bool isFunctionResponse = content.parts.any(
      (Part part) => part.functionResponse != null,
    );
    if (isFunctionResponse) {
      return content;
    }

    final Content? modifiedContent = await context.pluginManager
        .runOnUserMessageCallback(
          userMessage: content,
          invocationContext: context,
        );
    final Content resolvedContent = modifiedContent ?? content;

    final Event event = Event(
      invocationId: context.invocationId,
      author: 'user',
      branch: context.branch,
      isolationScope: context.isolationScope,
      content: resolvedContent.copyWith(),
      actions: stateDelta != null && stateDelta.isNotEmpty
          ? EventActions(stateDelta: Map<String, Object?>.from(stateDelta))
          : null,
    );
    await context.sessionService.appendEvent(
      session: context.session,
      event: event,
    );
    return resolvedContent;
  }

  /// Runs the standard request-response flow until completion.
  Stream<Event> runAsync(InvocationContext context) async* {
    while (true) {
      if (context.isAborted) {
        return;
      }
      Event? lastEvent;
      final List<Event> stepEvents = <Event>[];
      await for (final Event event in _runOneStepAsync(context)) {
        if (context.isAborted) {
          return;
        }
        lastEvent = event;
        stepEvents.add(event);
        yield event;
      }

      if (context.isAborted) {
        return;
      }

      await PersistBarrier.awaitPersisted(context, stepEvents);

      if (lastEvent == null ||
          lastEvent.isFinalResponse() ||
          lastEvent.partial == true) {
        break;
      }
    }
  }

  Stream<Event> _replayFunctionCalls(
    InvocationContext context,
    Event modelResponseEvent,
    LlmRequest request,
  ) async* {
    await for (final Event event in _postprocessHandleFunctionCallsAsync(
      context,
      modelResponseEvent,
      request,
    )) {
      if (context.isAborted) {
        return;
      }
      event.id = Event.newId();
      yield event;
    }
  }

  Stream<Event> _runOneStepAsync(InvocationContext context) async* {
    if (context.isAborted) {
      return;
    }

    final LlmRequest request = LlmRequest();

    bool preprocessYieldedFinalResponse = false;
    await for (final Event event in _preprocessAsync(context, request)) {
      if (context.isAborted) {
        return;
      }
      if (event.getFunctionResponses().isNotEmpty && event.isFinalResponse()) {
        preprocessYieldedFinalResponse = true;
      }
      yield event;
    }

    if (context.endInvocation ||
        context.isAborted ||
        preprocessYieldedFinalResponse) {
      return;
    }

    final ResumeDecision resumeDecision = decideStepResume(
      context,
      request.toolsDict,
    );
    if (resumeDecision.action == ResumeAction.pause) {
      return;
    }
    if (resumeDecision.action == ResumeAction.replayCalls) {
      await for (final Event event in _replayFunctionCalls(
        context,
        resumeDecision.replayEvent(),
        request,
      )) {
        if (context.isAborted) {
          return;
        }
        yield event;
      }
      return;
    }

    final Event modelResponseEvent = Event(
      id: Event.newId(),
      invocationId: context.invocationId,
      author: context.agent.name,
      branch: context.branch,
    );

    await for (final LlmResponse response in _callLlmAsync(
      context,
      request,
      modelResponseEvent,
    )) {
      if (context.isAborted) {
        return;
      }
      if (context.runConfig?.supportCfc == true && response is Event) {
        yield response;
        continue;
      }
      await for (final Event event in _postprocessAsync(
        context,
        request,
        response,
        modelResponseEvent,
      )) {
        if (context.isAborted) {
          return;
        }
        if (event.partial != true) {
          modelResponseEvent.id = Event.newId();
        }
        yield event;
      }
    }
  }

  HttpOptions? _readRunConfigHttpOptions(RunConfig? runConfig) {
    if (runConfig == null) {
      return null;
    }
    try {
      final Object? value = (runConfig as dynamic).httpOptions;
      if (value is HttpOptions) {
        return value.copyWith();
      }
    } on NoSuchMethodError {
      // RunConfig does not declare httpOptions yet.
    }
    return null;
  }

  Stream<Event> _preprocessAsync(
    InvocationContext context,
    LlmRequest request, {
    bool live = false,
  }) async* {
    final HttpOptions? runConfigHttpOptions = _readRunConfigHttpOptions(
      context.runConfig,
    );
    if (runConfigHttpOptions != null) {
      request.config.httpOptions = runConfigHttpOptions;
    }

    for (final BaseLlmRequestProcessor processor in _iterRequestProcessors()) {
      if (live &&
          (processor.name == 'output_schema' ||
              processor is output_schema.OutputSchemaRequestProcessor)) {
        continue;
      }
      await for (final Event event in processor.runAsync(context, request)) {
        if (context.isAborted) {
          return;
        }
        yield event;
      }
      if (context.endInvocation || context.isAborted) {
        return;
      }
    }
  }

  Stream<Event> _resolveToolsetAuth(InvocationContext context) async* {
    final BaseAgent current = context.agent;
    if (current is! LlmAgent || current.tools.isEmpty) {
      return;
    }

    final Map<String, AuthConfig> pendingAuthRequests =
        await resolveToolsetCredentials(context, current);
    if (pendingAuthRequests.isEmpty) {
      return;
    }

    yield flow_functions.buildAuthRequestEvent(
      context,
      pendingAuthRequests,
      author: current.name,
    );
    context.endInvocation = true;
  }

  Future<void> _processAgentTools(
    InvocationContext context,
    LlmRequest request,
  ) async {
    final LlmAgent agent = context.agent as LlmAgent;
    if (agent.tools.isEmpty) {
      context.canonicalToolsCache = <BaseTool>[];
      return;
    }

    final ToolContext toolContext = Context(context);
    for (final Object toolUnion in agent.tools) {
      if (toolUnion is BaseToolset) {
        await toolUnion.processLlmRequest(
          toolContext: toolContext,
          llmRequest: request,
        );
      }
    }

    final BaseLlm resolvedModel = await resolveModelAsync(
      agent,
      context,
      llmRequest: request,
    );
    final List<BaseTool> tools = await agent.canonicalTools(
      ReadonlyContext(context),
      resolvedModel,
    );
    for (final BaseTool tool in tools) {
      await tool.processLlmRequest(
        toolContext: toolContext,
        llmRequest: request,
      );
    }
    if (context.liveRequestQueue != null) {
      markLiveFunctionDeclarationBehavior(request);
    }
    context.canonicalToolsCache = tools;
  }

  /// Marks `FunctionDeclaration.behavior` on [request] for live sessions.
  static void markLiveFunctionDeclarationBehavior(LlmRequest request) {
    final List<ToolDeclaration>? tools = request.config.tools;
    if (tools == null || tools.isEmpty) {
      return;
    }
    for (final ToolDeclaration geminiTool in tools) {
      for (final FunctionDeclaration declaration
          in geminiTool.functionDeclarations) {
        if (declaration.name.isEmpty) {
          continue;
        }
        final BaseTool? tool = request.toolsDict[declaration.name];
        if (tool == null) {
          continue;
        }
        if (flow_functions.isLiveStreamingTool(tool)) {
          declaration.behavior = ToolBehavior.nonBlocking;
        } else if (tool.behavior != null) {
          declaration.behavior = tool.behavior;
        } else if (tool.responseScheduling != null) {
          declaration.behavior = ToolBehavior.nonBlocking;
        }
      }
    }
  }

  void _applyEmptyResponsePolicy(
    InvocationContext context,
    LlmResponse response,
  ) {
    final bool hasParts =
        response.content != null && response.content!.parts.isNotEmpty;
    if (response.partial != true &&
        response.errorCode == null &&
        response.finishReason == 'STOP' &&
        !hasMeaningfulContent(response) &&
        (context.runConfig?.streamingMode != StreamingMode.sse ||
            (hasParts &&
                isFeatureEnabled(FeatureName.progressiveSseStreaming)))) {
      response.errorCode = 'MODEL_RETURNED_NO_CONTENT';
      final String defaultMessage = hasParts
          ? 'The model returned no actionable content (finish_reason=STOP with thought-only or whitespace-only parts).'
          : 'The model returned no content (finish_reason=STOP with empty parts).';
      response.errorMessage = response.errorMessage ?? defaultMessage;
    }
  }

  Stream<Event> _postprocessAsync(
    InvocationContext context,
    LlmRequest request,
    LlmResponse response,
    Event modelResponseEvent,
  ) async* {
    _applyEmptyResponsePolicy(context, response);

    await for (final Event event in _postprocessRunProcessorsAsync(
      context,
      response,
    )) {
      if (context.isAborted) {
        return;
      }
      yield event;
    }

    if (context.isAborted) {
      return;
    }

    if (response.content == null &&
        response.errorCode == null &&
        response.interrupted != true &&
        response.groundingMetadata == null) {
      return;
    }

    modelResponseEvent.timestamp = getTime();
    final Event finalized = _finalizeModelResponseEvent(
      request,
      response,
      modelResponseEvent,
    );
    if (context.isAborted) {
      return;
    }
    yield finalized;

    if (finalized.getFunctionCalls().isNotEmpty) {
      if (finalized.partial == true) {
        return;
      }

      await PersistBarrier.awaitPersisted(context, <Event>[finalized]);
      if (context.isAborted) {
        return;
      }

      await for (final Event event in _postprocessHandleFunctionCallsAsync(
        context,
        finalized,
        request,
      )) {
        if (context.isAborted) {
          return;
        }
        yield event;
      }
    }
  }

  Stream<Event> _postprocessRunProcessorsAsync(
    InvocationContext context,
    LlmResponse response,
  ) async* {
    for (final BaseLlmResponseProcessor processor in responseProcessors) {
      await for (final Event event in processor.runAsync(context, response)) {
        if (context.isAborted) {
          return;
        }
        yield event;
      }
    }
  }

  Stream<Event> _postprocessHandleFunctionCallsAsync(
    InvocationContext context,
    Event functionCallEvent,
    LlmRequest request,
  ) async* {
    if (context.isAborted) {
      return;
    }

    final Event? functionResponseEvent;
    try {
      functionResponseEvent = await flow_functions.handleFunctionCallsAsync(
        context,
        functionCallEvent,
        request.toolsDict,
      );
    } catch (error) {
      final Event? keptEvent = flow_functions.popKeptFunctionResponseEvent(
        error,
      );
      if (keptEvent != null) {
        if (context.isAborting) {
          context.recordKeptAbortEvent(keptEvent);
        } else {
          bool yielded = false;
          try {
            yield keptEvent;
            yielded = true;
          } finally {
            if (!yielded && context.isAborting) {
              context.recordKeptAbortEvent(keptEvent);
            }
          }
        }
      }
      rethrow;
    }
    if (functionResponseEvent == null) {
      return;
    }

    final Event? plainEvent = flow_functions.popPlainResponseEvent(
      context,
      functionResponseEvent,
    );
    if (context.isAborted) {
      if (plainEvent != null) {
        context.recordKeptAbortEvent(plainEvent);
      }
      return;
    }

    final Event? authEvent = flow_functions.generateAuthEvent(
      context,
      functionResponseEvent,
    );
    bool responseYielded = false;
    try {
      if (authEvent != null) {
        yield authEvent;
        context.endInvocation = true;
      }

      final Event? confirmationEvent = flow_functions
          .generateRequestConfirmationEvent(
            context,
            functionCallEvent,
            functionResponseEvent,
          );
      if (confirmationEvent != null) {
        if (_hasSettledResponses(functionResponseEvent)) {
          functionResponseEvent.actions.skipSummarization = null;
          yield functionResponseEvent;
          responseYielded = true;
          yield confirmationEvent;
        } else {
          yield confirmationEvent;
          yield functionResponseEvent;
          responseYielded = true;
        }
      } else {
        yield functionResponseEvent;
        responseYielded = true;
      }
    } finally {
      if (plainEvent != null && !responseYielded && context.isAborting) {
        context.recordKeptAbortEvent(plainEvent);
      }
    }

    final String? jsonResponse = output_schema.getStructuredModelResponse(
      functionResponseEvent,
    );
    if (jsonResponse != null) {
      yield output_schema.createFinalModelResponseEvent(context, jsonResponse);
    }

    final String? transferToAgent =
        functionResponseEvent.actions.transferToAgent;
    if (transferToAgent != null && transferToAgent.isNotEmpty) {
      final BaseAgent agentToRun = _getAgentToRun(
        context,
        transferToAgent,
        allowSelfTransfer: true,
      );
      await for (final Event event in agentToRun.runAsync(context)) {
        if (context.isAborted) {
          return;
        }
        yield event;
      }
    }
  }

  Stream<LlmResponse> _callLlmAsync(
    InvocationContext context,
    LlmRequest request,
    Event modelResponseEvent,
  ) async* {
    if (context.isAborted) {
      return;
    }

    request.sessionId ??= context.session.id;

    final LlmResponse? beforeResponse = await _handleBeforeModelCallback(
      context,
      request,
      modelResponseEvent,
    );
    if (context.isAborted) {
      return;
    }
    if (beforeResponse != null) {
      yield beforeResponse;
      return;
    }

    request.config.labels['adk_agent_name'] ??= context.agent.name;

    final BaseLlm llm = await _getFlowLlm(context, request);
    context.incrementLlmCallCount();

    bool streamCompleted = false;
    bool notifiedOnCancel = false;
    bool hasUnfinishedPartialStream = false;
    try {
      if (context.runConfig?.supportCfc == true) {
        if (context.liveRequestQueue == null ||
            context.liveRequestQueue!.closed) {
          context.liveRequestQueue = LiveRequestQueue();
        }
        await for (Event event in runLive(context)) {
          if (context.isAborted) {
            notifiedOnCancel = true;
            await _notifyModelCancelled(
              context,
              request,
              modelResponseEvent,
              AdkAbortException(
                context.abortSignal?.reason ?? 'Model call cancelled',
              ),
            );
            return;
          }
          hasUnfinishedPartialStream = event.partial == true;
          final LlmResponse? altered = await _handleAfterModelCallback(
            context,
            event,
            event,
          );
          if (context.isAborted) {
            notifiedOnCancel = true;
            await _notifyModelCancelled(
              context,
              request,
              modelResponseEvent,
              AdkAbortException(
                context.abortSignal?.reason ?? 'Model call cancelled',
              ),
            );
            return;
          }
          if (altered != null && !identical(altered, event)) {
            if (altered is Event) {
              event = altered;
            } else {
              final Event baseEvent = Event(
                id: modelResponseEvent.id,
                invocationId: modelResponseEvent.invocationId,
                author: event.author.isNotEmpty
                    ? event.author
                    : modelResponseEvent.author,
                branch: event.branch ?? modelResponseEvent.branch,
                actions: event.actions,
              );
              event = _finalizeModelResponseEvent(request, altered, baseEvent);
            }
          }
          if (event.partial != true) {
            modelResponseEvent.id = Event.newId();
          }
          if (context.runConfig?.streamingMode == StreamingMode.sse ||
              event.partial != true) {
            yield event;
          }
          if (event.turnComplete == true) {
            context.liveRequestQueue?.close();
          }
        }
        streamCompleted = true;
        return;
      }

      await for (LlmResponse response in llm.generateContent(
        request.sanitizedForModelCall(),
        stream: context.runConfig?.streamingMode == StreamingMode.sse,
      )) {
        if (context.isAborted) {
          notifiedOnCancel = true;
          await _notifyModelCancelled(
            context,
            request,
            modelResponseEvent,
            AdkAbortException(
              context.abortSignal?.reason ?? 'Model call cancelled',
            ),
          );
          return;
        }
        hasUnfinishedPartialStream = response.partial == true;
        final LlmResponse? altered = await _handleAfterModelCallback(
          context,
          response,
          modelResponseEvent,
        );
        if (context.isAborted) {
          notifiedOnCancel = true;
          await _notifyModelCancelled(
            context,
            request,
            modelResponseEvent,
            AdkAbortException(
              context.abortSignal?.reason ?? 'Model call cancelled',
            ),
          );
          return;
        }
        if (altered != null) {
          response = altered;
        }
        yield response;
      }
      streamCompleted = true;
    } catch (error) {
      if (error is AdkAbortException || context.isAborted) {
        notifiedOnCancel = true;
        final Exception cancelException = error is Exception
            ? error
            : AdkAbortException(error.toString());
        await _notifyModelCancelled(
          context,
          request,
          modelResponseEvent,
          cancelException,
        );
        rethrow;
      }
      notifiedOnCancel = true;
      final Exception exception = error is Exception
          ? error
          : Exception(error.toString());
      final LlmResponse? handled = await _handleModelErrorCallbacks(
        context,
        request,
        modelResponseEvent,
        exception,
      );
      if (handled != null) {
        yield handled;
        return;
      }
      rethrow;
    } finally {
      if (!streamCompleted &&
          !notifiedOnCancel &&
          (context.isAborted || hasUnfinishedPartialStream)) {
        await _notifyModelCancelled(
          context,
          request,
          modelResponseEvent,
          AdkAbortException(
            context.abortSignal?.reason ??
                'Model response stream closed before completion.',
          ),
        );
      }
    }
  }

  Future<void> _notifyModelCancelled(
    InvocationContext context,
    LlmRequest request,
    Event modelResponseEvent,
    Exception cancelled,
  ) async {
    final LlmAgent agent = context.agent as LlmAgent;
    final CallbackContext callbackContext = Context(
      context,
      eventActions: modelResponseEvent.actions,
    );

    for (final BasePlugin plugin in context.pluginManager.plugins) {
      try {
        await runWithCallbackScope<LlmResponse?>(
          CallbackInfo(
            type: CallbackType.onModelError,
            name: 'on_model_error_callback',
            pluginName: plugin.name,
          ),
          () => plugin.onModelErrorCallback(
            callbackContext: callbackContext,
            llmRequest: request,
            error: cancelled,
          ),
          callbackContext: callbackContext,
        );
      } catch (_) {
        // Ignore callback errors during cancellation cleanup.
      }
    }

    for (final OnModelErrorCallback callback
        in agent.canonicalOnModelErrorCallbacks) {
      try {
        await runWithCallbackScope<LlmResponse?>(
          CallbackInfo(
            type: CallbackType.onModelError,
            name: resolveCallbackName(callback),
          ),
          () => callback(callbackContext, request, cancelled),
          callbackContext: callbackContext,
        );
      } catch (_) {
        // Ignore callback errors during cancellation cleanup.
      }
    }
  }

  Future<LlmResponse?> _handleBeforeModelCallback(
    InvocationContext context,
    LlmRequest request,
    Event modelResponseEvent,
  ) async {
    final LlmAgent agent = context.agent as LlmAgent;
    final CallbackContext callbackContext = Context(
      context,
      eventActions: modelResponseEvent.actions,
    );

    final LlmResponse? pluginOverride = await context.pluginManager
        .runBeforeModelCallback(
          callbackContext: callbackContext,
          llmRequest: request,
        );
    if (pluginOverride != null) {
      return pluginOverride;
    }

    for (final BeforeModelCallback callback
        in agent.canonicalBeforeModelCallbacks) {
      final LlmResponse? response = await runWithCallbackScope<LlmResponse?>(
        CallbackInfo(
          type: CallbackType.beforeModel,
          name: resolveCallbackName(callback),
        ),
        () => callback(callbackContext, request),
        callbackContext: callbackContext,
      );
      if (response != null) {
        return response;
      }
    }

    return null;
  }

  Future<LlmResponse?> _handleAfterModelCallback(
    InvocationContext context,
    LlmResponse response,
    Event modelResponseEvent,
  ) async {
    final LlmAgent agent = context.agent as LlmAgent;
    final CallbackContext callbackContext = Context(
      context,
      eventActions: modelResponseEvent.actions,
    );
    final CallbackContext pluginCallbackContext = Context(
      context,
      eventActions: modelResponseEvent.actions,
    );

    final LlmResponse? pluginOverride = await context.pluginManager
        .runAfterModelCallback(
          callbackContext: pluginCallbackContext,
          llmResponse: response,
        );
    if (pluginOverride != null) {
      final LlmResponse? withGrounding = await _maybeAddGroundingMetadata(
        context,
        response,
        pluginOverride,
      );
      return _inheritUnsetStreamingFields(response, withGrounding);
    }

    for (final AfterModelCallback callback
        in agent.canonicalAfterModelCallbacks) {
      final LlmResponse? altered = await runWithCallbackScope<LlmResponse?>(
        CallbackInfo(
          type: CallbackType.afterModel,
          name: resolveCallbackName(callback),
        ),
        () => callback(callbackContext, response),
        callbackContext: callbackContext,
      );
      if (altered != null) {
        final LlmResponse? withGrounding = await _maybeAddGroundingMetadata(
          context,
          response,
          altered,
        );
        return _inheritUnsetStreamingFields(response, withGrounding);
      }
    }

    return _maybeAddGroundingMetadata(context, response);
  }

  static LlmResponse? _inheritUnsetStreamingFields(
    LlmResponse original,
    LlmResponse? replacement,
  ) {
    if (replacement == null || identical(replacement, original)) {
      return replacement;
    }
    final bool inheritPartial =
        replacement.partial == null && original.partial != null;
    final bool inheritTurnComplete =
        replacement.turnComplete == null && original.turnComplete != null;
    final bool inheritUsageMetadata =
        replacement.usageMetadata == null && original.usageMetadata != null;
    final bool inheritCacheCreationTokenCount =
        replacement.cacheCreationTokenCount == null &&
        original.cacheCreationTokenCount != null;
    if (!inheritPartial &&
        !inheritTurnComplete &&
        !inheritUsageMetadata &&
        !inheritCacheCreationTokenCount) {
      return replacement;
    }
    return replacement.copyWith(
      partial: inheritPartial ? original.partial : replacement.partial,
      turnComplete: inheritTurnComplete
          ? original.turnComplete
          : replacement.turnComplete,
      usageMetadata: inheritUsageMetadata
          ? original.usageMetadata
          : replacement.usageMetadata,
      cacheCreationTokenCount: inheritCacheCreationTokenCount
          ? original.cacheCreationTokenCount
          : replacement.cacheCreationTokenCount,
    );
  }

  Future<LlmResponse?> _maybeAddGroundingMetadata(
    InvocationContext context,
    LlmResponse response, [
    LlmResponse? override,
  ]) async {
    final LlmAgent agent = context.agent as LlmAgent;
    List<BaseTool>? tools = context.canonicalToolsCache;
    if (tools == null) {
      final BaseLlm resolvedModel = await resolveModelAsync(
        agent,
        context,
        llmRequest: currentBoundLlmRequest(context),
      );
      tools = await agent.canonicalTools(
        ReadonlyContext(context),
        resolvedModel,
      );
      context.canonicalToolsCache = tools;
    }
    final bool hasGroundingTool = tools.any(_toolPropagatesGroundingMetadata);
    if (!hasGroundingTool) {
      return override;
    }

    final Object? groundingMetadata =
        context.session.state['temp:_adk_grounding_metadata'];
    if (groundingMetadata == null) {
      return override;
    }
    if (!_isValidGroundingMetadata(groundingMetadata)) {
      developer.log(
        'Ignoring invalid temp:_adk_grounding_metadata: '
        '${groundingMetadata.runtimeType}',
        name: 'adk_dart.flows',
      );
      return override;
    }

    final LlmResponse target = override ?? response;
    target.groundingMetadata = groundingMetadata;
    return target;
  }

  static const Set<String> _groundingMetadataAllowedKeys = <String>{
    'groundingChunks',
    'grounding_chunks',
    'groundingSupports',
    'grounding_supports',
    'webSearchQueries',
    'web_search_queries',
    'searchEntryPoint',
    'search_entry_point',
    'retrievalMetadata',
    'retrieval_metadata',
    'retrievalQueries',
    'retrieval_queries',
    'googleMapsWidgetContextToken',
    'google_maps_widget_context_token',
    'sourceFlaggingUris',
    'source_flagging_uris',
    'imageSearchQueries',
    'image_search_queries',
  };

  bool _isValidGroundingMetadata(Object? raw) {
    if (raw is! Map) {
      return false;
    }
    for (final MapEntry<Object?, Object?> entry in raw.entries) {
      final Object? key = entry.key;
      if (key is! String || !_groundingMetadataAllowedKeys.contains(key)) {
        return false;
      }
      final Object? value = entry.value;
      if (value == null) {
        continue;
      }
      switch (key) {
        case 'webSearchQueries':
        case 'web_search_queries':
        case 'retrievalQueries':
        case 'retrieval_queries':
        case 'imageSearchQueries':
        case 'image_search_queries':
          if (value is! List || value.any((Object? e) => e is! String)) {
            return false;
          }
          break;
        case 'groundingChunks':
        case 'grounding_chunks':
        case 'groundingSupports':
        case 'grounding_supports':
        case 'sourceFlaggingUris':
        case 'source_flagging_uris':
          if (value is! List) {
            return false;
          }
          break;
        case 'searchEntryPoint':
        case 'search_entry_point':
        case 'retrievalMetadata':
        case 'retrieval_metadata':
          if (value is! Map) {
            return false;
          }
          break;
        case 'googleMapsWidgetContextToken':
        case 'google_maps_widget_context_token':
          if (value is! String) {
            return false;
          }
          break;
      }
    }
    return true;
  }

  Future<LlmResponse?> _handleModelErrorCallbacks(
    InvocationContext context,
    LlmRequest request,
    Event modelResponseEvent,
    Exception error,
  ) async {
    final LlmAgent agent = context.agent as LlmAgent;
    final CallbackContext callbackContext = Context(
      context,
      eventActions: modelResponseEvent.actions,
    );

    final LlmResponse? pluginHandled = await context.pluginManager
        .runOnModelErrorCallback(
          callbackContext: callbackContext,
          llmRequest: request,
          error: error,
        );
    if (pluginHandled != null) {
      return pluginHandled;
    }

    for (final OnModelErrorCallback callback
        in agent.canonicalOnModelErrorCallbacks) {
      final LlmResponse? handled = await runWithCallbackScope<LlmResponse?>(
        CallbackInfo(
          type: CallbackType.onModelError,
          name: resolveCallbackName(callback),
        ),
        () => callback(callbackContext, request, error),
        callbackContext: callbackContext,
      );
      if (handled != null) {
        return handled;
      }
    }

    return null;
  }

  Event _finalizeModelResponseEvent(
    LlmRequest request,
    LlmResponse response,
    Event modelResponseEvent,
  ) {
    final Event finalized = modelResponseEvent.copyWith(
      modelVersion: response.modelVersion,
      content: response.content?.copyWith(),
      partial: response.partial,
      turnComplete: response.turnComplete,
      finishReason: response.finishReason,
      errorCode: response.errorCode,
      errorMessage: response.errorMessage,
      interrupted: response.interrupted,
      customMetadata: response.customMetadata,
      usageMetadata: response.usageMetadata,
      cacheCreationTokenCount: response.cacheCreationTokenCount,
      inputTranscription: response.inputTranscription,
      outputTranscription: response.outputTranscription,
      avgLogprobs: response.avgLogprobs,
      logprobsResult: response.logprobsResult,
      cacheMetadata: response.cacheMetadata,
      citationMetadata: response.citationMetadata,
      groundingMetadata: response.groundingMetadata,
      urlContextMetadata: response.urlContextMetadata,
      interactionId: response.interactionId,
      liveSessionId: response.liveSessionId,
      liveSessionResumptionUpdate: response.liveSessionResumptionUpdate,
      goAway: response.goAway,
      voiceActivity: response.voiceActivity,
    );

    if (finalized.content != null) {
      final List<FunctionCall> calls = finalized.getFunctionCalls();
      if (calls.isNotEmpty) {
        flow_functions.populateClientFunctionCallId(finalized);
        finalized.longRunningToolIds = flow_functions
            .getLongRunningFunctionCalls(calls, request.toolsDict);
        _populateToolDisplayNames(finalized, calls, request.toolsDict);
      }
    }

    return finalized;
  }

  void _populateToolDisplayNames(
    Event modelResponseEvent,
    List<FunctionCall> functionCalls,
    Map<String, BaseTool> toolsDict,
  ) {
    final Map<String, String> displayNames = <String, String>{};
    for (final FunctionCall functionCall in functionCalls) {
      final String name = functionCall.name;
      if (name.isEmpty || !toolsDict.containsKey(name)) {
        continue;
      }
      final BaseTool tool = toolsDict[name]!;
      String? title;
      final String? directTitle = tool.title?.trim();
      if (directTitle != null && directTitle.isNotEmpty) {
        title = directTitle;
      } else {
        final Object? metaTitle = tool.customMetadata?['title'];
        if (metaTitle is String) {
          final String trimmedMeta = metaTitle.trim();
          if (trimmedMeta.isNotEmpty) {
            title = trimmedMeta;
          }
        }
      }
      if (title != null && title.isNotEmpty) {
        displayNames[name] = title;
      }
    }
    if (displayNames.isNotEmpty) {
      final Map<String, dynamic> customMetadata =
          modelResponseEvent.customMetadata != null
          ? Map<String, dynamic>.from(modelResponseEvent.customMetadata!)
          : <String, dynamic>{};
      final Object? rawExisting = customMetadata[toolDisplayNamesMetadataKey];
      final Map<String, Object?> existingNames = rawExisting is Map
          ? rawExisting.map((Object? k, Object? v) => MapEntry('$k', v))
          : <String, Object?>{};
      customMetadata[toolDisplayNamesMetadataKey] = <String, Object?>{
        ...existingNames,
        ...displayNames,
      };
      modelResponseEvent.customMetadata = customMetadata;
    }
  }

  /// Flushes cached live audio and visual events based on control flags in [response].
  Future<List<Event>> handleControlEventFlush(
    InvocationContext context,
    LlmResponse response,
  ) async {
    if (response.interrupted == true) {
      return audioCacheManager.flushCaches(
        context,
        flushUserAudio: false,
        flushUserVisual: false,
        flushModelAudio: true,
      );
    }
    if (response.turnComplete == true) {
      return audioCacheManager.flushCaches(
        context,
        flushUserAudio: true,
        flushUserVisual: true,
        flushModelAudio: true,
      );
    }
    return const <Event>[];
  }

  bool _hasSettledResponses(Event functionResponseEvent) {
    final Map<String, Object> awaitingIds =
        functionResponseEvent.actions.requestedToolConfirmations;
    return functionResponseEvent.getFunctionResponses().any(
      (FunctionResponse fr) => !awaitingIds.containsKey(fr.id),
    );
  }

  static bool _toolPropagatesGroundingMetadata(BaseTool tool) {
    return tool.propagateGroundingMetadata ||
        tool.name == 'google_search_agent';
  }

  Future<BaseLlm> _getFlowLlm(InvocationContext context, LlmRequest request) {
    return runWithBoundLlmRequest(context, request, () => _getLlm(context));
  }

  Future<BaseLlm> _getLlm(InvocationContext context) async {
    final LlmAgent agent = context.agent as LlmAgent;
    final Object? rawConfig = context.session.state['_adk_replay_config'];
    if (rawConfig is Map) {
      final ConformanceJson config = rawConfig is Map<String, Object?>
          ? rawConfig
          : asConformanceObjectMap(rawConfig);
      context.session.state['_adk_replay_config'] = config;
      final int userMessageIndex = asConformanceInt(
        config['user_message_index'],
      );
      final Object? rawReplayIndexes = config['_adk_replay_indexes'];
      final ConformanceJson replayIndexes =
          rawReplayIndexes is Map<String, Object?>
          ? rawReplayIndexes
          : asConformanceObjectMap(rawReplayIndexes);
      final String replayKey = '${agent.name}::$userMessageIndex';
      final int currentReplayIndex = asConformanceInt(replayIndexes[replayKey]);
      config['current_replay_index'] = currentReplayIndex;
      replayIndexes[replayKey] = currentReplayIndex + 1;
      config['_adk_replay_indexes'] = replayIndexes;
      return ConformanceReplayLlm(config: config, agentName: agent.name);
    }

    return resolveModelAsync(
      agent,
      context,
      live: context.liveRequestQueue != null,
      llmRequest: currentBoundLlmRequest(context),
    );
  }

  BaseAgent _getAgentToRun(
    InvocationContext context,
    String agentName, {
    bool allowSelfTransfer = false,
  }) {
    final BaseAgent currentAgent = context.agent;
    final BaseAgent? agent = currentAgent.rootAgent.findAgent(agentName);
    if (agent == null) {
      throw StateError('Agent $agentName not found in the agent tree.');
    }
    if (agentName == currentAgent.name) {
      if (allowSelfTransfer) {
        return currentAgent;
      }
      throw ArgumentError("Agent '$agentName' cannot transfer to itself.");
    }
    if (currentAgent is LlmAgent) {
      if (agent.parentAgent != null &&
          currentAgent.parentAgent != null &&
          agent.parentAgent!.name == currentAgent.parentAgent!.name &&
          currentAgent.disallowTransferToPeers) {
        throw ArgumentError(
          "Cannot transfer from '${currentAgent.name}' to peer agent '$agentName': disallow_transfer_to_peers is set.",
        );
      }
      if (currentAgent.parentAgent != null &&
          currentAgent.parentAgent!.name == agent.name &&
          currentAgent.disallowTransferToParent) {
        throw ArgumentError(
          "Cannot transfer from '${currentAgent.name}' to parent agent '$agentName': disallow_transfer_to_parent is set.",
        );
      }
      for (final BaseAgent target in getTransferTargets(currentAgent)) {
        if (target.name == agentName) {
          return target;
        }
      }
      throw ArgumentError(
        "Agent '${currentAgent.name}' is not allowed to transfer to agent '$agentName'.",
      );
    }
    return agent;
  }
}

/// Returns whether the LLM response contains meaningful, actionable content.
///
/// A response is considered to have meaningful content if it contains at least
/// one part with:
/// - An active function call or function response
/// - Executable code or a code execution result
/// - Inline data or file data
/// - Non-thought, non-whitespace text
bool hasMeaningfulContent(LlmResponse? response) {
  if (response == null ||
      response.content == null ||
      response.content!.parts.isEmpty) {
    return false;
  }

  for (final Part part in response.content!.parts) {
    if (part.functionCall != null) {
      return true;
    }
    if (part.functionResponse != null) {
      return true;
    }
    if (part.executableCode != null) {
      return true;
    }
    if (part.codeExecutionResult != null) {
      return true;
    }
    if (part.inlineData != null) {
      return true;
    }
    if (part.fileData != null) {
      return true;
    }
    if (!part.thought && part.text != null && part.text!.trim().isNotEmpty) {
      return true;
    }
  }

  return false;
}

/// Resolves credentials for every `BaseToolset` with auth on [agent].
///
/// Populates `context.credentialByKey` for resolved credentials and returns
/// pending [AuthConfig] requests keyed by toolset auth credential ID for
/// toolsets whose credential is not yet available.
Future<Map<String, AuthConfig>> resolveToolsetCredentials(
  InvocationContext context,
  BaseAgent agent,
) async {
  final Map<String, AuthConfig> pendingAuthRequests = <String, AuthConfig>{};
  if (agent is! LlmAgent || agent.tools.isEmpty) {
    return pendingAuthRequests;
  }

  final Context callbackContext = Context(context);
  for (final Object toolUnion in agent.tools) {
    if (toolUnion is! BaseToolset) {
      continue;
    }

    final AuthConfig? authConfig = toolUnion.getAuthConfig()?.copyWith();
    if (authConfig == null) {
      continue;
    }

    AuthCredential? credential;
    try {
      credential = await CredentialManager(
        authConfig: authConfig,
      ).getAuthCredential(callbackContext);
    } catch (_) {
      // Keep toolset execution tolerant to auth validation errors.
      continue;
    }

    if (credential != null) {
      context.credentialByKey[authConfig.credentialKey] = credential.copyWith();
      continue;
    }

    final String toolsetCredentialId =
        '$toolsetAuthCredentialIdPrefix${toolUnion.runtimeType}';
    try {
      pendingAuthRequests[toolsetCredentialId] = AuthHandler(
        authConfig: authConfig,
      ).generateAuthRequest();
    } on ArgumentError {
      // Invalid auth config should not block tools that can still run unauthenticated.
      continue;
    }
  }

  return pendingAuthRequests;
}
