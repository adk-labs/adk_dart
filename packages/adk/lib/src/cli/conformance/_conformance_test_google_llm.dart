/// Custom Gemini LLM implementation for conformance replay testing.
library;

import 'package:adk_dart/src/models/conformance_replay_llm.dart';
import 'package:adk_dart/src/models/google_llm.dart';
import 'package:adk_dart/src/models/llm_request.dart';
import 'package:adk_dart/src/models/llm_response.dart';

import '../plugins/conformance_recordings_schema.dart';
import '../plugins/conformance_replay_plugin.dart';

export '../plugins/conformance_replay_plugin.dart' show ReplayVerificationError;

/// Normalizes a JSON schema type string to lowercase (`'STRING'` / `'Type.STRING'` -> `'string'`).
Object? normalizeType(Object? value) => normalizeConformanceType(value);

/// Resolves `$ref` pointers against `$defs` (or `definitions`) inside a JSON
/// schema map and removes the definitions block once resolved.
Map<String, Object?> resolveRefs(
  Map<String, Object?> schema, [
  Map<String, Object?>? defs,
]) => resolveConformanceSchemaRefs(schema, defs);

/// Normalizes a JSON schema dictionary by resolving `$ref` entries,
/// lowercasing `type` strings, stripping `title`/`default`/`description`, and
/// converting `anyOf` with a `null` branch into `nullable: true`.
Map<String, Object?> normalizeSchemaDict(Map<String, Object?> schema) =>
    normalizeConformanceSchemaDict(schema);

/// Normalizes tool declarations and response schemas inside a serialized
/// `GenerateContentConfig` map so older and newer schema representations match.
Map<String, Object?> normalizeToolConfig(Map<String, Object?> configDict) =>
    normalizeConformanceToolConfig(configDict);

/// Normalizes relayed agent text so both fenced and unframed shapes reduce to
/// the unframed payload (`For context:` + `[agent] said: <payload>`).
String? normalizeRelayedAgentText(String? text) =>
    normalizeConformanceRelayedAgentText(text);

/// Normalizes relayed agent text parts inside a serialized `Content` dictionary.
Map<String, Object?> normalizeRelayedAgentContent(
  Map<String, Object?> contentDict,
) => normalizeConformanceRelayedAgentContent(contentDict);

/// Custom [Gemini] model implementation that replays recorded [LlmResponse]
/// messages during conformance replay runs after verifying the [LlmRequest].
class ConformanceTestGemini extends Gemini {
  /// Creates a [ConformanceTestGemini] model.
  ConformanceTestGemini({
    required this.config,
    super.model,
    super.speechConfig,
    super.retryOptions,
  });

  /// Replay configuration dictionary containing `_adk_replay_recordings`,
  /// `agent_name`, `user_message_index`, and `current_replay_index`.
  final Map<String, Object?> config;

  final Map<String, int> _agentReplayIndices = <String, int>{};

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final ConformanceRecordings recordings = _extractRecordings();
    final String agentName = '${config['agent_name'] ?? ''}'.trim();
    final int userMessageIndex = _extractUserMessageIndex();
    final String key = '$agentName:$userMessageIndex';
    final int callIndex = config['current_replay_index'] != null
        ? asConformanceInt(config['current_replay_index'])
        : (_agentReplayIndices[key] ?? 0);

    final List<ConformanceRecording> matching = recordings.recordings.where((
      ConformanceRecording rec,
    ) {
      if (rec.llmRecording == null) {
        return false;
      }
      if (rec.userMessageIndex != userMessageIndex) {
        return false;
      }
      if (agentName.isNotEmpty && rec.agentName != agentName) {
        return false;
      }
      return true;
    }).toList();

    if (callIndex >= matching.length) {
      throw ReplayVerificationError(
        'No recorded LLM interaction found for agent "$agentName" '
        'at user_message_index=$userMessageIndex (call index $callIndex, '
        'available=${matching.length}).',
      );
    }

    final ConformanceLlmRecording llmRecording =
        matching[callIndex].llmRecording!;
    if (config['current_replay_index'] == null) {
      _agentReplayIndices[key] = callIndex + 1;
    }

    _verifyLlmRequest(request, llmRecording.llmRequest, agentName: agentName);

    for (final ConformanceJson responseJson in llmRecording.llmResponses) {
      yield deserializeLlmResponse(responseJson);
    }
  }

  ConformanceRecordings _extractRecordings() {
    final Object? raw =
        config['_adk_replay_recordings'] ?? config['recordings'];
    if (raw is ConformanceRecordings) {
      return raw;
    }
    if (raw is Map) {
      return ConformanceRecordings.fromJson(asConformanceObjectMap(raw));
    }
    return ConformanceRecordings();
  }

  int _extractUserMessageIndex() {
    final Object? raw = config['user_message_index'];
    if (raw is int) {
      return raw;
    }
    if (raw is num) {
      return raw.toInt();
    }
    return int.tryParse('${raw ?? 0}') ?? 0;
  }

  void _verifyLlmRequest(
    LlmRequest actualRequest,
    ConformanceJson recordedRequestJson, {
    required String agentName,
  }) {
    final ConformanceJson normalizedActual =
        prepareConformanceLlmRequestForComparison(
          serializeLlmRequest(actualRequest),
        );
    final ConformanceJson normalizedRecorded =
        prepareConformanceLlmRequestForComparison(recordedRequestJson);

    final String actualSig = stableJsonSignature(normalizedActual);
    final String recordedSig = stableJsonSignature(normalizedRecorded);
    if (actualSig != recordedSig) {
      throw ReplayVerificationError(
        'LLM request mismatch for agent "$agentName".\n'
        'Expected: $recordedSig\n'
        'Actual:   $actualSig',
      );
    }
  }
}
