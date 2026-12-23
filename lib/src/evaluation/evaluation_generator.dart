/// Evaluation trajectory generation helpers for eval sets.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import '../agents/base_agent.dart';
import '../agents/callback_context.dart';
import '../agents/live_request_queue.dart';
import '../agents/run_config.dart';
import '../apps/app.dart';
import '../artifacts/base_artifact_service.dart';
import '../artifacts/in_memory_artifact_service.dart';
import '../events/event.dart';
import '../events/internal_metadata.dart';
import '../events/rewind_events.dart';
import '../memory/base_memory_service.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../plugins/base_plugin.dart';
import '../runners/runner.dart';
import '../sessions/base_session_service.dart';
import '../sessions/in_memory_session_service.dart';
import '../sessions/schemas/v1.dart' show decodeEventData;
import '../sessions/session.dart';
import '../tools/base_tool.dart';
import '../tools/tool_context.dart';
import '../types/content.dart';
import '../utils/platform_io/file_io.dart';
import 'app_details.dart';
import 'common.dart';
import 'eval_case.dart';
import 'eval_set.dart';
import 'simulation/user_simulator.dart';
import 'simulation/user_simulator_provider.dart';
import '_retry_options_utils.dart';
import '_sse_streaming_utils.dart';
import 'request_intercepter_plugin.dart';

/// Author value used for synthetic user events.
const String userAuthor = 'user';

/// Fallback author label for agent-generated events.
const String defaultAuthor = 'agent';

/// Default application name used when an [EvalCase] has no [SessionInput].
const String defaultEvalAppName = 'EvaluationGenerator';

/// Default user identifier used when an [EvalCase] has no [SessionInput].
const String defaultEvalUserId = 'test_user_id';

/// Resolves `(appName, userId)` for an evaluation session from [initialSession].
(String, String) getEvalSessionAppNameAndUserId(SessionInput? initialSession) {
  if (initialSession == null) {
    return (defaultEvalAppName, defaultEvalUserId);
  }
  return (
    initialSession.appName.isNotEmpty
        ? initialSession.appName
        : defaultEvalAppName,
    initialSession.userId.isNotEmpty
        ? initialSession.userId
        : defaultEvalUserId,
  );
}

/// Generated responses for one [EvalCase] across repeated runs.
class EvalCaseResponses {
  /// Creates generated responses for one eval case.
  EvalCaseResponses({required this.evalCase, List<List<Invocation>>? responses})
    : responses = responses ?? <List<Invocation>>[];

  /// Source eval case.
  final EvalCase evalCase;

  /// Repeated invocation trajectories produced for the case.
  final List<List<Invocation>> responses;
}

/// Generates inference trajectories from eval sets.
class EvaluationGenerator {
  /// Runs [evalSet] against [rootAgent] and returns generated trajectories.
  ///
  /// When [parallelism] is provided (must be `>= 1`), at most [parallelism]
  /// eval case runs execute concurrently while preserving the output ordering
  /// of `evalSet.evalCases` and repetitions.
  static Future<List<EvalCaseResponses>> generateResponses({
    required EvalSet evalSet,
    required BaseAgent rootAgent,
    int repeatNum = 3,
    String appName = 'EvaluationGenerator',
    String userId = 'test_user_id',
    UserSimulatorProvider? userSimulatorProvider,
    int? parallelism,
    bool enableSseStreaming = false,
  }) async {
    validateEnableSseStreaming(enableSseStreaming);
    if (repeatNum < 1) {
      throw ArgumentError.value(
        repeatNum,
        'repeatNum',
        'Input should be greater than or equal to 1',
      );
    }
    if (parallelism != null && parallelism < 1) {
      throw ArgumentError.value(
        parallelism,
        'parallelism',
        'Input should be greater than or equal to 1',
      );
    }
    final UserSimulatorProvider simulatorProvider =
        userSimulatorProvider ?? UserSimulatorProvider();

    if (parallelism == null || parallelism == 1) {
      final List<EvalCaseResponses> results = <EvalCaseResponses>[];
      for (final EvalCase evalCase in evalSet.evalCases) {
        final List<List<Invocation>> responses = <List<Invocation>>[];
        for (int i = 0; i < repeatNum; i += 1) {
          final UserSimulator? userSimulator = _resolveUserSimulator(
            evalCase,
            simulatorProvider,
          );
          final (String caseAppName, String caseUserId) =
              evalCase.sessionInput != null
              ? getEvalSessionAppNameAndUserId(evalCase.sessionInput)
              : (appName, userId);
          responses.add(
            await _runEvalCase(
              rootAgent: rootAgent,
              evalCase: evalCase,
              userSimulator: userSimulator,
              appName: caseAppName,
              userId: caseUserId,
              enableSseStreaming: enableSseStreaming,
            ),
          );
        }
        results.add(
          EvalCaseResponses(evalCase: evalCase, responses: responses),
        );
      }
      return results;
    }

    final _EvalSemaphore semaphore = _EvalSemaphore(parallelism);
    final List<List<Future<List<Invocation>>>> futureMatrix =
        <List<Future<List<Invocation>>>>[];
    for (final EvalCase evalCase in evalSet.evalCases) {
      final List<Future<List<Invocation>>> caseFutures =
          <Future<List<Invocation>>>[];
      for (int i = 0; i < repeatNum; i += 1) {
        caseFutures.add(
          semaphore.withPermit(() async {
            final UserSimulator? userSimulator = _resolveUserSimulator(
              evalCase,
              simulatorProvider,
            );
            final (String caseAppName, String caseUserId) =
                evalCase.sessionInput != null
                ? getEvalSessionAppNameAndUserId(evalCase.sessionInput)
                : (appName, userId);
            return _runEvalCase(
              rootAgent: rootAgent,
              evalCase: evalCase,
              userSimulator: userSimulator,
              appName: caseAppName,
              userId: caseUserId,
              enableSseStreaming: enableSseStreaming,
            );
          }),
        );
      }
      futureMatrix.add(caseFutures);
    }

    final List<EvalCaseResponses> results = <EvalCaseResponses>[];
    for (int caseIdx = 0; caseIdx < evalSet.evalCases.length; caseIdx += 1) {
      final List<List<Invocation>> responses = await Future.wait(
        futureMatrix[caseIdx],
      );
      results.add(
        EvalCaseResponses(
          evalCase: evalSet.evalCases[caseIdx],
          responses: responses,
        ),
      );
    }
    return results;
  }

