import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _NonLlmAgent extends BaseAgent {
  _NonLlmAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}
}

class _CountingModel extends BaseLlm {
  _CountingModel(String model) : super(model: model);

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {}
}

void main() {
  group('Wave A3 core runtime parity', () {
    test('validateAppName allows hyphens and rejects leading underscores/newlines', () {
      expect(() => validateAppName('my-app_1'), returnsNormally);
      expect(() => validateAppName('_bad'), throwsArgumentError);
      expect(() => validateAppName('bad\n'), throwsArgumentError);
      expect(() => validateAppName('user'), throwsArgumentError);
    });

    test('EventsCompactionConfig enforces non-negative and positive bounds', () {
      expect(
        () => EventsCompactionConfig(compactionInterval: -1),
        throwsArgumentError,
      );
      expect(
        () => EventsCompactionConfig(overlapSize: -1),
        throwsArgumentError,
      );
      expect(
        () => EventsCompactionConfig(tokenThreshold: 0, eventRetentionSize: 1),
        throwsArgumentError,
      );
      expect(
        () => EventsCompactionConfig(tokenThreshold: 100, eventRetentionSize: -1),
        throwsArgumentError,
      );
      expect(
        EventsCompactionConfig(tokenThreshold: 100, eventRetentionSize: 0),
        isA<EventsCompactionConfig>(),
      );
    });

    test('CompactionRequestProcessor passes agent and rejects non-LlmAgent without summarizer', () async {
      final _NonLlmAgent nonLlm = _NonLlmAgent(name: 'custom_root');
      final InMemorySessionService sessions = InMemorySessionService();
      final Session session = await sessions.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await sessions.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv0',
          author: 'user',
          content: Content.userText(
            'some text exceeding the minimal token threshold for compaction',
          ),
        ),
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv1',
        sessionService: sessions,
        agent: nonLlm,
        session: session,
        eventsCompactionConfig: EventsCompactionConfig(
          tokenThreshold: 1,
          eventRetentionSize: 0,
        ),
      );
      await expectLater(
        () => runCompactionForTokenThresholdConfig(
          config: ctx.eventsCompactionConfig,
          session: session,
          sessionService: sessions,
          agent: nonLlm,
          agentName: nonLlm.name,
        ),
        throwsArgumentError,
      );
    });

    test('RunConfig accepts ServiceTier enum, rejects deferred + streaming, and carries httpOptions/avatar/translation', () {
      final RunConfig cfg = RunConfig(
        serviceTier: ServiceTier.priority,
        httpOptions: HttpOptions(timeout: 5000),
        avatarConfig: <String, Object?>{'id': 'av1'},
        translationConfig: <String, Object?>{'target': 'ko'},
      );
      expect(cfg.serviceTier, 'priority');
      expect(cfg.httpOptions?.timeout, 5000);
      expect(cfg.avatarConfig, <String, Object?>{'id': 'av1'});
      expect(cfg.translationConfig, <String, Object?>{'target': 'ko'});

      expect(
        () => RunConfig(
          serviceTier: ServiceTier.deferred,
          streamingMode: StreamingMode.sse,
        ),
        throwsArgumentError,
      );
      expect(
        () => RunConfig(
          serviceTier: 'deferred',
          streamingMode: StreamingMode.bidi,
        ),
        throwsArgumentError,
      );
    });

    test('ManagedAgent supports instruction, canonicalInstruction, callbacks, and subAgents', () async {
      final ManagedAgent child = ManagedAgent(name: 'child', agentId: 'a2');
      final ManagedAgent agent = ManagedAgent(
        name: 'parent',
        agentId: 'a1',
        instruction: 'Hello {user_name}',
        subAgents: <BaseAgent>[child],
        beforeAgentCallback: (CallbackContext ctx) async => null,
      );
      expect(agent.subAgents, hasLength(1));
      final InMemorySessionService sessions = InMemorySessionService();
      final Session session = await sessions.createSession(
        appName: 'app',
        userId: 'u1',
        state: <String, Object?>{'user_name': 'Ada'},
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv1',
        sessionService: sessions,
        agent: agent,
        session: session,
      );
      expect(await agent.canonicalInstruction(ReadonlyContext(ctx)), 'Hello Ada');
    });

    test('ContextCacheConfig preserves createHttpOptions and LlmAgent caches canonicalModel', () {
      final ContextCacheConfig cache = ContextCacheConfig(
        createHttpOptions: HttpOptions(timeout: 12000),
      );
      expect(cache.createHttpOptions?.timeout, 12000);

      LLMRegistry.clear();
      int builds = 0;
      LLMRegistry.register(
        supportedModels: <RegExp>[RegExp(r'^wave-a3-model$')],
        factory: (String model) {
          builds += 1;
          return _CountingModel(model);
        },
      );
      addTearDown(LLMRegistry.clear);

      final LlmAgent agent = LlmAgent(name: 'cached', model: 'wave-a3-model');
      final BaseLlm first = agent.canonicalModel;
      final BaseLlm second = agent.canonicalModel;
      expect(identical(first, second), isTrue);
      expect(builds, 1);
    });

    test('Built-in request processors expose stable explicit names', () {
      expect(AuthLlmRequestProcessor().name, 'auth');
      expect(IdentityLlmRequestProcessor().name, 'identity');
      expect(OutputSchemaRequestProcessor().name, 'output_schema');
      expect(RequestConfirmationLlmRequestProcessor().name, 'request_confirmation');
      expect(CompactionRequestProcessor().name, 'compaction');
    });
  });
}
