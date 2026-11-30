/// Data models and YAML loaders for CLI conformance recording and replay tests.
library;

import 'dart:io';

import 'package:adk_dart/src/agents/run_config.dart' show StreamingMode;
import 'package:adk_dart/src/utils/yaml_utils.dart';

/// One conversational turn in a lightweight conformance test.
class ConformanceTurn {
  /// Creates a conformance turn.
  ConformanceTurn({
    required this.userText,
    required this.expectedReplyContains,
  });

  /// User message sent to the agent.
  final String userText;

  /// Substring that should appear in the agent reply.
  final String expectedReplyContains;
}

/// Named conformance test case with ordered turns.
class ConformanceTestCase {
  /// Creates a conformance test case.
  ConformanceTestCase({required this.name, required this.turns});

  /// Human-readable test name.
  final String name;

  /// Ordered turns to replay.
  final List<ConformanceTurn> turns;
}

/// Result for one replayed turn.
class ConformanceTurnResult {
  /// Creates a turn result.
  ConformanceTurnResult({
    required this.turn,
    required this.reply,
    required this.passed,
  });

  /// Original turn definition.
  final ConformanceTurn turn;

  /// Actual agent reply.
  final String reply;

  /// Whether this turn met expectations.
  final bool passed;
}

/// Aggregate result for one lightweight conformance test case.
class ConformanceTestResult {
  /// Creates a conformance test result.
  ConformanceTestResult({required this.testCase, required this.turnResults});

  /// Source test case metadata.
  final ConformanceTestCase testCase;

  /// Per-turn replay results.
  final List<ConformanceTurnResult> turnResults;

  /// Whether every turn in this test case passed.
  bool get passed =>
      turnResults.every((ConformanceTurnResult item) => item.passed);
}

/// Normalized user message payload in conformance specs.
class UserMessage {
  /// Creates a conformance user message descriptor.
  UserMessage({this.text, this.content, this.stateDelta});

  /// Plain-text user message.
  final String? text;

  /// Structured content payload.
  final Object? content;

  /// Optional state delta to inject before sending.
  final Map<String, Object?>? stateDelta;
}

/// Parsed conformance test specification (`spec.yaml`).
class TestSpec {
  /// Creates a conformance test specification.
  TestSpec({
    required this.description,
    required this.agent,
    required this.initialState,
    required this.userMessages,
  });

  /// Human-readable test description.
  final String description;

  /// Target agent name.
  final String agent;

  /// Initial state for the test session.
  final Map<String, Object?> initialState;

  /// Ordered user messages for the test.
  final List<UserMessage> userMessages;
}

/// Concrete conformance test case loaded from disk.
class TestCase {
  /// Creates a concrete conformance test case.
  TestCase({
    required this.category,
    required this.name,
    required this.dir,
    required this.spec,
  });

  /// Category/group name.
  final String category;

  /// Case name.
  final String name;

  /// Case directory location.
  final Directory dir;

  /// Parsed test specification.
  final TestSpec spec;
}

/// Result of running a single conformance case.
class ConformanceCaseResult {
  /// Creates a conformance case result.
  ConformanceCaseResult({
    required this.category,
    required this.name,
    required this.success,
    this.errorMessage,
    this.description,
  });

  /// Category/group name.
  final String category;

  /// Case name.
  final String name;

  /// Whether the case passed.
  final bool success;

  /// Optional failure message.
  final String? errorMessage;

  /// Optional human-readable description.
  final String? description;
}

/// Aggregated summary for a conformance test run.
class ConformanceTestSummary {
  /// Creates a conformance run summary.
  ConformanceTestSummary({
    required this.totalTests,
    required this.passedTests,
    required this.failedTests,
    required this.results,
    required this.streamingMode,
  });

  /// Total executed cases.
  final int totalTests;

  /// Number of passed cases.
  final int passedTests;

  /// Number of failed cases.
  final int failedTests;

  /// Per-case execution results.
  final List<ConformanceCaseResult> results;

  /// Streaming mode used for this run.
  final StreamingMode streamingMode;

  /// Success rate in percentage.
  double get successRate {
    if (totalTests == 0) {
      return 0;
    }
    return (passedTests / totalTests) * 100;
  }
}

/// Loads a [TestSpec] from a `spec.yaml` file at [specFilePath].
TestSpec loadTestSpec(String specFilePath) {
  final Object? decoded = loadYamlFile(specFilePath);
  if (decoded is! Map) {
    throw const FormatException('spec.yaml must contain a YAML mapping.');
  }
  final Map<String, Object?> map = decoded.map(
    (Object? key, Object? value) => MapEntry('$key', value),
  );
  final String description = (map['description'] ?? '').toString();
  final String agent = (map['agent'] ?? '').toString().trim();
  if (agent.isEmpty) {
    throw const FormatException('spec.yaml must include a non-empty `agent`.');
  }

  final Map<String, Object?> initialState = _asObjectMap(map['initial_state']);
  final List<UserMessage> userMessages = <UserMessage>[];
  final Object? rawMessages = map['user_messages'];
  if (rawMessages is List) {
    for (int i = 0; i < rawMessages.length; i += 1) {
      final Object? raw = rawMessages[i];
      if (raw is! Map) {
        throw FormatException('user_messages[$i] must be a map.');
      }
      final Map<String, Object?> message = raw.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
      final String? text = _emptyToNull('${message['text'] ?? ''}');
      final Map<String, Object?>? content = message['content'] is Map
          ? _asObjectMap(message['content'])
          : null;
      final Map<String, Object?>? stateDelta = message['state_delta'] is Map
          ? _asObjectMap(message['state_delta'])
          : null;
      if (text == null && (content == null || content.isEmpty)) {
        throw FormatException(
          'user_messages[$i] must have either `text` or `content`.',
        );
      }
      userMessages.add(
        UserMessage(text: text, content: content, stateDelta: stateDelta),
      );
    }
  }

  return TestSpec(
    description: description,
    agent: agent,
    initialState: initialState,
    userMessages: userMessages,
  );
}

/// Loads a conformance [TestCase] from [caseDirPath] (containing `spec.yaml`).
TestCase loadTestCase(String caseDirPath, {String? category, String? name}) {
  final Directory caseDir = Directory(caseDirPath).absolute;
  final String specPath =
      '${caseDir.path}${Platform.pathSeparator}spec.yaml';
  final TestSpec spec = loadTestSpec(specPath);
  final String resolvedName = name ?? _dirBasename(caseDir.path);
  final String resolvedCategory =
      category ?? _dirBasename(caseDir.parent.path);
  return TestCase(
    category: resolvedCategory,
    name: resolvedName,
    dir: caseDir,
    spec: spec,
  );
}

/// Loads a recorded session YAML map from [sessionFilePath].
Map<String, Object?> loadRecordedSession(String sessionFilePath) {
  final Object? decoded = loadYamlFile(sessionFilePath);
  if (decoded is! Map) {
    throw FormatException(
      'Recorded session file format is invalid: $sessionFilePath',
    );
  }
  return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
}

Map<String, Object?> _asObjectMap(Object? value) {
  if (value is! Map) {
    return <String, Object?>{};
  }
  return value.map((Object? key, Object? item) => MapEntry('$key', item));
}

String? _emptyToNull(String value) {
  final String trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

String _dirBasename(String path) {
  final List<String> segments = Directory(path).uri.pathSegments
      .where((String segment) => segment.isNotEmpty)
      .toList(growable: false);
  return segments.isEmpty ? '' : segments.last;
}