  static UserSimulator? _resolveUserSimulator(
    EvalCase evalCase,
    UserSimulatorProvider userSimulatorProvider,
  ) {
    final bool hasConversationData =
        evalCase.conversation != null || evalCase.conversationScenario != null;
    if (!hasConversationData) {
      // Backward compatibility: older eval cases may only have `input`.
      return null;
    }
    return userSimulatorProvider.provide(evalCase);
  }

  static Future<List<Invocation>> _runEvalCase({
    required BaseAgent rootAgent,
    required EvalCase evalCase,
    required UserSimulator? userSimulator,
    required String appName,
    required String userId,
    bool enableSseStreaming = false,
  }) async {
    return generateInferencesFromRootAgent(
      rootAgent: rootAgent,
      userSimulator: userSimulator,
      evalCase: evalCase,
      initialSession: evalCase.sessionInput,
      appName: appName,
      userId: userId,
      enableSseStreaming: enableSseStreaming,
    );
  }

  /// Generates evaluation [Invocation]s by running [rootAgent] (or [app])
  /// against [userSimulator] or [evalCase].
  static Future<List<Invocation>> generateInferencesFromRootAgent({
    required BaseAgent rootAgent,
    UserSimulator? userSimulator,
    EvalCase? evalCase,
    SessionInput? initialSession,
    String? sessionId,
    BaseSessionService? sessionService,
    BaseArtifactService? artifactService,
    BaseMemoryService? memoryService,
    App? app,
    String? appName,
    String? userId,
    bool enableSseStreaming = false,
  }) async {
    validateEnableSseStreaming(enableSseStreaming);
    final (String resolvedAppName, String resolvedUserId) =
        initialSession != null
        ? getEvalSessionAppNameAndUserId(initialSession)
        : (
            appName ?? app?.name ?? defaultEvalAppName,
            userId ?? defaultEvalUserId,
          );
    final BaseSessionService resolvedSessionService =
        sessionService ?? InMemorySessionService();
    final BaseArtifactService resolvedArtifactService =
        artifactService ?? InMemoryArtifactService();
    final RequestIntercepterPlugin requestIntercepterPlugin =
        RequestIntercepterPlugin();
    final EnsureRetryOptionsPlugin ensureRetryOptionsPlugin =
        EnsureRetryOptionsPlugin();
    final _InvocationTimingPlugin timingPlugin = _InvocationTimingPlugin();
    final List<BasePlugin> plugins = <BasePlugin>[
      requestIntercepterPlugin,
      ensureRetryOptionsPlugin,
      timingPlugin,
    ];
    final App runnerApp = _buildEvalRunnerApp(
      app: app,
      appName: resolvedAppName,
      rootAgent: rootAgent,
      internalEvalPlugins: plugins,
    );
    final Runner runner = Runner(
      app: runnerApp,
      appName: resolvedAppName.isNotEmpty ? resolvedAppName : null,
      sessionService: resolvedSessionService,
      artifactService: resolvedArtifactService,
      memoryService: memoryService,
    );

    try {
      final String? pinnedSessionId = initialSession?.sessionId;
      final String effectiveSessionId =
          pinnedSessionId != null && pinnedSessionId.isNotEmpty
          ? pinnedSessionId
          : (sessionId ??
                'eval_${DateTime.now().microsecondsSinceEpoch}_${evalCase?.evalId ?? 'case'}');

      final existing = await resolvedSessionService.getSession(
        appName: runner.appName,
        userId: resolvedUserId,
        sessionId: effectiveSessionId,
      );
      if (existing == null) {
        final created = await resolvedSessionService.createSession(
          appName: runner.appName,
          userId: resolvedUserId,
          sessionId: effectiveSessionId,
          state: initialSession?.state,
        );
        final List<Event>? seedEvents = initialSession?.events;
        if (seedEvents != null && seedEvents.isNotEmpty) {
          for (final Event event in seedEvents) {
            await resolvedSessionService.appendEvent(
              session: created,
              event: markRestored(event.copyWith()),
            );
          }
        }
      }

      final List<Event> allEvents = <Event>[];
      final Map<String, double> durationsByInvocationId = <String, double>{};
      final Map<String, double> ttftByInvocationId = <String, double>{};

      Future<void> runSingleTurn(Content userContent) async {
        final Stopwatch turnWatch = Stopwatch()..start();
        String? turnInvocationId;
        double? firstTokenElapsedSec;
        await for (final Event event
            in _generateInferencesForSingleUserInvocation(
              runner: runner,
              userId: resolvedUserId,
              sessionId: effectiveSessionId,
              userContent: userContent,
              enableSseStreaming: enableSseStreaming,
            )) {
          turnInvocationId ??= event.invocationId;
          if (enableSseStreaming) {
            if (firstTokenElapsedSec == null && _hasVisibleText(event)) {
              firstTokenElapsedSec = _round3(
                turnWatch.elapsedMicroseconds / 1e6,
              );
            }
            if (event.partial == true) {
              continue;
            }
          }
          allEvents.add(event);
        }
        turnWatch.stop();
        if (turnInvocationId != null) {
          durationsByInvocationId[turnInvocationId] = _round3(
            turnWatch.elapsedMicroseconds / 1e6,
          );
          if (firstTokenElapsedSec != null) {
            ttftByInvocationId[turnInvocationId] = firstTokenElapsedSec;
          }
        }
      }

      if (userSimulator != null) {
        while (true) {
          final NextUserMessage nextUserMessage = await userSimulator
              .getNextUserMessage(_cloneEvents(allEvents));
          if (nextUserMessage.status != Status.success ||
              nextUserMessage.userMessage == null) {
            break;
          }
          await runSingleTurn(nextUserMessage.userMessage!);
        }
      } else if (evalCase != null) {
        final List<Content> userMessages = _collectUserMessages(evalCase);
        for (final Content userContent in userMessages) {
          await runSingleTurn(userContent);
        }
      }

      final Map<String, AppDetails> appDetailsByInvocationId =
          _getAppDetailsByInvocationId(allEvents, requestIntercepterPlugin);

      return convertEventsToEvalInvocations(
        allEvents,
        appDetailsPerInvocation: appDetailsByInvocationId,
        durationsPerInvocation: durationsByInvocationId,
        modelDurationsPerInvocation: timingPlugin.modelDurationsSeconds(),
        toolDurationsPerInvocation: timingPlugin.toolDurationsSeconds(),
        timeToFirstResponseTokenPerInvocation: ttftByInvocationId,
      );
    } finally {
      await runner.close();
    }
  }

