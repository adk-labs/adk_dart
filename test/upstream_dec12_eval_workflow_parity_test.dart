import 'dart:math' as math;

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _BeforeToolConfirmPlugin extends BasePlugin {
  _BeforeToolConfirmPlugin({this.overrideResult})
    : super(name: 'before_tool_confirm');

  final Map<String, dynamic>? overrideResult;

  @override
  Future<Map<String, dynamic>?> beforeToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
  }) async {
    toolContext.requestConfirmation(hint: 'Plugin requested confirmation');
    return overrideResult;
  }
}

class _BeforeToolAuthPlugin extends BasePlugin {
  _BeforeToolAuthPlugin() : super(name: 'before_tool_auth');

  @override
  Future<Map<String, dynamic>?> beforeToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
  }) async {
    toolContext.requestCredential(
      AuthConfig(
        authScheme: 'apiKey',
        credentialKey: 'plugin_cred',
      ),
    );
    return null;
  }
}

void main() {
  group('Dec 12 Unit 3: Evaluation multi-run, local eval, and rubric parsing', () {
    test(
      'multi-run aggregator treats default efficiency metrics as lower-is-better with min_over_runs',
      () {
        final List<EvalCaseResult> runs = <EvalCaseResult>[
          EvalCaseResult(
            evalSetId: 'set1',
            evalCaseId: 'case1',
            finalEvalStatus: EvalStatus.passed,
            overallEvalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.toolCallCountV1,
                score: 1.0,
                evalStatus: EvalStatus.informational,
              ),
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.responseMatchScore,
                threshold: 0.7,
                score: 0.8,
                evalStatus: EvalStatus.passed,
              ),
            ],
            evalMetricResultPerInvocation: const <EvalMetricResultPerInvocation>[],
          ),
          EvalCaseResult(
            evalSetId: 'set1',
            evalCaseId: 'case1',
            finalEvalStatus: EvalStatus.passed,
            overallEvalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.toolCallCountV1,
                score: 4.0,
                evalStatus: EvalStatus.informational,
              ),
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.responseMatchScore,
                threshold: 0.7,
                score: 0.9,
                evalStatus: EvalStatus.passed,
              ),
            ],
            evalMetricResultPerInvocation: const <EvalMetricResultPerInvocation>[],
          ),
        ];

        final MultiRunCaseResult aggregated =
            aggregateEvalCaseResults(
              runs,
              multiRunConfig: MultiRunConfig(
                numRuns: 2,
                crossRunScoring: 'min_over_runs',
              ),
            ).single;
        final EvalMetricResultSpec toolCount = aggregated
            .overallEvalMetricResults
            .firstWhere(
              (EvalMetricResultSpec m) =>
                  m.metricName == PrebuiltMetricNames.toolCallCountV1,
            );
        expect(toolCount.evalStatus, EvalStatus.informational);
        expect(toolCount.score, 4.0);
        expect(
          aggregated.metricMethods[PrebuiltMetricNames.toolCallCountV1]?.note,
          'lower is better',
        );

        final EvalMetricResultSpec responseMatch = aggregated
            .overallEvalMetricResults
            .firstWhere(
              (EvalMetricResultSpec m) =>
                  m.metricName == PrebuiltMetricNames.responseMatchScore,
            );
        expect(responseMatch.score, 0.8);
        expect(responseMatch.evalStatus, EvalStatus.passed);
      },
    );

    test(
      'LocalEvalService.evaluate does not mutate caller InferenceResult rubrics',
      () async {
        final LocalEvalService service = LocalEvalService(
          rootAgent: LlmAgent(name: 'root'),
        );
        final EvalCase evalCase = EvalCase(
          evalId: 'case_1',
          conversation: <Invocation>[
            Invocation(
              userContent: <String, Object?>{
                'role': 'user',
                'parts': <Object?>[
                  <String, Object?>{'text': 'hello'},
                ],
              },
              rubrics: <EvalJsonMap>[
                <String, Object?>{
                  'rubric_id': 'turn_r1',
                  'rubric_content': <String, Object?>{
                    'text_property': 'friendly',
                  },
                },
              ],
            ),
          ],
          rubrics: <EvalJsonMap>[
            <String, Object?>{
              'rubric_id': 'case_r1',
              'rubric_content': <String, Object?>{
                'text_property': 'concise',
              },
            },
          ],
        );
        final Invocation callerInvocation = Invocation(
          userContent: <String, Object?>{
            'role': 'user',
            'parts': <Object?>[
              <String, Object?>{'text': 'hello'},
            ],
          },
          finalResponse: <String, Object?>{
            'role': 'model',
            'parts': <Object?>[
              <String, Object?>{'text': 'hi there'},
            ],
          },
        );
        final InferenceResult inference = InferenceResult(
          appName: 'app',
          evalCaseId: 'case_1',
          userInput: 'hello',
          responseText: 'hi there',
          inferences: <Invocation>[callerInvocation],
        );

        final EvaluateConfig evalConfig = EvaluateConfig(
          evalMetricSpecs: <EvalMetricSpec>[
            EvalMetricSpec(
              metricName: PrebuiltMetricNames.toolCallCountV1,
            ),
          ],
        );

        final EvalCaseResult first = (await service
                .evaluate(
                  EvaluateRequest(
                    inferenceResults: <InferenceResult>[inference],
                    evalCasesById: <String, EvalCase>{evalCase.evalId: evalCase},
                    evaluateConfig: evalConfig,
                  ),
                )
                .toList())
            .single;
        expect(callerInvocation.rubrics, isEmpty);
        expect(
          first.evalMetricResultPerInvocation.single.actualInvocation.rubrics,
          hasLength(2),
        );

        // Re-evaluating the exact same inference must succeed idempotently.
        await service
            .evaluate(
              EvaluateRequest(
                inferenceResults: <InferenceResult>[inference],
                evalCasesById: <String, EvalCase>{evalCase.evalId: evalCase},
                evaluateConfig: evalConfig,
              ),
            )
            .toList();
      },
    );

    test(
      'DefaultAutoRaterResponseParser parses verdict strictly by first token',
      () {
        final DefaultAutoRaterResponseParser parser =
            DefaultAutoRaterResponseParser();

        final List<RubricResponse> parsed = parser.parse('''
ID: r1
Property: concise
Rationale: Started with no even though yes appears later.
Verdict: **no** - yes could apply later

ID: r2
Property: accurate
Rationale: Placeholder echoed.
Verdict: [yes|no]

ID: r3
Property: helpful
Rationale: Clear yes.
Verdict: _yes_!
''');
        expect(parsed, hasLength(3));
        expect(parsed[0].score, 0.0);
        expect(parsed[1].score, isNull);
        expect(parsed[2].score, 1.0);
      },
    );
  });

  group('Dec 12 Unit 3: Workflow RetryConfig, ToolNode, and schema narrowing', () {
    test('RetryConfig.shouldRetry and getRetryDelay honor policy bounds', () {
      const WorkflowRetryConfig config = WorkflowRetryConfig(
        maxAttempts: 3,
        initialDelay: Duration(milliseconds: 100),
        maxDelay: Duration(milliseconds: 250),
        backoffMultiplier: 2,
        jitter: 0.0,
        exceptions: <Object>[StateError],
      );

      expect(config.shouldRetry(StateError('boom'), 1), isTrue);
      expect(config.shouldRetry(StateError('boom'), 3), isFalse);
      expect(config.shouldRetry(ArgumentError('bad'), 1), isFalse);
      expect(
        config.shouldRetry(WorkflowConfigurationError('cfg'), 1),
        isFalse,
      );
      expect(
        config.shouldRetry(WorkflowInvariantError('inv'), 1),
        isFalse,
      );

      expect(config.getRetryDelay(1), const Duration(milliseconds: 100));
      expect(config.getRetryDelay(2), const Duration(milliseconds: 200));
      expect(config.getRetryDelay(3), const Duration(milliseconds: 250));

      const WorkflowRetryConfig jitterConfig = WorkflowRetryConfig(
        initialDelay: Duration(milliseconds: 100),
        maxDelay: Duration(milliseconds: 150),
        jitter: 0.5,
      );
      final Duration d = jitterConfig.getRetryDelay(
        5,
        random: math.Random(42),
      );
      expect(d.inMicroseconds, greaterThanOrEqualTo(0));
      expect(d.inMilliseconds, lessThanOrEqualTo(150));
    });

    test(
      'ToolNode pauses when beforeToolCallback requests confirmation or auth',
      () async {
        final FunctionTool tool = FunctionTool(
          name: 'echo_tool',
          description: 'Echoes input',
          func: ({String msg = ''}) => <String, Object?>{'echo': msg},
        );
        final ToolNode node = ToolNode(name: 'tool_node', tool: tool);

        final InMemorySessionService sessionService = InMemorySessionService();
        final Session session = await sessionService.createSession(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
        );

        final InvocationContext confirmCtx = InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv1',
          agent: LlmAgent(name: 'root'),
          session: session,
          pluginManager: PluginManager(
            plugins: <BasePlugin>[
              _BeforeToolConfirmPlugin(
                overrideResult: <String, dynamic>{'short_circuited': true},
              ),
            ],
          ),
        );
        final Object? confirmOut = await node.run(
          WorkflowContext(invocationContext: confirmCtx),
          <String, Object?>{'msg': 'hi'},
        );
        expect(confirmOut, isA<RequestInput>());
        expect(
          (confirmOut as RequestInput).message,
          'Plugin requested confirmation',
        );

        final InvocationContext authCtx = InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv2',
          agent: LlmAgent(name: 'root'),
          session: session,
          pluginManager: PluginManager(
            plugins: <BasePlugin>[_BeforeToolAuthPlugin()],
          ),
        );
        final Object? authOut = await node.run(
          WorkflowContext(invocationContext: authCtx),
          <String, Object?>{'msg': 'hi'},
        );
        expect(authOut, isA<Event>());
        expect(
          (authOut as Event).getFunctionCalls().single.name,
          requestEucFunctionCallName,
        );
      },
    );

    test(
      'validateWorkflowResumeResponse handles nullable string and list types safely',
      () {
        final Object? nullableString = validateWorkflowResumeResponse(
          '94103',
          <String, Object?>{
            'type': <String>['string', 'null'],
          },
        );
        expect(nullableString, '94103');

        final Object? anyOfString = validateWorkflowResumeResponse(
          'true',
          <String, Object?>{
            'anyOf': <Object?>[
              <String, Object?>{'type': 'string'},
              <String, Object?>{'type': 'null'},
            ],
          },
        );
        expect(anyOfString, 'true');
      },
    );
  });
}
