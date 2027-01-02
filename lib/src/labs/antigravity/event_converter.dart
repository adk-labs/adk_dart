/// Converts Antigravity SDK steps and captured tool results into ADK [Event]s.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import '../../agents/run_config.dart';
import '../../events/event.dart';
import '../../types/content.dart';
import 'tool_result_capture.dart';

const Map<String, String> _builtinOutputKeys = <String, String>{
  'run_command': 'combinedOutput',
  'find_by_name': 'result',
  'find_file': 'result',
  'list_dir': 'directoryRelativePaths',
  'grep_search': 'result',
  'search_dir': 'result',
  'search_web': 'summary',
  'read_url_content': 'resolvedContent',
  'generate_image': 'generatedMediaPath',
  'replace_file_content': 'diff',
  'multi_replace_file_content': 'diff',
  'edit_file': 'diff',
  'view_file': 'content',
  'write_to_file': 'diff',
};

Object? _unwrapJsonOutput(Object? value) {
  if (value is String) {
    final String trimmed = value.trim();
    if ((trimmed.startsWith('{') && trimmed.endsWith('}')) ||
        (trimmed.startsWith('[') && trimmed.endsWith(']'))) {
      try {
        return jsonDecode(trimmed);
      } catch (_) {
        return value;
      }
    }
  }
  return value;
}

Object? _extractToolOutput(String toolName, Object? result) {
  if (result == null) {
    return null;
  }
  if (result is String) {
    return _unwrapJsonOutput(result);
  }
  if (result is Map) {
    final String? key = _builtinOutputKeys[toolName];
    if (key != null && result.containsKey(key)) {
      return _unwrapJsonOutput(result[key]);
    }
    return result;
  }
  return result;
}

Map<String, dynamic> _buildToolResponsePayload(AntigravityToolResult tr) {
  if (tr.error.isNotEmpty) {
    return <String, dynamic>{'error': tr.error};
  }
  final Object? extracted = _extractToolOutput(tr.name, tr.result);
  if (extracted is Map) {
    return extracted.map<String, dynamic>(
      (Object? key, Object? value) => MapEntry<String, dynamic>('$key', value),
    );
  }
  return <String, dynamic>{'result': extracted};
}

/// Drains buffered tool results matching [pendingFunctionCalls] and returns one
/// synthetic tool-response [Event] per tool result, authored by the tool name.
List<Event> drainToolResultEvents({
  required String invocationId,
  required String author,
  String? branch,
  required List<FunctionCall> pendingFunctionCalls,
  required ToolResultBuffer resultBuffer,
  Set<String>? seenToolResults,
  Map<String, Object?>? customMetadata,
}) {
  if (pendingFunctionCalls.isEmpty) {
    return const <Event>[];
  }
  final List<String> callIds = <String>[
    for (final FunctionCall fc in pendingFunctionCalls)
      if (fc.id != null && fc.id!.isNotEmpty) fc.id!,
  ];
  final List<AntigravityToolResult> results = resultBuffer.take(callIds);
  pendingFunctionCalls.clear();
  if (results.isEmpty) {
    return const <Event>[];
  }

  final List<Event> events = <Event>[];
  for (final AntigravityToolResult tr in results) {
    final String key = tr.id.isNotEmpty ? tr.id : 'step_${tr.stepId}';
    if (seenToolResults != null && !seenToolResults.add(key)) {
      continue;
    }
    events.add(
      Event(
        invocationId: invocationId,
        author: tr.name.isNotEmpty ? tr.name : author,
        branch: branch,
        customMetadata: customMetadata == null
            ? null
            : Map<String, dynamic>.from(customMetadata),
        content: Content(
          role: 'user',
          parts: <Part>[
            Part.fromFunctionResponse(
              id: key,
              name: tr.name,
              response: _buildToolResponsePayload(tr),
            ),
          ],
        ),
      ),
    );
  }
  return events;
}

/// Drains buffered tool results matching [pendingFunctionCalls] and returns a
/// synthetic tool-response [Event], or `null` if no results are ready.
Event? drainToolResults({
  required String invocationId,
  required String author,
  String? branch,
  required List<FunctionCall> pendingFunctionCalls,
  required ToolResultBuffer resultBuffer,
  Set<String>? seenToolResults,
  Map<String, Object?>? customMetadata,
}) {
  final List<Event> events = drainToolResultEvents(
    invocationId: invocationId,
    author: author,
    branch: branch,
    pendingFunctionCalls: pendingFunctionCalls,
    resultBuffer: resultBuffer,
    seenToolResults: seenToolResults,
    customMetadata: customMetadata,
  );
  if (events.isEmpty) {
    return null;
  }
  if (events.length == 1) {
    return events.first;
  }
  return Event(
    invocationId: invocationId,
    author: author,
    branch: branch,
    customMetadata: customMetadata == null
        ? null
        : Map<String, dynamic>.from(customMetadata),
    content: Content(
      role: 'user',
      parts: <Part>[
        for (final Event e in events) ...?e.content?.parts,
      ],
    ),
  );
}

