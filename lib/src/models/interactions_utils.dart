/// Conversion helpers between ADK content and Gemini interactions payloads.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../types/content.dart';
import '../utils/google_client_headers.dart';
import 'gemini_rest_api_client.dart';
import 'llm_request.dart';
import 'llm_response.dart';

List<Map<String, Object?>> _functionResponseMediaContents(
  FunctionResponse functionResponse,
) {
  final List<Part>? responseParts = functionResponse.parts;
  if (responseParts == null || responseParts.isEmpty) {
    return const <Map<String, Object?>>[];
  }
  final List<Map<String, Object?>> mediaContents = <Map<String, Object?>>[];
  for (final Part responsePart in responseParts) {
    final InlineData? inlineData = responsePart.inlineData;
    final FileData? fileData = responsePart.fileData;
    if (inlineData != null) {
      if (inlineData.data.isEmpty || inlineData.mimeType.isEmpty) {
        _logWarning(
          'Skipping function_response inline_data part without data or mime_type',
        );
        continue;
      }
      mediaContents.add(<String, Object?>{
        'type': _contentTypeFromMimeType(inlineData.mimeType),
        'mime_type': inlineData.mimeType,
        'data': base64Encode(inlineData.data),
      });
    } else if (fileData != null) {
      if (fileData.fileUri.isEmpty || (fileData.mimeType ?? '').isEmpty) {
        _logWarning(
          'Skipping function_response file_data part without file_uri or mime_type',
        );
        continue;
      }
      mediaContents.add(<String, Object?>{
        'type': _contentTypeFromMimeType(fileData.mimeType),
        'uri': fileData.fileUri,
        'mime_type': fileData.mimeType,
      });
    }
  }
  return mediaContents;
}

/// Converts one [Part] into interactions API content format.
Map<String, Object?>? convertPartToInteractionContent(Part part) {
  if (part.text != null) {
    return <String, Object?>{'type': 'text', 'text': part.text};
  }
  if (part.functionCall != null) {
    return <String, Object?>{
      'type': 'function_call',
      'id': part.functionCall!.id ?? '',
      'name': part.functionCall!.name,
      'arguments': Map<String, Object?>.from(part.functionCall!.args),
      if (part.thoughtSignature != null)
        'thought_signature': base64Encode(part.thoughtSignature!),
    };
  }
  if (part.functionResponse != null) {
    final Object rawResponse = part.functionResponse!.response;
    final bool isError =
        rawResponse is Map &&
        (rawResponse.containsKey('error') ||
            rawResponse['isError'] == true ||
            rawResponse['is_error'] == true);
    Object result = rawResponse;
    if (result is! Map && result is! String && result is! List) {
      result = '$result';
    }
    final List<Map<String, Object?>> mediaContents =
        _functionResponseMediaContents(part.functionResponse!);
    if (mediaContents.isNotEmpty) {
      final String textResult = result is Map || result is List
          ? jsonEncode(result)
          : '$result';
      result = <Map<String, Object?>>[
        <String, Object?>{'type': 'text', 'text': textResult},
        ...mediaContents,
      ];
    }
    return <String, Object?>{
      'type': 'function_result',
      'name': part.functionResponse!.name,
      'call_id': part.functionResponse!.id ?? '',
      'result': result,
      'is_error': isError,
    };
  }
  if (part.inlineData != null) {
    return <String, Object?>{
      'type': _contentTypeFromMimeType(part.inlineData!.mimeType),
      'mime_type': part.inlineData!.mimeType,
      'data': base64Encode(part.inlineData!.data),
    };
  }
  if (part.fileData != null) {
    final String mimeType = part.fileData!.mimeType ?? '';
    return <String, Object?>{
      'type': _contentTypeFromMimeType(mimeType),
      'uri': part.fileData!.fileUri,
      'mime_type': mimeType,
    };
  }
  if (part.codeExecutionResult != null) {
    final Map<String, Object?> resultMap = _asMap(part.codeExecutionResult);
    final String output =
        _stringValue(resultMap['output']) ??
        _stringValue(resultMap['result']) ??
        '${part.codeExecutionResult}';
    final String? outcome = _stringValue(resultMap['outcome']);
    final bool isError =
        outcome == 'OUTCOME_FAILED' || outcome == 'OUTCOME_DEADLINE_EXCEEDED';
    return <String, Object?>{
      'type': 'code_execution_result',
      'call_id': '',
      'result': output,
      'is_error': isError,
    };
  }
  if (part.executableCode != null) {
    final Map<String, Object?> codeMap = _asMap(part.executableCode);
    final String rawLang = _stringValue(codeMap['language']) ?? 'python';
    return <String, Object?>{
      'type': 'code_execution_call',
      'id': '',
      'arguments': <String, Object?>{
        'code': _stringValue(codeMap['code']) ?? '${part.executableCode}',
        'language': rawLang.toLowerCase(),
      },
    };
  }
  if (part.thought) {
    return <String, Object?>{
      'type': 'thought',
      if (part.thoughtSignature != null)
        'signature': base64Encode(part.thoughtSignature!),
    };
  }
  return null;
}

/// Converts [contents] into Interactions v2 `StepParam` entries.
List<Map<String, Object?>> convertContentsToSteps(List<Content> contents) {
  final List<Map<String, Object?>> steps = <Map<String, Object?>>[];
  for (final Content content in contents) {
    final bool isModel = content.role == 'model';
    for (final Part part in content.parts) {
      final Map<String, Object?>? converted = convertPartToInteractionContent(
        part,
      );
      if (converted == null) {
        continue;
      }
      final String type = _stringValue(converted['type']) ?? '';
      if (type == 'function_call' ||
          type == 'function_result' ||
          type == 'thought' ||
          type == 'code_execution_call' ||
          type == 'code_execution_result') {
        steps.add(converted);
      } else {
        steps.add(<String, Object?>{
          'type': isModel ? 'model_output' : 'user_input',
          'content': <Map<String, Object?>>[converted],
        });
      }
    }
  }
  return steps;
}

/// Converts one [Content] turn into interactions API turn format.
Map<String, Object?> convertContentToTurn(Content content) {
  final List<Map<String, Object?>> converted = content.parts
      .map(convertPartToInteractionContent)
      .whereType<Map<String, Object?>>()
      .toList(growable: false);
  return <String, Object?>{
    'role': content.role ?? 'user',
    'content': converted,
  };
}

/// Converts conversation [contents] into interactions API turns.
List<Map<String, Object?>> convertContentsToTurns(List<Content> contents) {
  return contents
      .map(convertContentToTurn)
      .where((Map<String, Object?> turn) {
        final Object? content = turn['content'];
        return content is List && content.isNotEmpty;
      })
      .toList(growable: false);
}

/// Converts tool declarations in [config] to interactions API tool entries.
List<Map<String, Object?>> convertToolsConfigToInteractionsFormat(
  GenerateContentConfig config,
) {
  final List<ToolDeclaration>? tools = config.tools;
  if (tools == null || tools.isEmpty) {
    return const <Map<String, Object?>>[];
  }

  final List<Map<String, Object?>> output = <Map<String, Object?>>[];
  for (final ToolDeclaration tool in tools) {
    for (final FunctionDeclaration function in tool.functionDeclarations) {
      output.add(<String, Object?>{
        'type': 'function',
        'name': function.name,
        if (function.description.isNotEmpty)
          'description': function.description,
        if (function.parameters.isNotEmpty) 'parameters': function.parameters,
      });
    }
    if (tool.googleSearch != null || tool.googleSearchRetrieval != null) {
      output.add(<String, Object?>{'type': 'google_search'});
    }
    if (tool.codeExecution != null) {
      output.add(<String, Object?>{'type': 'code_execution'});
    }
    if (tool.urlContext != null) {
      output.add(<String, Object?>{'type': 'url_context'});
    }
    if (tool.computerUse != null) {
      output.add(<String, Object?>{'type': 'computer_use'});
    }
  }
  return output;
}

