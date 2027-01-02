import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _SimpleSampler extends Sampler<UnstructuredSamplingResult> {
  @override
  List<String> getTrainExampleIds() => const <String>['ex1'];

  @override
  List<String> getValidationExampleIds() => const <String>['val1'];

  @override
  Future<UnstructuredSamplingResult> sampleAndScore(
    Agent candidate, {
    ExampleSet exampleSet = ExampleSet.validation,
    List<String>? batch,
    bool captureFullEvalData = false,
  }) async {
    final List<String> ids = batch ?? const <String>['ex1'];
    final double score = candidate.instruction == 'improved' ? 0.9 : 0.4;
    return UnstructuredSamplingResult(
      scores: <String, double>{for (final String id in ids) id: score},
    );
  }
}

void main() {
  group('Wave C3 GEPA runDir resume & TelemetryContext node spans', () {
    test('GEPARootAgentOptimizer persists and resumes checkpoint from runDir', () async {
      final Directory dir = Directory.systemTemp.createTempSync('adk_gepa_c3_');
      addTearDown(() => dir.deleteSync(recursive: true));

      final File checkpoint = File(
        '${dir.path}${Platform.pathSeparator}gepa_state.json',
      )..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'best_candidate': <String, String>{'agent_prompt': 'improved'},
          'best_score': 0.95,
          'metric_calls_used': 5,
          'iterations_completed': 1,
        }),
      );
      expect(checkpoint.existsSync(), isTrue);

      final GEPARootAgentOptimizer optimizer = GEPARootAgentOptimizer(
        GEPARootAgentOptimizerConfig(
          maxMetricCalls: 5,
          runDir: dir.path,
        ),
      );
      final GEPARootAgentOptimizerResult res = await optimizer.optimize(
        LlmAgent(name: 'opt_agent', instruction: 'initial'),
        _SimpleSampler(),
      );
      expect(res.optimizedAgents.first.optimizedAgent.instruction, 'improved');
      expect(res.optimizedAgents.first.overallScore, closeTo(0.95, 1e-6));
    });

    test('startNodeSpanForType maps node types and merges TelemetryContext attributes', () async {
      tracer.clear();
      final TelemetryContext ctx = TelemetryContext(
        attributes: <String, Object?>{'tenant': 'acme'},
      );
      TraceSpanRecord? captured;
      await startNodeSpanForType<void>(
        'agent',
        'planner',
        (TraceSpanRecord span) async {
          captured = span;
        },
        telemetryContext: ctx,
        invocationId: 'inv-c3',
      );
      expect(captured?.attributes['gen_ai.operation.name'], 'invoke_agent');
      expect(captured?.attributes['tenant'], 'acme');
      expect(captured?.attributes[gcpVertexAgentInvocationId], 'inv-c3');
    });
  });
}