  /// Generates evaluation [Invocation]s in Live (bidirectional streaming) mode.
  static Future<List<Invocation>> generateInferencesFromRootAgentLive({
    required BaseAgent rootAgent,
    UserSimulator? userSimulator,
    EvalCase? evalCase,
    SessionInput? initialSession,
    String? sessionId,
    BaseSessionService? sessionService,
    BaseArtifactService? artifactService,
    BaseMemoryService? memoryService,
    App? app,
    String? appName,
    String? userId,
    int liveTimeoutSeconds = 30,
  }) async {
    final (String resolvedAppName, String resolvedUserId) =
        initialSession != null
        ? getEvalSessionAppNameAndUserId(initialSession)
        : (
            appName ?? app?.name ?? defaultEvalAppName,
            userId ?? defaultEvalUserId,
          );
    final BaseSessionService resolvedSessionService =
        sessionService ?? InMemorySessionService();
    final BaseArtifactService resolvedArtifactService =
        artifactService ?? InMemoryArtifactService();
    final RequestIntercepterPlugin requestIntercepterPlugin =
        RequestIntercepterPlugin();
    final EnsureRetryOptionsPlugin ensureRetryOptionsPlugin =
        EnsureRetryOptionsPlugin();
    final _InvocationTimingPlugin timingPlugin = _InvocationTimingPlugin();
    final List<BasePlugin> plugins = <BasePlugin>[
      requestIntercepterPlugin,
      ensureRetryOptionsPlugin,
      timingPlugin,
    ];
    final App runnerApp = _buildEvalRunnerApp(
      app: app,
      appName: resolvedAppName,
      rootAgent: rootAgent,
      internalEvalPlugins: plugins,
    );
    final Runner runner = Runner(
      app: runnerApp,
      appName: resolvedAppName.isNotEmpty ? resolvedAppName : null,
      sessionService: resolvedSessionService,
      artifactService: resolvedArtifactService,
      memoryService: memoryService,
    );

    try {
      final String? pinnedSessionId = initialSession?.sessionId;
      final String effectiveSessionId =
          pinnedSessionId != null && pinnedSessionId.isNotEmpty
          ? pinnedSessionId
          : (sessionId ??
                'eval_live_${DateTime.now().microsecondsSinceEpoch}_${evalCase?.evalId ?? 'case'}');

      final existing = await resolvedSessionService.getSession(
        appName: runner.appName,
        userId: resolvedUserId,
        sessionId: effectiveSessionId,
      );
      if (existing == null) {
        final created = await resolvedSessionService.createSession(
          appName: runner.appName,
          userId: resolvedUserId,
          sessionId: effectiveSessionId,
          state: initialSession?.state,
        );
        final List<Event>? seedEvents = initialSession?.events;
        if (seedEvents != null && seedEvents.isNotEmpty) {
          for (final Event event in seedEvents) {
            await resolvedSessionService.appendEvent(
              session: created,
              event: markRestored(event.copyWith()),
            );
          }
        }
      }

      final List<Event> allEvents = <Event>[];
      final Map<String, double> durationsByInvocationId = <String, double>{};

      Future<void> runLiveTurn(Content userContent) async {
        final LiveRequestQueue queue = LiveRequestQueue()
          ..sendContent(userContent)
          ..close();
        final Stopwatch turnWatch = Stopwatch()..start();
        String? turnInvocationId;
        await for (final Event event in runner
            .runLive(
              userId: resolvedUserId,
              sessionId: effectiveSessionId,
              liveRequestQueue: queue,
              runConfig: RunConfig(
                streamingMode: StreamingMode.bidi,
                responseModalities: const <String>['TEXT'],
              ),
            )
            .timeout(Duration(seconds: liveTimeoutSeconds))) {
          if (turnInvocationId == null) {
            turnInvocationId = event.invocationId;
            allEvents.add(
              Event(
                invocationId: turnInvocationId,
                author: userAuthor,
                content: userContent.copyWith(),
              ),
            );
          }
          allEvents.add(event);
        }
        turnWatch.stop();
        if (turnInvocationId == null) {
          final String syntheticId = 'e-${Event.newId()}';
          allEvents.add(
            Event(
              invocationId: syntheticId,
              author: userAuthor,
              content: userContent.copyWith(),
            ),
          );
          durationsByInvocationId[syntheticId] = _round3(
            turnWatch.elapsedMicroseconds / 1e6,
          );
        } else {
          durationsByInvocationId[turnInvocationId] = _round3(
            turnWatch.elapsedMicroseconds / 1e6,
          );
        }
      }

      if (userSimulator != null) {
        while (true) {
          final NextUserMessage nextUserMessage = await userSimulator
              .getNextUserMessage(_cloneEvents(allEvents));
          if (nextUserMessage.status != Status.success ||
              nextUserMessage.userMessage == null) {
            break;
          }
          await runLiveTurn(nextUserMessage.userMessage!);
        }
      } else if (evalCase != null) {
        final List<Content> userMessages = _collectUserMessages(evalCase);
        for (final Content userContent in userMessages) {
          await runLiveTurn(userContent);
        }
      }

      final Map<String, AppDetails> appDetailsByInvocationId =
          _getAppDetailsByInvocationId(allEvents, requestIntercepterPlugin);

      return convertEventsToEvalInvocations(
        allEvents,
        appDetailsPerInvocation: appDetailsByInvocationId,
        durationsPerInvocation: durationsByInvocationId,
        modelDurationsPerInvocation: timingPlugin.modelDurationsSeconds(),
        toolDurationsPerInvocation: timingPlugin.toolDurationsSeconds(),
      );
    } finally {
      await runner.close();
    }
  }

