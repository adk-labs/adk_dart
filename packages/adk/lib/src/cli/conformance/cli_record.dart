/// Conformance recording helpers backed by recording plugins.
library;

import 'dart:io';

import 'package:adk_dart/src/agents/run_config.dart' show StreamingMode;
import 'package:adk_dart/src/utils/yaml_utils.dart';

import '../plugins/recordings_plugin.dart';
import '../plugins/recordings_schema.dart';
import '_generate_markdown_utils.dart';
import '_replay_validators.dart';
import 'adk_web_server_client.dart';
import 'test_case.dart';

const List<StreamingMode> _supportedConformanceStreamingModes = <StreamingMode>[
  StreamingMode.none,
  StreamingMode.sse,
];

/// Replays [turns] and records resulting replies into a session recording.
Future<SessionRecording> recordConformanceSession({
  required AdkWebServerClient client,
  required String appName,
  required String userId,
  required String sessionId,
  required List<ConformanceTurn> turns,
}) async {
  final RecordingsPlugin plugin = RecordingsPlugin();
  final SessionRecording recording = plugin.startSession(
    appName: appName,
    userId: userId,
    sessionId: sessionId,
  );

  for (final ConformanceTurn turn in turns) {
    final Map<String, Object?> response = await client.sendMessage(
      sessionId: sessionId,
      userId: userId,
      text: turn.userText,
    );
    final String reply = '${response['reply'] ?? ''}';
    plugin.appendTurn(
      sessionId: sessionId,
      turn: RecordingTurn(
        userText: turn.userText,
        replyText: reply,
        metadata: <String, Object?>{
          'expected_reply_contains': turn.expectedReplyContains,
        },
      ),
    );
  }
  return recording;
}

/// Discovers conformance test cases under [paths] and records YAML fixtures.
Future<void> runConformanceRecord({
  required List<String> paths,
  required Uri baseUri,
  String userId = 'user',
  StreamingMode? streamingMode,
  IOSink? out,
  AdkWebServerClient? client,
}) async {
  final IOSink sink = out ?? stdout;
  sink.writeln('Generating ADK conformance tests...');
  final List<TestCase> testCases = await discoverConformanceCases(
    paths,
    out: sink,
    replayMode: false,
    streamingMode: streamingMode ?? StreamingMode.none,
  );
  if (testCases.isEmpty) {
    sink.writeln('No test specs found to process.');
    sink.writeln('Conformance test generation complete!');
    return;
  }

  sink.writeln('\nProcessing ${testCases.length} test cases...');

  final AdkWebServerClient effectiveClient =
      client ?? AdkWebServerClient(baseUri);
  final bool ownsClient = client == null;
  final List<StreamingMode> modesToRecord = streamingMode == null
      ? _supportedConformanceStreamingModes
      : <StreamingMode>[streamingMode];
  try {
    for (final StreamingMode mode in modesToRecord) {
      sink.writeln(
        '\nRecording conformance fixtures for streaming mode ${conformanceStreamingModeName(mode)}...',
      );
      for (final TestCase testCase in testCases) {
        try {
          await recordConformanceCase(
            effectiveClient,
            testCase,
            userId: userId,
            streamingMode: mode,
          );
          sink.writeln(
            'Generated conformance test files for: ${testCase.category}/${testCase.name} (${conformanceStreamingModeName(mode)})',
          );
        } on Exception catch (error) {
          sink.writeln(
            'Failed to generate ${testCase.category}/${testCase.name} (${conformanceStreamingModeName(mode)}): $error',
          );
        }
      }
    }
  } finally {
    if (ownsClient) {
      await effectiveClient.close();
    }
  }

  sink.writeln('\nConformance test generation complete!');
}

