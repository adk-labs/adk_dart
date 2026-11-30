/// Conformance replay helpers and test runner for validating ADK server responses.
library;

import 'dart:io';

import 'package:adk_dart/src/agents/run_config.dart' show StreamingMode;

import '_generate_markdown_utils.dart';
import '_replay_validators.dart';
import 'adk_web_server_client.dart';
import 'cli_record.dart';
import 'test_case.dart';

const List<StreamingMode> _supportedConformanceStreamingModes = <StreamingMode>[
  StreamingMode.none,
  StreamingMode.sse,
];

/// Runs one conformance [testCase] against an existing [sessionId].
Future<ConformanceTestResult> runConformanceTestCase({
  required AdkWebServerClient client,
  required ConformanceTestCase testCase,
  required String userId,
  required String sessionId,
}) async {
  final List<String> replies = <String>[];
  for (final ConformanceTurn turn in testCase.turns) {
    final Map<String, Object?> response = await client.sendMessage(
      sessionId: sessionId,
      userId: userId,
      text: turn.userText,
    );
    replies.add('${response['reply'] ?? ''}');
  }
  return validateReplay(testCase, replies);
}

/// Runs a full conformance suite and returns all case results.
Future<List<ConformanceTestResult>> runConformanceSuite({
  required AdkWebServerClient client,
  required List<ConformanceTestCase> testCases,
  required String userId,
  required String sessionId,
}) async {
  final List<ConformanceTestResult> results = <ConformanceTestResult>[];
  for (final ConformanceTestCase testCase in testCases) {
    results.add(
      await runConformanceTestCase(
        client: client,
        testCase: testCase,
        userId: userId,
        sessionId: sessionId,
      ),
    );
  }
  return results;
}

/// Executes ADK YAML conformance test cases in `replay` or `live` mode.
class ConformanceTestRunner {
  /// Creates a conformance test runner.
  ConformanceTestRunner({
    required this.paths,
    required this.mode,
    required this.baseUri,
    this.userId = 'user',
    this.streamingMode,
    this.generateReport = false,
    this.reportDir,
    AdkWebServerClient? client,
    IOSink? out,
  }) : _client = client,
       _out = out ?? stdout;

  /// Paths to conformance test directories.
  final List<String> paths;

  /// Execution mode (`replay` or `live`).
  final String mode;

  /// Target ADK web server base URI.
  final Uri baseUri;

  /// User ID used when creating sessions.
  final String userId;

  /// Optional streaming mode filter; runs both `none` and `sse` when omitted.
  final StreamingMode? streamingMode;

  /// Whether to write a markdown report file.
  final bool generateReport;

  /// Optional directory for the generated markdown report.
  final String? reportDir;

  final AdkWebServerClient? _client;
  final IOSink _out;

  /// Runs all discovered conformance test cases and returns per-mode summaries.
  Future<List<ConformanceTestSummary>> run() async {
    _out.writeln('==================================================');
    _out.writeln('Running ADK conformance tests in $mode mode...');
    _out.writeln('==================================================');

    final List<StreamingMode> modesToRun = streamingMode == null
        ? _supportedConformanceStreamingModes
        : <StreamingMode>[streamingMode!];

    final AdkWebServerClient client = _client ?? AdkWebServerClient(baseUri);
    final bool ownsClient = _client == null;
    final List<ConformanceTestSummary> summaries = <ConformanceTestSummary>[];
    Map<String, Object?> versionData = <String, Object?>{};
    try {
      for (final StreamingMode currentMode in modesToRun) {
        final List<TestCase> testCases = await discoverConformanceCases(
          paths,
          out: _out,
          replayMode: mode == 'replay',
          streamingMode: currentMode,
        );
        if (testCases.isEmpty) {
          _out.writeln('No test cases found!');
          summaries.add(
            ConformanceTestSummary(
              totalTests: 0,
              passedTests: 0,
              failedTests: 0,
              results: <ConformanceCaseResult>[],
              streamingMode: currentMode,
            ),
          );
          continue;
        }

        _out.writeln(
          '\nFound ${testCases.length} test cases to run in $mode mode for streaming mode ${conformanceStreamingModeName(currentMode)}.',
        );

        final List<ConformanceCaseResult> results = <ConformanceCaseResult>[];
        for (final TestCase testCase in testCases) {
          _out.write('Running ${testCase.category}/${testCase.name}...');
          late final ConformanceCaseResult result;
          if (mode == 'replay') {
            result = await _runReplayCase(
              client,
              testCase,
              streamingMode: currentMode,
            );
          } else if (mode == 'live') {
            result = await _runLiveCase(
              client,
              testCase,
              streamingMode: currentMode,
            );
          } else {
            result = ConformanceCaseResult(
              category: testCase.category,
              name: testCase.name,
              success: false,
              errorMessage: 'Unsupported conformance mode: $mode',
              description: testCase.spec.description,
            );
          }
          results.add(result);
          if (result.success) {
            _out.writeln(' PASS');
          } else {
            _out.writeln(' FAIL');
            if (result.errorMessage != null &&
                result.errorMessage!.trim().isNotEmpty) {
              _out.writeln('Error: ${result.errorMessage}');
            }
          }
        }

        final int passed = results.where((item) => item.success).length;
        summaries.add(
          ConformanceTestSummary(
            totalTests: results.length,
            passedTests: passed,
            failedTests: results.length - passed,
            results: results,
            streamingMode: currentMode,
          ),
        );
      }
      try {
        versionData = await client.getVersionData();
      } on Exception {
        versionData = <String, Object?>{};
      }
    } finally {
      if (ownsClient) {
        await client.close();
      }
    }

    _printSummary(summaries);

    if (generateReport) {
      final String reportPath = await writeConformanceMarkdownReport(
        summaries,
        reportDir: reportDir,
        versionData: versionData,
      );
      _out.writeln('Conformance report written to $reportPath');
    }
    return summaries;
  }

