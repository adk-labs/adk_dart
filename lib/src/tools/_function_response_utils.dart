/// Helpers for locating a tool's own function responses inside [LlmRequest].
library;

import '../models/llm_request.dart';
import '../types/content.dart';

/// Returns the [FunctionResponse] parts named [name] from the latest
/// non-transient, non-tool-appended content in [llmRequest].
List<FunctionResponse> findFunctionResponses(
  LlmRequest llmRequest, {
  required String name,
}) {
  Content? content;
  for (int i = llmRequest.contents.length - 1; i >= 0; i -= 1) {
    final Content candidate = llmRequest.contents[i];
    if (isTransientUserContent(llmRequest, candidate) ||
        isToolAppendedContent(llmRequest, candidate)) {
      continue;
    }
    content = candidate;
    break;
  }
  if (content == null || content.parts.isEmpty) {
    return const <FunctionResponse>[];
  }
  return <FunctionResponse>[
    for (final Part part in content.parts)
      if (part.functionResponse != null &&
          part.functionResponse!.name == name)
        part.functionResponse!,
  ];
}