/// Sampling knobs the interactions API applies when declared by the client.
const List<String> _clientDependentSamplingParams = <String>[
  'temperature',
  'top_p',
  'top_k',
];

/// Sampling knobs declared by the active client configuration.
Set<String> declaredInteractionsSamplingParams = <String>{};

/// Sampling knobs already reported as dropped, so each warning is emitted
/// once per process instead of once per model turn.
final Set<String> _warnedSamplingParams = <String>{};

/// Test hook to clear warned sampling parameters.
void resetWarnedSamplingParamsForTest() {
  _warnedSamplingParams.clear();
  declaredInteractionsSamplingParams = <String>{};
}

/// Optional callback to intercept warnings emitted by interactions utils (for testing).
typedef InteractionsLogHandler =
    void Function(String message, {int level, String name});

/// Test hook to intercept log warnings.
InteractionsLogHandler? interactionsLogHandlerForTest;

void _logWarning(String message) {
  if (interactionsLogHandlerForTest != null) {
    interactionsLogHandlerForTest!(
      message,
      level: 900,
      name: 'adk_dart.models.interactions_utils',
    );
  }
  developer.log(
    message,
    name: 'adk_dart.models.interactions_utils',
    level: 900,
  );
}

/// Builds interactions generation config from [config].
///
/// Only the parameters that reach the interactions API are carried over. A
/// sampling parameter that would be discarded before the request is sent is
/// logged as ignored, once per parameter per process, naming whether the client
/// or the API is the one that cannot carry it.
Map<String, Object?> buildGenerationConfig(
  GenerateContentConfig config, {
  Set<String>? declaredSamplingParams,
}) {
  final Set<String> declared =
      declaredSamplingParams ?? declaredInteractionsSamplingParams;
  final Map<String, Object?> generationConfig = <String, Object?>{};
  if (config.maxOutputTokens != null) {
    generationConfig['max_output_tokens'] = config.maxOutputTokens;
  }
  if (config.stopSequences.isNotEmpty) {
    generationConfig['stop_sequences'] = List<String>.from(
      config.stopSequences,
    );
  }
  if (config.seed != null) {
    generationConfig['seed'] = config.seed;
  }

  final Map<String, Object?> samplingValues = <String, Object?>{
    'temperature': config.temperature,
    'top_p': config.topP,
    'top_k': config.topK,
  };
  final List<String> undeclared = <String>[];
  for (final String name in _clientDependentSamplingParams) {
    final Object? value = samplingValues[name];
    if (value == null) {
      continue;
    }
    if (declared.contains(name)) {
      generationConfig[name] = value;
    } else if (!_warnedSamplingParams.contains(name)) {
      undeclared.add(name);
    }
  }
  if (undeclared.isNotEmpty) {
    _warnedSamplingParams.addAll(undeclared);
    _logWarning(
      'The installed google-genai has no field for ${undeclared.join(', ')} on the interactions'
      ' request, so they are dropped before the request is sent even though'
      ' the API itself applies them. Applying them needs a google-genai'
      ' release that declares those fields.',
    );
  }

  final Object? thinkingConfig = config.thinkingConfig;
  if (thinkingConfig != null) {
    Object? rawThinkingLevel;
    Object? rawThinkingSummaries;
    Object? rawIncludeThoughts;
    if (thinkingConfig is Map) {
      rawThinkingLevel =
          thinkingConfig['thinking_level'] ?? thinkingConfig['thinkingLevel'];
      rawThinkingSummaries =
          thinkingConfig['thinking_summaries'] ??
          thinkingConfig['thinkingSummaries'];
      rawIncludeThoughts =
          thinkingConfig['include_thoughts'] ??
          thinkingConfig['includeThoughts'];
    } else {
      final dynamic dyn = thinkingConfig;
      try {
        rawThinkingLevel = dyn.thinkingLevel;
      } catch (_) {
        try {
          rawThinkingLevel = dyn.thinking_level;
        } catch (_) {}
      }
      try {
        rawThinkingSummaries = dyn.thinkingSummaries;
      } catch (_) {
        try {
          rawThinkingSummaries = dyn.thinking_summaries;
        } catch (_) {}
      }
      try {
        rawIncludeThoughts = dyn.includeThoughts;
      } catch (_) {
        try {
          rawIncludeThoughts = dyn.include_thoughts;
        } catch (_) {}
      }
    }

    if (rawThinkingLevel != null) {
      final String levelStr = rawThinkingLevel is Enum
          ? rawThinkingLevel.name
          : '$rawThinkingLevel'.split('.').last.trim();
      if (levelStr.isNotEmpty &&
          levelStr.toUpperCase() != 'THINKING_LEVEL_UNSPECIFIED' &&
          levelStr.toLowerCase() != 'unspecified') {
        generationConfig['thinking_level'] = levelStr.toLowerCase();
      }
    }
    if (rawThinkingSummaries != null) {
      generationConfig['thinking_summaries'] = rawThinkingSummaries;
    } else if (rawIncludeThoughts is bool) {
      generationConfig['thinking_summaries'] = rawIncludeThoughts
          ? 'auto'
          : 'none';
    }
  }

  final List<String> unsupported = <String>[];
  if (config.presencePenalty != null &&
      !_warnedSamplingParams.contains('presence_penalty')) {
    unsupported.add('presence_penalty');
  }
  if (config.frequencyPenalty != null &&
      !_warnedSamplingParams.contains('frequency_penalty')) {
    unsupported.add('frequency_penalty');
  }
  if (unsupported.isNotEmpty) {
    _warnedSamplingParams.addAll(unsupported);
    _logWarning(
      'The interactions API has no equivalent for ${unsupported.join(', ')}, so the model decodes'
      ' with its own defaults instead. Unset them, or turn off'
      ' use_interactions_api to have them applied.',
    );
  }

  return generationConfig;
}

/// Returns a normalized system instruction string from [config].
String? extractSystemInstruction(GenerateContentConfig config) {
  final String? systemInstruction = config.systemInstruction;
  if (systemInstruction == null || systemInstruction.isEmpty) {
    return null;
  }
  return systemInstruction;
}

/// Returns the latest user segment from [contents].
///
/// If the user segment starts with function results and is preceded by a model
/// function-call turn, that model turn is included for continuity.
List<Content> getLatestUserContents(List<Content> contents) {
  if (contents.isEmpty) {
    return const <Content>[];
  }

  final List<Content> latestUserContents = <Content>[];
  for (int index = contents.length - 1; index >= 0; index -= 1) {
    final Content content = contents[index];
    if (content.role == 'user') {
      latestUserContents.insert(0, content);
      continue;
    }
    break;
  }

  bool hasFunctionResult = false;
  for (final Content content in latestUserContents) {
    for (final Part part in content.parts) {
      if (part.functionResponse != null) {
        hasFunctionResult = true;
        break;
      }
    }
    if (hasFunctionResult) {
      break;
    }
  }

  if (!hasFunctionResult || latestUserContents.length == contents.length) {
    return latestUserContents;
  }

  final int userStartIndex = contents.length - latestUserContents.length;
  if (userStartIndex <= 0) {
    return latestUserContents;
  }

  final Content preceding = contents[userStartIndex - 1];
  final List<Part> signatureParts = preceding.parts
      .where((Part part) => part.thoughtSignature != null)
      .toList(growable: false);
  if (signatureParts.isEmpty) {
    return latestUserContents;
  }
  return <Content>[
    Content(role: 'model', parts: signatureParts),
    ...latestUserContents,
  ];
}

