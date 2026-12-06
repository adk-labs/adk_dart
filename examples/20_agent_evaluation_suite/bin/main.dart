/// Runs the end-to-end ADK Dart agent evaluation suite.
library;

import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:agent_evaluation_suite_example/weather_assistant.dart';

/// Runs the agent evaluation suite example.
Future<void> main(List<String> args) async {
  final bool useLiveModel = args.contains('--live');

  Object model;
  if (useLiveModel) {
    final String? apiKey =
        Platform.environment['GEMINI_API_KEY'] ??
        Platform.environment['GOOGLE_API_KEY'];
    if (apiKey == null || apiKey.trim().isEmpty) {
      stderr.writeln(
        'Missing GEMINI_API_KEY (or GOOGLE_API_KEY) for --live mode.',
      );
      exitCode = 1;
      return;
    }
    model = Platform.environment['GEMINI_MODEL'] ?? 'gemini-4-hydrogen';
    print('Running evaluation in --live mode with model: $model');
  } else {
    model = DeterministicWeatherLlm();
    print('Running evaluation in offline deterministic mode.');
  }

  // Register custom metric callbacks referenced in `evals/test_config.json`.
  registerWeatherEvalCustomMetrics();

  final Agent agent = buildWeatherAssistantAgent(model: model);
  final String evalsDir = _resolveEvalsDir();

  final List<AgentEvalCaseSummary> summaries = await AgentEvaluator.evaluate(
    rootAgent: agent,
    evalDatasetFilePathOrDir: evalsDir,
    numRuns: 2,
    printDetailedResults: true,
    failOnFailure: true,
  );

  print('\n=== Evaluation Summary (${summaries.length} cases) ===');
  for (final AgentEvalCaseSummary summary in summaries) {
    print('Case: ${summary.evalCaseId} | passed=${summary.passed}');
    for (final AgentMetricAggregate metric in summary.metrics) {
      final String statusLabel = metric.evalStatus == EvalStatus.informational
          ? 'INFO'
          : (metric.passed ? 'PASS' : 'FAIL');
      final String thresholdLabel = metric.evalStatus == EvalStatus.informational
          ? 'n/a'
          : metric.threshold.toStringAsFixed(2);
      print(
        '  - ${metric.metricName}: '
        'score=${metric.averageScore.toStringAsFixed(3)} '
        '(threshold=$thresholdLabel) [$statusLabel]',
      );
    }
  }
}

String _resolveEvalsDir() {
  final Directory cwdEvals = Directory('evals');
  if (cwdEvals.existsSync()) {
    return cwdEvals.path;
  }
  final File scriptFile = File.fromUri(Platform.script);
  return '${scriptFile.parent.parent.path}${Platform.pathSeparator}evals';
}