/// Converts a single [AntigravityStep] into zero or more ADK [Event]s.
List<Event> convertStepToEvents(
  AntigravityStep step, {
  required String invocationId,
  required String author,
  String? branch,
  required List<FunctionCall> pendingFunctionCalls,
  required List<Part> pendingThoughts,
  required ToolResultBuffer resultBuffer,
  StreamingMode streamingMode = StreamingMode.none,
  Set<String>? seenToolCalls,
  Set<String>? seenToolResults,
  Map<String, Object?>? customMetadata,
}) {
  if (step.source != StepSource.model) {
    return const <Event>[];
  }

  final List<Event> events = <Event>[];
  final Map<String, dynamic>? metadataCopy = customMetadata == null
      ? null
      : Map<String, dynamic>.from(customMetadata);

  // Partial streaming step.
  if (step.status == StepStatus.active && !step.isCompleteResponse) {
    if (streamingMode != StreamingMode.sse) {
      return const <Event>[];
    }
    events.addAll(
      drainToolResultEvents(
        invocationId: invocationId,
        author: author,
        branch: branch,
        pendingFunctionCalls: pendingFunctionCalls,
        resultBuffer: resultBuffer,
        seenToolResults: seenToolResults,
        customMetadata: customMetadata,
      ),
    );

    if (step.thinkingDelta.isNotEmpty) {
      events.add(
        Event(
          invocationId: invocationId,
          author: author,
          branch: branch,
          partial: true,
          customMetadata: metadataCopy,
          content: Content(
            role: 'model',
            parts: <Part>[Part.text(step.thinkingDelta, thought: true)],
          ),
        ),
      );
    }
    if (step.contentDelta.isNotEmpty) {
      events.add(
        Event(
          invocationId: invocationId,
          author: author,
          branch: branch,
          partial: true,
          customMetadata: metadataCopy,
          content: Content(
            role: 'model',
            parts: <Part>[Part.text(step.contentDelta)],
          ),
        ),
      );
    }
    return events;
  }

  // Error step.
  if (step.status == StepStatus.error) {
    events.addAll(
      drainToolResultEvents(
        invocationId: invocationId,
        author: author,
        branch: branch,
        pendingFunctionCalls: pendingFunctionCalls,
        resultBuffer: resultBuffer,
        seenToolResults: seenToolResults,
        customMetadata: customMetadata,
      ),
    );
    if (pendingThoughts.isNotEmpty && step.content.isEmpty) {
      events.add(
        Event(
          invocationId: invocationId,
          author: author,
          branch: branch,
          customMetadata: metadataCopy,
          content: Content(
            role: 'model',
            parts: List<Part>.from(pendingThoughts),
          ),
        ),
      );
      pendingThoughts.clear();
    }
    Content? content;
    if (step.content.isNotEmpty) {
      final List<Part> parts = <Part>[
        ...pendingThoughts,
        Part.text(step.content),
      ];
      pendingThoughts.clear();
      content = Content(role: 'model', parts: parts);
    }
    events.add(
      Event(
        invocationId: invocationId,
        author: author,
        branch: branch,
        customMetadata: metadataCopy,
        errorCode: 'ANTIGRAVITY_STEP_ERROR',
        errorMessage: step.error.isNotEmpty
            ? step.error
            : 'Step ${step.stepIndex} failed',
        content: content,
      ),
    );
    return events;
  }

  // Tool call step.
  if (step.type == StepType.toolCall) {
    events.addAll(
      drainToolResultEvents(
        invocationId: invocationId,
        author: author,
        branch: branch,
        pendingFunctionCalls: pendingFunctionCalls,
        resultBuffer: resultBuffer,
        seenToolResults: seenToolResults,
        customMetadata: customMetadata,
      ),
    );

    final List<Part> parts = <Part>[...pendingThoughts];
    pendingThoughts.clear();
    if (step.thinking.isNotEmpty) {
      parts.add(Part.text(step.thinking, thought: true));
    }
    if (step.content.isNotEmpty) {
      parts.add(Part.text(step.content));
    }

    for (int i = 0; i < step.toolCalls.length; i += 1) {
      final AntigravityToolCall tc = step.toolCalls[i];
      final String adkId = tc.id.isNotEmpty
          ? tc.id
          : 'step_${step.stepIndex}_$i';
      if (seenToolCalls != null && !seenToolCalls.add(adkId)) {
        continue;
      }
      final FunctionCall fc = FunctionCall(
        name: tc.name,
        args: Map<String, dynamic>.from(tc.args),
        id: adkId,
      );
      parts.add(Part(functionCall: fc));
      pendingFunctionCalls.add(fc);
    }

    if (parts.isNotEmpty) {
      events.add(
        Event(
          invocationId: invocationId,
          author: author,
          branch: branch,
          customMetadata: metadataCopy,
          content: Content(role: 'model', parts: parts),
        ),
      );
    }
    return events;
  }

  // Text response step.
  if (step.type == StepType.textResponse) {
    if (!step.isCompleteResponse) {
      return events;
    }
    if (pendingFunctionCalls.isNotEmpty) {
      if (step.thinking.isNotEmpty) {
        pendingThoughts.add(Part.text(step.thinking, thought: true));
      }
      return events;
    }

    final List<Part> parts = <Part>[...pendingThoughts];
    pendingThoughts.clear();
    if (step.thinking.isNotEmpty) {
      parts.add(Part.text(step.thinking, thought: true));
    }
    if (step.content.isNotEmpty) {
      parts.add(Part.text(step.content));
    }
    if (parts.isNotEmpty) {
      events.add(
        Event(
          invocationId: invocationId,
          author: author,
          branch: branch,
          customMetadata: metadataCopy,
          content: Content(role: 'model', parts: parts),
        ),
      );
    }
    return events;
  }

  if (step.type != StepType.systemMessage && step.type != StepType.unknown) {
    developer.log(
      'Skipping unhandled StepType: ${step.type} (index=${step.stepIndex})',
      name: 'adk_dart.antigravity.event_converter',
    );
  }

  return events;
}