Map<String, Object?>? _buildUsageMetadata(Map<String, Object?>? usage) {
  if (usage == null || usage.isEmpty) {
    return null;
  }
  final int? inputTokens =
      _intValue(usage['total_input_tokens']) ??
      _intValue(usage['promptTokenCount']) ??
      _intValue(usage['prompt_token_count']);
  final int? outputTokens =
      _intValue(usage['total_output_tokens']) ??
      _intValue(usage['candidatesTokenCount']) ??
      _intValue(usage['candidates_token_count']);
  final int? cachedTokens =
      _intValue(usage['total_cached_tokens']) ??
      _intValue(usage['cachedContentTokenCount']) ??
      _intValue(usage['cached_content_token_count']);
  final int? thoughtTokens =
      _intValue(usage['total_thought_tokens']) ??
      _intValue(usage['thoughtsTokenCount']) ??
      _intValue(usage['thoughts_token_count']);
  final int? toolUseTokens =
      _intValue(usage['total_tool_use_tokens']) ??
      _intValue(usage['toolUsePromptTokenCount']) ??
      _intValue(usage['tool_use_prompt_token_count']);
  final int totalTokens =
      _intValue(usage['total_tokens']) ??
      _intValue(usage['totalTokenCount']) ??
      _intValue(usage['total_token_count']) ??
      ((inputTokens ?? 0) + (outputTokens ?? 0));
  final Object? cacheTokensDetails =
      usage['cache_tokens_details'] ??
      usage['cacheTokensDetails'] ??
      usage['cached_tokens_by_modality'];
  final Object? candidatesTokensDetails =
      usage['candidates_tokens_details'] ??
      usage['candidatesTokensDetails'] ??
      usage['output_tokens_by_modality'];
  final Object? promptTokensDetails =
      usage['prompt_tokens_details'] ??
      usage['promptTokensDetails'] ??
      usage['input_tokens_by_modality'];

  return <String, Object?>{
    'promptTokenCount': inputTokens ?? 0,
    'candidatesTokenCount': outputTokens ?? 0,
    'cachedContentTokenCount': ?cachedTokens,
    'thoughtsTokenCount': ?thoughtTokens,
    'toolUsePromptTokenCount': ?toolUseTokens,
    'cacheTokensDetails': ?cacheTokensDetails,
    'candidatesTokensDetails': ?candidatesTokensDetails,
    'promptTokensDetails': ?promptTokensDetails,
    'totalTokenCount': totalTokens,
  };
}

const Set<String> _unsuccessfulInteractionStatuses = <String>{
  'failed',
  'cancelled',
  'budget_exceeded',
};

const String _maxTokensNoOutputMessage =
    'Interaction reached max_output_tokens before producing any output';

String? _finishedTurnReason(String status) {
  if (status == 'completed' || status == 'requires_action') {
    return 'STOP';
  }
  if (status == 'incomplete') {
    return 'MAX_TOKENS';
  }
  return null;
}

(String?, String?) _maxTokensError(String? finishReason, List<Part> parts) {
  if (finishReason == 'MAX_TOKENS' && !parts.any((Part p) => !p.thought)) {
    return ('MAX_TOKENS', _maxTokensNoOutputMessage);
  }
  return (null, null);
}

(String, String) _unsuccessfulStatusError(String status) {
  if (status == 'failed') {
    return ('UNKNOWN_ERROR', 'Unknown error');
  }
  return (status.toUpperCase(), 'Interaction ended with status $status');
}

(String, String) _interactionErrorCodeAndMessage(
  Map<String, Object?> interaction, {
  String status = 'failed',
}) {
  final (String defaultCode, String defaultMessage) = _unsuccessfulStatusError(
    status,
  );
  final List<Object?> errors = _asList(interaction['errors']);
  if (errors.isNotEmpty) {
    final List<String> codes = <String>[];
    final List<String> messages = <String>[];
    for (final Object? err in errors) {
      final Map<String, Object?> errMap = _asMap(err);
      final String? code = _stringValue(errMap['code']);
      if (code != null && code.isNotEmpty) {
        codes.add(code);
      }
      final String? msg = _stringValue(errMap['message']);
      if (msg != null && msg.isNotEmpty) {
        messages.add(msg);
      }
    }
    return (
      codes.isNotEmpty ? codes.first : defaultCode,
      messages.isNotEmpty ? messages.join('; ') : defaultMessage,
    );
  }
  final Map<String, Object?> error = _asMap(interaction['error']);
  if (error.isNotEmpty) {
    return (
      _stringValue(error['code']) ?? defaultCode,
      _stringValue(error['message']) ?? defaultMessage,
    );
  }
  return (defaultCode, defaultMessage);
}

/// Converts a full interactions API object into an [LlmResponse].
LlmResponse convertInteractionToLlmResponse(
  Map<String, Object?> interaction, {
  String? fallbackModelVersion,
}) {
  final String status = _stringValue(interaction['status']) ?? '';
  final String? interactionId =
      _stringValue(interaction['id']) ??
      _stringValue(interaction['interaction_id']) ??
      _stringValue(interaction['interactionId']);
  final String? modelVersion =
      _stringValue(interaction['model']) ?? fallbackModelVersion;

  final Map<String, Object?> usage = _asMap(interaction['usage']);
  final Object? usageMetadata = _buildUsageMetadata(usage);

  if (_unsuccessfulInteractionStatuses.contains(status)) {
    final (String errorCode, String errorMessage) =
        _interactionErrorCodeAndMessage(interaction, status: status);
    return LlmResponse(
      modelVersion: modelVersion,
      usageMetadata: usageMetadata,
      errorCode: errorCode,
      errorMessage: errorMessage,
      interactionId: interactionId,
      turnComplete: true,
    );
  }

  final List<Object?> outputsRaw = _asList(
    interaction['outputs'] ?? interaction['steps'],
  );
  final List<Part> parts = outputsRaw
      .map(_asMap)
      .expand(convertInteractionOutputToParts)
      .toList(growable: false);

  final String? finishReason = _finishedTurnReason(status);
  final (String? errorCode, String? errorMessage) = _maxTokensError(
    finishReason,
    parts,
  );

  return LlmResponse(
    modelVersion: modelVersion,
    content: parts.isEmpty ? null : Content(role: 'model', parts: parts),
    usageMetadata: usageMetadata,
    finishReason: finishReason,
    errorCode: errorCode,
    errorMessage: errorMessage,
    turnComplete: finishReason != null,
    interactionId: interactionId,
  );
}

List<Part> _convertInteractionContentsToParts(List<Object?> contents) {
  final List<Part> parts = <Part>[];
  for (final Object? rawItem in contents) {
    final Map<String, Object?> item = _asMap(rawItem);
    final String? contentType = _stringValue(item['type']);
    if (contentType == 'text') {
      parts.add(Part.text(_stringValue(item['text']) ?? ''));
    } else if (contentType == 'image' ||
        contentType == 'audio' ||
        contentType == 'document' ||
        contentType == 'video') {
      final String mimeType = _stringValue(item['mime_type']) ?? '';
      final List<int>? bytes = _decodeBytes(item['data']);
      if (bytes != null) {
        parts.add(Part.fromInlineData(mimeType: mimeType, data: bytes));
      } else {
        final String? uri = _stringValue(item['uri']);
        if (uri != null && uri.isNotEmpty) {
          parts.add(Part.fromFileData(fileUri: uri, mimeType: mimeType));
        }
      }
    }
  }
  return parts;
}

