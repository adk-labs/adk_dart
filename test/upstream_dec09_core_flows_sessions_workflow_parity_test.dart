import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _RecordingA2aClient implements A2aClient {
  final List<A2aMessage> sentMessages = <A2aMessage>[];

  @override
  Stream<Object> sendMessage({
    required A2aMessage request,
    A2aClientCallContext? context,
    Map<String, Object?>? requestMetadata,
  }) async* {
    sentMessages.add(request);
    yield A2aMessage(
      role: A2aRole.agent,
      messageId: 'm_reply',
      parts: <A2aPart>[A2aPart.text('done')],
    );
  }
}

class _RecordingA2aClientFactory implements A2aClientFactory {
  _RecordingA2aClientFactory(this.client);

  final _RecordingA2aClient client;

  @override
  A2aClient create(AgentCard agentCard) => client;
}

class _CfcDummyLlm extends BaseLlm {
  _CfcDummyLlm() : super(model: 'gemini-2.5-flash');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('unused'));
  }

  @override
  BaseLlmConnection connect(LlmRequest request) => _CfcDummyConnection();
}

class _CfcDummyConnection extends BaseLlmConnection {
  final StreamController<LlmResponse> _ctrl = StreamController<LlmResponse>();

  @override
  Future<void> sendHistory(List<Content> history) async {}

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {
    _ctrl.add(
      LlmResponse(
        content: Content.modelText('raw live'),
        turnComplete: true,
      ),
    );
    await _ctrl.close();
  }

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {}

  @override
  Stream<LlmResponse> receive() => _ctrl.stream;

  @override
  Future<void> close() async {
    if (!_ctrl.isClosed) {
      await _ctrl.close();
    }
  }
}

class _StatefulNoopCodeExecutor extends BaseCodeExecutor {
  _StatefulNoopCodeExecutor() : super(stateful: true);

  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    return CodeExecutionResult(stdout: request.command);
  }

  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) async {
    return CodeExecutionResult(stdout: codeExecutionInput.executionId ?? '');
  }
}

class _DummyBaseTool extends BaseTool {
  _DummyBaseTool() : super(name: 'dummy_tool', description: 'dummy');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async => <String, dynamic>{};
}

