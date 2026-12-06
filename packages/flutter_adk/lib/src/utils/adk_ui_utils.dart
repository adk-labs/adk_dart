/// Formatting, color, and event inspection helpers for Flutter ADK widgets.
library;

import 'dart:convert';
import 'package:material_ui/material_ui.dart';
import 'package:adk_dart/adk_core.dart' as core;

import '../models/adk_token_usage_model.dart';
import '../models/adk_tool_call_info.dart';
import '../widgets/adk_workflow_graph_view.dart';

/// Formatting and string presentation utilities for ADK Flutter applications.
abstract final class AdkFormatters {
  /// Formats raw token count into human-readable representation.
  ///
  /// Examples:
  /// - `1200` -> `'1,200 tokens'` (or `'1.2k'` if [compact] is true)
  /// - `1250000` -> `'1.25M tokens'`
  static String formatTokens(int tokens, {bool compact = false}) {
    if (tokens < 1000) {
      return compact ? '$tokens' : '$tokens tokens';
    }
    if (tokens < 1000000) {
      final double k = tokens / 1000.0;
      final String val = k.toStringAsFixed(k >= 10 ? 0 : 1);
      return compact ? '${val}k' : '${val}k tokens';
    }
    final double m = tokens / 1000000.0;
    final String val = m.toStringAsFixed(1);
    return compact ? '${val}M' : '${val}M tokens';
  }

  /// Formats a [Duration] into clean human-readable latency.
  ///
  /// Examples:
  /// - `Duration(milliseconds: 145)` -> `'145ms'`
  /// - `Duration(milliseconds: 2340)` -> `'2.34s'`
  /// - `Duration(minutes: 2, seconds: 15)` -> `'2m 15s'`
  static String formatDuration(Duration duration) {
    if (duration.inMilliseconds < 1000) {
      return '${duration.inMilliseconds}ms';
    }
    if (duration.inSeconds < 60) {
      final double sec = duration.inMilliseconds / 1000.0;
      return '${sec.toStringAsFixed(2)}s';
    }
    final int minutes = duration.inMinutes;
    final int remainingSec = duration.inSeconds % 60;
    return '${minutes}m ${remainingSec}s';
  }

  /// Formats byte count into human-readable size string.
  ///
  /// Examples:
  /// - `512` -> `'512 B'`
  /// - `1024 * 320` -> `'320 KB'`
  /// - `1024 * 1024 * 4` -> `'4.0 MB'`
  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// Safely formats JSON or map data with 2-space indentation.
  static String formatJson(Object? data) {
    if (data == null) return '';
    try {
      const JsonEncoder encoder = JsonEncoder.withIndent('  ');
      return encoder.convert(data);
    } catch (_) {
      return data.toString();
    }
  }

  /// Decodes a [dataUrl] containing text or base64-encoded UTF-8 payload.
  ///
  /// Preserves non-ASCII characters (such as Korean, emoji, and accented
  /// characters) without mojibake.
  static String decodeDataUrlTextUtf8(String? dataUrl) {
    if (dataUrl == null || dataUrl.isEmpty) {
      return '';
    }
    final int commaIndex = dataUrl.indexOf(',');
    if (commaIndex < 0) {
      return dataUrl;
    }
    final String header = dataUrl.substring(0, commaIndex).toLowerCase();
    final String payload = dataUrl.substring(commaIndex + 1);
    if (header.contains(';base64')) {
      try {
        final String normalized = payload.replaceAll(RegExp(r'\s+'), '');
        final List<int> bytes = base64Decode(base64.normalize(normalized));
        return utf8.decode(bytes, allowMalformed: true);
      } catch (_) {
        return payload;
      }
    }
    try {
      return Uri.decodeComponent(payload);
    } catch (_) {
      return payload;
    }
  }

  /// Encodes [artifactName] as a URL path component so special characters
  /// (`#`, `?`, spaces) are safely escaped in artifact API paths.
  static String encodeArtifactFilename(String artifactName) {
    return Uri.encodeComponent(artifactName);
  }

  /// Computes `window.open()` popup feature coordinates centered over the
  /// current window, mirroring `centeredPopupFeatures` in `adk-web`.
  static String centeredPopupFeatures({
    required num screenX,
    required num screenY,
    required num outerWidth,
    required num outerHeight,
    int width = 600,
    int height = 700,
  }) {
    final double deltaX = (outerWidth - width) / 2.0;
    final double deltaY = (outerHeight - height) / 2.0;
    final int left = (screenX + (deltaX > 0 ? deltaX : 0.0)).round();
    final int top = (screenY + (deltaY > 0 ? deltaY : 0.0)).round();
    return 'width=$width,height=$height,left=$left,top=$top';
  }