/// Converts one interactions output/step row into zero or more [Part] objects.
///
/// Handles multi-part outputs such as `model_output` content lists and
/// `code_execution_result` content lists containing text and media items.
List<Part> convertInteractionOutputToParts(Map<String, Object?> output) {
  final String? outputType = _stringValue(output['type']);
  if (outputType == null || outputType.isEmpty) {
    return const <Part>[];
  }

  if (outputType == 'model_output') {
    return _convertInteractionContentsToParts(_asList(output['content']));
  }

  if (outputType == 'code_execution_result') {
    final Object? rawResult = output['result'];
    final bool isError = output['is_error'] == true;
    String textOutput = '';
    List<Part> mediaParts = const <Part>[];
    if (rawResult is List) {
      final List<Object?> nonTextItems = <Object?>[];
      final StringBuffer textBuffer = StringBuffer();
      for (final Object? item in rawResult) {
        final Map<String, Object?> itemMap = _asMap(item);
        if (_stringValue(itemMap['type']) == 'text') {
          textBuffer.write(_stringValue(itemMap['text']) ?? '');
        } else {
          nonTextItems.add(item);
        }
      }
      textOutput = textBuffer.toString();
      mediaParts = _convertInteractionContentsToParts(nonTextItems);
    } else {
      textOutput = _stringValue(rawResult) ?? '';
    }
    return <Part>[
      Part(
        codeExecutionResult: <String, Object?>{
          'output': textOutput,
          'outcome': isError ? 'OUTCOME_FAILED' : 'OUTCOME_OK',
        },
      ),
      ...mediaParts,
    ];
  }

  final Part? single = convertInteractionOutputToPart(output);
  return single == null ? const <Part>[] : <Part>[single];
}

/// Converts one interactions output row into a [Part].
Part? convertInteractionOutputToPart(Map<String, Object?> output) {
  final String? outputType = _stringValue(output['type']);
  if (outputType == null || outputType.isEmpty) {
    return null;
  }

  if (outputType == 'text') {
    return Part.text(_stringValue(output['text']) ?? '');
  }
  if (outputType == 'thought') {
    final List<int>? thoughtSignature = _decodeThoughtSignature(
      output['signature'] ?? output['thought_signature'],
    );
    if (thoughtSignature != null && thoughtSignature.isNotEmpty) {
      return Part(thought: true, thoughtSignature: thoughtSignature);
    }
    final Object? summaryRaw = output['summary'];
    if (summaryRaw is List) {
      final List<String> summaryTexts = <String>[];
      for (final Object? item in summaryRaw) {
        if (item is Map) {
          final String? text = _stringValue(item['text']);
          if (text != null && text.isNotEmpty) {
            summaryTexts.add(text);
          }
        } else if (item is String && item.isNotEmpty) {
          summaryTexts.add(item);
        }
      }
      if (summaryTexts.isNotEmpty) {
        return Part(text: summaryTexts.join(), thought: true);
      }
    } else if (summaryRaw is String && summaryRaw.isNotEmpty) {
      return Part(text: summaryRaw, thought: true);
    }
    return null;
  }
  if (outputType == 'function_call') {
    final String? name = _stringValue(output['name']);
    if (name == null || name.isEmpty) {
      return null;
    }
    final List<int>? thoughtSignature = _decodeThoughtSignature(
      output['thought_signature'],
    );
    return Part.fromFunctionCall(
      id: _stringValue(output['id']),
      name: name,
      args: _asMap(output['arguments']),
      thoughtSignature: thoughtSignature,
    );
  }
  if (outputType == 'function_result') {
    final Object? rawResult = output['result'];
    final JsonMap response = _coerceFunctionResult(rawResult);
    return Part.fromFunctionResponse(
      name: _stringValue(output['name']) ?? '',
      id: _stringValue(output['call_id']),
      response: response,
    );
  }
  if (outputType == 'image' ||
      outputType == 'audio' ||
      outputType == 'video' ||
      outputType == 'document') {
    final String mimeType = _stringValue(output['mime_type']) ?? '';
    final List<int>? bytes = _decodeBytes(output['data']);
    if (bytes != null) {
      return Part.fromInlineData(mimeType: mimeType, data: bytes);
    }
    final String? uri = _stringValue(output['uri']);
    if (uri != null && uri.isNotEmpty) {
      return Part.fromFileData(fileUri: uri, mimeType: mimeType);
    }
    return null;
  }
  if (outputType == 'code_execution_result') {
    final Object? rawResult = output['result'];
    final String result = rawResult is List
        ? rawResult
              .map(_asMap)
              .where((Map<String, Object?> item) => _stringValue(item['type']) == 'text')
              .map((Map<String, Object?> item) => _stringValue(item['text']) ?? '')
              .join()
        : (_stringValue(rawResult) ?? '');
    final bool isError = output['is_error'] == true;
    return Part(
      codeExecutionResult: <String, Object?>{
        'output': result,
        'outcome': isError ? 'OUTCOME_FAILED' : 'OUTCOME_OK',
      },
    );
  }
  if (outputType == 'code_execution_call') {
    final Map<String, Object?> args = _asMap(output['arguments']);
    return Part(
      executableCode: <String, Object?>{
        'code': _stringValue(args['code']) ?? '',
        'language': _stringValue(args['language']) ?? 'PYTHON',
      },
    );
  }
  if (outputType == 'google_search_result') {
    final List<Object?> rows = _asList(output['result']);
    final List<String> lines = rows.map((Object? value) => '$value').toList();
    if (lines.isEmpty) {
      return null;
    }
    return Part.text(lines.join('\n'));
  }
  return null;
}

/// State accumulator across Gemini Interactions API streaming events.
class InteractionsStreamState {
  /// Creates an interactions stream state.
  InteractionsStreamState({
    List<Part>? parts,
    Map<int, Part>? fcPartsByIndex,
    Map<int, Map<String, Object?>>? functionResultStepsByIndex,
    this.totalUsage,
  }) : parts = parts ?? <Part>[],
       fcPartsByIndex = fcPartsByIndex ?? <int, Part>{},
       functionResultStepsByIndex =
           functionResultStepsByIndex ?? <int, Map<String, Object?>>{};

  /// Multimodal parts accumulated so far.
  final List<Part> parts;

  /// Function-call parts indexed by step index.
  final Map<int, Part> fcPartsByIndex;

  /// Function-result step payloads indexed by step index.
  final Map<int, Map<String, Object?>> functionResultStepsByIndex;

  /// Latest usage metadata reported by `step.delta` events.
  Map<String, Object?>? totalUsage;

  /// Maps stored text/thought summary [Part] instances to their stream step index.
  final Map<Part, int> textPartStepIndex = Map<Part, int>.identity();

  /// Whether a streamed function-call argument parse error occurred.
  bool hasParseError = false;

  /// Whether a streamed `interaction.status_update` already emitted an error.
  bool hasStatusError = false;
}

void _appendTextPart(
  Part storedPart,
  List<Part> targetParts,
  InteractionsStreamState? streamState,
  int? stepIndex,
) {
  targetParts.add(storedPart);
  if (streamState != null && stepIndex != null) {
    streamState.textPartStepIndex[storedPart] = stepIndex;
  }
}

Part _mergeTextBlock(List<Part> block) {
  if (block.length == 1) {
    return block.first.copyWith();
  }
  final String mergedText = block.map((Part p) => p.text ?? '').join();
  List<int>? signature;
  for (final Part p in block) {
    final List<int>? sig = p.thoughtSignature;
    if (sig != null && sig.isNotEmpty) {
      signature = List<int>.from(sig);
      break;
    }
  }
  return Part(
    text: mergedText,
    thought: block.first.thought,
    thoughtSignature: signature,
  );
}