/// Records a single conformance [testCase] in [streamingMode].
Future<void> recordConformanceCase(
  AdkWebServerClient client,
  TestCase testCase, {
  required String userId,
  required StreamingMode streamingMode,
}) async {
  final File generatedSessionFile = File(
    '${testCase.dir.path}${Platform.pathSeparator}${conformanceSessionFileName(streamingMode)}',
  );
  final File generatedRecordingsFile = File(
    '${testCase.dir.path}${Platform.pathSeparator}${conformanceRecordingsFileName(streamingMode)}',
  );
  if (await generatedSessionFile.exists()) {
    await generatedSessionFile.delete();
  }
  if (await generatedRecordingsFile.exists()) {
    await generatedRecordingsFile.delete();
  }

  final Map<String, Object?> session = await client.createSession(
    appName: testCase.spec.agent,
    userId: userId,
    state: testCase.spec.initialState,
  );
  final String sessionId =
      extractSessionIdFromCreateSession(session) ??
      (throw StateError('Failed to create session id for conformance record.'));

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
      mode: 'record',
      testCaseDir: testCase.dir.path,
      userMessageIndex: userMessageIndex,
    );
    updateConformanceFunctionCallNameToIdMap(events, functionCallNameToId);
  }

  final Map<String, Object?> updatedSession = await client.getSession(
    appName: testCase.spec.agent,
    userId: userId,
    sessionId: sessionId,
  );

  // In record mode, strip ONLY `_adk_recordings_config` (preserve `_adk_replay_config` if any).
  final Map<String, Object?> sanitizedSession = sanitizeConformanceSessionMap(
    updatedSession,
    keepEvents: true,
    stripReplayConfig: false,
  );
  dumpPydanticToYaml(
    sanitizedSession,
    generatedSessionFile.path,
    sortKeys: false,
  );
}

/// Discovers conformance [TestCase] entries under [rawPaths].
Future<List<TestCase>> discoverConformanceCases(
  List<String> rawPaths, {
  required IOSink out,
  required bool replayMode,
  required StreamingMode streamingMode,
}) async {
  final List<String> paths = rawPaths.isEmpty ? <String>['tests'] : rawPaths;
  final List<TestCase> testCases = <TestCase>[];

  for (final String rawPath in paths) {
    final String normalized = rawPath.trim();
    if (normalized.isEmpty) {
      continue;
    }
    final Directory dir = Directory(normalized).absolute;
    if (!await dir.exists()) {
      out.writeln('Invalid path: $normalized');
      continue;
    }

    await for (final FileSystemEntity entity in dir.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      final String fileName = entity.uri.pathSegments.isEmpty
          ? ''
          : entity.uri.pathSegments.last;
      if (fileName != 'spec.yaml') {
        continue;
      }
      final Directory caseDir = entity.parent.absolute;
      final String category = _dirBasename(caseDir.parent.path);
      final String name = _dirBasename(caseDir.path);
      if (replayMode) {
        final File recordingsFile = File(
          '${caseDir.path}${Platform.pathSeparator}${conformanceRecordingsFileName(streamingMode)}',
        );
        if (!await recordingsFile.exists()) {
          out.writeln('Skipping $category/$name: no recordings');
          continue;
        }
      }
      try {
        final TestCase testCase = loadTestCase(
          caseDir.path,
          category: category,
          name: name,
        );
        testCases.add(testCase);
        if (!replayMode) {
          out.writeln('Loaded test spec: $category/$name');
        }
      } on Exception catch (error) {
        out.writeln('Failed to load ${entity.path}: $error');
      }
    }
  }

  testCases.sort((TestCase a, TestCase b) {
    final int categoryCompare = a.category.compareTo(b.category);
    if (categoryCompare != 0) {
      return categoryCompare;
    }
    return a.name.compareTo(b.name);
  });
  return testCases;
}

