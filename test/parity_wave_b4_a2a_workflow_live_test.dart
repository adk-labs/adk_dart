import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _EmptyFlow extends BaseLlmFlow {}

class _NoopConnection extends BaseLlmConnection {
  @override
  Future<void> close() async {}

  @override
  Stream<LlmResponse> receive() async* {}

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {}

  @override
  Future<void> sendHistory(List<Content> history) async {}

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {}
}

class _NoopLlm extends BaseLlm {
  _NoopLlm() : super(model: 'noop-live');

  @override
  BaseLlmConnection connect(LlmRequest request) => _NoopConnection();

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {}
}

void main() {
  group('Wave B4 A2A v2 & live flow guards', () {
    test('A2aAgentExecutorConfig exposes useLegacy and forceNewVersion', () {
      final A2aAgentExecutorConfig defaults = A2aAgentExecutorConfig();
      expect(defaults.useLegacy, isFalse);
      expect(defaults.forceNewVersion, isFalse);

      final A2aAgentExecutorConfig configured = A2aAgentExecutorConfig(
        useLegacy: true,
        forceNewVersion: true,
      );
      expect(configured.useLegacy, isTrue);
      expect(configured.forceNewVersion, isTrue);
    });

    test('RemoteA2aAgent exposes forwardSessionIdAsContextId and cardRequestInterceptors', () {
      final AgentCard card = AgentCard(
        name: 'remote_peer',
        description: 'Remote test agent',
        url: 'https://example.com/a2a',
        version: '1.0.0',
        capabilities: AgentCapabilities(),
        defaultInputModes: const <String>['text'],
        defaultOutputModes: const <String>['text'],
        skills: const <AgentSkill>[],
      );
      final Object interceptor = Object();
      final RemoteA2aAgent remote = RemoteA2aAgent(
        name: 'remote_peer',
        agentCard: card,
        forwardSessionIdAsContextId: true,
        cardRequestInterceptors: <Object>[interceptor],
      );
      expect(remote.forwardSessionIdAsContextId, isTrue);
      expect(remote.cardRequestInterceptors, <Object>[interceptor]);
    });

    test('BaseLlmFlow.runLive drains a pre-closed LiveRequestQueue without hanging', () async {
      final InMemorySessionService sessions = InMemorySessionService();
      final Session session = await sessions.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final LlmAgent agent = LlmAgent(name: 'live_agent', model: _NoopLlm());
      final LiveRequestQueue queue = LiveRequestQueue()..close();
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-1',
        agent: agent,
        session: session,
        sessionService: sessions,
        liveRequestQueue: queue,
      );
      final List<Event> events = await _EmptyFlow().runLive(ctx).toList();
      expect(events, isEmpty);
    });

    test('LoopAgent and ParallelAgent expose runLiveImpl', () async {
      final InMemorySessionService sessions = InMemorySessionService();
      final Session session = await sessions.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final LoopAgent loop = LoopAgent(name: 'loop', subAgents: <BaseAgent>[]);
      final ParallelAgent parallel = ParallelAgent(
        name: 'parallel',
        subAgents: <BaseAgent>[],
      );
      final InvocationContext loopCtx = InvocationContext(
        invocationId: 'inv-loop',
        agent: loop,
        session: session,
        sessionService: sessions,
      );
      final InvocationContext parCtx = InvocationContext(
        invocationId: 'inv-par',
        agent: parallel,
        session: session,
        sessionService: sessions,
      );
      expect(await loop.runLiveImpl(loopCtx).toList(), isEmpty);
      expect(await parallel.runLiveImpl(parCtx).toList(), isEmpty);
    });
  });
}
