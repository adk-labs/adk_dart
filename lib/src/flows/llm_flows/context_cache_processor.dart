/// LLM flow pipeline components and processors.
library;

import '../../agents/invocation_context.dart';
import '../../events/event.dart';
import '../../models/cache_metadata.dart';
import '../../models/llm_request.dart';
import 'base_llm_flow.dart';

/// Enables context-cache config and cache metadata reuse on requests.
class ContextCacheRequestProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'context_cache';

  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final Object? cacheConfig = invocationContext.contextCacheConfig;
    if (cacheConfig == null) {
      return;
    }

    llmRequest.cacheConfig = cacheConfig;

    final (Object? cacheMetadata, int? previousTokenCount) = _findCacheInfo(
      invocationContext,
      invocationContext.agent.name,
      invocationContext.invocationId,
    );

    if (cacheMetadata != null) {
      llmRequest.cacheMetadata = cacheMetadata;
    }
    if (previousTokenCount != null) {
      llmRequest.cacheableContentsTokenCount = previousTokenCount;
    }
  }
}

(Object?, int?) _findCacheInfo(
  InvocationContext invocationContext,
  String agentName,
  String currentInvocationId,
) {
  Object? cacheMetadata;
  int? previousTokenCount;

  final List<Event> events = invocationContext.session.events;
  for (int i = events.length - 1; i >= 0; i -= 1) {
    final Event event = events[i];
    if (event.author != agentName) {
      continue;
    }

    if (cacheMetadata == null && event.cacheMetadata != null) {
      final Object rawMeta = event.cacheMetadata!;
      if (rawMeta is CacheMetadata) {
        if (event.invocationId.isNotEmpty &&
            event.invocationId != currentInvocationId &&
            rawMeta.cacheName != null) {
          final int? invocationsUsed = rawMeta.invocationsUsed;
          if (invocationsUsed == null) {
            throw StateError(
              'Active cache metadata must include invocationsUsed.',
            );
          }
          cacheMetadata = rawMeta.copyWith(
            invocationsUsed: invocationsUsed + 1,
          );
        } else {
          cacheMetadata = rawMeta.copyWith();
        }
      } else if (rawMeta is Map) {
        final Map<String, dynamic> copied = Map<String, dynamic>.from(
          rawMeta.cast<String, dynamic>(),
        );
        if (event.invocationId.isNotEmpty &&
            event.invocationId != currentInvocationId &&
            (copied['cache_name'] ?? copied['cacheName']) != null) {
          final int invocationsUsed =
              _readInt(
                copied['invocations_used'] ?? copied['invocationsUsed'],
              ) ??
              0;
          if (copied.containsKey('invocationsUsed') &&
              !copied.containsKey('invocations_used')) {
            copied['invocationsUsed'] = invocationsUsed + 1;
          } else {
            copied['invocations_used'] = invocationsUsed + 1;
          }
        }
        cacheMetadata = copied;
      } else {
        cacheMetadata = rawMeta;
      }
    }

    previousTokenCount ??= _extractPromptTokenCount(event.usageMetadata);

    if (cacheMetadata != null && previousTokenCount != null) {
      break;
    }
  }

  return (cacheMetadata, previousTokenCount);
}

int? _extractPromptTokenCount(Object? usageMetadata) {
  if (usageMetadata == null) {
    return null;
  }
  if (usageMetadata is Map) {
    final Object? value =
        usageMetadata['initialPromptTokenCount'] ??
        usageMetadata['initial_prompt_token_count'] ??
        usageMetadata['promptTokenCount'] ??
        usageMetadata['prompt_token_count'];
    return _readInt(value);
  }
  try {
    final int? initial = _readInt(
      (usageMetadata as dynamic).initialPromptTokenCount,
    );
    if (initial != null) {
      return initial;
    }
  } on NoSuchMethodError {
    // Fall through to promptTokenCount for metadata types without
    // initialPromptTokenCount.
  }
  try {
    return _readInt((usageMetadata as dynamic).promptTokenCount);
  } on NoSuchMethodError {
    return null;
  }
}

int? _readInt(Object? value) {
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
