/// Validators and comparison helpers for replayed CLI conformance runs.
library;

import 'dart:convert';

import 'test_case.dart';

/// Result of comparing actual vs recorded conformance events or sessions.
class ComparisonResult {
  /// Creates a comparison result.
  ComparisonResult({required this.passed, this.errorMessage});

  /// Whether the actual output matched the recorded baseline.
  final bool passed;

  /// Human-readable mismatch description when [passed] is `false`.
  final String? errorMessage;
}

/// Validates one replayed turn by matching expected text against [actualReply].
ConformanceTurnResult validateTurn(ConformanceTurn turn, String actualReply) {
  final String expected = turn.expectedReplyContains.trim().toLowerCase();
  final String actual = actualReply.toLowerCase();
  return ConformanceTurnResult(
    turn: turn,
    reply: actualReply,
    passed: expected.isEmpty || actual.contains(expected),
  );
}

/// Validates all replay [replies] for the supplied [testCase].
ConformanceTestResult validateReplay(
  ConformanceTestCase testCase,
  List<String> replies,
) {
  final List<ConformanceTurnResult> results = <ConformanceTurnResult>[];
  for (int index = 0; index < testCase.turns.length; index += 1) {
    final String reply = index < replies.length ? replies[index] : '';
    results.add(validateTurn(testCase.turns[index], reply));
  }
  return ConformanceTestResult(testCase: testCase, turnResults: results);
}

/// Sanitizes an event map for deterministic conformance comparison or recording.
Map<String, Object?> sanitizeConformanceEventMap(
  Map<String, Object?> event, {
  bool stripReplayConfig = true,
}) {
  final Map<String, Object?> normalized = _deepCopyMap(event);
  const List<String> eventFieldsToRemove = <String>[
    'id',
    'timestamp',
    'invocation_id',
    'invocationId',
    'session_id',
    'sessionId',
    'long_running_tool_ids',
    'longRunningToolIds',
    'node_info',
    'nodeInfo',
  ];
  for (final String key in eventFieldsToRemove) {
    normalized.remove(key);
  }

  final Map<String, Object?> content = _asObjectMap(
    normalized['content'] ?? normalized['final_response'],
  );
  final List<Map<String, Object?>> parts = _readMapList(content['parts']);
  for (final Map<String, Object?> part in parts) {
    part.remove('thought_signature');
    part.remove('thoughtSignature');
    final Map<String, Object?> functionCall = _asObjectMap(
      part['function_call'] ?? part['functionCall'],
    );
    functionCall.remove('id');
    final List<Map<String, Object?>> partialArgs = _readMapList(
      functionCall['partial_args'] ?? functionCall['partialArgs'],
    );
    if (partialArgs.isEmpty) {
      functionCall.remove('partial_args');
      functionCall.remove('partialArgs');
    } else {
      functionCall['partial_args'] = partialArgs;
      functionCall['partialArgs'] = partialArgs;
    }
    if (functionCall.isNotEmpty) {
      part['function_call'] = functionCall;
      part['functionCall'] = functionCall;
    }
    final Map<String, Object?> functionResponse = _asObjectMap(
      part['function_response'] ?? part['functionResponse'],
    );
    functionResponse.remove('id');
    if (functionResponse.isNotEmpty) {
      part['function_response'] = functionResponse;
      part['functionResponse'] = functionResponse;
    }
  }
  if (parts.isNotEmpty) {
    content['parts'] = parts;
    normalized['content'] = content;
  }

  final Map<String, Object?> actions = _asObjectMap(normalized['actions']);
  final Map<String, Object?> stateDelta = _asObjectMap(
    actions['state_delta'] ?? actions['stateDelta'],
  );
  stateDelta.remove('_adk_recordings_config');
  if (stripReplayConfig) {
    stateDelta.remove('_adk_replay_config');
  }
  if (stateDelta.isNotEmpty) {
    actions['state_delta'] = stateDelta;
    actions['stateDelta'] = stateDelta;
  } else {
    actions.remove('state_delta');
    actions.remove('stateDelta');
  }
  actions.remove('requested_auth_configs');
  actions.remove('requestedAuthConfigs');
  actions.remove('requested_tool_confirmations');
  actions.remove('requestedToolConfirmations');
  if (actions.isNotEmpty) {
    normalized['actions'] = actions;
  } else {
    normalized.remove('actions');
  }
  return normalized;
}