List<Part> _coalesceTextParts(
  List<Part> parts,
  InteractionsStreamState? streamState,
) {
  if (streamState == null || streamState.textPartStepIndex.isEmpty) {
    return parts.map((Part part) => part.copyWith()).toList(growable: false);
  }
  final List<Part> result = <Part>[];
  final List<Part> block = <Part>[];
  (int, bool)? blockKey;
  bool blockHasSignature = false;

  void flush() {
    if (block.isNotEmpty) {
      result.add(_mergeTextBlock(block));
      block.clear();
      blockKey = null;
      blockHasSignature = false;
    }
  }

  for (final Part part in parts) {
    final int? stepIndex = streamState.textPartStepIndex[part];
    final (int, bool)? key = stepIndex == null
        ? null
        : (stepIndex, part.thought);
    final bool hasSignature = part.thoughtSignature != null;
    if (block.isNotEmpty &&
        (key != blockKey || (blockHasSignature && hasSignature))) {
      flush();
    }
    if (key == null) {
      result.add(part.copyWith());
    } else {
      block.add(part);
      blockKey = key;
      blockHasSignature = blockHasSignature || hasSignature;
    }
  }
  flush();
  return result;
}

Part? _resolveStreamingFunctionCallPart(
  int? index,
  List<Part> parts,
  Map<int, Part>? fcPartsByIndex,
) {
  if (index != null) {
    return fcPartsByIndex?[index];
  }
  if (parts.isNotEmpty && parts.last.functionCall != null) {
    return parts.last;
  }
  return null;
}