  /// Runs one user invocation and yields normalized user/agent events.
  static Stream<Event> _generateInferencesForSingleUserInvocation({
    required Runner runner,
    required String userId,
    required String sessionId,
    required Content userContent,
    bool enableSseStreaming = false,
  }) async* {
    validateEnableSseStreaming(enableSseStreaming);
    String? invocationId;
    await for (final Event event in runner.runAsync(
      userId: userId,
      sessionId: sessionId,
      newMessage: userContent,
      runConfig: enableSseStreaming
          ? RunConfig(streamingMode: StreamingMode.sse)
          : null,
    )) {
      if (invocationId == null) {
        invocationId = event.invocationId;
        yield Event(
          invocationId: invocationId,
          author: userAuthor,
          content: userContent.copyWith(),
        );
      }
      yield event;
    }
    if (invocationId == null) {
      // The runner produced no events (for example, a silent turn or an early
      // before_agent_callback exit). Emit a synthetic user event with a fresh
      // invocation_id so the turn is still represented in the trajectory and
      // later turns stay aligned with expected invocations.
      yield Event(
        invocationId: 'e-${Event.newId()}',
        author: userAuthor,
        content: userContent.copyWith(),
      );
    }
  }

  /// Collects initial user messages from an [EvalCase].
  static List<Content> _collectUserMessages(EvalCase evalCase) {
    if (evalCase.conversation != null && evalCase.conversation!.isNotEmpty) {
      return evalCase.conversation!.map((Invocation invocation) {
        return _contentFromEvalJson(invocation.userContent);
      }).toList();
    }
    if (evalCase.conversationScenario != null) {
      return <Content>[
        Content.userText(evalCase.conversationScenario!.startingPrompt),
      ];
    }
    if (evalCase.input.isNotEmpty) {
      return <Content>[Content.userText(evalCase.input)];
    }
    return <Content>[];
  }

  /// Converts raw runner events into eval [Invocation] objects.
  static List<Invocation> convertEventsToEvalInvocations(
    List<Event> events, {
    Map<String, AppDetails>? appDetailsPerInvocation,
    Map<String, double>? durationsPerInvocation,
    Map<String, double>? modelDurationsPerInvocation,
    Map<String, double>? toolDurationsPerInvocation,
    Map<String, double>? timeToFirstResponseTokenPerInvocation,
  }) {
    final Map<String, List<Event>> eventsByInvocationId =
        _collectEventsByInvocationId(getActiveEvents(events));

    final List<Invocation> invocations = <Invocation>[];
    eventsByInvocationId.forEach((String invocationId, List<Event> bucket) {
      final ({
        Map<int, Event> pairedUsageByTarget,
        Set<int> consumedUsageIndices,
      })
      usagePairing = _pairStandaloneUsageEvents(bucket);
      final Map<int, Event> pairedUsageByTarget =
          usagePairing.pairedUsageByTarget;
      final Set<int> consumedUsageIndices = usagePairing.consumedUsageIndices;

      EvalJsonMap? finalResponse;
      Event? finalEvent;
      int? finalEventIdx;
      EvalJsonMap? userContent;
      double invocationTimestamp = 0.0;

      for (int idx = 0; idx < bucket.length; idx++) {
        final Event event = bucket[idx];
        final String currentAuthor = (event.author).toLowerCase();
        if (currentAuthor == userAuthor) {
          if (userContent == null ||
              (event.content != null &&
                  !_hasOnlyFunctionResponses(event.content!))) {
            userContent = _contentToEvalJson(event.content);
            invocationTimestamp = event.timestamp;
          }
          continue;
        }
        if (consumedUsageIndices.contains(idx)) {
          continue;
        }
        if (event.content != null &&
            event.content!.parts.isNotEmpty &&
            event.isFinalResponse()) {
          finalResponse = _contentToEvalJson(event.content);
          finalEvent = event;
          finalEventIdx = idx;
        }
      }

      final List<InvocationEvent> eventsToAdd = <InvocationEvent>[];
      final Set<int> mergedBucketIndices = <int>{};
      for (int idx = 0; idx < bucket.length; idx++) {
        final Event event = bucket[idx];
        final String currentAuthor = (event.author).toLowerCase();
        if (currentAuthor == userAuthor) {
          continue;
        }
        if (consumedUsageIndices.contains(idx)) {
          continue;
        }

        final Event? pairedUsage = pairedUsageByTarget[idx];
        final Object? effectiveUsage =
            event.usageMetadata ?? pairedUsage?.usageMetadata;
        final String? effectiveModelVersion =
            event.modelVersion ?? pairedUsage?.modelVersion;

        if (identical(event, finalEvent) && idx == finalEventIdx) {
          if (event.groundingMetadata != null ||
              effectiveUsage != null ||
              effectiveModelVersion != null) {
            mergedBucketIndices.add(idx);
            eventsToAdd.add(
              InvocationEvent(
                author: event.author.isEmpty ? defaultAuthor : event.author,
                content: event.getFunctionCalls().isNotEmpty
                    ? _contentToEvalJson(event.content)
                    : null,
                groundingMetadata: _metadataToEvalJson(event.groundingMetadata),
                usageMetadata: _metadataToEvalJson(effectiveUsage),
                modelVersion: effectiveModelVersion,
              ),
            );
          }
          continue;
        }

        bool shouldIncludeContent = false;
        if (event.content != null && event.content!.parts.isNotEmpty) {
          for (final Part part in event.content!.parts) {
            if (part.functionCall != null ||
                part.functionResponse != null ||
                part.inlineData != null ||
                part.fileData != null ||
                part.executableCode != null ||
                part.codeExecutionResult != null ||
                (part.text != null && part.text!.isNotEmpty)) {
              shouldIncludeContent = true;
              break;
            }
          }
        }

        if (shouldIncludeContent ||
            event.groundingMetadata != null ||
            effectiveUsage != null) {
          mergedBucketIndices.add(idx);
          eventsToAdd.add(
            InvocationEvent(
              author: event.author.isEmpty ? defaultAuthor : event.author,
              content: shouldIncludeContent
                  ? _contentToEvalJson(event.content)
                  : null,
              groundingMetadata: _metadataToEvalJson(event.groundingMetadata),
              usageMetadata: _metadataToEvalJson(effectiveUsage),
              modelVersion: effectiveModelVersion,
            ),
          );
        }
      }

      final Object? userParts = userContent?['parts'];
      final bool hasUserParts = userParts is List && userParts.isNotEmpty;
      if (!hasUserParts && finalResponse == null && eventsToAdd.isEmpty) {
        return;
      }

      final Invocation invocation = Invocation(
        invocationId: invocationId,
        userContent: userContent ?? <String, Object?>{},
        finalResponse: finalResponse,
        intermediateData: InvocationEvents(invocationEvents: eventsToAdd),
        creationTimestamp: invocationTimestamp,
        duration: durationsPerInvocation?[invocationId],
        modelDuration: modelDurationsPerInvocation?[invocationId],
        toolDuration: toolDurationsPerInvocation?[invocationId],
        timeToFirstResponseToken:
            timeToFirstResponseTokenPerInvocation?[invocationId],
        appDetails: appDetailsPerInvocation?[invocationId],
      )..inferenceCallCount = _countStreamedInferenceCalls(
          bucket,
          mergedBucketIndices,
          pairedUsageByTarget,
        );
      invocations.add(invocation);
    });

    return invocations;
  }

