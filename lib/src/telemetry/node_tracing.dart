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

final Object _inWorkflowZoneKey = Object();

/// Whether execution is currently inside an active workflow span.
bool isInsideWorkflowSpan() => Zone.current[_inWorkflowZoneKey] == true;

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
        zoneValues: <Object?, Object?>{_inWorkflowZoneKey: true},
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