/// Converts one interactions streaming event into an [LlmResponse].
LlmResponse? convertInteractionEventToLlmResponse(
  Map<String, Object?> event,
  List<Part> aggregatedParts, {
  required String? interactionId,
  String? fallbackModelVersion,
  Map<int, Part>? fcPartsByIndex,
  InteractionsStreamState? streamState,
}) {
  if (streamState?.hasParseError == true) {
    return null;
  }

  final List<Part> targetParts = streamState?.parts ?? aggregatedParts;
  final Map<int, Part>? targetFcMap =
      streamState?.fcPartsByIndex ?? fcPartsByIndex;

  final String? eventType = _stringValue(
    event['event_type'] ?? event['eventType'],
  );

  if (eventType == null || eventType.isEmpty) {
    if (_looksLikeInteraction(event)) {
      return convertInteractionToLlmResponse(
        event,
        fallbackModelVersion: fallbackModelVersion,
      );
    }
    final Map<String, Object?> interaction = _asMap(event['interaction']);
    if (interaction.isNotEmpty) {
      return convertInteractionToLlmResponse(
        interaction,
        fallbackModelVersion: fallbackModelVersion,
      );
    }
    return null;
  }

  if (eventType == 'step.start') {
    final Map<String, Object?> step = _asMap(event['step']);
    final String? stepType = _stringValue(step['type']);
    if (stepType == 'function_call') {
      final String? name = _stringValue(step['name']);
      if (name != null && name.isNotEmpty) {
        final Part part = Part.fromFunctionCall(
          name: name,
          id: _stringValue(step['id']),
          partialArgs: <Map<String, Object?>>[],
        );
        targetParts.add(part);
        final int? index = _intValue(event['index']);
        if (index != null && targetFcMap != null) {
          targetFcMap[index] = part;
        }
        return LlmResponse(
          modelVersion: fallbackModelVersion,
          content: Content(role: 'model', parts: <Part>[part]),
          partial: true,
          turnComplete: false,
          interactionId: interactionId,
        );
      }
    }
    if (stepType == 'function_result') {
      final int? index = _intValue(event['index']);
      if (index != null && streamState != null) {
        streamState.functionResultStepsByIndex[index] =
            Map<String, Object?>.from(step);
      }
    }
    return null;
  }

  if (eventType == 'step.delta') {
    final Map<String, Object?> metadata = _asMap(event['metadata']);
    final Map<String, Object?> totalUsage = _asMap(
      metadata['total_usage'] ?? metadata['totalUsage'],
    );
    if (totalUsage.isNotEmpty && streamState != null) {
      streamState.totalUsage = totalUsage;
    }

    final Map<String, Object?> delta = _asMap(event['delta']);
    if (delta.isEmpty) {
      return null;
    }
    final String? deltaType = _stringValue(delta['type']);
    if (deltaType == 'arguments_delta') {
      final int? index = _intValue(event['index']);
      final Part? targetPart = _resolveStreamingFunctionCallPart(
        index,
        targetParts,
        targetFcMap,
      );
      if (targetPart == null || targetPart.functionCall == null) {
        developer.log(
          'Interactions streaming converter dropped an arguments delta: step'
          ' index $index has no function-call part; skipping.',
        );
        return null;
      }
      final FunctionCall fc = targetPart.functionCall!;
      final Object? deltaArgs = delta['arguments'];
      if (deltaArgs == null) {
        return null;
      }
      if (fc.partialArgs == null) {
        developer.log(
          'Interactions streaming converter dropped an arguments delta: step'
          ' index $index was already finalized; skipping.',
        );
        return null;
      }
      final String deltaArgStr = deltaArgs.toString();
      final List<Map<String, Object?>> mutablePartialArgs =
          List<Map<String, Object?>>.from(fc.partialArgs!);
      mutablePartialArgs.add(<String, Object?>{'string_value': deltaArgStr});
      fc.partialArgs = mutablePartialArgs;

      final Part chunkPart = Part.fromFunctionCall(
        name: fc.name,
        partialArgs: <Map<String, Object?>>[
          <String, Object?>{'string_value': deltaArgStr},
        ],
      );
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[chunkPart]),
        partial: true,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    if (deltaType == 'text') {
      final String text = _stringValue(delta['text']) ?? '';
      if (text.isEmpty) {
        return null;
      }
      final Part part = Part.text(text);
      _appendTextPart(
        part.copyWith(),
        targetParts,
        streamState,
        _intValue(event['index']),
      );
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[part]),
        partial: true,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    if (deltaType == 'thought_summary') {
      final Object? contentObj = delta['content'];
      final String text = contentObj is Map
          ? (_stringValue(contentObj['text']) ?? '')
          : (_stringValue(delta['text']) ?? _stringValue(contentObj) ?? '');
      if (text.isEmpty) {
        return null;
      }
      final Part part = Part(text: text, thought: true);
      _appendTextPart(
        part.copyWith(),
        targetParts,
        streamState,
        _intValue(event['index']),
      );
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[part]),
        partial: true,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    if (deltaType == 'thought_signature') {
      final List<int>? thoughtSignature = _decodeThoughtSignature(
        delta['signature'] ?? delta['thought_signature'],
      );
      if (thoughtSignature != null && thoughtSignature.isNotEmpty) {
        targetParts.add(Part(thought: true, thoughtSignature: thoughtSignature));
      }
      return null;
    }
    if (deltaType == 'image' ||
        deltaType == 'audio' ||
        deltaType == 'video' ||
        deltaType == 'document') {
      final Part? part = convertInteractionOutputToPart(delta);
      if (part == null) {
        return null;
      }
      targetParts.add(part.copyWith());
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[part]),
        partial: false,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    if (deltaType == 'function_result') {
      final int? index = _intValue(event['index']);
      final Map<String, Object?>? step = index != null
          ? streamState?.functionResultStepsByIndex[index]
          : null;
      String? callId = _stringValue(step?['call_id'] ?? step?['callId']);
      // Older servers may send call_id directly on the delta.
      callId ??= _stringValue(delta['call_id'] ?? delta['callId']);
      final String name =
          _stringValue(delta['name']) ?? _stringValue(step?['name']) ?? '';
      final Part part = Part.fromFunctionResponse(
        id: callId ?? '',
        name: name,
        response: _coerceFunctionResult(delta['result']),
      );
      targetParts.add(part.copyWith());
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[part]),
        partial: true,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    if (deltaType == 'code_execution_call' ||
        deltaType == 'code_execution_result' ||
        deltaType == 'google_search_call' ||
        deltaType == 'google_search_result' ||
        deltaType == 'url_context_call' ||
        deltaType == 'url_context_result') {
      final Part? part = convertInteractionOutputToPart(delta);
      if (part != null) {
        targetParts.add(part.copyWith());
      }
      return null;
    }
    return null;
  }

  if (eventType == 'step.stop') {
    final int? index = _intValue(event['index']);
    final Part? targetPart = _resolveStreamingFunctionCallPart(
      index,
      targetParts,
      targetFcMap,
    );
    if (targetPart != null && targetPart.functionCall != null) {
      final FunctionCall fc = targetPart.functionCall!;
      if (fc.partialArgs != null) {
        final String argStr = fc.partialArgs!
            .map(
              (Map<String, Object?> pa) =>
                  (pa['string_value'] ?? '').toString(),
            )
            .join();
        Map<String, dynamic> args = <String, dynamic>{};
        if (argStr.isNotEmpty) {
          String? parseError;
          try {
            final Object? decoded = jsonDecode(argStr);
            if (decoded is Map) {
              args = Map<String, dynamic>.from(decoded);
            } else {
              parseError =
                  'expected JSON object, got ${decoded.runtimeType}';
            }
          } catch (e) {
            parseError = '$e';
          }
          if (parseError != null) {
            developer.log(
              'Failed to parse function call args: $parseError. arg_str: $argStr',
            );
            targetParts.removeWhere((Part p) => identical(p, targetPart));
            targetFcMap?.removeWhere(
              (int _, Part p) => identical(p, targetPart),
            );
            streamState?.hasParseError = true;
            return LlmResponse(
              modelVersion: fallbackModelVersion,
              errorCode: 'JSON_PARSE_ERROR',
              errorMessage: 'Failed to parse function call arguments',
              turnComplete: true,
              finishReason: 'STOP',
              interactionId: interactionId,
            );
          }
        }
        fc.args = args;
        fc.partialArgs = null;
      }
    }
    return null;
  }

  if (eventType == 'content.delta') {
    final Map<String, Object?> delta = _asMap(event['delta']);
    if (delta.isEmpty) {
      return null;
    }
    final String? deltaType = _stringValue(delta['type']);
    if (deltaType == 'text') {
      final String text = _stringValue(delta['text']) ?? '';
      if (text.isEmpty) {
        return null;
      }
      final Part part = Part.text(text);
      _appendTextPart(
        part.copyWith(),
        targetParts,
        streamState,
        _intValue(event['index']),
      );
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[part]),
        partial: true,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    if (deltaType == 'thought_summary') {
      final Object? contentObj = delta['content'];
      final String text = contentObj is Map
          ? (_stringValue(contentObj['text']) ?? '')
          : (_stringValue(delta['text']) ?? _stringValue(contentObj) ?? '');
      if (text.isEmpty) {
        return null;
      }
      final Part part = Part(text: text, thought: true);
      _appendTextPart(
        part.copyWith(),
        targetParts,
        streamState,
        _intValue(event['index']),
      );
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[part]),
        partial: true,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    if (deltaType == 'thought_signature') {
      final List<int>? thoughtSignature = _decodeThoughtSignature(
        delta['signature'] ?? delta['thought_signature'],
      );
      if (thoughtSignature != null && thoughtSignature.isNotEmpty) {
        targetParts.add(Part(thought: true, thoughtSignature: thoughtSignature));
      }
      return null;
    }
    if (deltaType == 'function_call') {
      final Part? part = convertInteractionOutputToPart(delta);
      if (part != null) {
        targetParts.add(part.copyWith());
      }
      // Interaction ID can arrive later, so only include in final aggregate.
      return null;
    }
    if (deltaType == 'image' ||
        deltaType == 'audio' ||
        deltaType == 'video' ||
        deltaType == 'document') {
      final Part? part = convertInteractionOutputToPart(delta);
      if (part == null) {
        return null;
      }
      targetParts.add(part.copyWith());
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: Content(role: 'model', parts: <Part>[part]),
        partial: false,
        turnComplete: false,
        interactionId: interactionId,
      );
    }
    return null;
  }

  if (eventType == 'content.stop') {
    if (targetParts.isEmpty) {
      return null;
    }
    final List<Part> flushedParts = _coalesceTextParts(
      targetParts,
      streamState,
    );
    targetParts.clear();
    streamState?.textPartStepIndex.clear();
    return LlmResponse(
      modelVersion: fallbackModelVersion,
      content: Content(
        role: 'model',
        parts: flushedParts,
      ),
      partial: false,
      turnComplete: false,
      interactionId: interactionId,
    );
  }

  if (eventType == 'interaction' ||
      eventType == 'interaction.complete' ||
      eventType == 'interaction.completed') {
    final Map<String, Object?> interaction = _asMap(event['interaction']);
    final Map<String, Object?> targetInteraction = interaction.isNotEmpty
        ? interaction
        : event;
    final String? envId =
        _stringValue(targetInteraction['environment_id']) ??
        _stringValue(targetInteraction['environmentId']);
    final String status = _stringValue(targetInteraction['status']) ?? '';
    final String? finishReason = _finishedTurnReason(status);
    if (finishReason != null && targetParts.isNotEmpty) {
      final List<Part> copiedParts = _coalesceTextParts(
        targetParts,
        streamState,
      );
      final (String? errorCode, String? errorMessage) = _maxTokensError(
        finishReason,
        copiedParts,
      );
      return LlmResponse(
        modelVersion:
            _stringValue(targetInteraction['model']) ?? fallbackModelVersion,
        content: Content(role: 'model', parts: copiedParts),
        usageMetadata:
            _buildUsageMetadata(_asMap(targetInteraction['usage'])) ??
            _buildUsageMetadata(streamState?.totalUsage),
        partial: false,
        turnComplete: true,
        finishReason: finishReason,
        errorCode: errorCode,
        errorMessage: errorMessage,
        interactionId:
            _stringValue(targetInteraction['id']) ?? interactionId,
        environmentId: envId,
      );
    }
    if (streamState?.hasStatusError == true &&
        _unsuccessfulInteractionStatuses.contains(status)) {
      return null;
    }
    if (finishReason == null &&
        targetParts.isNotEmpty &&
        !_unsuccessfulInteractionStatuses.contains(status)) {
      _logWarning(
        'Interactions streaming converter discarded ${targetParts.length} '
        'streamed part(s): interaction $interactionId completed with status '
        "'$status'.",
      );
      targetParts.clear();
      streamState?.textPartStepIndex.clear();
    }
    final LlmResponse response = convertInteractionToLlmResponse(
      targetInteraction,
      fallbackModelVersion: fallbackModelVersion,
    );
    response.usageMetadata ??= _buildUsageMetadata(streamState?.totalUsage);
    response.interactionId ??= interactionId;
    response.environmentId ??= envId;
    return response;
  }

  if (eventType == 'interaction.status_update') {
    final String status = _stringValue(event['status']) ?? '';
    if (status == 'completed' || status == 'requires_action') {
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        content: targetParts.isEmpty
            ? null
            : Content(
                role: 'model',
                parts: _coalesceTextParts(targetParts, streamState),
              ),
        usageMetadata: _buildUsageMetadata(streamState?.totalUsage),
        partial: false,
        turnComplete: true,
        finishReason: 'STOP',
        interactionId: interactionId,
      );
    }
    if (_unsuccessfulInteractionStatuses.contains(status)) {
      streamState?.hasStatusError = true;
      final (String errorCode, String errorMessage) =
          _interactionErrorCodeAndMessage(event, status: status);
      return LlmResponse(
        modelVersion: fallbackModelVersion,
        usageMetadata:
            _buildUsageMetadata(_asMap(event['usage'])) ??
            _buildUsageMetadata(streamState?.totalUsage),
        errorCode: errorCode,
        errorMessage: errorMessage,
        turnComplete: true,
        interactionId: interactionId,
      );
    }
    return null;
  }

  if (eventType == 'error') {
    final Map<String, Object?> errorMap = _asMap(event['error']);
    return LlmResponse(
      modelVersion: fallbackModelVersion,
      errorCode:
          _stringValue(errorMap['code']) ??
          _stringValue(event['code']) ??
          'UNKNOWN_ERROR',
      errorMessage:
          _stringValue(errorMap['message']) ??
          _stringValue(event['message']) ??
          'Unknown error.',
      turnComplete: true,
      interactionId: interactionId,
    );
  }

  return null;
}