  static App _buildEvalRunnerApp({
    required App? app,
    required String appName,
    required BaseAgent rootAgent,
    required List<BasePlugin> internalEvalPlugins,
  }) {
    if (app == null) {
      if (appName.isEmpty) {
        throw ArgumentError(
          'app_name is required when agent is provided without app.',
        );
      }
      return App.unvalidated(
        name: appName,
        rootAgent: rootAgent,
        plugins: List<BasePlugin>.from(internalEvalPlugins),
      );
    }
    return App.unvalidated(
      name: app.name,
      rootAgent: rootAgent,
      plugins: <BasePlugin>[...app.plugins, ...internalEvalPlugins],
      eventsCompactionConfig: app.eventsCompactionConfig,
      contextCacheConfig: app.contextCacheConfig,
      resumabilityConfig: app.resumabilityConfig,
    );
  }

  static int? _countStreamedInferenceCalls(
    List<Event> events,
    Set<int> mergedBucketIndices,
    Map<int, Event> pairedUsageByTarget,
  ) {
    final Set<(String, String?)> turnBoundedKeys = <(String, String?)>{
      for (final Event event in events)
        if (event.author.toLowerCase() != userAuthor &&
            (event.liveSessionId != null ||
                event.turnComplete == true ||
                event.interrupted == true))
          (event.author, event.liveSessionId),
    };
    final Set<(String, String?)> streamKeys = <(String, String?)>{
      ...turnBoundedKeys,
      for (final Event event in events)
        if (event.author.toLowerCase() != userAuthor && event.partial == true)
          (event.author, event.liveSessionId),
    };
    if (streamKeys.isEmpty) {
      return null;
    }

    int count = 0;
    final Set<(String, String?)> activeSessions = <(String, String?)>{};
    for (int idx = 0; idx < events.length; idx += 1) {
      final Event event = events[idx];
      if (event.author.toLowerCase() == userAuthor) {
        if (event.inputTranscription == null && event.liveSessionId == null) {
          activeSessions.clear();
        }
        continue;
      }

      final Event? pairedUsage = pairedUsageByTarget[idx];
      final Object? effectiveUsage =
          event.usageMetadata ?? pairedUsage?.usageMetadata;
      final String? effectiveModelVersion =
          event.modelVersion ?? pairedUsage?.modelVersion;

      final bool hasModelData =
          effectiveModelVersion != null || effectiveUsage != null;
      final bool hasPayload =
          (event.content != null && event.content!.parts.isNotEmpty) ||
          effectiveUsage != null ||
          (event.groundingMetadata != null &&
              event.turnComplete != true &&
              event.interrupted != true);
      final (String, String?) key = (event.author, event.liveSessionId);
      if (mergedBucketIndices.contains(idx) && hasModelData && hasPayload) {
        if (!streamKeys.contains(key)) {
          count += 1;
        } else if (!activeSessions.contains(key)) {
          count += 1;
          activeSessions.add(key);
        }
      }

      final bool hasFunctionResponses = event.getFunctionResponses().isNotEmpty;
      if (hasFunctionResponses && event.liveSessionId == null) {
        activeSessions.removeWhere(
          ((String, String?) activeKey) => activeKey.$1 == event.author,
        );
      } else if (event.turnComplete == true ||
          event.interrupted == true ||
          hasFunctionResponses ||
          (!turnBoundedKeys.contains(key) && event.partial != true)) {
        activeSessions.remove(key);
      }
    }

    return count;
  }

