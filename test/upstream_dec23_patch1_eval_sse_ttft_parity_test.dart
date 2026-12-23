import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/evaluation/_sse_streaming_utils.dart';
import 'package:test/test.dart';

class _StreamingTtftLlm extends BaseLlm {
  _StreamingTtftLlm({required this.onGenerate})
      : super(model: 'streaming-ttft-model');

  final void Function(bool stream) onGenerate;
  final Duration thoughtDelay = const Duration(milliseconds: 5);
  final Duration textDelay = const Duration(milliseconds: 15);

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {
    onGenerate(stream);
    if (!stream) {
      yield LlmResponse(
        modelVersion: model,
        content: Content(
          role: 'model',
          parts: <Part>[Part.text('Unary response')],
        ),
        turnComplete: true,
        finishReason: 'STOP',
      );
      return;
    }

    await Future<void>.delayed(thoughtDelay);
    yield LlmResponse(
      modelVersion: model,
      partial: true,
      content: Content(
        role: 'model',
        parts: <Part>[Part.text('thinking...', thought: true)],
      ),
    );
    await Future<void>.delayed(textDelay);
    yield LlmResponse(
      modelVersion: model,
      partial: true,
      content: Content(
        role: 'model',
        parts: <Part>[Part.text('Hello ')],
      ),
    );
    yield LlmResponse(
      modelVersion: model,
      partial: true,
      content: Content(
        role: 'model',
        parts: <Part>[Part.text('world!')],
      ),
    );
    yield LlmResponse(
      modelVersion: model,
      partial: false,
      turnComplete: true,
      finishReason: 'STOP',
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.text('thinking...', thought: true),
          Part.text('Hello world!'),
        ],
      ),
    );
  }
}

