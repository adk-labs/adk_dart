/// Helpers for filtering and validating user-supplied A2A message parts.
library;

import '../../flows/llm_flows/_fencing.dart';
import '../../types/content.dart';

const String _thoughtSignatureMetadataKey = 'adk_thought_signature';

/// Error thrown when an A2A request carries a part that a caller may not send.
class DisallowedUserPartError extends FormatException {
  /// Creates a disallowed-user-part error with [message].
  const DisallowedUserPartError(super.message);
}

String? _extractCodeField(Object? payload, String key) {
  if (payload is Map) {
    final Object? value = payload[key];
    return value?.toString();
  }
  try {
    final dynamic dyn = payload;
    final Object? value = key == 'code' ? dyn.code : dyn.output;
    return value?.toString();
  } catch (_) {
    return null;
  }
}

Part? _codePartAsText(Part part) {
  final String label;
  final String? content;
  if (part.executableCode != null) {
    label = 'Executed code';
    content = _extractCodeField(part.executableCode, 'code');
  } else if (part.codeExecutionResult != null) {
    label = 'Code execution result';
    content = _extractCodeField(part.codeExecutionResult, 'output');
  } else {
    return null;
  }
  return Part.text('$label:\n${quoteUntrusted(content ?? '')}');
}

Part? _withoutThoughtSignature(Part part) {
  final Map<String, Object?> metadata =
      part.partMetadata ?? const <String, Object?>{};
  if (part.thoughtSignature == null &&
      !metadata.containsKey(_thoughtSignatureMetadataKey)) {
    return part;
  }
  final bool hasPayload =
      (part.text != null && part.text!.isNotEmpty) ||
      part.inlineData != null ||
      part.fileData != null ||
      part.functionResponse != null;
  if (!hasPayload) {
    return null;
  }
  final Map<String, Object?> remaining = <String, Object?>{
    for (final MapEntry<String, Object?> entry in metadata.entries)
      if (entry.key != _thoughtSignatureMetadataKey) entry.key: entry.value,
  };
  return part.copyWith(
    thoughtSignature: null,
    partMetadata: remaining.isEmpty ? null : remaining,
  );
}

/// Returns the parts a caller may contribute to a user message.
///
/// Thoughts, thought signatures, and code execution parts are produced by a
/// model, so a caller's copies are dropped or reduced to text.
///
/// Throws [DisallowedUserPartError] if any part contains a [FunctionCall].
List<Part> toUserParts(List<Part> parts) {
  final bool hasFunctionResponse = parts.any(
    (Part part) => part.functionResponse != null,
  );
  final List<Part> userParts = <Part>[];
  for (final Part part in parts) {
    if (part.functionCall != null) {
      throw const DisallowedUserPartError(
        'A2A request cannot contain a function call',
      );
    }
    if (part.thought) {
      continue;
    }
    final Part? codeText = _codePartAsText(part);
    if (codeText != null) {
      if (!hasFunctionResponse) {
        userParts.add(codeText);
      }
      continue;
    }
    final Part? userPart = _withoutThoughtSignature(part);
    if (userPart != null) {
      userParts.add(userPart);
    }
  }
  return userParts;
}