  static bool _isStandaloneUsageReport(Event event) {
    return event.usageMetadata != null &&
        (event.content == null || event.content!.parts.isEmpty) &&
        event.groundingMetadata == null;
  }

  static bool _isModelCallEvent(Event event) {
    if ((event.author).toLowerCase() == userAuthor) {
      return false;
    }
    if (_isStandaloneUsageReport(event)) {
      return false;
    }
    if (event.getFunctionResponses().isNotEmpty &&
        event.getFunctionCalls().isEmpty) {
      return false;
    }
    return (event.content != null && event.content!.parts.isNotEmpty) ||
        event.groundingMetadata != null ||
        event.usageMetadata != null;
  }

  static int? _findUsagePairIndex(
    List<Event> invocationEvents,
    int usageIndex,
    Set<int> claimedEventIndices,
  ) {
    final Event usageEvent = invocationEvents[usageIndex];

    bool isCompatible(int candidateIndex) {
      if (claimedEventIndices.contains(candidateIndex)) {
        return false;
      }
      final Event candidate = invocationEvents[candidateIndex];
      if (!_isModelCallEvent(candidate)) {
        return false;
      }
      if (candidate.usageMetadata != null) {
        return false;
      }
      if (candidate.author != usageEvent.author) {
        return false;
      }
      if (candidate.liveSessionId != usageEvent.liveSessionId) {
        return false;
      }
      if (candidate.modelVersion != null &&
          usageEvent.modelVersion != null &&
          candidate.modelVersion != usageEvent.modelVersion) {
        return false;
      }
      return true;
    }

    for (int idx = usageIndex - 1; idx >= 0; idx--) {
      if (isCompatible(idx)) {
        return idx;
      }
    }
    for (int idx = usageIndex + 1; idx < invocationEvents.length; idx++) {
      if (isCompatible(idx)) {
        return idx;
      }
    }
    return null;
  }

  static ({
    Map<int, Event> pairedUsageByTarget,
    Set<int> consumedUsageIndices,
  })
  _pairStandaloneUsageEvents(List<Event> invocationEvents) {
    final Set<int> claimed = <int>{
      for (int idx = 0; idx < invocationEvents.length; idx++)
        if (!_isStandaloneUsageReport(invocationEvents[idx]) &&
            invocationEvents[idx].usageMetadata != null)
          idx,
    };
    final Map<int, Event> pairedUsageByTarget = <int, Event>{};
    final Set<int> consumedUsageIndices = <int>{};

    for (int idx = 0; idx < invocationEvents.length; idx++) {
      final Event event = invocationEvents[idx];
      if (!_isStandaloneUsageReport(event)) {
        continue;
      }
      final int? targetIdx = _findUsagePairIndex(
        invocationEvents,
        idx,
        claimed,
      );
      if (targetIdx != null) {
        claimed.add(targetIdx);
        pairedUsageByTarget[targetIdx] = event;
        consumedUsageIndices.add(idx);
      }
    }
    return (
      pairedUsageByTarget: pairedUsageByTarget,
      consumedUsageIndices: consumedUsageIndices,
    );
  }

  static EvalJsonMap? _metadataToEvalJson(Object? metadata) {
    if (metadata == null) {
      return null;
    }
    if (metadata is Map) {
      return asEvalJson(metadata);
    }
    try {
      final Object? serialized = (metadata as dynamic).toJson();
      if (serialized is Map) {
        return asEvalJson(serialized);
      }
    } catch (_) {}
    return <String, Object?>{'value': '$metadata'};
  }

