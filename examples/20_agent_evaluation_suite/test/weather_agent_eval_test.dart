import 'package:adk_dart/adk_dart.dart';
import 'package:agent_evaluation_suite_example/weather_assistant.dart';
import 'package:test/test.dart';

class _BrokenWeatherLlm extends BaseLlm {
  _BrokenWeatherLlm() : super(model: 'broken-weather-llm');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(
      content: Content.modelText(
        'Sorry, I cannot check the weather right now.',
      ),
    );
  }
}

void main() {
  setUp(registerWeatherEvalCustomMetrics);

  test(
    'passes all weather agent eval cases (trajectory, response, custom, efficiency)',
    () async {
      final List<AgentEvalCaseSummary> summaries =
          await AgentEvaluator.evaluate(
            rootAgent: buildWeatherAssistantAgent(),
            evalDatasetFilePathOrDir: 'evals',
            numRuns: 2,
            printDetailedResults: false,
            failOnFailure: true,
          );

      expect(summaries, hasLength(3));
      for (final AgentEvalCaseSummary summary in summaries) {
        expect(
          summary.passed,
          isTrue,
          reason: 'Expected ${summary.evalCaseId} to pass.',
        );

        final Map<String, AgentMetricAggregate> byName =
            <String, AgentMetricAggregate>{
              for (final AgentMetricAggregate m in summary.metrics)
                m.metricName: m,
            };

        expect(
          byName[PrebuiltMetricNames.toolTrajectoryAvgScore]?.averageScore,
          1.0,
        );
        expect(
          byName[PrebuiltMetricNames.responseMatchScore]?.averageScore,
          greaterThanOrEqualTo(0.85),
        );
        expect(byName['no_apology_response']?.averageScore, 1.0);

        // Efficiency metrics are appended automatically as informational metrics.
        expect(
          byName[PrebuiltMetricNames.toolCallCountV1]?.evalStatus,
          EvalStatus.informational,
        );
        expect(
          byName[PrebuiltMetricNames.inferenceCallCountV1]?.evalStatus,
          EvalStatus.informational,
        );
        expect(
          byName[PrebuiltMetricNames.tokenUsageV1]?.evalStatus,
          EvalStatus.informational,
        );
        expect(
          byName[PrebuiltMetricNames.invocationDurationV1]?.evalStatus,
          EvalStatus.informational,
        );
      }
    },
  );

  test('detects regression when agent fails tool call and apologizes', () async {
    final Agent brokenAgent = buildWeatherAssistantAgent(
      model: _BrokenWeatherLlm(),
    );

    final List<AgentEvalCaseSummary> summaries = await AgentEvaluator.evaluate(
      rootAgent: brokenAgent,
      evalDatasetFilePathOrDir: 'evals',
      numRuns: 1,
      printDetailedResults: false,
      failOnFailure: false,
    );

    final AgentEvalCaseSummary seoulCase = summaries.firstWhere(
      (AgentEvalCaseSummary s) => s.evalCaseId == 'seoul_weather_case',
    );
    expect(seoulCase.passed, isFalse);

    final Map<String, AgentMetricAggregate> byName =
        <String, AgentMetricAggregate>{
          for (final AgentMetricAggregate m in seoulCase.metrics)
            m.metricName: m,
        };
    expect(
      byName[PrebuiltMetricNames.toolTrajectoryAvgScore]?.averageScore,
      0.0,
    );
    expect(byName['no_apology_response']?.averageScore, 0.0);

    await expectLater(
      () => AgentEvaluator.evaluate(
        rootAgent: brokenAgent,
        evalDatasetFilePathOrDir: 'evals',
        numRuns: 1,
        printDetailedResults: false,
        failOnFailure: true,
      ),
      throwsA(isA<StateError>()),
    );
  });
}
