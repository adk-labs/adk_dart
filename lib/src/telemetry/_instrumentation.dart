/// Telemetry instrumentation scopes, accumulators, and skill/compaction hooks.
library;

import 'dart:async';

import '_adk_attributes.dart';
import '_hallucination.dart';
import 'metrics.dart';
import 'tracing.dart';

export 'node_tracing.dart'
    show
        gcpVertexAgentInvocationId,
        setCurrentWorkflowInvocationId,
        setInvocationId;

/// Zone key for active [ToolScope].
final Object _toolScopeZoneKey = Object();

/// Zone key for active [InferenceScope].
final Object _inferenceScopeZoneKey = Object();

/// Zone key for active [BusyIntervals].
final Object _busyIntervalsZoneKey = Object();

/// Zone key for active [_WorkflowAccumulator].
final Object _workflowAccumulatorZoneKey = Object();

/// Zone key for active [_AgentInvocationAccumulator].
final Object _agentAccumulatorZoneKey = Object();

/// Base interface for skill telemetry payloads attached to a [ToolScope].
sealed class SkillTelemetry {
  /// Creates a skill telemetry payload.
  const SkillTelemetry({
    required this.skillName,
    this.additionalTools = const <String>[],
  });

  /// Skill name (may be unconfirmed / hallucinated).
  final MaybeHallucinated<String> skillName;

  /// Additional tools granted by loading the skill.
  final List<String> additionalTools;
}

/// Telemetry recorded when a skill is loaded.
class SkillLoadTelemetry extends SkillTelemetry {
  /// Creates a [SkillLoadTelemetry] payload.
  const SkillLoadTelemetry({
    required super.skillName,
    super.additionalTools = const <String>[],
    this.errorType,
  });

  /// Optional error type if skill loading failed.
  final String? errorType;
}

/// Telemetry recorded when a skill resource is loaded.
class SkillResourceLoadTelemetry extends SkillTelemetry {
  /// Creates a [SkillResourceLoadTelemetry] payload.
  const SkillResourceLoadTelemetry({
    required super.skillName,
    required this.resourceName,
    super.additionalTools = const <String>[],
    this.errorType,
  });

  /// Resource name within the skill.
  final MaybeHallucinated<String> resourceName;

  /// Optional error type if loading failed.
  final String? errorType;
}

/// Telemetry recorded when a skill script is executed.
class SkillScriptExecutionTelemetry extends SkillTelemetry {
  /// Creates a [SkillScriptExecutionTelemetry] payload.
  const SkillScriptExecutionTelemetry({
    required super.skillName,
    required this.scriptPath,
    this.exitCode,
    super.additionalTools = const <String>[],
  });

  /// Path of the executed script.
  final MaybeHallucinated<String> scriptPath;

  /// Process exit code, if the script terminated.
  final int? exitCode;
}

/// Mutable counters accumulated over an agent or workflow invocation.
class TelemetryAccumulator {
  /// Accumulated token usage.
  TokenUsage tokenUsage = const TokenUsage();

  /// Accumulated model inference call count.
  int inferenceCalls = 0;

  /// Accumulated tool call count.
  int toolCalls = 0;

  /// Accumulated skill load count.
  int skillLoads = 0;

  /// Accumulated compaction count.
  int compactions = 0;
}

class _AgentInvocationAccumulator extends TelemetryAccumulator {
  _AgentInvocationAccumulator(this.agentName);
  final String agentName;
}

class _WorkflowAccumulator extends TelemetryAccumulator {
  _WorkflowAccumulator({
    required this.rootAgentName,
    this.workflowName,
    this.nested = false,
  });

  final String rootAgentName;
  final String? workflowName;
  final bool nested;
}

/// Busy interval `[startSeconds, endSeconds]` collector for active operations.
class BusyIntervals {
  final List<(double, double)> _intervals = <(double, double)>[];

  /// Records a busy interval `[startSeconds, endSeconds]`.
  void add(double startSeconds, double endSeconds) {
    if (endSeconds > startSeconds) {
      _intervals.add((startSeconds, endSeconds));
    }
  }

  /// Recorded intervals.
  List<(double, double)> get intervals =>
      List<(double, double)>.unmodifiable(_intervals);