  Future<ConformanceCaseResult> _runLiveCase(
    AdkWebServerClient client,
    TestCase testCase, {
    required StreamingMode streamingMode,
  }) async {
    String? sessionId;
    try {
      final Map<String, Object?> session = await client.createSession(
        appName: testCase.spec.agent,
        userId: userId,
        state: testCase.spec.initialState,
      );
      sessionId =
          extractSessionIdFromCreateSession(session) ??
          (throw StateError(
            'Failed to create session id for conformance test.',
          ));
      final Map<String, List<String>> functionCallNameToId =
          <String, List<String>>{};
      for (final UserMessage userMessage in testCase.spec.userMessages) {
        final List<Map<String, Object?>> events = await client.runAgentSse(
          appName: testCase.spec.agent,
          userId: userId,
          sessionId: sessionId,
          newMessage: buildConformanceRunMessage(
            userMessage,
            functionCallNameToId,
          ),
          stateDelta: userMessage.stateDelta,
          streaming: streamingMode == StreamingMode.sse,
        );
        updateConformanceFunctionCallNameToIdMap(events, functionCallNameToId);
      }

      return ConformanceCaseResult(
        category: testCase.category,
        name: testCase.name,
        success: true,
        description: testCase.spec.description,
      );
    } on Exception catch (error) {
      return ConformanceCaseResult(
        category: testCase.category,
        name: testCase.name,
        success: false,
        errorMessage: 'Live execution failed: $error',
        description: testCase.spec.description,
      );
    } finally {
      if (sessionId != null) {
        try {
          await client.deleteSession(
            appName: testCase.spec.agent,
            userId: userId,
            sessionId: sessionId,
          );
        } on Exception {
          // Best effort cleanup.
        }
      }
    }
  }

  Future<ConformanceCaseResult> _runReplayCase(
    AdkWebServerClient client,
    TestCase testCase, {
    required StreamingMode streamingMode,
  }) async {
    final File sessionFile = File(
      '${testCase.dir.path}${Platform.pathSeparator}${conformanceSessionFileName(streamingMode)}',
    );
    if (!await sessionFile.exists()) {
      return ConformanceCaseResult(
        category: testCase.category,
        name: testCase.name,
        success: false,
        errorMessage: 'No recorded session found for replay comparison',
        description: testCase.spec.description,
      );
    }

    String? sessionId;
    try {
      final Map<String, Object?> session = await client.createSession(
        appName: testCase.spec.agent,
        userId: userId,
        state: testCase.spec.initialState,
      );
      sessionId =
          extractSessionIdFromCreateSession(session) ??
          (throw StateError(
            'Failed to create session id for conformance test.',
          ));
      final Map<String, List<String>> functionCallNameToId =
          <String, List<String>>{};
      for (
        int userMessageIndex = 0;
        userMessageIndex < testCase.spec.userMessages.length;
        userMessageIndex += 1
      ) {
        final UserMessage userMessage =
            testCase.spec.userMessages[userMessageIndex];
        final List<Map<String, Object?>> events = await client.runAgentSse(
          appName: testCase.spec.agent,
          userId: userId,
          sessionId: sessionId,
          newMessage: buildConformanceRunMessage(
            userMessage,
            functionCallNameToId,
          ),
          stateDelta: userMessage.stateDelta,
          streaming: streamingMode == StreamingMode.sse,
          mode: 'replay',
          testCaseDir: testCase.dir.path,
          userMessageIndex: userMessageIndex,
        );
        updateConformanceFunctionCallNameToIdMap(events, functionCallNameToId);
      }

      final Map<String, Object?> finalSession = await client.getSession(
        appName: testCase.spec.agent,
        userId: userId,
        sessionId: sessionId,
      );
      final Map<String, Object?> recordedSession = loadRecordedSession(
        sessionFile.path,
      );

      final List<Map<String, Object?>> actualEvents = _readMapList(
        finalSession['events'],
      );
      final List<Map<String, Object?>> recordedEvents = _readMapList(
        recordedSession['events'],
      );
      final ComparisonResult eventsComparison = compareEvents(
        actualEvents,
        recordedEvents,
      );
      if (!eventsComparison.passed) {
        return ConformanceCaseResult(
          category: testCase.category,
          name: testCase.name,
          success: false,
          errorMessage: eventsComparison.errorMessage,
          description: testCase.spec.description,
        );
      }

      final ComparisonResult sessionComparison = compareSession(
        finalSession,
        recordedSession,
      );
      if (!sessionComparison.passed) {
        return ConformanceCaseResult(
          category: testCase.category,
          name: testCase.name,
          success: false,
          errorMessage: sessionComparison.errorMessage,
          description: testCase.spec.description,
        );
      }

      return ConformanceCaseResult(
        category: testCase.category,
        name: testCase.name,
        success: true,
        description: testCase.spec.description,
      );
    } on Exception catch (error) {
      return ConformanceCaseResult(
        category: testCase.category,
        name: testCase.name,
        success: false,
        errorMessage: 'Replay verification failed: $error',
        description: testCase.spec.description,
      );
    } finally {
      if (sessionId != null) {
        try {
          await client.deleteSession(
            appName: testCase.spec.agent,
            userId: userId,
            sessionId: sessionId,
          );
        } on Exception {
          // Best effort cleanup.
        }
      }
    }
  }

