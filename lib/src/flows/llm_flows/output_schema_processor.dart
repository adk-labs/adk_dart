/// LLM flow pipeline components and processors.
library;

import 'dart:convert';

import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../events/event.dart';
import '../../models/base_llm.dart';
import '../../models/llm_request.dart';
import '../../tools/set_model_response_tool.dart';
import '../../types/content.dart';
import '../../utils/output_schema_utils.dart';
import '_model_resolution.dart';
import 'base_llm_flow.dart';

/// Handles output schema when the agent also has tools.
class OutputSchemaRequestProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'output_schema';

  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final LlmAgent agent = invocationContext.agent as LlmAgent;
    if (agent.mode == 'task' ||
        agent.outputSchema == null ||
        !hasFunctionTools(agent)) {
      return;
    }
    final BaseLlm resolvedModel = await resolveModelAsync(
      agent,
      invocationContext,
      llmRequest: llmRequest,
    );
    if (canUseOutputSchemaWithTools(resolvedModel)) {
      return;
    }

    // Preserve Python parity fallback for unsupported model+tool combinations.
    final SetModelResponseTool setResponseTool = SetModelResponseTool(
      agent.outputSchema!,
    );
    llmRequest.appendTools(<SetModelResponseTool>[setResponseTool]);
    llmRequest.appendInstructions(<String>[
      'IMPORTANT: You have access to other tools, but you must provide '
          'your final response using the set_model_response tool with the '
          'required structured format. After using any other tools needed '
          'to complete the task, always call set_model_response with your '
          'final answer in the specified schema format.',
    ]);
  }
}

Object? _toJsonableValue(Object? value) {
  if (value == null || value is num || value is bool || value is String) {
    return value;
  }
  if (value is DateTime) {
    return value.toIso8601String();
  }
  if (value is Enum) {
    return value.name;
  }
  if (value is Map) {
    return <String, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        '${entry.key}': _toJsonableValue(entry.value),
    };
  }
  if (value is Iterable) {
    return value.map(_toJsonableValue).toList(growable: false);
  }
  try {
    final Object? jsonValue = (value as dynamic).toJson();
    return _toJsonableValue(jsonValue);
  } catch (_) {
    return '$value';
  }
}

/// The serialized response payload from `set_model_response` tool output.
String? getStructuredModelResponse(Event functionResponseEvent) {
  for (final FunctionResponse functionResponse
      in functionResponseEvent.getFunctionResponses()) {
    if (functionResponse.name == 'set_model_response') {
      final Object? response = functionResponseEvent.actions.setModelResponse;
      if (response == null) {
        return null;
      }
      return jsonEncode(_toJsonableValue(response));
    }
  }
  return null;
}

/// The final model-text event built from [jsonResponse].
Event createFinalModelResponseEvent(
  InvocationContext invocationContext,
  String jsonResponse,
) {
  return Event(
    invocationId: invocationContext.invocationId,
    author: invocationContext.agent.name,
    branch: invocationContext.branch,
    content: Content(role: 'model', parts: <Part>[Part.text(jsonResponse)]),
  );
}
