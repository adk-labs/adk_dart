/// Data models and YAML loaders for CLI conformance recording and replay tests.
library;

import 'dart:io';

import 'package:adk_dart/src/agents/run_config.dart' show StreamingMode;
import 'package:adk_dart/src/utils/yaml_utils.dart';

/// One conversational turn in a lightweight conformance test.
class ConformanceTurn({
  /// User message sent to the agent.
  required final String userText,

  /// Substring that should appear in the agent reply.
  required final String expectedReplyContains,
}) {
  /// Creates a conformance turn.
  this;
}

/// Named conformance test case with ordered turns.
class ConformanceTestCase({
  /// Human-readable test name.
  required final String name,

  /// Ordered turns to replay.
  required final List<ConformanceTurn> turns,
}) {
  /// Creates a conformance test case.
  this;
}

/// Result for one replayed turn.
class ConformanceTurnResult({
  /// Original turn definition.
  required final ConformanceTurn turn,

  /// Actual agent reply.
  required final String reply,

  /// Whether this turn met expectations.
  required final bool passed,
}) {
  /// Creates a turn result.
  this;
}

/// Aggregate result for one lightweight conformance test case.
class ConformanceTestResult({
  /// Source test case metadata.
  required final ConformanceTestCase testCase,

  /// Per-turn replay results.
  required final List<ConformanceTurnResult> turnResults,
}) {
  /// Creates a conformance test result.
  this;

  /// Whether every turn in this test case passed.
  bool get passed =>
      turnResults.every((ConformanceTurnResult item) => item.passed);
}

/// Normalized user message payload in conformance specs.
class UserMessage({
  /// Plain-text user message.
  final String? text,

  /// Structured content payload.
  final Object? content,

  /// Optional state delta to inject before sending.
  final Map<String, Object?>? stateDelta,
}) {
  /// Creates a conformance user message descriptor.
  this;
}

/// Parsed conformance test specification (`spec.yaml`).
class TestSpec({
  /// Human-readable test description.
  required final String description,

  /// Target agent name.
  required final String agent,

  /// Initial state for the test session.
  required final Map<String, Object?> initialState,

  /// Ordered user messages for the test.
  required final List<UserMessage> userMessages,
}) {
  /// Creates a conformance test specification.
  this;
}

/// Concrete conformance test case loaded from disk.
class TestCase({
  /// Category/group name.
  required final String category,

  /// Case name.
  required final String name,

  /// Case directory location.
  required final Directory dir,

  /// Parsed test specification.
  required final TestSpec spec,
}) {
  /// Creates a concrete conformance test case.
  this;
}

/// Result of running a single conformance case.
class ConformanceCaseResult({
  /// Category/group name.
  required final String category,

  /// Case name.
  required final String name,

  /// Whether the case passed.
  required final bool success,

  /// Optional failure message.
  final String? errorMessage,

  /// Optional human-readable description.
  final String? description,
}) {
  /// Creates a conformance case result.
  this;
}

/// Aggregated summary for a conformance test run.
class ConformanceTestSummary({
  /// Total executed cases.
  required final int totalTests,

  /// Number of passed cases.
  required final int passedTests,

  /// Number of failed cases.
  required final int failedTests,

  /// Per-case execution results.
  required final List<ConformanceCaseResult> results,

  /// Streaming mode used for this run.
  required final StreamingMode streamingMode,
}) {
  /// Creates a conformance run summary.
  this;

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