const int _maxLoggedTextChars = 300;

String _truncateForLog(String text, {int limit = _maxLoggedTextChars}) {
  if (text.length <= limit) {
    return text;
  }
  return '${text.substring(0, limit)}...';
}

/// Formats a debug log block for a non-streaming Interactions API [interaction].
///
/// Supports both legacy `outputs` (`text`, `function_call`, etc.) and newer
/// `steps` entries including `model_output` content lists. Text values longer
/// than 300 characters are truncated with `...`.
String buildInteractionsResponseLog(Map<String, Object?> interaction) {
  final String id = _stringValue(interaction['id']) ?? 'unknown';
  final String status = _stringValue(interaction['status']) ?? 'unknown';
  final List<String> lines = <String>[
    'Interactions Response [id: $id, status: $status]:',
  ];
  final List<Object?> rawOutputs = _asList(interaction['outputs']);
  final List<Object?> outputs = rawOutputs.isNotEmpty
      ? rawOutputs
      : _asList(interaction['steps']);

  for (final Object? rawOutput in outputs) {
    if (rawOutput is! Map) {
      continue;
    }
    final Map<String, Object?> output = _asMap(rawOutput);
    final String outputType = _stringValue(output['type']) ?? 'unknown';
    if (outputType == 'text') {
      lines.add(
        '  text: "${_truncateForLog(_stringValue(output['text']) ?? '')}"',
      );
    } else if (outputType == 'function_call') {
      final String name = _stringValue(output['name']) ?? 'unknown';
      final Object args = output['arguments'] ?? const <String, Object?>{};
      lines.add('  function_call: $name($args)');
    } else if (outputType == 'model_output') {
      for (final Object? rawContent in _asList(output['content'])) {
        if (rawContent is! Map) {
          continue;
        }
        final Map<String, Object?> content = _asMap(rawContent);
        final String contentType = _stringValue(content['type']) ?? 'unknown';
        if (contentType == 'text') {
          lines.add(
            '  text: "${_truncateForLog(_stringValue(content['text']) ?? '')}"',
          );
        } else {
          lines.add('  $contentType: ...');
        }
      }
    } else {
      lines.add('  $outputType: ...');
    }
  }
  return lines.join('\n');
}

/// Formats a concise debug log line for a streamed Interactions SSE [event].
///
/// Lifecycle events (`interaction.completed`, `interaction.requires_action`,
/// `interaction.status_update`) include their status from either the nested
/// `interaction` object or the top level. Error events (`error`,
/// `interaction.error`) include `code` and `message` from either the nested
/// `error` object or the top level.
String buildInteractionsEventLog(Map<String, Object?> event) {
  final String eventType =
      _stringValue(event['event_type']) ??
      _stringValue(event['type']) ??
      'unknown';
  final List<String> details = <String>[];

  if (eventType == 'content.delta' || eventType == 'step.delta') {
    final Map<String, Object?> delta = _asMap(event['delta']);
    final String deltaType = _stringValue(delta['type']) ?? 'unknown';
    if (deltaType == 'text') {
      final String rawText = _stringValue(delta['text']) ?? '';
      final String preview = rawText.length > 60
          ? '${rawText.substring(0, 60)}...'
          : rawText;
      details.add('text: "$preview"');
    } else {
      details.add('$deltaType: ...');
    }
  } else if (eventType == 'interaction.completed' ||
      eventType == 'interaction.requires_action' ||
      eventType == 'interaction.status_update') {
    final Map<String, Object?> interaction = _asMap(event['interaction']);
    final String status =
        _stringValue(interaction['status']) ??
        _stringValue(event['status']) ??
        'unknown';
    details.add('status: $status');
  } else if (eventType == 'error' || eventType == 'interaction.error') {
    final Map<String, Object?> error = _asMap(event['error']);
    final String code =
        _stringValue(error['code']) ??
        _stringValue(event['code']) ??
        'unknown';
    final String message =
        _stringValue(error['message']) ??
        _stringValue(event['message']) ??
        'unknown';
    details.add('error: $code - $message');
  }

  return details.isEmpty
      ? 'Interactions event [$eventType]'
      : 'Interactions event [$eventType]: ${details.join(', ')}';
}

Map<String, Object?> _dropEchoedInputSteps(Map<String, Object?> interaction) {
  final Object? rawSteps = interaction['steps'];
  if (rawSteps is! List || rawSteps.isEmpty) {
    return interaction;
  }
  int lastInput = -1;
  for (int i = 0; i < rawSteps.length; i += 1) {
    final Object? step = rawSteps[i];
    if (step is Map) {
      final String? stepType = _stringValue(step['type'])?.toLowerCase();
      if (stepType == 'user_input' || stepType == 'function_result') {
        lastInput = i;
      }
    }
  }
  if (lastInput < 0) {
    return interaction;
  }
  return <String, Object?>{
    ...interaction,
    'steps': rawSteps.sublist(lastInput + 1),
  };
}