/// Builds a `/run_sse` `new_message` payload and resolves FIFO function call IDs
/// across all parts in `userMessage.content`.
Object? buildConformanceRunMessage(
  UserMessage userMessage,
  Map<String, List<String>> functionCallNameToId,
) {
  if (userMessage.content != null) {
    final Object? clonedContent = _deepCloneJsonValue(userMessage.content);
    if (clonedContent is! Map) {
      return userMessage.content;
    }
    final Map<String, Object?> content = clonedContent.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
    if (content['parts'] is! List) {
      return content;
    }
    final List<Object?> parts = List<Object?>.from(content['parts']! as List);
    for (int i = 0; i < parts.length; i += 1) {
      final Object? rawPart = parts[i];
      if (rawPart is! Map) {
        continue;
      }
      final Map<String, Object?> part = rawPart.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
      final Object? rawFunctionResponse =
          part['function_response'] ?? part['functionResponse'];
      if (rawFunctionResponse is! Map) {
        continue;
      }
      final Map<String, Object?> functionResponse = rawFunctionResponse.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
      final String? functionName = _emptyToNull(
        '${functionResponse['name'] ?? ''}',
      );
      if (functionName == null) {
        continue;
      }
      final List<String>? queue = functionCallNameToId[functionName];
      if (queue == null || queue.isEmpty) {
        throw StateError(
          'Function response for $functionName does not match any pending function call.',
        );
      }
      final String functionCallId = queue.removeAt(0);
      functionResponse['id'] = functionCallId;
      if (part.containsKey('function_response')) {
        part['function_response'] = functionResponse;
      }
      if (part.containsKey('functionResponse')) {
        part['functionResponse'] = functionResponse;
      }
      if (!part.containsKey('function_response') &&
          !part.containsKey('functionResponse')) {
        part['function_response'] = functionResponse;
      }
      parts[i] = part;
    }
    content['parts'] = parts;
    return content;
  }
  if (userMessage.text != null) {
    return userMessage.text;
  }
  return '';
}

/// Appends non-partial function call IDs from [events] into the FIFO
/// [functionCallNameToId] map.
void updateConformanceFunctionCallNameToIdMap(
  Iterable<Map<String, Object?>> events,
  Map<String, List<String>> functionCallNameToId,
) {
  for (final Map<String, Object?> event in events) {
    if (event['partial'] == true) {
      continue;
    }
    final Object? rawContent = event['content'];
    if (rawContent is! Map) {
      continue;
    }
    final Object? rawParts = rawContent['parts'];
    if (rawParts is! List) {
      continue;
    }
    for (final Object? rawPart in rawParts) {
      if (rawPart is! Map) {
        continue;
      }
      final Object? rawFunctionCall =
          rawPart['function_call'] ?? rawPart['functionCall'];
      if (rawFunctionCall is! Map) {
        continue;
      }
      final String? name = _emptyToNull('${rawFunctionCall['name'] ?? ''}');
      final String? id = _emptyToNull('${rawFunctionCall['id'] ?? ''}');
      if (name == null || id == null) {
        continue;
      }
      functionCallNameToId.putIfAbsent(name, () => <String>[]).add(id);
    }
  }
}

/// Returns the expected recorded session YAML filename for [streamingMode].
String conformanceSessionFileName(StreamingMode streamingMode) {
  return streamingMode == StreamingMode.sse
      ? 'generated-session-sse.yaml'
      : 'generated-session.yaml';
}

/// Returns the expected recordings YAML filename for [streamingMode].
String conformanceRecordingsFileName(StreamingMode streamingMode) {
  return streamingMode == StreamingMode.sse
      ? 'generated-recordings-sse.yaml'
      : 'generated-recordings.yaml';
}

/// Extracts the session ID from a `/sessions` create response.
String? extractSessionIdFromCreateSession(Map<String, Object?> session) {
  final String? directId = _emptyToNull('${session['id'] ?? ''}');
  if (directId != null) {
    return directId;
  }
  final Object? nested = session['session'];
  if (nested is Map) {
    return _emptyToNull('${nested['id'] ?? ''}');
  }
  return null;
}

Object? _deepCloneJsonValue(Object? value) {
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) =>
          MapEntry('$key', _deepCloneJsonValue(item)),
    );
  }
  if (value is List) {
    return value
        .map((Object? item) => _deepCloneJsonValue(item))
        .toList(growable: false);
  }
  return value;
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
