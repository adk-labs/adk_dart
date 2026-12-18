import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _FailingTaskAgent extends BaseAgent {
  _FailingTaskAgent({required super.name, required this.errorToThrow});

  final Object errorToThrow;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    throw errorToThrow;
  }
}

class _EchoTextAgent extends BaseAgent {
  _EchoTextAgent({required super.name, this.reply = 'ok'});

  final String reply;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      content: Content.modelText(reply),
    );
  }
}

class _ScriptedGroundingLlm extends BaseLlm {
  _ScriptedGroundingLlm() : super(model: 'gemini-2.5-flash');

  int callCount = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    if (callCount == 1) {
      yield LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(name: 'tool_one', id: 'c1', args: <String, dynamic>{}),
            Part.fromFunctionCall(name: 'tool_two', id: 'c2', args: <String, dynamic>{}),
          ],
        ),
      );
      return;
    }
    yield LlmResponse(content: Content.modelText('done'));
  }
}

class _TestSummarizer extends BaseEventsSummarizer {
  _TestSummarizer(this.onSummarize);

  final Future<Event?> Function(List<Event> events) onSummarize;

  @override
  Future<Event?> maybeSummarizeEvents({required List<Event> events}) {
    return onSummarize(events);
  }
}

class _RecordingErrorPlugin extends BasePlugin {
  _RecordingErrorPlugin({
    required super.name,
    this.throwInOnUserMessage = false,
  });

  final bool throwInOnUserMessage;
  int runErrorCount = 0;
  Object? lastError;

  @override
  Future<Content?> onUserMessageCallback({
    required InvocationContext invocationContext,
    required Content userMessage,
  }) async {
    if (throwInOnUserMessage) {
      throw StateError('user message hook failed');
    }
    return null;
  }

  @override
  Future<void> onRunErrorCallback({
    required InvocationContext invocationContext,
    required Object error,
  }) async {
    runErrorCount += 1;
    lastError = error;
  }
}