  /// Canonical built-in Google Maps tool names.
  static const Set<String> googleMapsToolNames = <String>{
    'get_street_view_image',
    'validate_address',
    'reverse_geocode',
  };

  static String _bareToolName(String? toolName) {
    if (toolName == null || toolName.trim().isEmpty) {
      return '';
    }
    return toolName.trim().split(RegExp(r'[:./]')).last;
  }

  /// Whether [toolName] is a recognized Google Maps tool (`get_street_view_image`,
  /// `validate_address`, or `reverse_geocode`).
  static bool isGoogleMapsTool(String? toolName) {
    return googleMapsToolNames.contains(_bareToolName(toolName));
  }

  /// Returns a human-friendly label for a recognized Google Maps [toolName],
  /// or `null` if [toolName] is not a Google Maps tool.
  static String? googleMapsToolLabel(String? toolName) {
    switch (_bareToolName(toolName)) {
      case 'get_street_view_image':
        return 'Street View Image';
      case 'validate_address':
        return 'Validate Address';
      case 'reverse_geocode':
        return 'Reverse Geocode';
      default:
        return null;
    }
  }

  /// Resolves an [IconData] for [toolName], using specialized Google Maps icons
  /// when recognized and [defaultIcon] otherwise.
  static IconData iconForTool(
    String? toolName, {
    IconData defaultIcon = Icons.build_circle_outlined,
  }) {
    switch (_bareToolName(toolName)) {
      case 'get_street_view_image':
        return Icons.streetview;
      case 'validate_address':
        return Icons.where_to_vote_outlined;
      case 'reverse_geocode':
        return Icons.place_outlined;
      default:
        return defaultIcon;
    }
  }
}

/// Helper utilities for extracting UI models and state from ADK event streams.
abstract final class AdkEventStreamUtils {
  /// Scans [events] and returns all open, unresolved long-running tool interrupts.
  ///
  /// Delegates to [core.indexOpenInterrupts].
  static Map<String, core.OpenInterrupt> extractOpenInterrupts(
    List<core.Event> events,
  ) {
    return core.indexOpenInterrupts(events);
  }

  /// Returns whether [events] currently contains at least one open, unanswered interrupt.
  static bool hasOpenInterrupts(List<core.Event> events) {
    return extractOpenInterrupts(events).isNotEmpty;
  }

  /// Returns whether [event] marks an aborted invocation ([core.invocationAbortedErrorCode]).
  static bool isAbortedEvent(core.Event event) {
    return core.isAbortEvent(event);
  }

