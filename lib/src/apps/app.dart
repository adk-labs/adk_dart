/// Application-level configuration models for ADK runtime.
library;

import '../agents/base_agent.dart';
import '../plugins/base_plugin.dart';

/// Validates that [name] is a supported app identifier.
void validateAppName(String name) {
  final RegExp pattern = RegExp(r'^[a-zA-Z][a-zA-Z0-9_-]*$');
  if (name.contains('\n') || !pattern.hasMatch(name)) {
    throw ArgumentError(
      "Invalid app name '$name': must start with a letter and contain only letters, digits, underscores, or hyphens.",
    );
  }
  if (name == 'user') {
    throw ArgumentError(
      "App name cannot be 'user'; reserved for end-user input.",
    );
  }
}

/// Resumability settings for an app.
class ResumabilityConfig {
  /// Creates resumability settings.
  ResumabilityConfig({this.isResumable = false});

  /// Whether invocation resumption is enabled.
  bool isResumable;
}

/// Configuration for event compaction behavior.
class EventsCompactionConfig {
  /// Creates event compaction settings.
  EventsCompactionConfig({
    this.compactionInterval = 0,
    this.overlapSize = 0,
    this.tokenThreshold,
    this.eventRetentionSize,
    this.summarizer,
  }) {
    if (compactionInterval < 0) {
      throw ArgumentError.value(
        compactionInterval,
        'compactionInterval',
        'Must be >= 0.',
      );
    }
    if (overlapSize < 0) {
      throw ArgumentError.value(overlapSize, 'overlapSize', 'Must be >= 0.');
    }
    final bool tokenSet = tokenThreshold != null;
    final bool retentionSet = eventRetentionSize != null;
    if (tokenSet != retentionSet) {
      throw ArgumentError(
        'tokenThreshold and eventRetentionSize must be set together.',
      );
    }
    if (tokenThreshold != null && tokenThreshold! <= 0) {
      throw ArgumentError.value(
        tokenThreshold,
        'tokenThreshold',
        'Must be > 0.',
      );
    }
    if (eventRetentionSize != null && eventRetentionSize! < 0) {
      throw ArgumentError.value(
        eventRetentionSize,
        'eventRetentionSize',
        'Must be >= 0.',
      );
    }
  }

  /// User-turn interval for sliding-window compaction.
  int compactionInterval;

  /// Number of recent user turns to keep un-compacted.
  int overlapSize;

  /// Optional token threshold for token-based compaction.
  int? tokenThreshold;

  /// Optional number of recent events to retain when compacting.
  int? eventRetentionSize;

  /// Optional summarizer callback.
  Object? summarizer;
}

/// App container describing root agent, plugins, and runtime options.
///
/// ```dart
/// final app = App(
///   name: 'support_app',
///   rootAgent: LlmAgent(
///     name: 'support_agent',
///     model: 'gemini-2.5-flash',
///     instruction: 'Assist customers with billing questions.',
///   ),
///   resumabilityConfig: ResumabilityConfig(isResumable: true),
/// );
/// ```
class App {
  /// Creates an app configuration.
  App({
    required this.name,
    required this.rootAgent,
    List<BasePlugin>? plugins,
    this.eventsCompactionConfig,
    this.contextCacheConfig,
    this.resumabilityConfig,
  }) : plugins = plugins ?? <BasePlugin>[] {
    validateAppName(name);
  }

  /// Creates an [App] without validating [name], for internal/eval wrappers
  /// that must accept arbitrary app names.
  App.unvalidated({
    required this.name,
    required this.rootAgent,
    List<BasePlugin>? plugins,
    this.eventsCompactionConfig,
    this.contextCacheConfig,
    this.resumabilityConfig,
  }) : plugins = plugins ?? <BasePlugin>[];

  /// Application name.
  String name;

  /// Root agent for this app.
  BaseAgent rootAgent;

  /// Plugins attached to app execution.
  List<BasePlugin> plugins;

  /// Optional event-compaction configuration.
  EventsCompactionConfig? eventsCompactionConfig;

  /// Optional context cache configuration.
  Object? contextCacheConfig;

  /// Optional resumability configuration.
  ResumabilityConfig? resumabilityConfig;
}
