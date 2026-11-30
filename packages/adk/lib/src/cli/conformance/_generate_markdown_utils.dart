/// Markdown reporting helpers for CLI conformance runs.
library;

import 'package:adk_dart/src/agents/run_config.dart' show StreamingMode;

import 'test_case.dart';

/// Builds a markdown report from conformance [results].
///
/// Accepts either `List<ConformanceTestSummary>` (full conformance test runner
/// summaries) or `List<ConformanceTestResult>` (lightweight turn-by-turn
/// results).
String generateMarkdownReport(
  List<Object> results, {
  Map<String, Object?> versionData = const <String, Object?>{},
}) {
  if (results.isNotEmpty && results.first is ConformanceTestSummary) {
    return _generateSummaryMarkdownReport(
      results.whereType<ConformanceTestSummary>().toList(growable: false),
      versionData: versionData,
    );
  }
  return _generateTurnMarkdownReport(
    results.whereType<ConformanceTestResult>().toList(growable: false),
  );
}

String _generateTurnMarkdownReport(List<ConformanceTestResult> results) {
  final StringBuffer out = StringBuffer();
  out.writeln('# ADK Conformance Report');
  out.writeln();

  for (final ConformanceTestResult result in results) {
    out.writeln('## ${result.testCase.name}');
    out.writeln('- status: ${result.passed ? 'passed' : 'failed'}');
    out.writeln();
    out.writeln('| turn | expected | actual | passed |');
    out.writeln('| --- | --- | --- | --- |');
    for (int index = 0; index < result.turnResults.length; index += 1) {
      final ConformanceTurnResult turnResult = result.turnResults[index];
      out.writeln(
        '| ${index + 1} | ${turnResult.turn.expectedReplyContains} | ${turnResult.reply} | ${turnResult.passed} |',
      );
    }
    out.writeln();
  }

  return out.toString().trimRight();
}

String _generateSummaryMarkdownReport(
  List<ConformanceTestSummary> summaries, {
  required Map<String, Object?> versionData,
}) {
  final StringBuffer out = StringBuffer();
  out.writeln('# ADK Conformance Report');
  out.writeln();
  if (versionData.isNotEmpty) {
    out.writeln('## Version');
    for (final MapEntry<String, Object?> entry in versionData.entries) {
      out.writeln('- ${entry.key}: ${entry.value}');
    }
    out.writeln();
  }
  out.writeln('## Summary');
  out.writeln('| Streaming Mode | Total | Passed | Failed | Success Rate |');
  out.writeln('| --- | --- | --- | --- | --- |');
  for (final ConformanceTestSummary summary in summaries) {
    out.writeln(
      '| ${conformanceStreamingModeName(summary.streamingMode)} | ${summary.totalTests} | ${summary.passedTests} | ${summary.failedTests} | ${summary.successRate.toStringAsFixed(1)}% |',
    );
  }
  out.writeln();
  out.writeln('## Results');
  final List<String> modeNames = summaries
      .map(
        (ConformanceTestSummary summary) =>
            conformanceStreamingModeName(summary.streamingMode),
      )
      .toList(growable: false);
  final Map<String, Map<String, ConformanceCaseResult>> byCase =
      <String, Map<String, ConformanceCaseResult>>{};
  for (final ConformanceTestSummary summary in summaries) {
    final String modeName = conformanceStreamingModeName(summary.streamingMode);
    for (final ConformanceCaseResult result in summary.results) {
      final String testName = '${result.category}/${result.name}';
      byCase.putIfAbsent(
        testName,
        () => <String, ConformanceCaseResult>{},
      )[modeName] = result;
    }
  }
  out.writeln('| Test | Description | ${modeNames.join(' | ')} |');
  out.writeln(
    '| --- | --- | ${List<String>.filled(modeNames.length, '---').join(' | ')} |',
  );
  final List<String> sortedCaseNames = byCase.keys.toList()..sort();
  for (final String testName in sortedCaseNames) {
    final Map<String, ConformanceCaseResult> resultsByMode = byCase[testName]!;
    final String description = (resultsByMode.values.first.description ?? '')
        .replaceAll('|', r'\|');
    final List<String> statuses = modeNames
        .map((String modeName) {
          final ConformanceCaseResult? result = resultsByMode[modeName];
          if (result == null) {
            return 'N/A';
          }
          return result.success ? 'PASS' : 'FAIL';
        })
        .toList(growable: false);
    out.writeln('| $testName | $description | ${statuses.join(' | ')} |');
  }

  final bool hasFailures = summaries.any(
    (ConformanceTestSummary summary) => summary.failedTests > 0,
  );
  if (hasFailures) {
    out.writeln();
    out.writeln('## Failed Test Details');
    for (final ConformanceTestSummary summary in summaries) {
      final String modeName = conformanceStreamingModeName(
        summary.streamingMode,
      );
      for (final ConformanceCaseResult result in summary.results) {
        if (result.success) {
          continue;
        }
        out.writeln();
        out.writeln('### ${result.category}/${result.name} ($modeName)');
        if (result.description != null &&
            result.description!.trim().isNotEmpty) {
          out.writeln();
          out.writeln('Description: ${result.description}');
        }
        if (result.errorMessage != null &&
            result.errorMessage!.trim().isNotEmpty) {
          out.writeln();
          out.writeln('```');
          out.writeln(result.errorMessage!.replaceAll('```', r'\`\`\`'));
          out.writeln('```');
        }
      }
    }
  }

  return out.toString().trimRight();
}

/// Returns the canonical string name for [mode].
String conformanceStreamingModeName(StreamingMode mode) {
  return switch (mode) {
    StreamingMode.none => 'none',
    StreamingMode.sse => 'sse',
    StreamingMode.bidi => 'bidi',
  };
}