void main() {
  group('Dec 18 Unit 2 parity (Agents, Flows, Runners, Workflow)', () {
    test('TaskAgentTool returns error payload on ordinary runtime failures', () async {
      final _FailingTaskAgent child = _FailingTaskAgent(
        name: 'failing_sub',
        errorToThrow: StateError('downstream boom'),
      );
      final LlmAgent parent = LlmAgent(
        name: 'parent',
        model: 'gemini-2.5-flash',
        subAgents: <BaseAgent>[child],
      );
      final TaskAgentTool tool = TaskAgentTool(agent: child);
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-1',
        agent: parent,
        session: session,
      );
      final ToolContext toolCtx = ToolContext(invCtx, functionCallId: 'fc-1');

      final Object? result = await tool.run(
        args: <String, dynamic>{},
        toolContext: toolCtx,
      );
      expect(result, isA<Map<String, Object?>>());
      final Map<String, Object?> map = result! as Map<String, Object?>;
      expect(map['is_error'], isTrue);
      expect('${map['error']}', contains('downstream boom'));
    });

    test('TaskAgentTool rethrows WorkflowConfigurationError', () async {
      final _FailingTaskAgent child = _FailingTaskAgent(
        name: 'bad_cfg_sub',
        errorToThrow: WorkflowConfigurationError('bad config'),
      );
      final LlmAgent parent = LlmAgent(
        name: 'parent',
        model: 'gemini-2.5-flash',
        subAgents: <BaseAgent>[child],
      );
      final TaskAgentTool tool = TaskAgentTool(agent: child);
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-2',
        agent: parent,
        session: session,
      );
      final ToolContext toolCtx = ToolContext(invCtx, functionCallId: 'fc-2');

      await expectLater(
        () => tool.run(args: <String, dynamic>{}, toolContext: toolCtx),
        throwsA(isA<WorkflowConfigurationError>()),
      );
    });

    test('mergeParallelFunctionResponseEvents replaces grounding metadata and rejects invalid shapes', () async {
      final Event e1 = Event(
        invocationId: 'inv-1',
        author: 'agent',
        actions: EventActions(
          stateDelta: <String, Object?>{
            'temp:_adk_grounding_metadata': <String, Object?>{
              'webSearchQueries': <String>['q1'],
              'searchEntryPoint': <String, Object?>{'renderedContent': 'first'},
            },
          },
        ),
        content: Content(
          role: 'user',
          parts: <Part>[
            Part.fromFunctionResponse(
              name: 'tool_one',
              id: 'c1',
              response: <String, dynamic>{'ok': true},
            ),
          ],
        ),
      );
      final Event e2 = Event(
        invocationId: 'inv-1',
        author: 'agent',
        actions: EventActions(
          stateDelta: <String, Object?>{
            'temp:_adk_grounding_metadata': <String, Object?>{
              'webSearchQueries': <String>['q2'],
            },
          },
        ),
        content: Content(
          role: 'user',
          parts: <Part>[
            Part.fromFunctionResponse(
              name: 'tool_two',
              id: 'c2',
              response: <String, dynamic>{'ok': true},
            ),
          ],
        ),
      );
      final Event merged = mergeParallelFunctionResponseEvents(<Event>[e1, e2]);
      final Map<String, Object?> gm =
          merged.actions.stateDelta['temp:_adk_grounding_metadata']!
              as Map<String, Object?>;
      expect(gm['webSearchQueries'], <String>['q2']);
      expect(gm.containsKey('searchEntryPoint'), isFalse);

      // Invalid temp:_adk_grounding_metadata is ignored by BaseLlmFlow.
      final _ScriptedGroundingLlm model = _ScriptedGroundingLlm();
      final LlmAgent agent = LlmAgent(
        name: 'root',
        model: model,
        tools: <Object>[
          FunctionTool(
            name: 'tool_one',
            func: (ToolContext ctx) {
              ctx.state['temp:_adk_grounding_metadata'] = <String, Object?>{
                'foo': 'bar',
              };
              return 'r1';
            },
          ),
          FunctionTool(
            name: 'tool_two',
            func: (ToolContext ctx) => 'r2',
          ),
        ],
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session s = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
      );
      final List<Event> events = await runner
          .runAsync(
            userId: 'u1',
            sessionId: s.id,
            newMessage: Content.userText('go'),
          )
          .toList();
      final Event finalModelEvent = events.lastWhere(
        (Event e) => e.author == 'root' && e.content?.parts.first.text == 'done',
      );
      expect(finalModelEvent.groundingMetadata, isNull);
    });

    test('sliding window compaction keeps tool sub-branch events out of summary and widens range', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final List<String> summarizedAuthors = <String>[];
      final EventsCompactionConfig config = EventsCompactionConfig(
        compactionInterval: 1,
        overlapSize: 0,
        summarizer: _TestSummarizer((List<Event> events) async {
          summarizedAuthors.addAll(events.map((Event e) => e.author));
          return Event(
            invocationId: 'cmp',
            author: 'model',
            actions: EventActions(
              compaction: EventCompaction(
                startTimestamp: events.first.timestamp,
                endTimestamp: events.last.timestamp,
                compactedContent: Content.modelText('summary'),
              ),
            ),
          );
        }),
      );
      final BaseAgent agent = _EchoTextAgent(name: 'root');
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'user',
          timestamp: 10.0,
          content: Content.userText('hi'),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'root',
          timestamp: 20.0,
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(name: 'sub', id: 'fc-sub', args: <String, dynamic>{}),
            ],
          ),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'sub',
          branch: 'root.sub@fc-sub',
          timestamp: 30.0,
          content: Content.modelText('sub-branch internal'),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'root',
          timestamp: 35.0,
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'sub',
                id: 'fc-sub',
                response: <String, dynamic>{'ok': true},
              ),
            ],
          ),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'root',
          timestamp: 40.0,
          content: Content.modelText('final answer'),
        ),
      );

      final bool didCompact = await runCompactionForSlidingWindowConfig(
        config: config,
        session: session,
        sessionService: sessionService,
        agent: agent,
        currentBranch: null,
      );
      expect(didCompact, isTrue);
      final Event compacted = session.events.last;
      expect(summarizedAuthors, isNot(contains('sub')));
      expect(compacted.actions.compaction!.startTimestamp, 10.0);
      expect(compacted.actions.compaction!.endTimestamp, 40.0);
    });

    test('buildNode defaults rerunOnResume to true for transferred RemoteA2aAgent and false for standalone', () {
      final RemoteA2aAgent standalone = RemoteA2aAgent(
        name: 'remote_standalone',
        agentCard: AgentCard(
          name: 'remote_standalone',
          description: 'standalone',
          version: '1.0.0',
          url: 'https://example.com/a2a',
        ),
      );
      final AgentNode standaloneNode = buildNode(standalone) as AgentNode;
      expect(standaloneNode.rerunOnResume, isFalse);

      final RemoteA2aAgent transferred = RemoteA2aAgent(
        name: 'remote_child',
        agentCard: AgentCard(
          name: 'remote_child',
          description: 'child',
          version: '1.0.0',
          url: 'https://example.com/a2a',
        ),
      );
      final LlmAgent parent = LlmAgent(
        name: 'coordinator',
        model: 'gemini-2.5-flash',
        subAgents: <BaseAgent>[transferred],
      );
      expect(transferred.parentAgent, same(parent));
      final AgentNode transferredNode = buildNode(transferred) as AgentNode;
      expect(transferredNode.rerunOnResume, isTrue);
      expect(transferredNode.agent, isNot(same(transferred)));
      expect(transferredNode.agent.parentAgent, same(parent));
    });

    test('Runner notifies onRunErrorCallback once on setup failure', () async {
      final _RecordingErrorPlugin plugin = _RecordingErrorPlugin(
        name: 'err_plugin',
        throwInOnUserMessage: true,
      );
      final InMemoryRunner runner = InMemoryRunner(
        agent: _EchoTextAgent(name: 'root'),
        plugins: <BasePlugin>[plugin],
      );
      final Session s = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
      );
      await expectLater(
        runner
            .runAsync(
              userId: 'u1',
              sessionId: s.id,
              newMessage: Content.userText('hi'),
            )
            .toList(),
        throwsA(isA<PluginManagerException>()),
      );
      expect(plugin.runErrorCount, 1);
      expect(plugin.lastError, isA<PluginManagerException>());
    });

    test('State.dropSupersededDeltas clears parent delta overwritten by child run', () async {
      final Map<String, Object?> sessionState = <String, Object?>{'k': 'init'};
      final Map<String, Object?> parentDelta = <String, Object?>{};
      final State parentState = State(value: sessionState, delta: parentDelta);
      parentState['k'] = 'from_parent';
      parentState['untouched'] = 'keep';

      await runWithStateWriteTracking(sessionState, (Set<String> childKeys) async {
        // Child commits a new value to sessionState and records the key.
        sessionState['k'] = 'from_child';
        recordCommittedStateWriteKeys(sessionState, <String>['k']);
        parentState.dropSupersededDeltas(childKeys);
      });

      expect(parentDelta.containsKey('k'), isFalse);
      expect(parentDelta['untouched'], 'keep');
      expect(sessionState['k'], 'from_child');
    });

    test('action-only before/after agent callbacks emit events and stop LoopAgent', () async {
      final _EchoTextAgent worker = _EchoTextAgent(
        name: 'worker',
        reply: 'ran once',
      )..afterAgentCallback = (CallbackContext ctx) {
          ctx.actions.escalate = true;
          return null;
        };
      final LoopAgent loop = LoopAgent(
        name: 'loop',
        subAgents: <BaseAgent>[worker],
        maxIterations: 5,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: loop);
      final Session s = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
      );
      final List<Event> events = await runner
          .runAsync(
            userId: 'u1',
            sessionId: s.id,
            newMessage: Content.userText('start'),
          )
          .toList();
      final List<Event> workerReplies = events
          .where((Event e) => e.author == 'worker' && e.content != null)
          .toList();
      final List<Event> escalateEvents = events
          .where((Event e) => e.author == 'worker' && e.actions.escalate == true)
          .toList();
      expect(workerReplies.length, 1);
      expect(escalateEvents.length, 1);
    });
  });
}