  /// Extracts non-thought visible text parts from [event], joined by [splitter].
  static String extractVisibleText(
    core.Event event, {
    String splitter = '\n',
  }) {
    final core.Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return '';
    }
    return content.parts
        .where(
          (core.Part p) =>
              !p.thought && p.text != null && p.text!.trim().isNotEmpty,
        )
        .map((core.Part p) => p.text!.trim())
        .join(splitter);
  }

  /// Extracts the [core.toolDisplayNamesMetadataKey] map (`toolName -> displayTitle`) from [event].
  static Map<String, String> extractToolDisplayNames(core.Event event) {
    final Object? raw =
        event.customMetadata?[core.toolDisplayNamesMetadataKey];
    if (raw is! Map) {
      return const <String, String>{};
    }
    final Map<String, String> result = <String, String>{};
    for (final MapEntry<Object?, Object?> entry in raw.entries) {
      final String key = '${entry.key ?? ''}'.trim();
      final String value = '${entry.value ?? ''}'.trim();
      if (key.isNotEmpty && value.isNotEmpty) {
        result[key] = value;
      }
    }
    return result;
  }

  /// Extracts [AdkToolCallInfo] objects from a single ADK [event].
  static List<AdkToolCallInfo> extractToolCalls(core.Event event) {
    final core.Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return const <AdkToolCallInfo>[];
    }

    final Map<String, String> displayNames = extractToolDisplayNames(event);
    final List<AdkToolCallInfo> result = <AdkToolCallInfo>[];
    for (final core.Part part in content.parts) {
      final core.FunctionCall? call = part.functionCall;
      if (call != null) {
        result.add(
          AdkToolCallInfo(
            toolName: call.name,
            displayTitle: displayNames[call.name],
            callId: call.id,
            arguments: call.args.cast<String, dynamic>(),
            startTime: DateTime.fromMillisecondsSinceEpoch(
              (event.timestamp * 1000).toInt(),
            ),
          ),
        );
      }
    }
    return result;
  }

  /// Extracts an [AdkTokenUsage] object from an [event] if token metrics are present.
  static AdkTokenUsage? extractTokenUsage(core.Event event) {
    final int customCacheCreation = _extractCacheCreationFromMetadata(event);
    final Object? rawUsage = event.usageMetadata;
    if (rawUsage == null) {
      if (customCacheCreation > 0) {
        return AdkTokenUsage(cacheCreationTokens: customCacheCreation);
      }
      return null;
    }

    if (rawUsage is Map) {
      final int prompt = (rawUsage['prompt_token_count'] as num?)?.toInt() ??
          (rawUsage['promptTokenCount'] as num?)?.toInt() ??
          (rawUsage['input_tokens'] as num?)?.toInt() ??
          0;
      final int completion =
          (rawUsage['candidates_token_count'] as num?)?.toInt() ??
              (rawUsage['candidatesTokenCount'] as num?)?.toInt() ??
              (rawUsage['completion_tokens'] as num?)?.toInt() ??
              (rawUsage['output_tokens'] as num?)?.toInt() ??
              0;
      final int thought = (rawUsage['thoughts_token_count'] as num?)?.toInt() ??
          (rawUsage['thoughtsTokenCount'] as num?)?.toInt() ??
          (rawUsage['thought_tokens'] as num?)?.toInt() ??
          (rawUsage['thoughtTokens'] as num?)?.toInt() ??
          0;
      final int cached =
          (rawUsage['cached_content_token_count'] as num?)?.toInt() ??
              (rawUsage['cachedContentTokenCount'] as num?)?.toInt() ??
              (rawUsage['cached_tokens'] as num?)?.toInt() ??
              0;
      final int cacheCreation =
          (rawUsage['cache_creation_token_count'] as num?)?.toInt() ??
              (rawUsage['cacheCreationTokenCount'] as num?)?.toInt() ??
              (rawUsage['cache_creation_input_tokens'] as num?)?.toInt() ??
              (rawUsage['cache_write_input_tokens'] as num?)?.toInt() ??
              customCacheCreation;
      final int toolUsePrompt =
          (rawUsage['tool_use_prompt_token_count'] as num?)?.toInt() ??
              (rawUsage['toolUsePromptTokenCount'] as num?)?.toInt() ??
              0;
      final int total = (rawUsage['total_token_count'] as num?)?.toInt() ??
          (rawUsage['totalTokenCount'] as num?)?.toInt() ??
          (prompt + completion + thought);
      final String? trafficType =
          (rawUsage['traffic_type'] ?? rawUsage['trafficType'])?.toString();
      return AdkTokenUsage(
        promptTokens: prompt,
        completionTokens: completion,
        totalTokens: total,
        thoughtTokens: thought,
        cachedTokens: cached,
        cacheCreationTokens: cacheCreation,
        toolUsePromptTokens: toolUsePrompt,
        trafficType: trafficType,
      );
    }

    try {
      final dynamic d = rawUsage;
      final int prompt = (d.promptTokenCount as num?)?.toInt() ??
          (d.prompt_token_count as num?)?.toInt() ??
          0;
      final int completion = (d.candidatesTokenCount as num?)?.toInt() ??
          (d.candidates_token_count as num?)?.toInt() ??
          0;
      int thought = 0;
      try {
        thought = (d.thoughtsTokenCount as num?)?.toInt() ??
            (d.thoughtTokens as num?)?.toInt() ??
            0;
      } catch (_) {}
      int cached = 0;
      try {
        cached = (d.cachedContentTokenCount as num?)?.toInt() ??
            (d.cachedTokens as num?)?.toInt() ??
            0;
      } catch (_) {}
      int cacheCreation = customCacheCreation;
      try {
        cacheCreation = (d.cacheCreationTokenCount as num?)?.toInt() ??
            (d.cache_creation_token_count as num?)?.toInt() ??
            customCacheCreation;
      } catch (_) {}
      int toolUsePrompt = 0;
      try {
        toolUsePrompt = (d.toolUsePromptTokenCount as num?)?.toInt() ?? 0;
      } catch (_) {}
      final int total = (d.totalTokenCount as num?)?.toInt() ??
          (d.total_token_count as num?)?.toInt() ??
          (prompt + completion + thought);
      return AdkTokenUsage(
        promptTokens: prompt,
        completionTokens: completion,
        totalTokens: total,
        thoughtTokens: thought,
        cachedTokens: cached,
        cacheCreationTokens: cacheCreation,
        toolUsePromptTokens: toolUsePrompt,
      );
    } catch (_) {
      return null;
    }
  }

  static int _extractCacheCreationFromMetadata(core.Event event) {
    final Map<String, dynamic>? custom = event.customMetadata;
    if (custom != null) {
      final num? count = (custom['cacheCreationTokenCount'] as num?) ??
          (custom['cache_creation_token_count'] as num?) ??
          (custom['cache_creation_input_tokens'] as num?);
      if (count != null) {
        return count.toInt();
      }
    }
    final Object? cacheMeta = event.cacheMetadata;
    if (cacheMeta is Map) {
      final num? count = (cacheMeta['cacheCreationTokenCount'] as num?) ??
          (cacheMeta['cache_creation_token_count'] as num?);
      if (count != null) {
        return count.toInt();
      }
    }
    return 0;
  }

  /// Detects events where an agent's system instruction changed compared to
  /// that same agent's previous turn (`event.author` scoped, matching `adk-web`).
  ///
  /// Expects each entry in [eventsWithInstructions] to provide the [core.Event]
  /// and its resolved system instruction string (if any). Returns the set of
  /// event IDs where the system instruction changed for that specific agent.
  static Set<String> detectSystemInstructionChangesByAgent(
    Iterable<({core.Event event, String? systemInstruction})>
        eventsWithInstructions,
  ) {
    final Map<String, String> lastInstructionByAuthor = <String, String>{};
    final Set<String> changedEventIds = <String>{};

    for (final ({core.Event event, String? systemInstruction}) item
        in eventsWithInstructions) {
      final String? instruction = item.systemInstruction;
      if (instruction == null || instruction.isEmpty) {
        continue;
      }
      final String author = item.event.author.isNotEmpty
          ? item.event.author
          : 'agent';
      final String? previous = lastInstructionByAuthor[author];
      if (previous != null && previous != instruction) {
        changedEventIds.add(item.event.id);
      }
      lastInstructionByAuthor[author] = instruction;
    }
    return changedEventIds;
  }

  /// Aggregates cumulative [AdkTokenUsage] across a sequence of [events].
  static AdkTokenUsage aggregateTokenUsage(Iterable<core.Event> events) {
    AdkTokenUsage total = const AdkTokenUsage();
    for (final core.Event event in events) {
      final AdkTokenUsage? usage = extractTokenUsage(event);
      if (usage != null) {
        total = total + usage;
      }
    }
    return total;
  }

  /// Whether [event] indicates an advisor model consultation was performed
  /// via `ModelConsultTool` or `ForceEscalationPlugin`.
  static bool isModelConsultEvent(core.Event event) {
    final core.Content? content = event.content;
    if (content != null) {
      for (final core.Part part in content.parts) {
        final String? name =
            part.functionCall?.name ?? part.functionResponse?.name;
        if (name == 'consult_model' || name == 'model_consult') {
          return true;
        }
      }
    }
    return event.customMetadata?['model_consult'] == true ||
        event.customMetadata?['escalated'] == true;
  }

  /// Extracts model consultation metadata from an [event].
  static ({
    String? advisorModel,
    String? escalationReason,
    int? turnCount,
    int? turnBudget,
  }) extractModelConsultInfo(core.Event event) {
    final Map<String, dynamic>? meta =
        event.customMetadata?.cast<String, dynamic>();

    String? advisor = meta?['advisor_model'] as String?;
    String? reason = meta?['escalation_reason'] as String?;
    int? turn = meta?['turn_count'] as int?;
    int? budget = meta?['turn_budget'] as int?;

    if (advisor == null && event.content != null) {
      for (final core.Part part in event.content!.parts) {
        final core.FunctionCall? call = part.functionCall;
        if (call != null &&
            (call.name == 'consult_model' || call.name == 'model_consult')) {
          advisor ??=
              call.args['model'] as String? ?? call.args['advisor_model'] as String?;
          reason ??= call.args['reason'] as String?;
          break;
        }
      }
    }

    return (
      advisorModel: advisor,
      escalationReason: reason,
      turnCount: turn,
      turnBudget: budget,
    );
  }
}

/// Color resolution helpers for statuses, confidence scores, and node lifecycles.
abstract final class AdkColorUtils {
  /// Resolves an appropriate status color based on classification or model confidence.
  static Color confidenceColor(BuildContext context, double confidence) {
    if (confidence >= 0.8) return Colors.green.shade600;
    if (confidence >= 0.5) return Colors.orange.shade700;
    return Theme.of(context).colorScheme.error;
  }

  /// Resolves theme-friendly status colors for workflow graph nodes.
  static Color nodeStatusColor(
    BuildContext context,
    AdkGraphNodeStatus status,
  ) {
    final ThemeData theme = Theme.of(context);
    switch (status) {
      case AdkGraphNodeStatus.completed:
        return Colors.green.shade600;
      case AdkGraphNodeStatus.running:
        return theme.colorScheme.primary;
      case AdkGraphNodeStatus.failed:
        return theme.colorScheme.error;
      case AdkGraphNodeStatus.skipped:
        return theme.colorScheme.outline;
      case AdkGraphNodeStatus.pending:
        return theme.colorScheme.outlineVariant;
    }
  }
}