  /// Computes the union duration in seconds across overlapping intervals.
  double unionSeconds() {
    if (_intervals.isEmpty) {
      return 0.0;
    }
    final List<(double, double)> sorted = List<(double, double)>.of(_intervals)
      ..sort(((double, double) a, (double, double) b) => a.$1.compareTo(b.$1));
    double total = 0.0;
    double currentStart = sorted.first.$1;
    double currentEnd = sorted.first.$2;
    for (int i = 1; i < sorted.length; i += 1) {
      final (double start, double end) = sorted[i];
      if (start <= currentEnd) {
        if (end > currentEnd) {
          currentEnd = end;
        }
      } else {
        total += currentEnd - currentStart;
        currentStart = start;
        currentEnd = end;
      }
    }
    total += currentEnd - currentStart;
    return total;
  }
}

/// Runs [fn] while collecting [BusyIntervals] in the current [Zone].
Future<T> collectBusyIntervals<T>(
  Future<T> Function(BusyIntervals intervals) fn,
) async {
  final BusyIntervals intervals = BusyIntervals();
  return runZoned<Future<T>>(
    () => fn(intervals),
    zoneValues: <Object?, Object?>{_busyIntervalsZoneKey: intervals},
  );
}

/// Returns the active [BusyIntervals] in the current [Zone], if any.
BusyIntervals? currentBusyIntervals() {
  final Object? value = Zone.current[_busyIntervalsZoneKey];
  return value is BusyIntervals ? value : null;
}

/// Scope for an active tool execution.
class ToolScope {
  /// Creates a [ToolScope].
  ToolScope({required this.toolName, this.agentName, this.span});

  /// Name of the executing tool.
  final String toolName;

  /// Name of the owning agent, if any.
  final String? agentName;

  /// Active span, if any.
  final TraceSpanRecord? span;

  /// Attached skill telemetry payload, if any.
  SkillTelemetry? skillTelemetry;

  /// Records this tool scope inside [fn] using [Zone] propagation.
  static Future<T> run<T>({
    required String toolName,
    String? agentName,
    TraceSpanRecord? span,
    required Future<T> Function(ToolScope scope) fn,
  }) {
    final ToolScope scope = ToolScope(
      toolName: toolName,
      agentName: agentName,
      span: span,
    );
    final Object? wf = Zone.current[_workflowAccumulatorZoneKey];
    if (wf is _WorkflowAccumulator) {
      wf.toolCalls += 1;
    }
    final Object? agent = Zone.current[_agentAccumulatorZoneKey];
    if (agent is _AgentInvocationAccumulator) {
      agent.toolCalls += 1;
    }
    return runZoned<Future<T>>(
      () => fn(scope),
      zoneValues: <Object?, Object?>{_toolScopeZoneKey: scope},
    );
  }
}

/// Scope for an active model inference call.
class InferenceScope {
  /// Creates an [InferenceScope].
  InferenceScope({this.agentName, this.span});

  /// Name of the owning agent, if any.
  final String? agentName;

  /// Active span, if any.
  final TraceSpanRecord? span;

  /// Source callback name if a callback produced the response.
  String? responseSource;

  /// Records token usage into enclosing agent/workflow accumulators.
  void accumulateTokens(TokenUsage usage) {
    final Object? wf = Zone.current[_workflowAccumulatorZoneKey];
    if (wf is _WorkflowAccumulator) {
      wf.tokenUsage = wf.tokenUsage.add(usage);
    }
    final Object? agent = Zone.current[_agentAccumulatorZoneKey];
    if (agent is _AgentInvocationAccumulator) {
      agent.tokenUsage = agent.tokenUsage.add(usage);
    }
  }

  /// Runs [fn] with an active [InferenceScope] in the current [Zone].
  static Future<T> run<T>({
    String? agentName,
    TraceSpanRecord? span,
    required Future<T> Function(InferenceScope scope) fn,
  }) {
    final InferenceScope scope = InferenceScope(
      agentName: agentName,
      span: span,
    );
    final Object? wf = Zone.current[_workflowAccumulatorZoneKey];
    if (wf is _WorkflowAccumulator) {
      wf.inferenceCalls += 1;
    }
    final Object? agent = Zone.current[_agentAccumulatorZoneKey];
    if (agent is _AgentInvocationAccumulator) {
      agent.inferenceCalls += 1;
    }
    return runZoned<Future<T>>(
      () => fn(scope),
      zoneValues: <Object?, Object?>{_inferenceScopeZoneKey: scope},
    );
  }
}

