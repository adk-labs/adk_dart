import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _EchoFakeLlm extends BaseLlm {
  _EchoFakeLlm(this.responder) : super(model: 'gemini-2.5-flash');

  final Future<LlmResponse> Function(LlmRequest request) responder;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield await responder(request);
  }
}

class _SlowTool extends BaseTool {
  _SlowTool({
    required super.name,
    required this.onRun,
  }) : super(description: name);

  final Future<Object?> Function(
    Map<String, dynamic> args,
    ToolContext toolContext,
  )
  onRun;

  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, dynamic>{'type': 'object'},
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) => onRun(args, toolContext);
}

class _FlushTrackingSessionService extends InMemorySessionService {
  int flushCalls = 0;
  int flushSessionCalls = 0;

  @override
  Future<void> flush() async {
    flushCalls += 1;
  }

  @override
  Future<void> flushSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    flushSessionCalls += 1;
  }
}

class _DelayedDelegateSessionService extends InMemorySessionService {
  final Completer<void> appendStarted = Completer<void>();
  final Completer<void> allowAppendFinish = Completer<void>();
  final List<Event> appendedEvents = <Event>[];

  @override
  Future<Event> appendEvent({
    required Session session,
    required Event event,
  }) async {
    if (!appendStarted.isCompleted) {
      appendStarted.complete();
    }
    await allowAppendFinish.future;
    final Event saved = await super.appendEvent(session: session, event: event);
    appendedEvents.add(saved);
    return saved;
  }
}

