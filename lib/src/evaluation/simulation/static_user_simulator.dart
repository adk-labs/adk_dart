/// Static conversation simulator for deterministic evaluation.
library;

import 'dart:convert';

import '../../events/event.dart';
import '../../types/content.dart';
import '../eval_case.dart';
import '../eval_config.dart';
import '../evaluator.dart';
import 'user_simulator.dart';

/// Static list of expected user-side invocations.
typedef StaticConversation = List<Invocation>;

/// Replays a fixed conversation as simulator output.
class StaticUserSimulator extends UserSimulator<BaseUserSimulatorConfig> {
  /// Creates a simulator that replays [staticConversation] in order.
  StaticUserSimulator({required this.staticConversation})
    : _invocationIdx = 0,
      super(
        config: BaseUserSimulatorConfig(),
        configDecoder: (BaseUserSimulatorConfig config) => config,
      );

  /// Ordered scripted user invocations.
  final StaticConversation staticConversation;
  int _invocationIdx;

  /// Returns the next scripted user message, or stop when exhausted.
  @override
  Future<NextUserMessage> getNextUserMessage(List<Event> events) async {
    if (_invocationIdx >= staticConversation.length) {
      return NextUserMessage(status: Status.stopSignalDetected);
    }
    final Invocation invocation = staticConversation[_invocationIdx];
    _invocationIdx += 1;
    return NextUserMessage(
      status: Status.success,
      userMessage: _contentFromEvalJson(invocation.userContent),
    );
  }

  /// Returns `null` because static simulation does not provide extra scoring.
  @override
  Evaluator? getSimulationEvaluator() => null;
}

Content _contentFromEvalJson(Map<String, Object?> content) {
  final List<Part> parts = <Part>[];
  if (content['parts'] is List) {
    for (final Object? rawPart in content['parts']! as List<Object?>) {
      if (rawPart is! Map) {
        continue;
      }
      final Map<String, Object?> part = rawPart.map(
        (Object? key, Object? value) =>
            MapEntry<String, Object?>(key.toString(), value),
      );
      final String? text = part['text'] as String?;
      if (text != null) {
        parts.add(
          Part.text(text, thought: (part['thought'] as bool?) ?? false),
        );
        continue;
      }
      final Object? rawFunctionCall =
          part['function_call'] ?? part['functionCall'];
      if (rawFunctionCall is Map) {
        final Map<String, Object?> functionCall = rawFunctionCall.map(
          (Object? key, Object? value) =>
              MapEntry<String, Object?>(key.toString(), value),
        );
        parts.add(
          Part.fromFunctionCall(
            name: (functionCall['name'] ?? '').toString(),
            args: (functionCall['args'] is Map)
                ? (functionCall['args'] as Map).cast<String, dynamic>()
                : <String, dynamic>{},
            id: functionCall['id']?.toString(),
          ),
        );
        continue;
      }
      final Object? rawFunctionResponse =
          part['function_response'] ?? part['functionResponse'];
      if (rawFunctionResponse is Map) {
        final Map<String, Object?> functionResponse = rawFunctionResponse.map(
          (Object? key, Object? value) =>
              MapEntry<String, Object?>(key.toString(), value),
        );
        parts.add(
          Part.fromFunctionResponse(
            name: (functionResponse['name'] ?? '').toString(),
            response: (functionResponse['response'] is Map)
                ? (functionResponse['response'] as Map).cast<String, dynamic>()
                : <String, dynamic>{},
            id: functionResponse['id']?.toString(),
          ),
        );
        continue;
      }
      final Object? rawInlineData = part['inline_data'] ?? part['inlineData'];
      if (rawInlineData is Map) {
        final Map<String, Object?> inlineData = rawInlineData.map(
          (Object? key, Object? value) =>
              MapEntry<String, Object?>(key.toString(), value),
        );
        final Object? data = inlineData['data'];
        if (data is String) {
          parts.add(
            Part.fromInlineData(
              mimeType:
                  (inlineData['mime_type'] ?? inlineData['mimeType'] ?? '')
                      .toString(),
              data: base64Decode(data),
            ),
          );
        } else if (data is List<int>) {
          parts.add(
            Part.fromInlineData(
              mimeType:
                  (inlineData['mime_type'] ?? inlineData['mimeType'] ?? '')
                      .toString(),
              data: data,
            ),
          );
        }
        continue;
      }
      final Object? rawFileData = part['file_data'] ?? part['fileData'];
      if (rawFileData is Map) {
        final Map<String, Object?> fileData = rawFileData.map(
          (Object? key, Object? value) =>
              MapEntry<String, Object?>(key.toString(), value),
        );
        parts.add(
          Part.fromFileData(
            fileUri:
                (fileData['file_uri'] ?? fileData['fileUri'] ?? '').toString(),
            mimeType:
                (fileData['mime_type'] ?? fileData['mimeType']) as String?,
          ),
        );
      }
    }
  }
  return Content(role: content['role'] as String?, parts: parts);
}