/// Returns the active [ToolScope] in the current [Zone], if any.
ToolScope? currentToolScope() {
  final Object? value = Zone.current[_toolScopeZoneKey];
  return value is ToolScope ? value : null;
}

/// Returns the active [InferenceScope] in the current [Zone], if any.
InferenceScope? currentInferenceScope() {
  final Object? value = Zone.current[_inferenceScopeZoneKey];
  return value is InferenceScope ? value : null;
}

/// Attaches [skillTelemetry] to the active [ToolScope] (or [scope] if given)
/// and updates span attributes and skill metrics when enabled.
void attachSkillTelemetry(
  SkillTelemetry skillTelemetry, {
  ToolScope? scope,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  final ToolScope? targetScope = scope ?? currentToolScope();
  if (targetScope != null) {
    targetScope.skillTelemetry = skillTelemetry;
    final TraceSpanRecord? span = targetScope.span;
    if (span != null) {
      span.setAttribute('gen_ai.skill.name', skillTelemetry.skillName.bounded());
      if (skillTelemetry.additionalTools.isNotEmpty) {
        span.setAttribute(
          adkSkillAdditionalTools,
          List<String>.unmodifiable(skillTelemetry.additionalTools),
        );
      }
      if (skillTelemetry is SkillResourceLoadTelemetry) {
        span.setAttribute(
          'gen_ai.skill.resource.name',
          skillTelemetry.resourceName.bounded(),
        );
      } else if (skillTelemetry is SkillScriptExecutionTelemetry) {
        span.setAttribute(
          'gen_ai.skill.resource.name',
          skillTelemetry.scriptPath.bounded(),
        );
        if (skillTelemetry.exitCode != null) {
          span.setAttribute(
            adkExperimentalSkillScriptEndedWithError,
            skillTelemetry.exitCode != 0,
          );
        }
      }
    }
  }

  final String agentName = targetScope?.agentName ?? '';
  if (skillTelemetry is SkillLoadTelemetry) {
    final Object? wf = Zone.current[_workflowAccumulatorZoneKey];
    if (wf is _WorkflowAccumulator) {
      wf.skillLoads += 1;
    }
    final Object? agent = Zone.current[_agentAccumulatorZoneKey];
    if (agent is _AgentInvocationAccumulator) {
      agent.skillLoads += 1;
    }
    recordSkillLoad(
      agentName: agentName,
      skillName: skillTelemetry.skillName,
      errorType: skillTelemetry.errorType,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
  } else if (skillTelemetry is SkillScriptExecutionTelemetry) {
    recordSkillScriptExecution(
      agentName: agentName,
      skillName: skillTelemetry.skillName,
      scriptPath: skillTelemetry.scriptPath,
      scriptExitCode: skillTelemetry.exitCode,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
  }
}

/// Tracks a skill load in the active [ToolScope].
void trackSkillLoad({
  required MaybeHallucinated<String> skillName,
  List<String> additionalTools = const <String>[],
  String? errorType,
  ToolScope? scope,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  attachSkillTelemetry(
    SkillLoadTelemetry(
      skillName: skillName,
      additionalTools: additionalTools,
      errorType: errorType,
    ),
    scope: scope,
    telemetryConfig: telemetryConfig,
    environment: environment,
    recorder: recorder,
  );
}

/// Tracks a skill resource load in the active [ToolScope].
void trackSkillResourceLoad({
  required MaybeHallucinated<String> skillName,
  required MaybeHallucinated<String> resourceName,
  List<String> additionalTools = const <String>[],
  String? errorType,
  ToolScope? scope,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  attachSkillTelemetry(
    SkillResourceLoadTelemetry(
      skillName: skillName,
      resourceName: resourceName,
      additionalTools: additionalTools,
      errorType: errorType,
    ),
    scope: scope,
    telemetryConfig: telemetryConfig,
    environment: environment,
    recorder: recorder,
  );
}

/// Tracks a skill script execution in the active [ToolScope].
void trackSkillScriptExecution({
  required MaybeHallucinated<String> skillName,
  required MaybeHallucinated<String> scriptPath,
  int? exitCode,
  List<String> additionalTools = const <String>[],
  ToolScope? scope,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  attachSkillTelemetry(
    SkillScriptExecutionTelemetry(
      skillName: skillName,
      scriptPath: scriptPath,
      exitCode: exitCode,
      additionalTools: additionalTools,
    ),
    scope: scope,
    telemetryConfig: telemetryConfig,
    environment: environment,
    recorder: recorder,
  );
}

/// Records the [source] callback name that produced a model response on the
/// active [InferenceScope] / [span].
void recordResponseSource(
  String source, {
  InferenceScope? scope,
  TraceSpanRecord? span,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
}) {
  final InferenceScope? targetScope = scope ?? currentInferenceScope();
  if (targetScope != null) {
    targetScope.responseSource = source;
  }
  final TelemetryConfig config = telemetryConfig ?? const TelemetryConfig();
  if (!config.isExperimentalFeatureEnabled(
    'workflow',
    environment: environment,
  )) {
    // Also allow response source when any experimental telemetry is enabled.
    if (!config.isExperimentalFeatureEnabled(
      'reasoning',
      environment: environment,
    )) {
      return;
    }
  }
  final TraceSpanRecord? targetSpan = span ?? targetScope?.span;
  targetSpan?.setAttribute(adkExperimentalResponseSource, source);
}

/// Increments the compaction counter on the active workflow accumulator.
void countCompaction() {
  final Object? wf = Zone.current[_workflowAccumulatorZoneKey];
  if (wf is _WorkflowAccumulator) {
    wf.compactions += 1;
  }
}

/// Runs [fn] inside an agent invocation accumulator scope and flushes agent
/// metrics upon completion.
Future<T> runWithAgentInvocationScope<T>(
  String agentName,
  Future<T> Function() fn, {
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) async {
  final _AgentInvocationAccumulator acc = _AgentInvocationAccumulator(
    agentName,
  );
  try {
    return await runZoned<Future<T>>(
      fn,
      zoneValues: <Object?, Object?>{_agentAccumulatorZoneKey: acc},
    );
  } finally {
    recordInvokeAgentInferenceCalls(
      agentName,
      acc.inferenceCalls,
      recorder: recorder,
    );
    recordInvokeAgentToolCalls(agentName, acc.toolCalls, recorder: recorder);
    recordInvokeAgentTokenUsage(
      agentName,
      acc.tokenUsage,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
    recordInvokeAgentSkillLoads(
      agentName,
      acc.skillLoads,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
  }
}

/// Runs [fn] inside a workflow accumulator scope and flushes workflow metrics
/// upon completion.
Future<T> runWithWorkflowScope<T>({
  required String rootAgentName,
  String? workflowName,
  bool nested = false,
  required Future<T> Function() fn,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) async {
  final _WorkflowAccumulator acc = _WorkflowAccumulator(
    rootAgentName: rootAgentName,
    workflowName: workflowName,
    nested: nested,
  );
  try {
    return await runZoned<Future<T>>(
      fn,
      zoneValues: <Object?, Object?>{_workflowAccumulatorZoneKey: acc},
    );
  } finally {
    recordInvokeWorkflowTokenUsage(
      rootAgentName: rootAgentName,
      workflowName: workflowName,
      totals: acc.tokenUsage,
      nested: nested,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
    recordInvokeWorkflowInferenceCalls(
      rootAgentName: rootAgentName,
      workflowName: workflowName,
      count: acc.inferenceCalls,
      nested: nested,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
    recordInvokeWorkflowToolCalls(
      rootAgentName: rootAgentName,
      workflowName: workflowName,
      count: acc.toolCalls,
      nested: nested,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
    recordInvokeWorkflowSkillLoads(
      rootAgentName: rootAgentName,
      workflowName: workflowName,
      count: acc.skillLoads,
      nested: nested,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
    recordInvokeWorkflowCompactions(
      rootAgentName: rootAgentName,
      workflowName: workflowName,
      count: acc.compactions,
      nested: nested,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );
  }
}