  void _printSummary(List<ConformanceTestSummary> summaries) {
    for (final ConformanceTestSummary summary in summaries) {
      _out.writeln('\n==================================================');
      _out.writeln(
        'CONFORMANCE TEST SUMMARY FOR STREAMING MODE: ${conformanceStreamingModeName(summary.streamingMode)}',
      );
      _out.writeln('==================================================');
      if (summary.totalTests == 0) {
        _out.writeln('No tests were run.');
        continue;
      }
      _out.writeln('Total tests: ${summary.totalTests}');
      _out.writeln('Passed: ${summary.passedTests}');
      _out.writeln('Failed: ${summary.failedTests}');
      _out.writeln('Success rate: ${summary.successRate.toStringAsFixed(1)}%');

      if (summary.failedTests == 0) {
        _out.writeln('\nAll tests passed.');
        continue;
      }

      _out.writeln('\nFailed tests:');
      for (final ConformanceCaseResult result in summary.results) {
        if (result.success) {
          continue;
        }
        _out.writeln('\n${result.category}/${result.name}');
        if (result.errorMessage != null &&
            result.errorMessage!.trim().isNotEmpty) {
          _out.writeln(result.errorMessage!);
        }
      }
    }
  }
}

/// Runs conformance tests under [paths] in [mode] (`replay` or `live`).
Future<List<ConformanceTestSummary>> runConformanceTest({
  required List<String> paths,
  required String mode,
  required Uri baseUri,
  String userId = 'user',
  StreamingMode? streamingMode,
  bool generateReport = false,
  String? reportDir,
  AdkWebServerClient? client,
  IOSink? out,
}) {
  return ConformanceTestRunner(
    paths: paths,
    mode: mode,
    baseUri: baseUri,
    userId: userId,
    streamingMode: streamingMode,
    generateReport: generateReport,
    reportDir: reportDir,
    client: client,
    out: out,
  ).run();
}

/// Writes a conformance markdown report for [summaries] and returns its path.
Future<String> writeConformanceMarkdownReport(
  List<ConformanceTestSummary> summaries, {
  required String? reportDir,
  required Map<String, Object?> versionData,
}) async {
  final Directory targetDir = Directory(
    reportDir ?? Directory.current.path,
  ).absolute;
  await targetDir.create(recursive: true);
  final String rawVersion =
      '${versionData['version'] ?? versionData['server_version'] ?? ''}'.trim();
  final String serverVersion = rawVersion.isEmpty ? 'unknown' : rawVersion;
  final String reportName =
      'python_${serverVersion.replaceAll('.', '_')}_report.md';
  final String outputPath =
      '${targetDir.path}${Platform.pathSeparator}$reportName';

  final String markdown = generateMarkdownReport(
    summaries,
    versionData: versionData,
  );
  await File(outputPath).writeAsString(markdown);
  return outputPath;
}

List<Map<String, Object?>> _readMapList(Object? value) {
  if (value is! List) {
    return <Map<String, Object?>>[];
  }
  return value
      .whereType<Map>()
      .map(
        (Map item) =>
            item.map((Object? key, Object? value) => MapEntry('$key', value)),
      )
      .toList(growable: false);
}
