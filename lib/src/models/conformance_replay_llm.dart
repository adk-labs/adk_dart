/// Replay-only LLM used by conformance tests.
library;

import '../flows/llm_flows/_fencing.dart';
import '../plugins/conformance/conformance_recordings_schema.dart';
import '../plugins/conformance/conformance_replay_plugin.dart'
    show ReplayConfigError, ReplayVerificationError;
import 'base_llm.dart';
import 'llm_request.dart';
import 'llm_response.dart';

/// Normalizes a JSON schema type string to lowercase (`'STRING'` / `'Type.STRING'` -> `'string'`).
Object? normalizeConformanceType(Object? value) {
  if (value is String) {
    if (value.startsWith('Type.')) {
      return value.split('.').last.toLowerCase();
    }
    const Set<String> upperTypes = <String>{
      'STRING',
      'NUMBER',
      'OBJECT',
      'ARRAY',
      'INTEGER',
      'BOOLEAN',
      'NULL',
    };
    if (upperTypes.contains(value)) {
      return value.toLowerCase();
    }
  }
  return value;
}

/// Resolves `$ref` pointers against `$defs` (or `definitions`) inside a JSON
/// schema map and removes the definitions block once resolved.
Map<String, Object?> resolveConformanceSchemaRefs(
  Map<String, Object?> schema, [
  Map<String, Object?>? defs,
]) {
  final Map<String, Object?> copy = asConformanceObjectMap(
    normalizeConformanceJsonValue(schema),
  );
  final Map<String, Object?> effectiveDefs = <String, Object?>{
    ...?defs,
    if (copy[r'$defs'] is Map) ...asConformanceObjectMap(copy[r'$defs']),
    if (copy['definitions'] is Map)
      ...asConformanceObjectMap(copy['definitions']),
  };
  copy.remove(r'$defs');
  copy.remove('definitions');

  final Object? ref = copy[r'$ref'];
  if (ref is String) {
    const String prefixDefs = r'#/$defs/';
    const String prefixDefinitions = '#/definitions/';
    String? defName;
    if (ref.startsWith(prefixDefs)) {
      defName = ref.substring(prefixDefs.length);
    } else if (ref.startsWith(prefixDefinitions)) {
      defName = ref.substring(prefixDefinitions.length);
    }
    if (defName != null && effectiveDefs[defName] is Map) {
      final Map<String, Object?> resolved = resolveConformanceSchemaRefs(
        asConformanceObjectMap(effectiveDefs[defName]),
        effectiveDefs,
      );
      final Map<String, Object?> merged = <String, Object?>{...resolved};
      for (final MapEntry<String, Object?> entry in copy.entries) {
        if (entry.key != r'$ref') {
          merged[entry.key] = entry.value;
        }
      }
      return merged;
    }
  }

  final Map<String, Object?> result = <String, Object?>{};
  for (final MapEntry<String, Object?> entry in copy.entries) {
    final Object? value = entry.value;
    if (value is Map) {
      result[entry.key] = resolveConformanceSchemaRefs(
        asConformanceObjectMap(value),
        effectiveDefs,
      );
    } else if (value is List) {
      result[entry.key] = value
          .map(
            (Object? item) => item is Map
                ? resolveConformanceSchemaRefs(
                    asConformanceObjectMap(item),
                    effectiveDefs,
                  )
                : item,
          )
          .toList();
    } else {
      result[entry.key] = value;
    }
  }
  return result;
}

/// Normalizes a JSON schema dictionary by resolving `$ref` entries,
/// lowercasing `type` strings, stripping `title`/`default`/`description`, and
/// converting `anyOf` with a `null` branch into `nullable: true`.
Map<String, Object?> normalizeConformanceSchemaDict(
  Map<String, Object?> schema,
) {
  final Map<String, Object?> resolved = resolveConformanceSchemaRefs(schema);
  return _normalizeSchemaNode(resolved);
}

