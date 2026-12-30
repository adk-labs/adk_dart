import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _CapturingA2aClient implements A2aClient {
  A2aClientCallContext? lastContext;

  @override
  Stream<Object> sendMessage({
    required A2aMessage request,
    Map<String, Object?>? requestMetadata,
    A2aClientCallContext? context,
  }) async* {
    lastContext = context;
    yield A2aMessage(
      messageId: 'reply-1',
      role: A2aRole.agent,
      parts: <A2aPart>[A2aPart.text('ok')],
    );
  }
}

class _CapturingA2aClientFactory implements A2aClientFactory {
  _CapturingA2aClientFactory(this.client);

  final _CapturingA2aClient client;

  @override
  A2aClient create(AgentCard agentCard) => client;
}

class _SequenceJudgeLlm extends BaseLlm {
  _SequenceJudgeLlm(this.responses) : super(model: 'judge');

  final List<String> responses;
  int callCount = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final int idx = callCount++;
    final String text = idx < responses.length ? responses[idx] : '';
    yield LlmResponse(content: Content.modelText(text), finishReason: 'STOP');
  }
}

Invocation _inv(
  String id,
  Map<String, Object?> userContent, {
  Map<String, Object?>? finalResponse,
}) {
  return Invocation(
    invocationId: id,
    userContent: userContent,
    finalResponse: finalResponse,
  );
}

Map<String, Object?> _textContent(String text) => <String, Object?>{
  'role': 'user',
  'parts': <Object?>[
    <String, Object?>{'text': text},
  ],
};

Map<String, Object?> _audioOnlyContent() => <String, Object?>{
  'role': 'user',
  'parts': <Object?>[
    <String, Object?>{
      'inline_data': <String, Object?>{
        'mime_type': 'audio/wav',
        'data': Uint8List.fromList(<int>[1, 2, 3]),
      },
    },
  ],
};

Map<String, Object?> _thoughtOnlyContent() => <String, Object?>{
  'role': 'user',
  'parts': <Object?>[
    <String, Object?>{'text': 'hidden reasoning', 'thought': true},
  ],
};

ConversationScenario _scenario() => ConversationScenario(
  startingPrompt: 'Hello!',
  conversationPlan: 'Ask for weather then stop.',
);

EvalMetricSpec _metric(_SequenceJudgeLlm judge) => EvalMetricSpec(
  metricName: PrebuiltMetricNames.perTurnUserSimulatorQualityV1,
  threshold: 1.0,
  criterion: LlmBackedUserSimulatorCriterion(
    threshold: 1.0,
    stopSignal: 'DONE',
    judgeModelOptions: JudgeModelOptions(
      judgeModel: judge,
      numSamples: 1,
    ),
  ),
);