void main() {
  group('Unit 4 upstream parity (2026.12.15)', () {
    test(
      'SetModelResponseTool and validateNodeData accept list-typed and nullable schemas and preserve required nulls',
      () async {
        final SetModelResponseTool tool = SetModelResponseTool(<String, dynamic>{
          'type': <Object?>['object', 'null'],
          'required': <String>['reason'],
          'properties': <String, Object?>{
            'reason': <String, Object?>{
              'type': <Object?>['string', 'null'],
            },
          },
        });
        final ToolContext toolContext = ToolContext(
          InvocationContext(
            sessionService: InMemorySessionService(),
            invocationId: 'inv1',
            agent: LlmAgent(name: 'a'),
            session: Session(id: 's1', appName: 'app', userId: 'u1'),
          ),
        );
        final Object? out = await tool.run(
          args: <String, dynamic>{'reason': null},
          toolContext: toolContext,
        );
        expect(out, <String, dynamic>{'reason': null});
        expect(toolContext.actions.setModelResponse, <String, dynamic>{
          'reason': null,
        });

        final Object? validated = validateNodeData(
          <String, Object?>{
            'type': <Object?>['object', 'null'],
            'required': <String>['reason'],
            'properties': <String, Object?>{
              'reason': <String, Object?>{
                'type': 'string',
                'nullable': true,
              },
            },
          },
          <String, Object?>{'reason': null},
        );
        expect(validated, <String, Object?>{'reason': null});
      },
    );

    test(
      'use_as_output child output passes to caller successors and respects explicit override',
      () async {
        final FunctionNode child = node(
          (WorkflowContext _, Object? input) => 'from-child:$input',
          name: 'child',
        );
        final FunctionNode parent = node(
          (WorkflowContext ctx, Object? input) async {
            await ctx.runNode(child, input: input, useAsOutput: true);
            return null;
          },
          name: 'parent',
          rerunOnResume: true,
        );
        final FunctionNode successor = node(
          (WorkflowContext _, Object? input) => 'got:$input',
          name: 'successor',
        );
        final Workflow wf = Workflow(
          name: 'wf_delegated',
          nodes: <BaseNode>[parent, successor],
          edges: <Edge>[Edge(fromNode: parent, toNode: successor)],
        );
        final WorkflowResult res = await wf.runWorkflow(input: 'x');
        expect(res.outputs['parent'], 'from-child:x');
        expect(res.outputs['successor'], 'got:from-child:x');

        // Explicit parent return overrides delegated output.
        final FunctionNode parentOverride = node(
          (WorkflowContext ctx, Object? input) async {
            await ctx.runNode(child, input: input, useAsOutput: true);
            return 'override';
          },
          name: 'parent_override',
          rerunOnResume: true,
        );
        final Workflow wfOverride = Workflow(
          name: 'wf_override',
          nodes: <BaseNode>[parentOverride, successor],
          edges: <Edge>[Edge(fromNode: parentOverride, toNode: successor)],
        );
        final WorkflowResult resOverride = await wfOverride.runWorkflow(
          input: 'x',
        );
        expect(resOverride.outputs['parent_override'], 'override');
        expect(resOverride.outputs['successor'], 'got:override');
      },
    );

    test(
      'unstored workflow LLM input events do not alter BufferedSessionService version',
      () async {
        final InMemorySessionService base = InMemorySessionService();
        final BufferedSessionService buffered = BufferedSessionService(base);
        final Session session = await buffered.createSession(
          appName: 'app',
          userId: 'user',
          sessionId: 's_unstored',
        );
        final Event stored1 = Event(
          id: 'e1',
          invocationId: 'inv1',
          author: 'user',
          content: Content.userText('stored'),
        );
        await buffered.appendEvent(session: session, event: stored1);

        final Event injected = Event(
          id: 'temp_injected',
          invocationId: 'inv2',
          author: 'user',
          content: Content.userText('injected'),
        );
        addUnstoredEvent(session, injected);
        expect(session.unstoredEventCount, 1);
        expect(isUnstoredEvent(injected), isTrue);
        expect(publicEvent(injected).customMetadata, isNull);

        // Appending another stored event must not fail with StaleSessionError.
        final Event stored2 = Event(
          id: 'e2',
          invocationId: 'inv2',
          author: 'model',
          content: Content.modelText('reply'),
        );
        await buffered.appendEvent(session: session, event: stored2);
        removeUnstoredEvent(session, injected);
        expect(session.unstoredEventCount, 0);

        await buffered.flushSession(
          appName: 'app',
          userId: 'user',
          sessionId: 's_unstored',
        );
        final Session? persisted = await base.getSession(
          appName: 'app',
          userId: 'user',
          sessionId: 's_unstored',
        );
        expect(
          persisted!.events.map((Event e) => e.id).toList(),
          <String>['e1', 'e2'],
        );
      },
    );

    test(
      'flushSessionForAbortSeal skips non-flushable services and flushes BufferedSessionService before abort seal',
      () async {
        final _FlushTrackingSessionService nonFlushable =
            _FlushTrackingSessionService();
        final Session s1 = await nonFlushable.createSession(
          appName: 'app',
          userId: 'u',
          sessionId: 's1',
        );
        final Runner r1 = Runner(
          appName: 'app',
          agent: LlmAgent(name: 'a'),
          sessionService: nonFlushable,
        );
        await r1.flushSessionForAbortSeal(
          InvocationContext(
            sessionService: nonFlushable,
            invocationId: 'inv1',
            agent: r1.agent,
            session: s1,
          ),
        );
        expect(nonFlushable.flushCalls, 0);
        expect(nonFlushable.flushSessionCalls, 0);

        // BufferedSessionService flushes pending writes before abort sealing inspects history.
        final _DelayedDelegateSessionService delegate =
            _DelayedDelegateSessionService();
        final BufferedSessionService buffered = BufferedSessionService(
          delegate,
        );
        final Session s2 = await buffered.createSession(
          appName: 'app',
          userId: 'u',
          sessionId: 's2',
        );
        final Event pendingConfirm = Event(
          id: 'confirm_evt',
          invocationId: 'inv_abort',
          author: 'a',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                id: 'call_guarded',
                name: 'dangerous_tool',
                args: <String, dynamic>{},
              ),
            ],
          ),
          actions: EventActions(
            requestedToolConfirmations: <String, ToolConfirmation>{
              'call_guarded': ToolConfirmation(hint: 'confirm?'),
            },
          ),
        );
        unawaited(buffered.appendEvent(session: s2, event: pendingConfirm));
        await delegate.appendStarted.future;
        delegate.allowAppendFinish.complete();

        final Runner r2 = Runner(
          appName: 'app',
          agent: LlmAgent(name: 'a'),
          sessionService: buffered,
        );
        await r2.flushSessionForAbortSeal(
          InvocationContext(
            sessionService: buffered,
            invocationId: 'inv_abort',
            agent: r2.agent,
            session: s2,
          ),
        );
        expect(delegate.appendedEvents.map((Event e) => e.id), <String>[
          'confirm_evt',
        ]);
      },
    );

    test(
      'buildAbortEvents validates, normalizes, and prepends kept parallel tool events',
      () {
        final Event callEvent = Event(
          id: 'call_evt',
          invocationId: 'inv1',
          author: 'agent_a',
          branch: 'b1',
          isolationScope: 'iso1',
          nodeInfo: NodeInfo(path: 'root/agent_a'),
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(id: 'c1', name: 't1', args: <String, dynamic>{}),
              Part.fromFunctionCall(id: 'c2', name: 't2', args: <String, dynamic>{}),
            ],
          ),
        );
        final Event validKept = Event(
          id: 'kept_1',
          invocationId: 'inv1',
          author: 'user',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                id: 'c1',
                name: 't1',
                response: <String, dynamic>{'ok': true},
              ),
            ],
          ),
          actions: EventActions(skipSummarization: true),
        );
        final Event invalidKeptWrongInv = Event(
          id: 'kept_bad',
          invocationId: 'other_inv',
          author: 'user',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                id: 'c2',
                name: 't2',
                response: <String, dynamic>{'ok': true},
              ),
            ],
          ),
        );

        final List<Event> result = buildAbortEvents(
          <Event>[callEvent],
          invocationId: 'inv1',
          rootAgentName: 'root',
          keptEvents: <Event>[validKept, invalidKeptWrongInv],
        );
        expect(result, hasLength(2));
        expect(result.first.author, 'agent_a');
        expect(result.first.branch, 'b1');
        expect(result.first.isolationScope, 'iso1');
        expect(result.first.nodeInfo.path, 'root/agent_a');
        expect(result.first.actions.skipSummarization, isNull);
        expect(result.first.getFunctionResponses().single.id, 'c1');

        expect(result.last.errorCode, invocationAbortedErrorCode);
        expect(result.last.getFunctionResponses().single.id, 'c2');
      },
    );

    test(
      'Runner preserves finished parallel plain tool result when aborted mid-batch',
      () async {
        final Completer<void> fastDone = Completer<void>();
        final Completer<void> slowStarted = Completer<void>();
        int turn = 0;

        final _EchoFakeLlm model = _EchoFakeLlm((LlmRequest req) async {
          turn += 1;
          if (turn == 1) {
            return LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    id: 'fc_fast',
                    name: 'fast_tool',
                    args: <String, dynamic>{},
                  ),
                  Part.fromFunctionCall(
                    id: 'fc_slow',
                    name: 'slow_tool',
                    args: <String, dynamic>{},
                  ),
                ],
              ),
            );
          }
          return LlmResponse(content: Content.modelText('done'));
        });

        final _SlowTool fastTool = _SlowTool(
          name: 'fast_tool',
          onRun: (Map<String, dynamic> args, ToolContext tc) async {
            tc.state['fast_key'] = 'fast_val';
            if (!fastDone.isCompleted) {
              fastDone.complete();
            }
            return <String, Object?>{'fast': 1};
          },
        );
        final _SlowTool slowTool = _SlowTool(
          name: 'slow_tool',
          onRun: (Map<String, dynamic> args, ToolContext tc) async {
            if (!slowStarted.isCompleted) {
              slowStarted.complete();
            }
            await Future<void>.delayed(const Duration(seconds: 10));
            return <String, Object?>{'slow': 2};
          },
        );

        final LlmAgent agent = LlmAgent(
          name: 'agent',
          model: model,
          tools: <BaseTool>[fastTool, slowTool],
        );
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'user',
        );
        final Runner runner = Runner(
          appName: 'app',
          agent: agent,
          sessionService: sessionService,
        );
        final AdkAbortController abortController = AdkAbortController();

        final List<Event> streamed = <Event>[];
        final Future<void> runFuture = runner
            .runAsync(
              userId: 'user',
              sessionId: session.id,
              newMessage: Content.userText('go'),
              abortSignal: abortController.signal,
            )
            .forEach(streamed.add);

        await Future.wait(<Future<void>>[fastDone.future, slowStarted.future]);
        await Future<void>.delayed(Duration.zero);
        abortController.abort('user cancelled');
        await runFuture;

        final Session? stored = await sessionService.getSession(
          appName: 'app',
          userId: 'user',
          sessionId: session.id,
        );
        expect(stored, isNotNull);
        expect(stored!.state['fast_key'], 'fast_val');
        final List<String?> responseIds = stored.events
            .expand((Event e) => e.getFunctionResponses())
            .map((FunctionResponse fr) => fr.id)
            .toList();
        expect(responseIds, containsAllInOrder(<String>['fc_fast', 'fc_slow']));
        expect(
          stored.events.last.errorCode,
          invocationAbortedErrorCode,
        );
      },
    );
  });
}