Map<String, Object?> _normalizeSchemaNode(Map<String, Object?> node) {
  final Map<String, Object?> copy = <String, Object?>{};
  for (final MapEntry<String, Object?> entry in node.entries) {
    final String key = entry.key;
    final Object? value = entry.value;
    if (key == 'title' || key == 'default' || key == 'description') {
      continue;
    } else if (key == 'type') {
      copy[key] = normalizeConformanceType(value);
    } else if (key == 'properties' && value is Map) {
      final Map<String, Object?> props = <String, Object?>{};
      for (final MapEntry<String, Object?> prop
          in asConformanceObjectMap(value).entries) {
        props[prop.key] = prop.value is Map
            ? _normalizeSchemaNode(asConformanceObjectMap(prop.value))
            : prop.value;
      }
      copy[key] = props;
    } else if (key == 'items' && value is Map) {
      copy[key] = _normalizeSchemaNode(asConformanceObjectMap(value));
    } else if ((key == 'anyOf' || key == 'any_of') && value is List) {
      final List<Map<String, Object?>> branches = value
          .whereType<Map>()
          .map(
            (Map item) => _normalizeSchemaNode(asConformanceObjectMap(item)),
          )
          .toList();
      final List<Map<String, Object?>> nonNullBranches = branches
          .where(
            (Map<String, Object?> b) =>
                '${b['type'] ?? ''}'.toLowerCase() != 'null',
          )
          .toList();
      final bool hasNullBranch = branches.length != nonNullBranches.length;
      if (hasNullBranch && nonNullBranches.length == 1) {
        copy.addAll(nonNullBranches.first);
        copy['nullable'] = true;
      } else {
        copy[key] = branches;
      }
    } else if (value is Map) {
      copy[key] = _normalizeSchemaNode(asConformanceObjectMap(value));
    } else if (value is List) {
      copy[key] = value
          .map(
            (Object? item) => item is Map
                ? _normalizeSchemaNode(asConformanceObjectMap(item))
                : item,
          )
          .toList();
    } else {
      copy[key] = value;
    }
  }
  return copy;
}

/// Normalizes tool declarations and response schemas inside a serialized
/// `GenerateContentConfig` map so older and newer schema representations match.
Map<String, Object?> normalizeConformanceToolConfig(
  Map<String, Object?> configDict,
) {
  final Map<String, Object?> copy = asConformanceObjectMap(
    normalizeConformanceJsonValue(configDict),
  );
  if (copy['tools'] is List) {
    copy['tools'] = asConformanceObjectList(copy['tools']).map((Object? tool) {
      if (tool is! Map) {
        return tool;
      }
      final Map<String, Object?> toolMap = asConformanceObjectMap(tool);
      if (toolMap['function_declarations'] is List) {
        toolMap['function_declarations'] =
            asConformanceObjectList(toolMap['function_declarations']).map((
              Object? decl,
            ) {
              if (decl is! Map) {
                return decl;
              }
              final Map<String, Object?> declMap = asConformanceObjectMap(decl);
              if (declMap['name'] == 'transfer_to_agent') {
                declMap['description'] =
                    'Transfer the question to another agent.';
              } else if (declMap['description'] is String) {
                declMap['description'] = (declMap['description']! as String)
                    .trim();
              }
              final Object? params = declMap.remove('parameters');
              if (params != null) {
                declMap['parameters_json_schema'] = params;
              }
              if (declMap['parameters_json_schema'] is Map) {
                declMap['parameters_json_schema'] =
                    normalizeConformanceSchemaDict(
                      asConformanceObjectMap(declMap['parameters_json_schema']),
                    );
              }
              declMap.remove('response');
              declMap.remove('response_json_schema');
              return declMap;
            }).toList();
      }
      return toolMap;
    }).toList();
  }
  if (copy['response_json_schema'] is Map && copy['response_schema'] == null) {
    copy['response_schema'] = normalizeConformanceSchemaDict(
      asConformanceObjectMap(copy['response_json_schema']),
    );
    copy.remove('response_json_schema');
  } else if (copy['response_schema'] is Map) {
    copy['response_schema'] = normalizeConformanceSchemaDict(
      asConformanceObjectMap(copy['response_schema']),
    );
  }
  return copy;
}

const String _otherAgentContextPrefix = 'For context:';

final RegExp _quotedContentPattern = RegExp(
  r':\n' +
      RegExp.escape(quotedContentBegin) +
      r'\n([\s\S]*)\n' +
      RegExp.escape(quotedContentEnd) +
      r'$',
);

/// Normalizes relayed agent text so both fenced and unframed shapes reduce to
/// the unframed payload (`For context:` + `[agent] said: <payload>`).
String? normalizeConformanceRelayedAgentText(String? text) {
  if (text == null) {
    return null;
  }
  if (text == _otherAgentContextPrefix || text == otherAgentContextPreamble) {
    return _otherAgentContextPrefix;
  }
  return text.replaceFirstMapped(
    _quotedContentPattern,
    (Match match) => ': ${match.group(1) ?? ''}',
  );
}