void main() {
  group('convertA2aMessageToEvent id-less long-running call (58c2ecd01)', () {
    test('keeps call in content with null longRunningToolIds', () {
      final A2aMessage msg = A2aMessage(
        messageId: 'm-1',
        role: A2aRole.agent,
        parts: <A2aPart>[
          A2aPart.data(
            const <String, Object?>{'name': 'wait_for_human', 'args': <String, Object?>{}},
            metadata: const <String, Object?>{
              'adk_type': 'function_call',
              'adk_is_long_running': true,
            },
          ),
        ],
      );

      final Event event = convertA2aMessageToEvent(msg);
      expect(event.longRunningToolIds, isNull);
      expect(event.content?.parts.single.functionCall?.name, 'wait_for_human');
      expect(event.content?.parts.single.functionCall?.id, isNull);
    });
  });

  group('A2A extension serviceParameters (e72d560cd)', () {
    test('mergeExtensionHeaders deduplicates, resolves case collisions, and does not mutate input', () {
      final Map<String, String> original = <String, String>{
        'a2a-extensions': 'https://ext1.example/a , , https://ext2.example/b',
        'A2A-Extensions': 'https://ext2.example/b, https://ext3.example/c',
        'X-Other': 'keep',
      };
      final Map<String, String> merged = mergeExtensionHeaders(
        original,
        const <String>[newA2aAdkIntegrationExtension],
        headerName: a2aV1HttpExtensionHeader,
        prependUris: const <String>['https://default.example/0'],
      );
      expect(original.containsKey('a2a-extensions'), isTrue);
      expect(
        merged[a2aV1HttpExtensionHeader],
        'https://default.example/0,https://ext1.example/a,https://ext2.example/b,https://ext3.example/c,$newA2aAdkIntegrationExtension',
      );
      expect(merged['X-Other'], 'keep');
      expect(merged.containsKey('a2a-extensions'), isFalse);
    });

    test('mergeExtensionIntoServiceParameters preserves legacy X-A2A-Extensions and avoids in-place mutation', () {
      final Map<String, String> origSvc = <String, String>{
        'X-A2A-Extensions': 'https://svc.example/x',
      };
      final Map<String, Object?> origHeaders = <String, Object?>{
        'X-A2A-Extensions': 'https://state.example/x',
        'A2A-Extensions': 'https://state.example/v1',
      };
      final A2aClientCallContext ctx = A2aClientCallContext(
        state: <String, Object?>{
          'http_kwargs': <String, Object?>{'headers': origHeaders},
        },
        serviceParameters: origSvc,
      );

      mergeExtensionIntoServiceParameters(
        ctx,
        defaultHeaders: const <String, String>{
          'A2A-Extensions': 'https://default.example/v1',
        },
      );

      expect(origSvc['X-A2A-Extensions'], 'https://svc.example/x');
      expect(origHeaders['A2A-Extensions'], 'https://state.example/v1');
      expect(
        ctx.serviceParameters[a2aV1HttpExtensionHeader],
        'https://default.example/v1,https://state.example/v1,$newA2aAdkIntegrationExtension',
      );
      expect(
        ctx.serviceParameters[a2aHttpExtensionHeader],
        'https://state.example/x,https://svc.example/x,$newA2aAdkIntegrationExtension',
      );
    });

    test('RemoteA2aAgent injects A2A-Extensions only when useLegacy is false', () async {
      final AgentCard card = AgentCard(
        name: 'remote_agent',
        description: 'Test remote agent',
        url: 'https://remote.example.com/a2a',
        version: '1.0.0',
        skills: const <AgentSkill>[],
      );

      for (final bool useLegacy in <bool>[true, false]) {
        final _CapturingA2aClient client = _CapturingA2aClient();
        final RemoteA2aAgent agent = RemoteA2aAgent(
          name: 'remote',
          agentCard: card,
          useLegacy: useLegacy,
          a2aClientFactory: _CapturingA2aClientFactory(client),
        );
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's-$useLegacy',
        );
        session.events.add(
          Event(
            invocationId: 'inv-1',
            author: 'user',
            content: Content.userText('hi'),
          ),
        );
        final InvocationContext ctx = InvocationContext(
          invocationId: 'inv-1',
          agent: agent,
          session: session,
          sessionService: sessionService,
        );
        await agent.runAsync(ctx).toList();

        if (useLegacy) {
          expect(
            client.lastContext?.serviceParameters.containsKey(
              a2aV1HttpExtensionHeader,
            ),
            isFalse,
          );
        } else {
          expect(
            client.lastContext?.serviceParameters[a2aV1HttpExtensionHeader],
            newA2aAdkIntegrationExtension,
          );
        }
      }
    });
  });

  group('PerTurnUserSimulatorQualityV1 (c1ce275d9, d8d8dd31d)', () {
    test('skips unevaluated intermediate turns from denominator', () async {
      final _SequenceJudgeLlm judge = _SequenceJudgeLlm(<String>[
        'unparseable output', // turn 1 -> NOT_EVALUATED
        '{"is_valid": "valid"}', // stop signal -> PASSED
      ]);
      final PerTurnUserSimulatorQualityV1 evaluator =
          PerTurnUserSimulatorQualityV1(_metric(judge));

      final EvaluationResult result = await evaluator.evaluateInvocations(
        actualInvocations: <Invocation>[
          _inv('i0', _textContent('Hello!')),
          _inv('i1', _textContent('What is the weather?')),
        ],
        conversationScenario: _scenario(),
      );

      expect(result.overallEvalStatus, EvalStatus.passed);
      expect(result.overallScore, 1.0);
      expect(result.perInvocationResults[1].evalStatus, EvalStatus.notEvaluated);
    });

    test('complete judge outage clears turn-0 PASSED to NOT_EVALUATED, keeps FAILED', () async {
      final _SequenceJudgeLlm passJudge = _SequenceJudgeLlm(<String>[
        'bad',
        'bad',
      ]);
      final EvaluationResult cleared =
          await PerTurnUserSimulatorQualityV1(_metric(passJudge))
              .evaluateInvocations(
                actualInvocations: <Invocation>[
                  _inv('i0', _textContent('Hello!')),
                  _inv('i1', _textContent('Follow up')),
                ],
                conversationScenario: _scenario(),
              );
      expect(cleared.overallEvalStatus, EvalStatus.notEvaluated);
      expect(cleared.overallScore, isNull);
      expect(cleared.perInvocationResults.first.evalStatus, EvalStatus.notEvaluated);

      final _SequenceJudgeLlm failJudge = _SequenceJudgeLlm(<String>[
        'bad',
        'bad',
      ]);
      final EvaluationResult keptFail =
          await PerTurnUserSimulatorQualityV1(_metric(failJudge))
              .evaluateInvocations(
                actualInvocations: <Invocation>[
                  _inv('i0', _textContent('Wrong start')),
                  _inv('i1', _textContent('Follow up')),
                ],
                conversationScenario: _scenario(),
              );
      expect(keptFail.overallEvalStatus, EvalStatus.failed);
      expect(keptFail.overallScore, 0.0);
      expect(keptFail.perInvocationResults.first.evalStatus, EvalStatus.failed);
    });

    test('marks audio-only and thought-only turns NOT_EVALUATED without calling judge', () async {
      final _SequenceJudgeLlm judge = _SequenceJudgeLlm(<String>[]);
      final EvaluationResult result =
          await PerTurnUserSimulatorQualityV1(_metric(judge))
              .evaluateInvocations(
                actualInvocations: <Invocation>[
                  _inv('i0', _textContent('Hello!')),
                  _inv('i1', _audioOnlyContent()),
                  _inv('i2', _thoughtOnlyContent()),
                ],
                conversationScenario: _scenario(),
              );

      expect(judge.callCount, 0);
      expect(result.overallEvalStatus, EvalStatus.passed);
      expect(result.overallScore, 1.0);
      expect(result.perInvocationResults[0].evalStatus, EvalStatus.passed);
      expect(result.perInvocationResults[1].evalStatus, EvalStatus.notEvaluated);
      expect(result.perInvocationResults[2].evalStatus, EvalStatus.notEvaluated);
    });

    test('explicit empty text turn-0 still scores 0.0 FAILED', () async {
      final _SequenceJudgeLlm judge = _SequenceJudgeLlm(<String>[]);
      final EvaluationResult result =
          await PerTurnUserSimulatorQualityV1(_metric(judge))
              .evaluateInvocations(
                actualInvocations: <Invocation>[
                  _inv('i0', _textContent('')),
                ],
                conversationScenario: _scenario(),
              );

      expect(result.overallEvalStatus, EvalStatus.failed);
      expect(result.overallScore, 0.0);
    });
  });
}