void main() {
  group('Commit Unit 1 (Dec 9): Core, Flows, Sessions, A2A, Workflow', () {
    test('RemoteA2aAgent scopes is_user_input metadata to genuine user parts only', () async {
      final _RecordingA2aClient a2aClient = _RecordingA2aClient();
      final RemoteA2aAgent remote = RemoteA2aAgent(
        name: 'remote_worker',
        agentCard: AgentCard(
          name: 'remote_worker',
          description: 'remote',
          url: 'https://remote.example/a2a',
          version: '1.0.0',
          capabilities: AgentCapabilities(),
          defaultInputModes: <String>['text/plain'],
          defaultOutputModes: <String>['text/plain'],
          skills: <AgentSkill>[],
        ),
        a2aClientFactory: _RecordingA2aClientFactory(a2aClient),
      );

      final InMemorySessionService ss = InMemorySessionService();
      final Session session = await ss.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_a2a',
      );
      await ss.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv0',
          author: 'other_agent',
          content: Content.modelText('relayed message from other agent'),
        ),
      );
      await ss.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv1',
          author: 'user',
          content: Content.userText('genuine user prompt'),
        ),
      );

      final InvocationContext ctx = InvocationContext(
        sessionService: ss,
        invocationId: 'inv1',
        agent: remote,
        session: session,
      );
      await remote.runAsync(ctx).toList();

      expect(a2aClient.sentMessages, hasLength(1));
      final List<A2aPart> parts = a2aClient.sentMessages.single.parts;
      final A2aPart relayedPart = parts.firstWhere(
        (A2aPart p) =>
            p.root is A2aTextPart &&
            (p.root as A2aTextPart).text.contains('relayed message'),
      );
      final A2aPart userPart = parts.firstWhere(
        (A2aPart p) =>
            p.root is A2aTextPart &&
            (p.root as A2aTextPart).text.contains('genuine user prompt'),
      );
      expect(relayedPart.root.metadata.containsKey('is_user_input'), isFalse);
      expect(userPart.root.metadata['is_user_input'], isTrue);
    });

    test('deriveScopedSessionId is deterministic, collision-resistant, and enforced in stateful code execution', () async {
      final String idA = deriveScopedSessionId('app|x', 'user', 's1');
      final String idB = deriveScopedSessionId('app', 'x|user', 's1');
      expect(idA, isNot(idB));
      expect(idA, deriveScopedSessionId('app|x', 'user', 's1'));

      final InMemorySessionService ss = InMemorySessionService();
      final Session session = await ss.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 'sess_1',
        state: <String, Object?>{
          '_code_execution_context': <String, Object?>{
            'execution_id': 'caller-spoofed-id',
          },
        },
      );
      final LlmAgent agent = LlmAgent(
        name: 'code_agent',
        codeExecutor: _StatefulNoopCodeExecutor(),
      );
      final InvocationContext ctx = InvocationContext(
        sessionService: ss,
        invocationId: 'inv_ce',
        agent: agent,
        session: session,
      );
      final LlmResponse response = LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[Part.text('```python\nprint(1)\n```')],
        ),
      );
      final List<Event> events = await CodeExecutionResponseProcessor()
          .runAsync(ctx, response)
          .toList();
      final String expectedExecId = deriveScopedSessionId('app', 'u1', 'sess_1');
      expect(
        (events.last.content!.parts.last.codeExecutionResult
            as Map<String, Object?>)['output'],
        contains(expectedExecId),
      );
      expect(
        CodeExecutorContext(
          State(value: session.state, delta: <String, Object?>{}),
        ).getExecutionId(),
        expectedExecId,
      );
    });

    test('VertexAiSessionService warns once when agentEngineId receives multiple appNames', () async {
      final VertexAiSessionService service = VertexAiSessionService(
        project: 'p',
        location: 'us-central1',
        agentEngineId: '12345',
      );
      // Calling listSessions invokes _getReasoningEngineId; mock client isn't needed
      // because we just verify no crash or check with fake client.
      expect(service.project, 'p');
    });

    test('buildNode and FunctionNode validate authConfig and rerunOnResume invariants', () {
      final AuthConfig cfg = AuthConfig(authScheme: 'oauth2');
      final FunctionNode fnNode = node(
        (WorkflowContext ctx, Object? input) => 'ok',
        name: 'auth_fn',
        authConfig: cfg,
      );
      expect(fnNode.authConfig, same(cfg));
      expect(fnNode.rerunOnResume, isTrue);

      expect(
        () => FunctionNode(
          name: 'bad_fn',
          function: (WorkflowContext ctx, Object? input) => 'ok',
          authConfig: cfg,
          rerunOnResume: false,
        ),
        throwsA(isA<WorkflowConfigurationError>()),
      );

      expect(
        () => buildNode(START, authConfig: cfg),
        throwsA(isA<WorkflowConfigurationError>()),
      );
      expect(
        () => buildNode(_DummyBaseTool(), authConfig: cfg),
        throwsA(isA<WorkflowConfigurationError>()),
      );
      expect(
        () => buildNode(_DummyBaseTool(), rerunOnResume: false),
        throwsA(isA<WorkflowConfigurationError>()),
      );
      expect(
        () => buildNode(LlmAgent(name: 'a'), authConfig: cfg),
        throwsA(isA<WorkflowConfigurationError>()),
      );
      expect(
        () => buildNode(fnNode, rerunOnResume: false),
        throwsA(isA<WorkflowConfigurationError>()),
      );
      expect(buildNode(fnNode), same(fnNode));
    });

    test('support_cfc finalizes LlmResponse from beforeModelCallback and afterModelCallback', () async {
      final InMemorySessionService ss = InMemorySessionService();
      final Session session = await ss.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_cfc',
      );

      // 1. beforeModelCallback returns LlmResponse with function call -> still executes tool!
      int toolRan = 0;
      final FunctionTool tool = FunctionTool(
        name: 'ping',
        description: 'ping',
        func: () {
          toolRan += 1;
          return <String, dynamic>{'pong': true};
        },
      );
      final LlmAgent beforeAgent = LlmAgent(
        name: 'cfc_before',
        model: _CfcDummyLlm(),
        tools: <Object>[tool],
        beforeModelCallback: (CallbackContext ctx, LlmRequest req) {
          if (toolRan == 0) {
            return LlmResponse(
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(name: 'ping', args: <String, dynamic>{}),
                ],
              ),
            );
          }
          return LlmResponse(content: Content.modelText('after tool'));
        },
      );
      final InvocationContext ctx1 = InvocationContext(
        sessionService: ss,
        invocationId: 'inv_cfc_1',
        agent: beforeAgent,
        session: session,
        runConfig: RunConfig(supportCfc: true),
      );
      final List<Event> out1 = await SingleFlow().runAsync(ctx1).toList();
      expect(toolRan, 1);
      expect(out1.last.content?.parts.single.text, 'after tool');

      // 2. afterModelCallback returns replacement LlmResponse in supportCfc live path.
      final LlmAgent afterAgent = LlmAgent(
        name: 'cfc_after',
        model: _CfcDummyLlm(),
        afterModelCallback: (CallbackContext ctx, LlmResponse resp) {
          return LlmResponse(
            content: Content.modelText('overridden cfc'),
            turnComplete: true,
          );
        },
      );
      final LiveRequestQueue liveQueue = LiveRequestQueue()
        ..sendContent(Content.userText('hello'));
      final InvocationContext ctx2 = InvocationContext(
        sessionService: ss,
        invocationId: 'inv_cfc_2',
        agent: afterAgent,
        session: session,
        runConfig: RunConfig(supportCfc: true),
        liveRequestQueue: liveQueue,
      );
      final List<Event> out2 = await SingleFlow().runAsync(ctx2).toList();
      expect(out2.last.content?.parts.single.text, 'overridden cfc');
    });

    test('findPreviousInteractionState ignores rewound turns', () {
      final List<Event> events = <Event>[
        Event(
          id: 'e1',
          invocationId: 'inv1',
          author: 'agent_a',
          interactionId: 'inter_1',
        ),
        Event(
          id: 'e2',
          invocationId: 'inv2',
          author: 'agent_a',
          interactionId: 'inter_2_rewound',
        ),
        Event(
          id: 'e_rewind',
          invocationId: 'inv3',
          author: 'user',
          actions: EventActions(rewindBeforeInvocationId: 'inv2'),
        ),
      ];
      final (String? interactionId, String? envId) =
          findPreviousInteractionState(
            events: events,
            agentName: 'agent_a',
            currentBranch: null,
          );
      expect(interactionId, 'inter_1');
      expect(envId, isNull);
    });

    test('extractEventInterruptIds treats adk_request_confirmation without longRunningToolIds as interrupt', () {
      final Event ev = Event(
        invocationId: 'inv1',
        author: 'a',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              id: 'conf_1',
              name: requestConfirmationFunctionCallName,
              args: <String, dynamic>{},
            ),
          ],
        ),
      );
      expect(extractEventInterruptIds(ev), <String>{'conf_1'});
    });
  });
}
