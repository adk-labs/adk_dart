import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Wave C2 A2A v2 complete implementation', () {
    test('A2aAgentExecutor.effectiveUseLegacy and fromAdkEvent tag protocol version', () async {
      final LlmAgent agent = LlmAgent(name: 'a2a_root', instruction: 'hi');
      final InMemoryRunner runner = InMemoryRunner(
        agent: agent,
        appName: 'app',
      );
      final Session session = await runner.sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-1',
        agent: agent,
        session: session,
        sessionService: runner.sessionService,
      );

      final A2aAgentExecutor v2 = A2aAgentExecutor(
        runner: runner,
        config: A2aAgentExecutorConfig(useLegacy: true, forceNewVersion: true),
      );
      expect(v2.effectiveUseLegacy, isFalse);
      final List<Object> outV2 = await v2.fromAdkEvent(
        Event(
          invocationId: 'inv-1',
          author: 'a2a_root',
          content: Content.modelText('hello'),
        ),
        invocationContext: ctx,
        taskId: 't1',
        contextId: 'c1',
      );
      expect(outV2, isNotEmpty);
      final Object first = outV2.first;
      final Map<String, Object?> meta = switch (first) {
        final A2aTaskStatusUpdateEvent e => e.metadata,
        final A2aTaskArtifactUpdateEvent e => e.metadata,
        final A2aMessage e => e.metadata,
        _ => <String, Object?>{},
      };
      expect(meta[getAdkMetadataKey('a2a_protocol_version')], 'v2');

      final A2aAgentExecutor v1 = A2aAgentExecutor(
        runner: runner,
        config: A2aAgentExecutorConfig(useLegacy: true),
      );
      expect(v1.effectiveUseLegacy, isTrue);
    });

    test('toA2a exposes pushConfigStore and A2aApplication.handleRpcRequest routes tasks/get, tasks/cancel, and card', () async {
      final LlmAgent agent = LlmAgent(name: 'rpc_agent', description: 'demo');
      final Object store = Object();
      final A2aApplication app = await toA2a(
        agent,
        pushConfigStore: store,
      );
      expect(app.pushConfigStore, same(store));

      final A2aTask task = A2aTask(
        id: 'task-1',
        contextId: 'ctx-1',
        status: A2aTaskStatus(state: A2aTaskState.working),
      );
      await app.a2aTaskStore.save(task);

      final Map<String, Object?> got = await app.handleRpcRequest(
        <String, Object?>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tasks/get',
          'params': <String, Object?>{'id': 'task-1'},
        },
      );
      expect((got['result']! as Map)['id'], 'task-1');

      final Map<String, Object?> canceled = await app.handleRpcRequest(
        <String, Object?>{
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tasks/cancel',
          'params': <String, Object?>{'id': 'task-1'},
        },
      );
      expect(((canceled['result']! as Map)['status'] as Map)['state'], 'canceled');

      final Map<String, Object?> cardRes = await app.handleRpcRequest(
        <String, Object?>{
          'jsonrpc': '2.0',
          'id': 3,
          'method': 'agent/authenticatedExtendedCard',
        },
      );
      expect((cardRes['result']! as Map)['name'], 'rpc_agent');
    });

    test('convertGenaiPartToA2aPart preserves video_metadata and media_resolution', () {
      final Object? a2aPart = convertGenaiPartToA2aPart(
        Part.text(
          'clip',
          partMetadata: <String, Object?>{
            'videoMetadata': <String, Object?>{'fps': 2},
            'mediaResolution': 'MEDIA_RESOLUTION_LOW',
          },
        ),
      );
      expect(a2aPart, isA<A2aPart>());
      final Map<String, Object?> meta = (a2aPart! as A2aPart).root.metadata;
      expect(meta['video_metadata'], <String, Object?>{'fps': 2});
      expect(meta['media_resolution'], 'MEDIA_RESOLUTION_LOW');
    });

    test('AgentCardBuilder cross-validates defaultSkillSecurity against securitySchemes', () async {
      final AgentCardBuilder invalid = AgentCardBuilder(
        agent: LlmAgent(name: 'sec_agent'),
        securitySchemes: <String, A2aSecurityScheme>{},
        defaultSkillSecurity: <Map<String, List<String>>>[
          <String, List<String>>{'oauth2': <String>['read']},
        ],
      );
      await expectLater(invalid.build(), throwsArgumentError);

      final AgentCardBuilder valid = AgentCardBuilder(
        agent: LlmAgent(name: 'sec_agent'),
        securitySchemes: <String, A2aSecurityScheme>{
          'oauth2': A2aSecurityScheme(type: 'apiKey'),
        },
        defaultSkillSecurity: <Map<String, List<String>>>[
          <String, List<String>>{'oauth2': <String>['read']},
        ],
      );
      final AgentCard card = await valid.build();
      expect(card.securitySchemes.containsKey('oauth2'), isTrue);
    });
  });
}
