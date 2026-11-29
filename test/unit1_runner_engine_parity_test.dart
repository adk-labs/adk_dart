import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _ScriptedLlm extends BaseLlm {
  _ScriptedLlm({required List<LlmResponse> responses})
    : _responses = List<LlmResponse>.from(responses),
      super(model: 'mock-model');

  final List<LlmResponse> _responses;
  final List<LlmRequest> requests = <LlmRequest>[];

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    requests.add(request);
    if (_responses.isNotEmpty) {
      yield _responses.removeAt(0);
    } else {
      yield LlmResponse(content: Content.modelText('default'));
    }
  }
}

class _StatefulToolset extends BaseToolset {
  int closeCount = 0;
  bool throwOnClose = false;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    return <BaseTool>[];
  }

  @override
  Future<void> close() async {
    closeCount += 1;
    if (throwOnClose) {
      throw StateError('toolset close failure');
    }
  }
}

class _HookRecorderPlugin extends BasePlugin {
  _HookRecorderPlugin({
    this.earlyExitContent,
    this.clearPartialOnEvent = false,
    this.setPartialOnEvent = false,
  }) : super(name: 'hook_recorder');

  final Content? earlyExitContent;
  final bool clearPartialOnEvent;
  final bool setPartialOnEvent;
  final List<String> eventsSeen = <String>[];
  bool beforeRunCalled = false;
  bool afterRunCalled = false;

  @override
  Future<Content?> beforeRunCallback({
    required InvocationContext invocationContext,
  }) async {
    beforeRunCalled = true;
    return earlyExitContent;
  }

  @override
  Future<Event?> onEventCallback({
    required InvocationContext invocationContext,
    required Event event,
  }) async {
    eventsSeen.add(event.content?.parts.firstOrNull?.text ?? event.author);
    if (clearPartialOnEvent && event.partial == true) {
      return event.copyWith(partial: false);
    }
    if (setPartialOnEvent && event.partial != true) {
      return event.copyWith(partial: true);
    }
    return null;
  }

  @override
  Future<void> afterRunCallback({
    required InvocationContext invocationContext,
  }) async {
    afterRunCalled = true;
  }
}

class _ClientOnlyToolAgent extends BaseAgent {
  _ClientOnlyToolAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.fromFunctionCall(
            name: 'client_action',
            id: 'fc_client_1',
            args: <String, dynamic>{},
          ),
        ],
      ),
    );
  }
}

class _LiveBufferedEventsAgent extends BaseAgent {
  _LiveBufferedEventsAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}

  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      partial: true,
      inputTranscription: <String, Object?>{'text': 'hel'},
    );
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.fromFunctionCall(name: 'ping', id: 'fc_live_1', args: {}),
        ],
      ),
    );
  }
}

class _NoopSummarizer extends BaseEventsSummarizer {
  @override
  Future<Event?> maybeSummarizeEvents({required List<Event> events}) async {
    if (events.isEmpty) {
      return null;
    }
    return Event(
      invocationId: Event.newId(),
      author: 'model',
      timestamp: events.last.timestamp,
      actions: EventActions(
        compaction: EventCompaction(
          startTimestamp: events.first.timestamp,
          endTimestamp: events.last.timestamp,
          compactedContent: Content.modelText('summary(${events.length})'),
        ),
      ),
    );
  }
}

