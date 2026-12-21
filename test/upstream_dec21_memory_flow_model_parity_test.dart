import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/flows/llm_flows/_model_resolution.dart';
import 'package:test/test.dart';

Event _textEvent({
  required String id,
  required String invocationId,
  required String text,
  String author = 'user',
  double timestamp = 1.0,
}) {
  return Event(
    id: id,
    invocationId: invocationId,
    author: author,
    timestamp: timestamp,
    content: Content.userText(text),
  );
}

Event _rewindEvent({
  required String id,
  required String invocationId,
  required String targetInvocationId,
  double timestamp = 10.0,
}) {
  return Event(
    id: id,
    invocationId: invocationId,
    author: 'user',
    timestamp: timestamp,
    actions: EventActions(rewindBeforeInvocationId: targetInvocationId),
  );
}

void main() {
  group('InMemoryMemoryService rewind snapshot parity (03ffd0692)', () {
    test('older session snapshot cannot resurrect rewound events or unseen sibling events', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      final Event e1 = _textEvent(
        id: 'e1',
        invocationId: 'inv1',
        text: 'keep alpha fact',
        timestamp: 1.0,
      );
      final Event e2 = _textEvent(
        id: 'e2',
        invocationId: 'inv2',
        text: 'rewound beta secret',
        timestamp: 2.0,
      );
      final Event e2Unseen = _textEvent(
        id: 'e2_unseen',
        invocationId: 'inv2',
        text: 'unseen gamma secret',
        timestamp: 2.5,
      );
      final Event rewind = _rewindEvent(
        id: 'rw1',
        invocationId: 'inv3',
        targetInvocationId: 'inv2',
        timestamp: 3.0,
      );
      final Event e4 = _textEvent(
        id: 'e4',
        invocationId: 'inv4',
        text: 'live delta note',
        timestamp: 4.0,
      );

      // Rewound session snapshot added first (contains e2 + rewind + e4).
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[e1, e2, rewind, e4],
        ),
      );

      // Stale snapshot taken before the rewind arrives later, including an
      // unseen event from the rewound invocation inv2.
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[e1, e2, e2Unseen],
        ),
      );

      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'alpha',
        )).memories,
        hasLength(1),
      );
      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'beta',
        )).memories,
        isEmpty,
      );
      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'gamma',
        )).memories,
        isEmpty,
      );
      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'delta',
        )).memories,
        hasLength(1),
      );
    });

    test('rewind target unseen before rewind blocks older snapshot from restoring it', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      final Event e1 = _textEvent(
        id: 'e1',
        invocationId: 'inv1',
        text: 'baseline memory',
      );
      final Event rewind = _rewindEvent(
        id: 'rw1',
        invocationId: 'inv3',
        targetInvocationId: 'inv2',
      );

      // Add only e1 + rewind (inv2 was never seen by memory service).
      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        events: <Event>[e1, rewind],
      );

      // Now an older snapshot containing inv2 arrives.
      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        events: <Event>[
          _textEvent(
            id: 'e2_late',
            invocationId: 'inv2',
            text: 'should stay rewound',
          ),
        ],
      );

      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'should stay rewound',
        )).memories,
        isEmpty,
      );

      // Same invocation ID in a DIFFERENT session is unaffected.
      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's2',
        events: <Event>[
          _textEvent(
            id: 'other_e2',
            invocationId: 'inv2',
            text: 'other session memory',
          ),
        ],
      );

      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'other session',
        )).memories,
        hasLength(1),
      );
    });
  });

  group('Unified resolveModelAsync & per-step LlmRequest cache (14d5a38f1, cabb13699)', () {
    test('canonicalModelAsync is resolved once per step across processors and model call', () async {
      final _CountingModel firstModel = _CountingModel('async-model-1');
      final _CountingModel secondModel = _CountingModel('async-model-2');
      final _AsyncCountingAgent agent = _AsyncCountingAgent(
        name: 'async_agent',
        model: 'sync-placeholder',
        models: <BaseLlm>[firstModel, secondModel],
        outputSchema: const <String, Object?>{
          'type': 'object',
          'properties': <String, Object?>{
            'answer': <String, Object?>{'type': 'string'},
          },
        },
        tools: <Object>[
          FunctionTool(
            name: 'ping',
            description: 'Ping tool',
            declaration: FunctionDeclaration(
              name: 'ping',
              description: 'Ping tool',
              parameters: const <String, dynamic>{
                'type': 'object',
                'properties': <String, dynamic>{},
              },
            ),
            func: () => 'pong',
          ),
        ],
        subAgents: <BaseAgent>[
          LlmAgent(name: 'child', model: 'sync-child'),
        ],
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final InvocationContext context = InvocationContext(
        invocationId: 'inv-step-1',
        agent: agent,
        session: session,
        sessionService: sessionService,
        userContent: Content.userText('hello'),
        runConfig: RunConfig(),
      );

      final AutoFlow flow = AutoFlow();
      final List<Event> events = await flow.runAsync(context).toList();
      expect(events, isNotEmpty);
      expect(agent.syncModelCalls, 0);
      expect(agent.asyncModelCalls, 1);
      expect(firstModel.capturedRequestModels, <String?>['async-model-1']);
      expect(secondModel.capturedRequestModels, isEmpty);

      // A new step creates a new LlmRequest and resolves anew.
      final InvocationContext nextContext = InvocationContext(
        invocationId: 'inv-step-2',
        agent: agent,
        session: session,
        sessionService: sessionService,
        userContent: Content.userText('second turn'),
        runConfig: RunConfig(),
      );
      await flow.runAsync(nextContext).toList();
      expect(agent.asyncModelCalls, 2);
      expect(secondModel.capturedRequestModels, <String?>['async-model-2']);
    });

    test('cache separates live modes, guards agent identity, and resets on sanitizedForModelCall', () async {
      final _CountingModel normalModel = _CountingModel('normal-async');
      final _CountingModel liveModel = _CountingModel('live-async');
      final _AsyncCountingAgent agentA = _AsyncCountingAgent(
        name: 'a',
        model: 'sync-a',
        models: <BaseLlm>[normalModel],
        liveModels: <BaseLlm>[liveModel],
      );
      final _AsyncCountingAgent agentB = _AsyncCountingAgent(
        name: 'b',
        model: 'sync-b',
        models: <BaseLlm>[_CountingModel('b-model')],
      );
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-cache',
        agent: agentA,
        session: session,
        sessionService: sessionService,
      );
      final LlmRequest req = LlmRequest();

      expect(
        identical(
          await resolveModelAsync(agentA, ctx, llmRequest: req),
          normalModel,
        ),
        isTrue,
      );
      expect(
        identical(
          await resolveModelAsync(agentA, ctx, llmRequest: req),
          normalModel,
        ),
        isTrue,
      );
      expect(agentA.asyncModelCalls, 1);

      // live=true uses its own slot.
      expect(
        identical(
          await resolveModelAsync(agentA, ctx, live: true, llmRequest: req),
          liveModel,
        ),
        isTrue,
      );
      expect(agentA.asyncLiveModelCalls, 1);

      // Reusing request for another agent misses cache.
      final BaseLlm bResolved = await resolveModelAsync(
        agentB,
        ctx,
        llmRequest: req,
      );
      expect(bResolved.model, 'b-model');
      expect(agentB.asyncModelCalls, 1);

      // sanitizedForModelCall() returns a fresh empty cache.
      final LlmRequest clone = req.sanitizedForModelCall();
      final StepModelCache? cloneCache = LlmRequest.getModelCache(clone);
      expect(cloneCache?.get(agentA, live: false), isNull);
      expect(cloneCache?.get(agentA, live: true), isNull);
    });

    test('zone-bound LlmRequest lets single-arg flow lookup reuse cached model', () async {
      final _CountingModel model = _CountingModel('zone-model');
      final _AsyncCountingAgent agent = _AsyncCountingAgent(
        name: 'zone_agent',
        model: 'sync',
        models: <BaseLlm>[model],
      );
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-zone',
        agent: agent,
        session: session,
        sessionService: sessionService,
      );
      final LlmRequest req = LlmRequest();

      final BaseLlm first = await resolveModelAsync(
        agent,
        ctx,
        llmRequest: req,
      );
      final BaseLlm second = await runWithBoundLlmRequest(
        ctx,
        req,
        () => resolveModelAsync(
          agent,
          ctx,
          llmRequest: currentBoundLlmRequest(ctx),
        ),
      );
      expect(identical(first, second), isTrue);
      expect(agent.asyncModelCalls, 1);
      expect(currentBoundLlmRequest(ctx), isNull);
    });
  });
}