  /// Returns evaluation responses by combining session data loaded from
  /// [sessionPath] with [evalDataset].
  ///
  /// Within each conversation, repeated queries match successive recorded
  /// invocations with the same user text.
  static List<List<Map<String, Object?>>> generateResponsesFromSession({
    required String sessionPath,
    required List<List<Map<String, Object?>>> evalDataset,
  }) {
    final String rawJson = readFileAsStringOrThrowSync(
      sessionPath,
      notFoundMessage: 'Session file not found',
    );
    final Object? decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      throw const FormatException('Session JSON must be an object.');
    }
    final Map<String, Object?> sessionMap = decoded.map<String, Object?>(
      (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
    );
    final Object? rawEvents = sessionMap['events'];
    final List<Event> events = <Event>[];
    if (rawEvents is List) {
      for (final Object? rawEvent in rawEvents) {
        if (rawEvent is Map) {
          events.add(
            decodeEventData(
              rawEvent.map<String, Object?>(
                (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
              ),
            ),
          );
        }
      }
    }
    final Session sessionData = Session(
      id: (sessionMap['id'] ?? '').toString(),
      appName: (sessionMap['app_name'] ?? sessionMap['appName'] ?? '').toString(),
      userId: (sessionMap['user_id'] ?? sessionMap['userId'] ?? '').toString(),
      state: sessionMap['state'] is Map
          ? (sessionMap['state']! as Map).map<String, Object?>(
              (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
            )
          : <String, Object?>{},
      events: events,
    );

    final List<List<Map<String, Object?>>> responses =
        <List<Map<String, Object?>>>[];
    for (final List<Map<String, Object?>> conversation in evalDataset) {
      responses.add(
        processQueryWithSession(
          sessionData: sessionData,
          data: conversation,
        ),
      );
    }
    return responses;
  }

  /// Processes evaluation [data] entries against recorded [sessionData] events
  /// without invoking a runner.
  ///
  /// Repeated identical queries consume successive recorded invocations in
  /// order, without mutating the caller's input maps.
  static List<Map<String, Object?>> processQueryWithSession({
    required Session sessionData,
    required List<Map<String, Object?>> data,
  }) {
    final Map<String, List<Event>> eventsByInvocationId =
        _collectEventsByInvocationId(getActiveEvents(sessionData.events));

    // Queue each invocation once per distinct user query text, in order.
    final Map<String, Queue<List<Event>>> invocationsByQuery =
        <String, Queue<List<Event>>>{};
    for (final List<Event> events in eventsByInvocationId.values) {
      final Set<String> queries = <String>{};
      for (final Event event in events) {
        if (event.author.toLowerCase() == userAuthor &&
            event.content != null &&
            event.content!.parts.isNotEmpty) {
          final String? text = event.content!.parts.first.text;
          if (text != null) {
            queries.add(text);
          }
        }
      }
      for (final String text in queries) {
        invocationsByQuery
            .putIfAbsent(text, () => Queue<List<Event>>())
            .addLast(events);
      }
    }

    final List<Map<String, Object?>> responses = data
        .map<Map<String, Object?>>(Map<String, Object?>.from)
        .toList();
    for (final Map<String, Object?> evalEntry in responses) {
      final Object? query = evalEntry['query'];
      if (query is! String) {
        throw ArgumentError('Each evaluation entry must contain a string query.');
      }
      final List<Map<String, Object?>> actualToolUses = <Map<String, Object?>>[];
      String? response;

      final Queue<List<Event>>? matches = invocationsByQuery[query];
      if (matches != null && matches.isNotEmpty) {
        for (final Event event in matches.removeFirst()) {
          final Content? content = event.content;
          if (content == null || content.parts.isEmpty) {
            continue;
          }
          final Part firstPart = content.parts.first;
          if (firstPart.functionCall != null) {
            final FunctionCall call = firstPart.functionCall!;
            actualToolUses.add(<String, Object?>{
              'tool_name': call.name,
              'tool_input': call.args,
            });
          } else if (event.author.toLowerCase() != userAuthor) {
            response = firstPart.text;
          }
        }
      }

      evalEntry['actual_tool_use'] = actualToolUses;
      evalEntry['response'] = response;
    }
    return responses;
  }

  static bool _hasOnlyFunctionResponses(Content content) {
    return content.parts.isNotEmpty &&
        content.parts.every((Part part) => part.functionResponse != null);
  }

  static bool _hasVisibleText(Event event) {
    if (event.author.toLowerCase() == userAuthor) {
      return false;
    }
    final Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return false;
    }
    final String? role = content.role;
    if (role != null &&
        role.toLowerCase() == userAuthor &&
        event.actions.skipSummarization != true) {
      return false;
    }
    return content.parts.any(
      (Part part) =>
          part.text != null && part.text!.trim().isNotEmpty && !part.thought,
    );
  }

  static Map<String, List<Event>> _collectEventsByInvocationId(
    List<Event> events,
  ) {
    final Map<String, List<Event>> grouped = <String, List<Event>>{};
    for (final Event event in events) {
      grouped.putIfAbsent(event.invocationId, () => <Event>[]).add(event);
    }
    return grouped;
  }

  static Map<String, AppDetails> _getAppDetailsByInvocationId(
    List<Event> events,
    RequestIntercepterPlugin requestIntercepter,
  ) {
    final Map<String, List<Event>> eventsByInvocationId =
        _collectEventsByInvocationId(getActiveEvents(events));
    final Map<String, AppDetails> appDetailsByInvocationId =
        <String, AppDetails>{};

    eventsByInvocationId.forEach((String invocationId, List<Event> bucket) {
      final AppDetails appDetails = AppDetails(
        agentDetails: <String, AgentDetails>{},
      );
      appDetailsByInvocationId[invocationId] = appDetails;

      for (final Event event in bucket) {
        if (event.author == userAuthor) {
          continue;
        }

        final LlmRequest? llmRequest = requestIntercepter.getModelRequest(
          event,
        );
        if (llmRequest == null) {
          continue;
        }

        if (!appDetails.agentDetails.containsKey(event.author)) {
          appDetails.agentDetails[event.author] = AgentDetails(
            name: event.author,
            instructions: llmRequest.config.systemInstruction ?? '',
            toolDeclarations: _serializeToolDeclarations(
              llmRequest.config.tools,
            ),
          );
        }
      }
    });

    return appDetailsByInvocationId;
  }

  static List<Event> _cloneEvents(List<Event> events) {
    return events.map((Event event) => event.copyWith()).toList();
  }
}

double _round3(double value) => (value * 1000).roundToDouble() / 1000;

class _InvocationTimingPlugin extends BasePlugin {
  _InvocationTimingPlugin() : super(name: 'eval_invocation_timing_plugin');

  final Map<String, Stopwatch> _activeModelWatches = <String, Stopwatch>{};
  final Map<String, Stopwatch> _activeToolWatches = <String, Stopwatch>{};
  final Map<String, double> _modelSeconds = <String, double>{};
  final Map<String, double> _toolSeconds = <String, double>{};

  Map<String, double> modelDurationsSeconds() =>
      _modelSeconds.map((String k, double v) => MapEntry(k, _round3(v)));

  Map<String, double> toolDurationsSeconds() =>
      _toolSeconds.map((String k, double v) => MapEntry(k, _round3(v)));

