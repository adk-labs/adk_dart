import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _SimpleAgent extends BaseAgent {
  _SimpleAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText('hello:$name'),
    );
  }
}

class _UserPlugin extends BasePlugin {
  _UserPlugin(this.calls) : super(name: 'user_plugin');
  final List<String> calls;

  @override
  Future<Content?> beforeAgentCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
  }) async {
    calls.add('user:${agent.name}');
    return null;
  }
}

void main() {
  group('Unit 5 upstream parity (2026.12.15)', () {
    test(
      'EvaluationGenerator wraps bare agent in App.unvalidated and copies App without mutating caller',
      () async {
        final _SimpleAgent root = _SimpleAgent(name: 'root_agent');
        final _SimpleAgent sub = _SimpleAgent(name: 'sub_agent');
        final List<String> userCalls = <String>[];
        final _UserPlugin userPlugin = _UserPlugin(userCalls);
        final App app = App(
          name: 'valid_app',
          rootAgent: root,
          plugins: <BasePlugin>[userPlugin],
        );

        final EvalCase evalCase = EvalCase(
          evalId: 'case_app',
          conversation: <Invocation>[
            Invocation(
              invocationId: 'i1',
              userContent: <String, Object?>{
                'role': 'user',
                'parts': <Object?>[
                  <String, Object?>{'text': 'hi'},
                ],
              },
            ),
          ],
        );
        final List<Invocation> appInferences =
            await EvaluationGenerator.generateInferencesFromRootAgent(
              rootAgent: sub,
              app: app,
              evalCase: evalCase,
            );
        expect(appInferences, hasLength(1));
        expect(userCalls, <String>['user:sub_agent']);
        expect(app.rootAgent, same(root));
        expect(app.plugins, hasLength(1));

        // Without App + non-identifier appName (e.g. hyphenated): succeeds.
        final List<Invocation> nonIdentInferences =
            await EvaluationGenerator.generateInferencesFromRootAgent(
              rootAgent: root,
              appName: 'my-eval-app',
              evalCase: evalCase,
            );
        expect(nonIdentInferences, hasLength(1));

        // Without App + empty appName: throws ArgumentError.
        await expectLater(
          EvaluationGenerator.generateInferencesFromRootAgent(
            rootAgent: root,
            appName: '',
            evalCase: evalCase,
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'EvaluationGenerator counts streamed model generations once across chunks and omits inferenceCallCount from JSON',
      () {
        final List<Event> sessionEvents = <Event>[
          Event(
            id: 'u1',
            invocationId: 'inv_stream',
            author: 'user',
            content: Content.userText('question'),
          ),
          Event(
            id: 'm1_p1',
            invocationId: 'inv_stream',
            author: 'agent',
            modelVersion: 'gemini-2.5-flash',
            partial: true,
            content: Content.modelText('Hel'),
          ),
          Event(
            id: 'm1_p2',
            invocationId: 'inv_stream',
            author: 'agent',
            modelVersion: 'gemini-2.5-flash',
            partial: true,
            content: Content.modelText('lo '),
          ),
          Event(
            id: 'm1_final',
            invocationId: 'inv_stream',
            author: 'agent',
            modelVersion: 'gemini-2.5-flash',
            usageMetadata: <String, Object?>{'totalTokenCount': 12},
            content: Content.modelText('Hello world'),
          ),
        ];

        final List<Invocation> invocations =
            EvaluationGenerator.convertEventsToEvalInvocations(sessionEvents);
        expect(invocations, hasLength(1));
        expect(invocations.single.inferenceCallCount, 1);

        final InferenceCallCountV1Evaluator evaluator =
            InferenceCallCountV1Evaluator();
        final EvaluationResult result = evaluator.evaluateInvocations(
          actualInvocations: invocations,
        );
        expect(result.overallScore, 1.0);

        final Map<String, Object?> json = invocations.single.toJson();
        expect(json.containsKey('inference_call_count'), isFalse);
        expect(json.containsKey('inferenceCallCount'), isFalse);
        final Invocation roundTripped = Invocation.fromJson(json);
        expect(roundTripped.inferenceCallCount, isNull);
        final EvaluationResult rescoreResult = evaluator.evaluateInvocations(
          actualInvocations: <Invocation>[roundTripped],
        );
        expect(rescoreResult.overallScore, 3.0);

        // Unary invocation leaves inferenceCallCount null.
        final List<Invocation> unary =
            EvaluationGenerator.convertEventsToEvalInvocations(<Event>[
              Event(
                id: 'u2',
                invocationId: 'inv_unary',
                author: 'user',
                content: Content.userText('hi'),
              ),
              Event(
                id: 'm2',
                invocationId: 'inv_unary',
                author: 'agent',
                modelVersion: 'gemini-2.5-flash',
                content: Content.modelText('yo'),
              ),
            ]);
        expect(unary.single.inferenceCallCount, isNull);
      },
    );

    test(
      'BigQueryAgentAnalyticsPlugin unwinds orphaned child spans when popping agent spans and preserves outer spans on spanless error',
      () async {
        final InMemoryBigQueryEventSink sink = InMemoryBigQueryEventSink();
        final BigQueryAgentAnalyticsPlugin plugin =
            BigQueryAgentAnalyticsPlugin(
              projectId: 'proj',
              datasetId: 'ds',
              sink: sink,
            );
        final _SimpleAgent outer = _SimpleAgent(name: 'outer');
        final _SimpleAgent inner = _SimpleAgent(name: 'inner');
        final _SimpleAgent spanless = _SimpleAgent(name: 'spanless');

        final InvocationContext ic = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv_bq',
          agent: outer,
          session: Session(id: 's1', appName: 'app', userId: 'user'),
        );
        final CallbackContext cb = CallbackContext(ic);

        await plugin.beforeRunCallback(invocationContext: ic);
        await plugin.beforeAgentCallback(agent: outer, callbackContext: cb);
        await plugin.beforeAgentCallback(agent: inner, callbackContext: cb);
        await plugin.afterAgentCallback(agent: outer, callbackContext: cb);

        final Map<String, Object?> outerCompleted = sink.rows.lastWhere(
          (Map<String, Object?> r) => r['event_type'] == 'AGENT_COMPLETED',
        );
        expect(
          outerCompleted['span_id'],
          isNot(equals(outerCompleted['parent_span_id'])),
        );

        await plugin.onAgentErrorCallback(
          agent: spanless,
          callbackContext: cb,
          error: StateError('boom'),
        );
        final Map<String, Object?> errRow = sink.rows.lastWhere(
          (Map<String, Object?> r) => r['event_type'] == 'AGENT_ERROR',
        );
        expect(errRow['parent_span_id'], isNull);

        await plugin.afterRunCallback(invocationContext: ic);
        final Map<String, Object?> invCompleted = sink.rows.lastWhere(
          (Map<String, Object?> r) => r['event_type'] == 'INVOCATION_COMPLETED',
        );
        expect(invCompleted['span_id'], isNotNull);
        await plugin.close();
      },
    );
  });
}