/// Generates model responses through the Gemini interactions API pathway.
///
/// When [invoker] is provided, this delegates to [invoker] instead of issuing
/// HTTP requests through [restTransport].
Stream<LlmResponse> generateContentViaInteractions({
  required LlmRequest llmRequest,
  required bool stream,
  Stream<LlmResponse> Function(LlmRequest request, {required bool stream})?
  invoker,
  GeminiRestTransport? restTransport,
  String? apiKey,
  String? baseUrl,
  String apiVersion = 'v1beta',
  Map<String, String>? headers,
  HttpRetryOptions? retryOptions,
  bool excludeRuntimeTag = false,
  Map<String, String>? environment,
}) async* {
  if (invoker != null) {
    yield* invoker(llmRequest, stream: stream);
    return;
  }
  if (restTransport == null) {
    throw ArgumentError(
      'restTransport is required when interactions invoker is not provided.',
    );
  }
  if (apiKey == null || apiKey.isEmpty) {
    throw ArgumentError(
      'apiKey is required when interactions invoker is not provided.',
    );
  }
  final String? model = llmRequest.model;
  if (model == null || model.isEmpty) {
    throw ArgumentError('llmRequest.model must be set for interactions API.');
  }

  final String? previousInteractionId = llmRequest.previousInteractionId;
  List<Content> contents = llmRequest.contents;
  if ((previousInteractionId ?? '').isNotEmpty && contents.isNotEmpty) {
    contents = getLatestUserContents(contents);
  }

  final List<Map<String, Object?>> inputTurns = convertContentsToTurns(
    contents,
  );
  final List<Map<String, Object?>> interactionTools =
      convertToolsConfigToInteractionsFormat(llmRequest.config);
  final String systemInstruction =
      extractSystemInstruction(llmRequest.config) ?? '';
  final Map<String, Object?> generationConfig = buildGenerationConfig(
    llmRequest.config,
  );

  final String? serviceTier = llmRequest.serviceTier;
  final Map<String, Object?> payload = <String, Object?>{
    'model': model,
    'input': inputTurns,
    'stream': stream,
    if (systemInstruction.isNotEmpty) 'system_instruction': systemInstruction,
    if (interactionTools.isNotEmpty) 'tools': interactionTools,
    if (generationConfig.isNotEmpty) 'generation_config': generationConfig,
    if (previousInteractionId case final String id when id.isNotEmpty)
      'previous_interaction_id': id,
    if (serviceTier != null && serviceTier.isNotEmpty) ...<String, Object?>{
      'service_tier': serviceTier,
      if (serviceTier == 'deferred') 'background': true,
    },
  };

  final Map<String, String> effectiveHeaders = mergeTrackingHeaders(
    headers ?? llmRequest.config.httpOptions?.headers,
    excludeRuntimeTag: excludeRuntimeTag,
    environment: environment,
  );

  if (stream) {
    final InteractionsStreamState streamState = InteractionsStreamState();
    final List<Part> aggregatedParts = streamState.parts;
    final Map<int, Part> fcPartsByIndex = streamState.fcPartsByIndex;
    String? currentInteractionId;
    String? currentEnvironmentId;
    bool emittedTerminal = false;
    await for (final Map<String, Object?> event
        in restTransport.streamCreateInteraction(
          apiKey: apiKey,
          payload: payload,
          baseUrl: baseUrl,
          apiVersion: apiVersion,
          headers: effectiveHeaders,
          retryOptions: retryOptions,
        )) {
      currentInteractionId ??=
          _stringValue(event['id']) ??
          _stringValue(event['interaction_id']) ??
          _stringValue(event['interactionId']) ??
          _stringValue(_asMap(event['interaction'])['id']);
      currentEnvironmentId ??=
          _stringValue(event['environment_id']) ??
          _stringValue(event['environmentId']) ??
          _stringValue(_asMap(event['interaction'])['environment_id']) ??
          _stringValue(_asMap(event['interaction'])['environmentId']);

      assert(() {
        developer.log(
          buildInteractionsEventLog(event),
          name: 'adk_dart.models.interactions_utils',
        );
        return true;
      }());
      final LlmResponse? response = convertInteractionEventToLlmResponse(
        event,
        aggregatedParts,
        fcPartsByIndex: fcPartsByIndex,
        streamState: streamState,
        interactionId: currentInteractionId,
        fallbackModelVersion: model,
      );
      if (response == null) {
        continue;
      }
      response.interactionId ??= currentInteractionId;
      response.environmentId ??= currentEnvironmentId;
      currentInteractionId ??= response.interactionId;
      emittedTerminal =
          emittedTerminal ||
          response.turnComplete == true ||
          response.errorCode != null;
      yield response;
    }

    if (!emittedTerminal && aggregatedParts.isNotEmpty) {
      yield LlmResponse(
        modelVersion: model,
        content: Content(
          role: 'model',
          parts: _coalesceTextParts(aggregatedParts, streamState),
        ),
        usageMetadata: _buildUsageMetadata(streamState.totalUsage),
        partial: false,
        turnComplete: true,
        finishReason: 'STOP',
        interactionId: currentInteractionId,
      );
    }
    return;
  }

  Map<String, Object?> interaction = await restTransport.createInteraction(
    apiKey: apiKey,
    payload: payload,
    baseUrl: baseUrl,
    apiVersion: apiVersion,
    headers: effectiveHeaders,
    retryOptions: retryOptions,
  );
  const Set<String> pendingStatuses = <String>{'in_progress', 'queued'};
  String status = _stringValue(interaction['status']) ?? '';
  final String? interactionId =
      _stringValue(interaction['id']) ??
      _stringValue(interaction['interaction_id']) ??
      _stringValue(interaction['interactionId']);
  if (pendingStatuses.contains(status) &&
      (interactionId == null || interactionId.isEmpty)) {
    throw StateError(
      'Pending interaction with status "$status" is missing an interaction id.',
    );
  }
  bool polled = false;
  int pollAttempt = 0;
  int consecutiveErrors = 0;
  const int maxConsecutiveErrors = 3;
  while (pendingStatuses.contains(status) &&
      interactionId != null &&
      interactionId.isNotEmpty) {
    polled = true;
    final int backoffMs = (1000 * (1 << pollAttempt)).clamp(1000, 16000);
    await Future<void>.delayed(Duration(milliseconds: backoffMs));
    pollAttempt += 1;
    try {
      interaction = await restTransport.getInteraction(
        apiKey: apiKey,
        interactionId: interactionId,
        baseUrl: baseUrl,
        apiVersion: baseUrl == null ? apiVersion : apiVersion,
        headers: effectiveHeaders,
        retryOptions: retryOptions,
      );
      consecutiveErrors = 0;
      status = _stringValue(interaction['status']) ?? '';
    } catch (_) {
      consecutiveErrors += 1;
      if (consecutiveErrors >= maxConsecutiveErrors) {
        rethrow;
      }
    }
  }
  if (polled) {
    interaction = _dropEchoedInputSteps(interaction);
  }
  assert(() {
    developer.log(
      buildInteractionsResponseLog(interaction),
      name: 'adk_dart.models.interactions_utils',
    );
    return true;
  }());
  final LlmResponse response = convertInteractionToLlmResponse(
    interaction,
    fallbackModelVersion: model,
  );
  response.environmentId ??=
      _stringValue(interaction['environment_id']) ??
      _stringValue(interaction['environmentId']);
  yield response;
}

String _contentTypeFromMimeType(String? mimeType) {
  final String value = (mimeType ?? '').toLowerCase();
  if (value.startsWith('image/')) {
    return 'image';
  }
  if (value.startsWith('audio/')) {
    return 'audio';
  }
  if (value.startsWith('video/')) {
    return 'video';
  }
  return 'document';
}

bool _looksLikeInteraction(Map<String, Object?> value) {
  return value.containsKey('status') || value.containsKey('outputs');
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return const <String, Object?>{};
}

List<Object?> _asList(Object? value) {
  if (value is List) {
    return value.cast<Object?>();
  }
  return const <Object?>[];
}

String? _stringValue(Object? value) {
  if (value == null) {
    return null;
  }
  final String text = '$value';
  if (text.isEmpty) {
    return null;
  }
  return text;
}

int? _intValue(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}

List<int>? _decodeBytes(Object? value) {
  if (value is List<int>) {
    return List<int>.from(value);
  }
  if (value is List) {
    final List<int> bytes = <int>[];
    for (final Object? item in value) {
      if (item is num) {
        bytes.add(item.toInt());
      }
    }
    return bytes.isEmpty ? null : bytes;
  }
  if (value is String && value.isNotEmpty) {
    try {
      return base64Decode(value);
    } catch (_) {
      return utf8.encode(value);
    }
  }
  return null;
}

List<int>? _decodeThoughtSignature(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is List<int>) {
    return List<int>.from(value);
  }
  if (value is List) {
    final List<int> bytes = <int>[];
    for (final Object? item in value) {
      if (item is num) {
        bytes.add(item.toInt());
      }
    }
    return bytes.isEmpty ? null : bytes;
  }
  final String? encoded = _stringValue(value);
  if (encoded == null || encoded.isEmpty) {
    return null;
  }
  try {
    return base64Decode(encoded);
  } catch (_) {
    try {
      return base64Url.decode(base64Url.normalize(encoded));
    } catch (_) {
      return null;
    }
  }
}

JsonMap _coerceFunctionResult(Object? value) {
  if (value is JsonMap) {
    return Map<String, dynamic>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  if (value is String) {
    try {
      final Object? decoded = jsonDecode(value);
      if (decoded is Map) {
        return decoded.map(
          (Object? key, Object? item) => MapEntry('$key', item),
        );
      }
    } catch (_) {
      return <String, dynamic>{'result': value};
    }
    return <String, dynamic>{'result': value};
  }
  if (value == null) {
    return const <String, dynamic>{};
  }
  return <String, dynamic>{'result': value};
}