  @override
  Future<LlmResponse?> beforeModelCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
  }) async {
    _activeModelWatches[callbackContext.invocationId] = Stopwatch()..start();
    return null;
  }

  @override
  Future<LlmResponse?> afterModelCallback({
    required CallbackContext callbackContext,
    required LlmResponse llmResponse,
  }) async {
    _finishModel(callbackContext.invocationId);
    return null;
  }

  @override
  Future<LlmResponse?> onModelErrorCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
    required Exception error,
  }) async {
    _finishModel(callbackContext.invocationId);
    return null;
  }

  @override
  Future<Map<String, dynamic>?> beforeToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
  }) async {
    _activeToolWatches[toolContext.invocationId] = Stopwatch()..start();
    return null;
  }

  @override
  Future<Map<String, dynamic>?> afterToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Map<String, dynamic> result,
  }) async {
    _finishTool(toolContext.invocationId);
    return null;
  }

  @override
  Future<Map<String, dynamic>?> onToolErrorCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Exception error,
  }) async {
    _finishTool(toolContext.invocationId);
    return null;
  }

  void _finishModel(String invocationId) {
    final Stopwatch? watch = _activeModelWatches.remove(invocationId);
    if (watch != null) {
      watch.stop();
      _modelSeconds[invocationId] =
          (_modelSeconds[invocationId] ?? 0.0) +
          watch.elapsedMicroseconds / 1e6;
    }
  }

  void _finishTool(String invocationId) {
    final Stopwatch? watch = _activeToolWatches.remove(invocationId);
    if (watch != null) {
      watch.stop();
      _toolSeconds[invocationId] =
          (_toolSeconds[invocationId] ?? 0.0) +
          watch.elapsedMicroseconds / 1e6;
    }
  }
}

List<Object?> _serializeToolDeclarations(List<ToolDeclaration>? tools) {
  if (tools == null || tools.isEmpty) {
    return <Object?>[];
  }
  return tools.map((ToolDeclaration tool) {
    return <String, Object?>{
      'function_declarations': _serializeFunctionDeclarations(
        tool.functionDeclarations,
      ),
    };
  }).toList();
}

List<Object?> _serializeFunctionDeclarations(
  List<FunctionDeclaration> declarations,
) {
  return declarations.map((FunctionDeclaration declaration) {
    return <String, Object?>{
      'name': declaration.name,
      'description': declaration.description,
      'parameters': Map<String, Object?>.from(declaration.parameters),
    };
  }).toList();
}

Content _contentFromEvalJson(EvalJsonMap content) {
  final List<Part> parts = <Part>[];
  for (final Object? rawPart in asObjectList(content['parts'])) {
    final EvalJsonMap part = asEvalJson(rawPart);
    if (part['function_call'] != null || part['functionCall'] != null) {
      final EvalJsonMap call = asEvalJson(
        part['function_call'] ?? part['functionCall'],
      );
      parts.add(
        Part.fromFunctionCall(
          name: (call['name'] ?? '').toString(),
          args: asEvalJson(call['args']).cast<String, dynamic>(),
          id: call['id']?.toString(),
        ),
      );
      continue;
    }
    if (part['function_response'] != null || part['functionResponse'] != null) {
      final EvalJsonMap response = asEvalJson(
        part['function_response'] ?? part['functionResponse'],
      );
      parts.add(
        Part.fromFunctionResponse(
          name: (response['name'] ?? '').toString(),
          response: asEvalJson(response['response']).cast<String, dynamic>(),
          id: response['id']?.toString(),
        ),
      );
      continue;
    }
    if (part['inline_data'] != null || part['inlineData'] != null) {
      final EvalJsonMap data = asEvalJson(
        part['inline_data'] ?? part['inlineData'],
      );
      final String? encoded = asNullableString(data['data']);
      if (encoded != null) {
        parts.add(
          Part.fromInlineData(
            mimeType:
                asNullableString(data['mime_type'] ?? data['mimeType']) ?? '',
            data: base64Decode(encoded),
          ),
        );
      }
      continue;
    }
    if (part['file_data'] != null || part['fileData'] != null) {
      final EvalJsonMap data = asEvalJson(
        part['file_data'] ?? part['fileData'],
      );
      final String? uri = asNullableString(data['file_uri'] ?? data['fileUri']);
      if (uri != null) {
        parts.add(
          Part.fromFileData(
            fileUri: uri,
            mimeType: asNullableString(data['mime_type'] ?? data['mimeType']),
          ),
        );
      }
      continue;
    }
    final String? text = asNullableString(part['text']);
    if (text != null) {
      parts.add(Part.text(text));
    }
  }
  return Content(role: asNullableString(content['role']), parts: parts);
}

EvalJsonMap? _contentToEvalJson(Content? content) {
  if (content == null) {
    return null;
  }
  return <String, Object?>{
    if (content.role != null) 'role': content.role,
    'parts': content.parts.map((Part part) {
      if (part.functionCall != null) {
        return <String, Object?>{
          'function_call': <String, Object?>{
            'name': part.functionCall!.name,
            'args': part.functionCall!.args,
            if (part.functionCall!.id != null) 'id': part.functionCall!.id,
          },
        };
      }
      if (part.functionResponse != null) {
        return <String, Object?>{
          'function_response': <String, Object?>{
            'name': part.functionResponse!.name,
            'response': part.functionResponse!.response,
            if (part.functionResponse!.id != null)
              'id': part.functionResponse!.id,
          },
        };
      }
      if (part.inlineData != null) {
        return <String, Object?>{
          'inline_data': <String, Object?>{
            'mime_type': part.inlineData!.mimeType,
            'data': base64Encode(part.inlineData!.data),
          },
        };
      }
      if (part.fileData != null) {
        return <String, Object?>{
          'file_data': <String, Object?>{
            'file_uri': part.fileData!.fileUri,
            if (part.fileData!.mimeType != null)
              'mime_type': part.fileData!.mimeType,
          },
        };
      }
      return <String, Object?>{'text': part.text ?? ''};
    }).toList(),
  };
}

class _EvalSemaphore {
  _EvalSemaphore(this._maxConcurrency);

  final int _maxConcurrency;
  int _current = 0;
  final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  Future<T> withPermit<T>(Future<T> Function() action) async {
    if (_current >= _maxConcurrency) {
      final Completer<void> waiter = Completer<void>();
      _waiters.addLast(waiter);
      await waiter.future;
    } else {
      _current += 1;
    }
    try {
      return await action();
    } finally {
      if (_waiters.isNotEmpty) {
        final Completer<void> next = _waiters.removeFirst();
        next.complete();
      } else {
        _current -= 1;
      }
    }
  }
}
