/// Plugin hooks and implementations for ADK runtime pipelines.
library;

import 'dart:io';

import '../agents/callback_context.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../types/content.dart';
import 'base_plugin.dart';

int _adjustSplitIndexToAvoidOrphanedFunctionResponses(
  List<Content> contents,
  int splitIndex,
) {
  final Set<String> neededCallIds = <String>{};

  for (int i = contents.length - 1; i >= 0; i -= 1) {
    final List<Part> parts = contents[i].parts;
    for (int j = parts.length - 1; j >= 0; j -= 1) {
      final Part part = parts[j];
      final String? responseId = part.functionResponse?.id;
      if (responseId != null && responseId.isNotEmpty) {
        neededCallIds.add(responseId);
      }
      final String? callId = part.functionCall?.id;
      if (callId != null && callId.isNotEmpty) {
        neededCallIds.remove(callId);
      }
    }

    if (i <= splitIndex && neededCallIds.isEmpty) {
      return i;
    }
  }

  return 0;
}

bool _isFunctionResponseContent(Content content) {
  return content.parts.any((Part part) => part.functionResponse != null);
}

bool _isHumanUserContent(Content content) {
  return content.role == 'user' && !_isFunctionResponseContent(content);
}

List<int> _getInvocationStartIndices(
  List<Content> contents, {
  LlmRequest? llmRequest,
}) {
  final List<int> indices = <int>[];
  bool previousWasHumanUser = false;

  for (int i = 0; i < contents.length; i += 1) {
    if (llmRequest != null &&
        isTransientUserContent(llmRequest, contents[i])) {
      continue;
    }
    final bool isHumanUser = _isHumanUserContent(contents[i]);
    if (isHumanUser && !previousWasHumanUser) {
      indices.add(i);
    }
    previousWasHumanUser = isHumanUser;
  }
  return indices;
}

/// Trims retained context while preserving function-call/response integrity.
class ContextFilterPlugin extends BasePlugin {
  /// Creates a context filter plugin.
  ContextFilterPlugin({
    int? numInvocationsToKeep,
    List<Content> Function(List<Content> contents)? customFilter,
    super.name = 'context_filter_plugin',
    int removeAmount = 1,
  }) : _numInvocationsToKeep = numInvocationsToKeep,
       _customFilter = customFilter,
       _removeAmount = removeAmount {
    if (_removeAmount < 1) {
      throw ArgumentError.value(
        _removeAmount,
        'removeAmount',
        'removeAmount must be at least 1',
      );
    }
  }

  final int? _numInvocationsToKeep;
  final List<Content> Function(List<Content> contents)? _customFilter;
  final int _removeAmount;

  /// Applies configured filtering to [llmRequest] contents.
  @override
  Future<LlmResponse?> beforeModelCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
  }) async {
    try {
      List<Content> contents = llmRequest.contents;

      final int? keep = _numInvocationsToKeep;
      if (keep != null && keep > 0) {
        final List<int> invocationStartIndices = _getInvocationStartIndices(
          contents,
          llmRequest: llmRequest,
        );
        if (invocationStartIndices.length >= keep + _removeAmount) {
          int splitIndex =
              invocationStartIndices[invocationStartIndices.length - keep];
          splitIndex = _adjustSplitIndexToAvoidOrphanedFunctionResponses(
            contents,
            splitIndex,
          );
          while (splitIndex > 0 &&
              isTransientUserContent(llmRequest, contents[splitIndex - 1])) {
            splitIndex -= 1;
          }
          contents = contents.sublist(splitIndex);
        }
      }

      if (_customFilter != null) {
        contents = _customFilter(contents);
      }

      llmRequest.contents = contents;
    } catch (error) {
      stderr.writeln('Failed to reduce context for request: $error');
    }

    return null;
  }
}