void main() {
  group('Unit 1 Runner, InvocationContext & Compaction Python Parity', () {
    test('InMemoryRunner defaults autoCreateSession=false and wires InMemoryMemoryService', () async {
      final Agent agent = Agent(
        name: 'root',
        model: _ScriptedLlm(responses: <LlmResponse>[]),
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);

      expect(runner.autoCreateSession, isFalse);
      expect(runner.memoryService, isA<InMemoryMemoryService>());

      expect(
        () => runner
            .runAsync(
              userId: 'u1',
              sessionId: 'missing',
              newMessage: Content.userText('hi'),
            )
            .toList(),
        throwsA(isA<SessionNotFoundError>()),
      );
    });

    test('Runner rejects providing both app and plugins', () {
      final App app = App(name: 'app', rootAgent: LlmAgent(name: 'root'));
      expect(
        () => Runner(
          app: app,
          plugins: <BasePlugin>[_HookRecorderPlugin()],
          sessionService: InMemorySessionService(),
        ),
        throwsArgumentError,
      );
    });

    test('Runner suppresses toolset close errors on close() and preserves toolsets across turns', () async {
      final _StatefulToolset toolset = _StatefulToolset()..throwOnClose = true;
      final Agent agent = Agent(
        name: 'root',
        model: _ScriptedLlm(
          responses: <LlmResponse>[
            LlmResponse(content: Content.modelText('one')),
            LlmResponse(content: Content.modelText('two')),
          ],
        ),
        tools: <Object>[toolset],
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's1',
      );

      await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's1',
            newMessage: Content.userText('t1'),
          )
          .toList();
      await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's1',
            newMessage: Content.userText('t2'),
          )
          .toList();
      expect(toolset.closeCount, 0);

      await runner.close();
      expect(toolset.closeCount, 1);
    });

    test('maxLlmCalls is shared across SequentialAgent sub-agents', () async {
      final LlmAgent sub1 = LlmAgent(
        name: 'sub1',
        model: _ScriptedLlm(
          responses: <LlmResponse>[
            LlmResponse(content: Content.modelText('from sub1')),
          ],
        ),
      );
      final LlmAgent sub2 = LlmAgent(
        name: 'sub2',
        model: _ScriptedLlm(
          responses: <LlmResponse>[
            LlmResponse(content: Content.modelText('from sub2')),
          ],
        ),
      );
      final SequentialAgent seq = SequentialAgent(
        name: 'seq',
        subAgents: <BaseAgent>[sub1, sub2],
      );
      final InMemoryRunner runner = InMemoryRunner(agent: seq);
      await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_limit',
      );

      await expectLater(
        () => runner
            .runAsync(
              userId: 'u1',
              sessionId: 's_limit',
              newMessage: Content.userText('go'),
              runConfig: RunConfig(maxLlmCalls: 1),
            )
            .toList(),
        throwsA(isA<LlmCallsLimitExceededError>()),
      );
    });

    test('normal completion does not synthesize INVOCATION_ABORTED for unguarded client FC', () async {
      final InMemoryRunner runner = InMemoryRunner(
        agent: _ClientOnlyToolAgent(name: 'client_agent'),
      );
      await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_client_fc',
      );

      final List<Event> events = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_client_fc',
            newMessage: Content.userText('trigger client call'),
          )
          .toList();

      expect(events, hasLength(1));
      expect(events.single.errorCode, isNull);
      final Session? reloaded = await runner.sessionService.getSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_client_fc',
      );
      expect(reloaded!.events.any(isAbortEvent), isFalse);
    });

    test('beforeRunCallback early exit invokes onEventCallback before persisting', () async {
      final _HookRecorderPlugin plugin = _HookRecorderPlugin(
        earlyExitContent: Content.modelText('early exit text'),
      );
      final InMemoryRunner runner = InMemoryRunner(
        agent: Agent(name: 'root', model: _ScriptedLlm(responses: <LlmResponse>[])),
        plugins: <BasePlugin>[plugin],
      );
      await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_early',
      );

      final List<Event> events = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_early',
            newMessage: Content.userText('hi'),
          )
          .toList();

      expect(events, hasLength(1));
      expect(plugin.beforeRunCalled, isTrue);
      expect(plugin.afterRunCalled, isTrue);
      expect(plugin.eventsSeen, contains('early exit text'));
    });

    test('persistence checks outputEvent.partial modified by onEventCallback', () async {
      final _HookRecorderPlugin suppressPersistPlugin = _HookRecorderPlugin(
        setPartialOnEvent: true,
      );
      final InMemoryRunner runner = InMemoryRunner(
        agent: Agent(
          name: 'root',
          model: _ScriptedLlm(
            responses: <LlmResponse>[
              LlmResponse(content: Content.modelText('turned partial')),
            ],
          ),
        ),
        plugins: <BasePlugin>[suppressPersistPlugin],
      );
      await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_partial_mod',
      );

      final List<Event> events = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_partial_mod',
            newMessage: Content.userText('hi'),
          )
          .toList();

      expect(events, hasLength(1));
      expect(events.single.partial, isTrue);
      final Session? reloaded = await runner.sessionService.getSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_partial_mod',
      );
      expect(reloaded!.events.where((Event e) => e.author != 'user'), isEmpty);

      final _HookRecorderPlugin forcePersistPlugin = _HookRecorderPlugin(
        clearPartialOnEvent: true,
      );
      expect(forcePersistPlugin.clearPartialOnEvent, isTrue);
    });

    test('Runner.run forwards stateDelta and runAsync yieldUserMessage emits user event', () async {
      final InMemoryRunner runner = InMemoryRunner(
        agent: Agent(
          name: 'root',
          model: _ScriptedLlm(
            responses: <LlmResponse>[
              LlmResponse(content: Content.modelText('reply')),
            ],
          ),
        ),
      );
      await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_run_sync',
      );

      final List<Event> syncEvents = await runner
          .run(
            userId: 'u1',
            sessionId: 's_run_sync',
            newMessage: Content.userText('hello'),
            stateDelta: <String, Object?>{'k': 'v'},
          )
          .toList();
      expect(syncEvents, hasLength(1));

      final Session? session = await runner.sessionService.getSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_run_sync',
      );
      expect(session?.state['k'], 'v');

      final List<Event> yieldedUserEvents = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_run_sync',
            newMessage: Content.userText('hello2'),
            yieldUserMessage: true,
          )
          .toList();
      expect(yieldedUserEvents, hasLength(2));
      expect(yieldedUserEvents.first.author, 'user');
      expect(yieldedUserEvents.last.author, 'root');
    });

    test('sliding-window compaction uses backward overlapSize when compactionInterval == overlapSize', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv1',
          author: 'user',
          timestamp: 1.0,
          content: Content.userText('u1'),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv1',
          author: 'root',
          timestamp: 2.0,
          content: Content.modelText('m1'),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv2',
          author: 'user',
          timestamp: 3.0,
          content: Content.userText('u2'),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv2',
          author: 'root',
          timestamp: 4.0,
          content: Content.modelText('m2'),
        ),
      );

      final bool compacted = await runCompactionForSlidingWindowConfig(
        config: EventsCompactionConfig(
          compactionInterval: 2,
          overlapSize: 2,
          summarizer: _NoopSummarizer(),
        ),
        session: session,
        sessionService: sessionService,
        agent: LlmAgent(name: 'root'),
      );

      expect(compacted, isTrue);
      final Event? summaryEvent = session.events
          .where((Event e) => e.actions.compaction != null)
          .firstOrNull;
      expect(summaryEvent, isNotNull);
      expect(summaryEvent!.actions.compaction!.startTimestamp, 1.0);
      expect(summaryEvent.actions.compaction!.endTimestamp, 4.0);
    });

    test('runLive flushes remaining buffered tool events when live stream ends', () async {
      final InMemoryRunner runner = InMemoryRunner(
        agent: _LiveBufferedEventsAgent(name: 'live_root'),
      );
      await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
        sessionId: 's_live_flush',
      );

      final List<Event> events = await runner
          .runLive(
            userId: 'u1',
            sessionId: 's_live_flush',
            liveRequestQueue: LiveRequestQueue()..close(),
          )
          .toList();

      expect(
        events.any((Event e) => e.getFunctionCalls().isNotEmpty),
        isTrue,
      );
    });

    test('multimodal resumed invocation accepts image-first user message', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final App app = App(
        name: 'mm_app',
        rootAgent: LlmAgent(
          name: 'root',
          model: _ScriptedLlm(
            responses: <LlmResponse>[
              LlmResponse(content: Content.modelText('resumed mm')),
            ],
          ),
        ),
        resumabilityConfig: ResumabilityConfig(isResumable: true),
      );
      final Runner runner = Runner(app: app, sessionService: sessionService);
      final Session session = await sessionService.createSession(
        appName: 'mm_app',
        userId: 'u1',
        sessionId: 's_mm',
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv_mm',
          author: 'user',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromInlineData(mimeType: 'image/png', data: <int>[1, 2, 3]),
            ],
          ),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv_mm',
          author: 'root',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(name: 'tool_x', id: 'fc_mm', args: {}),
            ],
          ),
        ),
      );

      final List<Event> events = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_mm',
            invocationId: 'inv_mm',
          )
          .toList();

      expect(events, isNotEmpty);
    });
  });
}