/// Sanitizes a session map for deterministic conformance comparison or recording.
Map<String, Object?> sanitizeConformanceSessionMap(
  Map<String, Object?> session, {
  bool keepEvents = false,
  bool stripReplayConfig = true,
}) {
  final Map<String, Object?> normalized = _deepCopyMap(session);
  normalized.remove('id');
  normalized.remove('last_update_time');
  normalized.remove('lastUpdateTime');
  if (keepEvents) {
    normalized['events'] = _readMapList(normalized['events'])
        .map(
          (Map<String, Object?> event) => sanitizeConformanceEventMap(
            event,
            stripReplayConfig: stripReplayConfig,
          ),
        )
        .toList(growable: false);
  } else {
    normalized.remove('events');
  }

  final Map<String, Object?> state = _asObjectMap(normalized['state']);
  state.remove('_adk_recordings_config');
  if (stripReplayConfig) {
    state.remove('_adk_replay_config');
  }
  if (state.isEmpty) {
    normalized.remove('state');
  } else {
    normalized['state'] = state;
  }
  return normalized;
}

/// Compares [actualEvents] against [recordedEvents] after normalization.
ComparisonResult compareEvents(
  List<Map<String, Object?>> actualEvents,
  List<Map<String, Object?>> recordedEvents,
) {
  if (actualEvents.length != recordedEvents.length) {
    return ComparisonResult(
      passed: false,
      errorMessage:
          'Event count mismatch - Actual: ${actualEvents.length}, Recorded: ${recordedEvents.length}',
    );
  }
  for (int i = 0; i < actualEvents.length; i += 1) {
    final Map<String, Object?> normalizedActual = sanitizeConformanceEventMap(
      actualEvents[i],
    );
    final Map<String, Object?> normalizedRecorded = sanitizeConformanceEventMap(
      recordedEvents[i],
    );
    if (!_deepMapEquals(normalizedActual, normalizedRecorded)) {
      return ComparisonResult(
        passed: false,
        errorMessage: _conformanceMismatchMessage(
          context: 'event $i',
          actual: normalizedActual,
          recorded: normalizedRecorded,
        ),
      );
    }
  }
  return ComparisonResult(passed: true);
}

/// Compares [actualSession] against [recordedSession] after normalization.
ComparisonResult compareSession(
  Map<String, Object?> actualSession,
  Map<String, Object?> recordedSession,
) {
  final Map<String, Object?> normalizedSession = sanitizeConformanceSessionMap(
    actualSession,
  );
  final Map<String, Object?> normalizedRecordedSession =
      sanitizeConformanceSessionMap(recordedSession);
  if (!_deepMapEquals(normalizedSession, normalizedRecordedSession)) {
    return ComparisonResult(
      passed: false,
      errorMessage: _conformanceMismatchMessage(
        context: 'session',
        actual: normalizedSession,
        recorded: normalizedRecordedSession,
      ),
    );
  }
  return ComparisonResult(passed: true);
}

Map<String, Object?> _asObjectMap(Object? value) {
  if (value is! Map) {
    return <String, Object?>{};
  }
  return value.map((Object? key, Object? item) => MapEntry('$key', item));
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

Object? _normalizeJsonValue(Object? value) {
  if (value is Map) {
    final List<String> keys =
        value.keys.map((Object? key) => '$key').toList()..sort();
    final Map<String, Object?> sorted = <String, Object?>{};
    for (final String key in keys) {
      final Object? item = value[key];
      if (item == null) {
        continue;
      }
      sorted[key] = _normalizeJsonValue(item);
    }
    return sorted;
  }
  if (value is List) {
    return value.map(_normalizeJsonValue).toList(growable: false);
  }
  return value;
}

Map<String, Object?> _deepCopyMap(Map<String, Object?> input) {
  final Object? normalized = _normalizeJsonValue(input);
  return Map<String, Object?>.from(normalized! as Map);
}

bool _deepMapEquals(Map<String, Object?> left, Map<String, Object?> right) {
  return jsonEncode(_normalizeJsonValue(left)) ==
      jsonEncode(_normalizeJsonValue(right));
}

String _conformanceMismatchMessage({
  required String context,
  required Map<String, Object?> actual,
  required Map<String, Object?> recorded,
}) {
  final String actualJson = const JsonEncoder.withIndent(
    '  ',
  ).convert(_normalizeJsonValue(actual));
  final String recordedJson = const JsonEncoder.withIndent(
    '  ',
  ).convert(_normalizeJsonValue(recorded));
  return '$context mismatch -\nActual:\n$actualJson\nRecorded:\n$recordedJson';
}