class _CountingModel extends BaseLlm {
  _CountingModel(String model) : super(model: model);

  final List<String?> capturedRequestModels = <String?>[];

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    capturedRequestModels.add(request.model);
    yield LlmResponse(content: Content.modelText('ok from $model'));
  }
}

class _AsyncCountingAgent extends LlmAgent {
  _AsyncCountingAgent({
    required super.name,
    required super.model,
    required List<BaseLlm> models,
    List<BaseLlm>? liveModels,
    super.outputSchema,
    super.tools,
    super.subAgents,
  }) : _models = models,
       _liveModels = liveModels ?? models;

  final List<BaseLlm> _models;
  final List<BaseLlm> _liveModels;
  int syncModelCalls = 0;
  int asyncModelCalls = 0;
  int asyncLiveModelCalls = 0;

  @override
  BaseLlm get canonicalModel {
    syncModelCalls += 1;
    return super.canonicalModel;
  }

  @override
  Future<BaseLlm> canonicalModelAsync(ReadonlyContext context) async {
    final int idx = asyncModelCalls < _models.length
        ? asyncModelCalls
        : _models.length - 1;
    asyncModelCalls += 1;
    return _models[idx];
  }

  @override
  Future<BaseLlm> canonicalLiveModelAsync(ReadonlyContext context) async {
    final int idx = asyncLiveModelCalls < _liveModels.length
        ? asyncLiveModelCalls
        : _liveModels.length - 1;
    asyncLiveModelCalls += 1;
    return _liveModels[idx];
  }
}