/// Converts a sequence of [AntigravityStep]s into ADK [Event]s and drains any
/// remaining buffered tool results or buffered thoughts.
List<Event> convertEventsToAdk(
  Iterable<AntigravityStep> steps, {
  required String invocationId,
  required String author,
  String? branch,
  List<FunctionCall>? pendingFunctionCalls,
  List<Part>? pendingThoughts,
  ToolResultBuffer? resultBuffer,
  StreamingMode streamingMode = StreamingMode.none,
  Set<String>? seenToolCalls,
  Set<String>? seenToolResults,
}) {
  final List<FunctionCall> fcs = pendingFunctionCalls ?? <FunctionCall>[];
  final List<Part> thoughts = pendingThoughts ?? <Part>[];
  final ToolResultBuffer buffer = resultBuffer ?? ToolResultBuffer();
  final Set<String> callDedupe = seenToolCalls ?? <String>{};
  final Set<String> resultDedupe = seenToolResults ?? <String>{};
  final List<Event> events = <Event>[];

  for (final AntigravityStep step in steps) {
    events.addAll(
      convertStepToEvents(
        step,
        invocationId: invocationId,
        author: author,
        branch: branch,
        pendingFunctionCalls: fcs,
        pendingThoughts: thoughts,
        resultBuffer: buffer,
        streamingMode: streamingMode,
        seenToolCalls: callDedupe,
        seenToolResults: resultDedupe,
      ),
    );
  }

  events.addAll(
    drainToolResultEvents(
      invocationId: invocationId,
      author: author,
      branch: branch,
      pendingFunctionCalls: fcs,
      resultBuffer: buffer,
      seenToolResults: resultDedupe,
    ),
  );
  if (thoughts.isNotEmpty) {
    events.add(
      Event(
        invocationId: invocationId,
        author: author,
        branch: branch,
        content: Content(role: 'model', parts: List<Part>.from(thoughts)),
      ),
    );
    thoughts.clear();
  }
  return events;
}

/// Extracts the final model text response from [steps], or `null` if none.
String? finalModelText(Iterable<AntigravityStep> steps) {
  final List<AntigravityStep> list = steps.toList(growable: false);
  for (int i = list.length - 1; i >= 0; i--) {
    final AntigravityStep step = list[i];
    if (step.source == StepSource.model &&
        step.type == StepType.textResponse &&
        step.isCompleteResponse &&
        step.content.isNotEmpty) {
      return step.content;
    }
  }
  return null;
}

/// Coalesces consecutive partial model text and thinking delta [events] into
/// consolidated events while preserving non-partial events and order.
List<Event> coalesceAntigravityEvents(List<Event> events) {
  if (events.isEmpty) {
    return const <Event>[];
  }
  final List<Event> coalesced = <Event>[];
  final StringBuffer textBuffer = StringBuffer();
  final StringBuffer thoughtBuffer = StringBuffer();
  Event? pendingAnchor;

  void flushPending() {
    final Event? anchor = pendingAnchor;
    if (anchor == null) {
      return;
    }
    final List<Part> parts = <Part>[
      if (thoughtBuffer.isNotEmpty)
        Part(text: thoughtBuffer.toString(), thought: true),
      if (textBuffer.isNotEmpty) Part.text(textBuffer.toString()),
    ];
    coalesced.add(
      anchor.copyWith(
        partial: false,
        content: Content(role: anchor.content?.role ?? 'model', parts: parts),
      ),
    );
    textBuffer.clear();
    thoughtBuffer.clear();
    pendingAnchor = null;
  }

  for (final Event event in events) {
    final Content? content = event.content;
    final bool isDelta =
        event.partial == true &&
        content != null &&
        content.parts.isNotEmpty &&
        content.parts.every((Part p) => p.text != null && p.functionCall == null);
    if (!isDelta) {
      flushPending();
      coalesced.add(event);
      continue;
    }
    pendingAnchor ??= event;
    for (final Part part in content.parts) {
      if (part.thought) {
        thoughtBuffer.write(part.text);
      } else {
        textBuffer.write(part.text);
      }
    }
  }
  flushPending();
  return coalesced;
}