/// Normalizes relayed agent text parts inside a serialized `Content` dictionary.
Map<String, Object?> normalizeConformanceRelayedAgentContent(
  Map<String, Object?> contentDict,
) {
  final Map<String, Object?> copy = asConformanceObjectMap(
    normalizeConformanceJsonValue(contentDict),
  );
  if (copy['role'] != 'user' || copy['parts'] is! List) {
    return copy;
  }
  final List<Map<String, Object?>> parts =
      asConformanceObjectList(copy['parts'])
          .map((Object? item) => asConformanceObjectMap(item))
          .toList();
  if (parts.length < 2) {
    return copy;
  }
  final String? firstText = parts.first['text'] as String?;
  final bool isRelayedContext =
      firstText != null &&
      (firstText == _otherAgentContextPrefix ||
          firstText == otherAgentContextPreamble);
  if (!isRelayedContext) {
    return copy;
  }
  for (int i = 0; i < parts.length; i++) {
    final String? partText = parts[i]['text'] as String?;
    if (partText != null) {
      parts[i] = <String, Object?>{
        ...parts[i],
        'text': normalizeConformanceRelayedAgentText(partText),
      };
    }
  }
  copy['parts'] = parts;
  return copy;
}

/// Prepares a serialized [LlmRequest] map for conformance comparison by
/// stripping volatile config fields and normalizing tool schemas and relayed
/// agent content.
ConformanceJson prepareConformanceLlmRequestForComparison(
  ConformanceJson rawRequest,
) {
  final ConformanceJson canonical = canonicalizeSerializedLlmRequest(
    rawRequest,
  );
  canonical.remove('live_connect_config');
  if (canonical['config'] is Map) {
    final Map<String, Object?> cfg = normalizeConformanceToolConfig(
      asConformanceObjectMap(canonical['config']),
    );
    cfg.remove('http_options');
    cfg.remove('labels');
    canonical['config'] = cfg;
  }
  if (canonical['contents'] is List) {
    canonical['contents'] = asConformanceObjectList(canonical['contents'])
        .map(
          (Object? c) => c is Map
              ? normalizeConformanceRelayedAgentContent(
                  asConformanceObjectMap(c),
                )
              : c,
        )
        .toList();
  }
  return canonical;
}

/// Model adapter that replays recorded responses instead of calling a backend.
class ConformanceReplayLlm extends BaseLlm {
  /// Creates a replay model from serialized [config] and [agentName].
  ConformanceReplayLlm({
    required ConformanceJson config,
    required this.agentName,
  }) : _config = config,
       super(model: 'adk-conformance-replay');

  final ConformanceJson _config;

  /// Name of the agent whose recorded LLM responses are replayed.
  final String agentName;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final Object? rawRecordings = _config['_adk_replay_recordings'];
    final ConformanceRecordings recordings = rawRecordings is Map
        ? ConformanceRecordings.fromJson(asConformanceObjectMap(rawRecordings))
        : throw ReplayConfigError('Replay recordings are not loaded.');
    final int userMessageIndex = asConformanceInt(
      _config['user_message_index'],
    );
    final int replayIndex = asConformanceInt(_config['current_replay_index']);

    final List<ConformanceLlmRecording> agentRecordings = recordings.recordings
        .where((ConformanceRecording recording) {
          return recording.agentName == agentName &&
              recording.userMessageIndex == userMessageIndex &&
              recording.llmRecording != null;
        })
        .map((ConformanceRecording recording) => recording.llmRecording!)
        .toList(growable: false);

    if (replayIndex >= agentRecordings.length) {
      throw ReplayVerificationError(
        'Runtime sent more LLM requests than expected for agent '
        "'$agentName' at user_message_index $userMessageIndex.",
      );
    }

    final ConformanceLlmRecording recording = agentRecordings[replayIndex];
    _verifyRequestMatch(
      recording.llmRequest,
      request,
      replayIndex: replayIndex,
      userMessageIndex: userMessageIndex,
    );

    for (final ConformanceJson response in recording.llmResponses) {
      yield deserializeLlmResponse(response);
    }
  }

  void _verifyRequestMatch(
    ConformanceJson recordedRequest,
    LlmRequest currentRequest, {
    required int replayIndex,
    required int userMessageIndex,
  }) {
    final String recorded = stableJsonSignature(
      prepareConformanceLlmRequestForComparison(recordedRequest),
    );
    final String current = stableJsonSignature(
      prepareConformanceLlmRequestForComparison(
        serializeLlmRequest(currentRequest),
      ),
    );
    if (recorded != current) {
      throw ReplayVerificationError(
        "LLM request mismatch in turn $userMessageIndex for agent '$agentName' "
        '(index $replayIndex).',
      );
    }
  }
}
