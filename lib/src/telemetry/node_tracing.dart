/// Workflow and node-level OpenTelemetry span tracing helpers.
library;

import 'dart:async';

import 'metrics.dart';
import 'tracing.dart';

/// Span/metric attribute marking a nested workflow invocation.
const String genAiWorkflowNested = 'gen_ai.workflow.nested';

/// Span attribute listing event IDs associated with a workflow/node span.
const String gcpVertexAgentAssociatedEventIds =
    'gcp.vertex.agent.associated_event_ids';

/// Span attribute recording the ADK invocation ID on workflow/node spans.
const String gcpVertexAgentInvocationId = 'gcp.vertex.agent.invocation_id';

final Object _inWorkflowZoneKey = Object();
final Object _workflowSpanZoneKey = Object();

/// Whether execution is currently inside an active workflow span.
bool isInsideWorkflowSpan() => Zone.current[_inWorkflowZoneKey] == true;

/// Stamps [invocationId] on [span] when non-empty.
void setInvocationId(TraceSpanRecord? span, String invocationId) {
  if (span == null || invocationId.isEmpty) {
    return;
  }
  span.setAttribute(gcpVertexAgentInvocationId, invocationId);
}

/// Stamps [invocationId] on the active workflow span in the current Zone, if
/// the active tracer span belongs to that workflow scope.
void setCurrentWorkflowInvocationId(String invocationId) {
  if (invocationId.isEmpty) {
    return;
  }
  final TraceSpanRecord? workflowSpan =
      Zone.current[_workflowSpanZoneKey] as TraceSpanRecord?;
  if (workflowSpan == null) {
    return;
  }
  final TraceSpanRecord? current = tracer.currentSpan;
  if (current != null && !identical(current, workflowSpan)) {
    return;
  }
  workflowSpan.setAttribute(gcpVertexAgentInvocationId, invocationId);
}

/// Attaches [associatedEventIds] to [span] when non-empty.
void maybeSetAssociatedEvents(
  TraceSpanRecord span,
  List<String>? associatedEventIds,
) {
  if (associatedEventIds != null && associatedEventIds.isNotEmpty) {
    span.setAttribute(
      gcpVertexAgentAssociatedEventIds,
      List<String>.unmodifiable(associatedEventIds),
    );
  }
}

/// Starts a workflow/node span (`invoke_workflow <nodeName>`), runs [run],
/// sets `gen_ai.workflow.nested` when nested inside another workflow,
/// attaches [associatedEventIds] if provided, and records workflow duration.
Future<T> startAsCurrentNodeSpan<T>(
  String nodeName,
  Future<T> Function(TraceSpanRecord span) run, {
  String? invocationId,
  List<String>? associatedEventIds,
  Map<String, Object?>? attributes,
  AdkMetricsRecorder? recorder,
}) async {
  final bool nested = isInsideWorkflowSpan();
  final String spanName = nodeName.isNotEmpty
      ? 'invoke_workflow $nodeName'
      : 'invoke_workflow';
  final Stopwatch stopwatch = Stopwatch()..start();
  Object? caughtError;
  try {
    return await tracer.inSpanAsync(spanName, (TraceSpanRecord span) async {
      span.setAttribute('gen_ai.operation.name', 'invoke_workflow');
      if (nodeName.isNotEmpty) {
        span.setAttribute('gen_ai.workflow.name', nodeName);
      }
      if (invocationId != null && invocationId.isNotEmpty) {
        span.setAttribute(gcpVertexAgentInvocationId, invocationId);
      }
      if (nested) {
        span.setAttribute(genAiWorkflowNested, true);
      }
      maybeSetAssociatedEvents(span, associatedEventIds);
      if (attributes != null) {
        for (final MapEntry<String, Object?> entry in attributes.entries) {
          span.setAttribute(entry.key, entry.value);
        }
      }
      return await runZoned<Future<T>>(
        () => run(span),
        zoneValues: <Object?, Object?>{
          _inWorkflowZoneKey: true,
          _workflowSpanZoneKey: span,
        },
      );
    });
  } catch (error) {
    caughtError = error;
    rethrow;
  } finally {
    stopwatch.stop();
    recordWorkflowInvocationDuration(
      nodeName,
      stopwatch.elapsed,
      nested: nested,
      error: caughtError,
      recorder: recorder,
    );
  }
}

/// Starts a span typed by [nodeType] (`workflow`, `agent`, `tool`, or `llm`),
/// applying canonical `gen_ai.operation.name` and attributes from
/// [telemetryContext].
Future<T> startNodeSpanForType<T>(
  String nodeType,
  String nodeName,
  Future<T> Function(TraceSpanRecord span) run, {
  TelemetryContext? telemetryContext,
  String? invocationId,
  List<String>? associatedEventIds,
  Map<String, Object?>? attributes,
  AdkMetricsRecorder? recorder,
}) {
  final String normalizedType = nodeType.trim().toLowerCase();
  final String operationName = switch (normalizedType) {
    'workflow' => 'invoke_workflow',
    'agent' => 'invoke_agent',
    'tool' => 'execute_tool',
    'llm' => 'chat',
    _ => normalizedType.isEmpty ? 'invoke_workflow' : normalizedType,
  };
  final Map<String, Object?> mergedAttributes = <String, Object?>{
    if (telemetryContext != null) ...telemetryContext.attributes,
    ...?attributes,
    'gen_ai.operation.name': operationName,
  };
  return startAsCurrentNodeSpan<T>(
    nodeName,
    (TraceSpanRecord span) {
      span.setAttribute('gen_ai.operation.name', operationName);
      return run(span);
    },
    invocationId: invocationId,
    associatedEventIds: associatedEventIds,
    attributes: mergedAttributes,
    recorder: recorder,
  );
}