void main() {
  group('SSE streaming validation and config (adk-python b970fc970)', () {
    late bool initialProgressiveSse;

    setUp(() {
      initialProgressiveSse = isFeatureEnabled(
        FeatureName.progressiveSseStreaming,
      );
    });

    tearDown(() {
      overrideFeatureEnabled(
        FeatureName.progressiveSseStreaming,
        initialProgressiveSse,
      );
    });

    test('metric name and enum constants match upstream wire value', () {
      expect(
        PrebuiltMetricNames.timeToFirstResponseTokenV1,
        'time_to_first_response_token_v1',
      );
      expect(
        PrebuiltMetrics.timeToFirstResponseTokenV1.value,
        'time_to_first_response_token_v1',
      );
      expect(
        lowerIsBetterEfficiencyMetrics,
        contains(PrebuiltMetricNames.timeToFirstResponseTokenV1),
      );
      expect(
        defaultEfficiencyMetrics,
        isNot(contains(PrebuiltMetricNames.timeToFirstResponseTokenV1)),
      );
    });

    test('validateEnableSseStreaming enforces PROGRESSIVE_SSE_STREAMING', () {
      overrideFeatureEnabled(FeatureName.progressiveSseStreaming, false);
      expect(() => validateEnableSseStreaming(false), returnsNormally);
      expect(
        () => validateEnableSseStreaming(true),
        throwsA(isA<ArgumentError>()),
      );

      overrideFeatureEnabled(FeatureName.progressiveSseStreaming, true);
      expect(() => validateEnableSseStreaming(true), returnsNormally);
    });

    test('EvalConfig validates strict bool and live exclusion', () {
      expect(
        () => EvalConfig.fromJson(<String, Object?>{
          'enable_sse_streaming': 'true',
        }),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => EvalConfig.fromJson(<String, Object?>{
          'enable_sse_streaming': 1,
        }),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => EvalConfig(
          liveModelConfig: const LiveModelConfig(),
          enableSseStreaming: true,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => EvalConfig.fromJson(<String, Object?>{
          'live_model_config': <String, Object?>{},
          'enable_sse_streaming': true,
        }),
        throwsA(isA<ArgumentError>()),
      );

      final EvalConfig defaultConfig = EvalConfig();
      expect(defaultConfig.enableSseStreaming, isFalse);
      expect(defaultConfig.toJson().containsKey('enable_sse_streaming'), isFalse);

      final EvalConfig sseConfig = EvalConfig(enableSseStreaming: true);
      expect(sseConfig.toJson()['enable_sse_streaming'], isTrue);
      expect(EvalConfig.fromJson(sseConfig.toJson()).enableSseStreaming, isTrue);
    });

    test('getEvalMetricsFromConfig appends TTFT metric only when SSE enabled', () {
      final List<EvalMetricSpec> defaultMetrics = getEvalMetricsFromConfig(
        EvalConfig(criteria: <String, Object?>{'response_match_score': 0.8}),
      );
      expect(
        defaultMetrics.map((EvalMetricSpec m) => m.metricName),
        isNot(contains(PrebuiltMetricNames.timeToFirstResponseTokenV1)),
      );

      final List<EvalMetricSpec> sseMetrics = getEvalMetricsFromConfig(
        EvalConfig(
          criteria: <String, Object?>{'response_match_score': 0.8},
          enableSseStreaming: true,
        ),
      );
      final List<String> names = sseMetrics
          .map((EvalMetricSpec m) => m.metricName)
          .toList();
      expect(
        names.where(
          (String n) => n == PrebuiltMetricNames.timeToFirstResponseTokenV1,
        ),
        hasLength(1),
      );
    });

    test('InferenceConfig validates strict bool and useLive exclusion', () {
      expect(
        () => InferenceConfig.fromJson(<String, Object?>{
          'enable_sse_streaming': 'yes',
        }),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => InferenceConfig.fromJson(<String, Object?>{
          'use_live': true,
          'enable_sse_streaming': true,
        }),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => InferenceConfig(useLive: true).copyWith(enableSseStreaming: true),
        throwsA(isA<ArgumentError>()),
      );

      final InferenceConfig cfg = InferenceConfig(enableSseStreaming: true);
      expect(InferenceConfig.fromJson(cfg.toJson()).enableSseStreaming, isTrue);
    });

    test('Invocation validates and omits null timeToFirstResponseToken in JSON', () {
      final Invocation withoutTtft = Invocation(
        userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
      );
      expect(
        withoutTtft.toJson().containsKey('time_to_first_response_token'),
        isFalse,
      );

      final Invocation withTtft = Invocation(
        userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
        timeToFirstResponseToken: 0.234,
      );
      expect(withTtft.toJson()['time_to_first_response_token'], 0.234);
      expect(
        Invocation.fromJson(withTtft.toJson()).timeToFirstResponseToken,
        0.234,
      );

      expect(
        () => Invocation(
          userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
          timeToFirstResponseToken: -0.01,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => Invocation(
          userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
          timeToFirstResponseToken: double.nan,
        ),
        throwsA(isA<ArgumentError>()),
      );
      expect(
        () => Invocation(
          userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
          timeToFirstResponseToken: double.infinity,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('TimeToFirstResponseTokenV1Evaluator scores, rounds, and rejects threshold', () async {
      expect(
        () => TimeToFirstResponseTokenV1Evaluator(
          evalMetric: EvalMetricSpec(
            metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
            threshold: 1.0,
          ),
        ),
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => e.message,
            'message',
            contains('enable_sse_streaming=true'),
          ),
        ),
      );

      final Evaluator registered = defaultMetricEvaluatorRegistry.getEvaluator(
        EvalMetricSpec(
          metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
        ),
      );
      expect(registered, isA<TimeToFirstResponseTokenV1Evaluator>());
      final MetricInfo info = defaultMetricEvaluatorRegistry
          .getRegisteredMetrics()
          .firstWhere(
            (MetricInfo m) =>
                m.metricName == PrebuiltMetricNames.timeToFirstResponseTokenV1,
          );
      expect(info.requiresThreshold, isFalse);

      final EvaluationResult result = await registered.evaluateInvocations(
        actualInvocations: <Invocation>[
          Invocation(
            userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
            timeToFirstResponseToken: 0.1,
          ),
          Invocation(
            userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
          ),
          Invocation(
            userContent: <String, Object?>{'role': 'user', 'parts': <Object?>[]},
            timeToFirstResponseToken: 0.2339,
          ),
        ],
      );
      expect(result.overallEvalStatus, EvalStatus.informational);
      expect(result.overallScore, 0.167);
      expect(result.perInvocationResults[1].score, isNull);
    });

    test('multi-run aggregator treats TTFT as lower is better', () {
      final List<MultiRunCaseResult> agg = aggregateEvalCaseResults(
        <EvalCaseResult>[
          EvalCaseResult(
            evalSetId: 's1',
            evalId: 'c1',
            finalEvalStatus: EvalStatus.passed,
            overallEvalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
                score: 0.2,
                evalStatus: EvalStatus.informational,
              ),
            ],
          ),
          EvalCaseResult(
            evalSetId: 's1',
            evalId: 'c1',
            finalEvalStatus: EvalStatus.passed,
            overallEvalMetricResults: <EvalMetricResultSpec>[
              EvalMetricResultSpec(
                metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
                score: 0.5,
                evalStatus: EvalStatus.informational,
              ),
            ],
          ),
        ],
        multiRunConfig: MultiRunConfig(
          numRuns: 2,
          crossRunScoring: 'min_over_runs',
        ),
      );

      final MethodResult? method = agg.single.metricMethods[
          PrebuiltMetricNames.timeToFirstResponseTokenV1];
      expect(method, isNotNull);
      expect(method!.note, 'lower is better');
      expect(method.value, 0.5);
    });

    test('end-to-end SSE eval streams, drops partials, and preserves TTFT', () async {
      final List<bool> streamFlags = <bool>[];
      final LlmAgent agent = LlmAgent(
        name: 'ttft_agent',
        model: _StreamingTtftLlm(onGenerate: streamFlags.add),
        instruction: 'Answer briefly.',
      );
      final LocalEvalService evalService = LocalEvalService(
        rootAgent: agent,
        appName: 'ttft_app',
      );
      final EvalCase evalCase = EvalCase(
        evalId: 'case-1',
        input: 'Hi',
        expectedOutput: 'Hello world!',
      );

      final List<InferenceResult> inferences = await evalService
          .performInference(
            InferenceRequest(
              appName: 'ttft_app',
              evalCases: <EvalCase>[evalCase],
              inferenceConfig: InferenceConfig(enableSseStreaming: true),
            ),
          )
          .toList();

      expect(streamFlags, contains(true));
      expect(inferences, hasLength(1));
      final Invocation inv = inferences.single.inferences!.single;
      expect(inv.timeToFirstResponseToken, isNotNull);
      expect(inv.timeToFirstResponseToken!, greaterThanOrEqualTo(0.01));
      expect(
        inv.finalResponse?['parts'],
        isA<List<Object?>>().having(
          (List<Object?> parts) => parts
              .whereType<Map<Object?, Object?>>()
              .map((Map<Object?, Object?> p) => p['text'])
              .whereType<String>()
              .join(),
          'final text',
          contains('Hello world!'),
        ),
      );

      final List<EvalCaseResult> evaluated = await evalService
          .evaluate(
            EvaluateRequest(
              inferenceResults: inferences,
              evalCasesById: <String, EvalCase>{evalCase.evalId: evalCase},
              evaluateConfig: EvaluateConfig(
                evalMetricSpecs: <EvalMetricSpec>[
                  EvalMetricSpec(
                    metricName: PrebuiltMetricNames.timeToFirstResponseTokenV1,
                  ),
                ],
              ),
            ),
          )
          .toList();

      expect(evaluated, hasLength(1));
      final EvalMetricResultSpec ttftResult = evaluated
          .single
          .overallEvalMetricResults
          .firstWhere(
            (EvalMetricResultSpec r) =>
                r.metricName == PrebuiltMetricNames.timeToFirstResponseTokenV1,
          );
      expect(ttftResult.evalStatus, EvalStatus.informational);
      expect(ttftResult.score, inv.timeToFirstResponseToken);
    });

    test('LocalEvalService rejects disabled progressive SSE feature before running', () async {
      overrideFeatureEnabled(FeatureName.progressiveSseStreaming, false);
      final LocalEvalService evalService = LocalEvalService(
        rootAgent: LlmAgent(
          name: 'ttft_agent',
          model: _StreamingTtftLlm(onGenerate: (_) {}),
        ),
      );
      await expectLater(
        () => evalService
            .performInference(
              InferenceRequest(
                appName: 'app',
                evalCases: <EvalCase>[
                  EvalCase(evalId: 'c1', input: 'hi'),
                ],
                inferenceConfig: InferenceConfig(enableSseStreaming: true),
              ),
            )
            .toList(),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('GridSearchAgentOptimizer rejects TTFT as a quality metric', () {
      expect(
        () => GridSearchAgentOptimizerConfig(
          paramGrid: <String, List<Object?>>{
            'model': <Object?>['gemini-2.5-flash'],
          },
          qualityMetric: PrebuiltMetricNames.timeToFirstResponseTokenV1,
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
