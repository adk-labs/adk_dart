/// LLM flow pipeline components and processors.
library;

import 'dart:convert';

import '../../agents/base_agent.dart';
import '../../agents/context.dart';
import '../../agents/invocation_context.dart';
import '../../agents/llm_agent.dart';
import '../../agents/readonly_context.dart';
import '../../auth/auth_tool.dart';
import '../../events/event.dart';
import '../../models/llm_request.dart';
import '../../tools/base_tool.dart';
import '../../tools/tool_confirmation.dart';
import '../../tools/tool_context.dart';
import '../../tools/transfer_to_agent_tool.dart';
import '../../types/content.dart';
import 'agent_transfer.dart';
import 'base_llm_flow.dart';
import 'functions.dart' as flow_functions;

/// Resumes tool calls after user answers `adk_request_confirmation`.
class RequestConfirmationLlmRequestProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'request_confirmation';

  @override
  Stream<Event> runAsync(
    InvocationContext invocationContext,
    LlmRequest llmRequest,
  ) async* {
    final Object maybeAgent = invocationContext.agent;
    if (maybeAgent is! LlmAgent) {
      return;
    }
    final LlmAgent agent = maybeAgent;
    final List<Event> events = invocationContext.getEvents(currentBranch: true);
    if (events.isEmpty) {
      return;
    }

    final Map<String, ToolConfirmation> confirmationByRequestId =
        <String, ToolConfirmation>{};
    int confirmationEventIndex = -1;
    bool hasNonConfirmationResponse = false;

    for (int i = events.length - 1; i >= 0; i -= 1) {
      final Event event = events[i];
      if (event.author != 'user') {
        continue;
      }

      final List<FunctionResponse> responses = event.getFunctionResponses();
      if (responses.isEmpty) {
        return;
      }

      for (final FunctionResponse response in responses) {
        if (response.name !=
            flow_functions.requestConfirmationFunctionCallName) {
          hasNonConfirmationResponse = true;
          continue;
        }
        final String? requestId = response.id;
        if (requestId == null || requestId.isEmpty) {
          continue;
        }
        final ToolConfirmation? confirmation = _parseToolConfirmation(
          response.response,
        );
        if (confirmation != null) {
          confirmationByRequestId[requestId] = confirmation;
        }
      }
      confirmationEventIndex = i;
      break;
    }

    if (confirmationByRequestId.isEmpty) {
      return;
    }

    // Map confirmation request fc.id -> original tool fc.id across history,
    // and identify confirmations that were already answered and consumed.
    final Map<String, String> originalIdByConfirmationFcId = <String, String>{};
    final Set<String> answeredConfirmationFcIds = <String>{};
    final Set<String> consumedConfirmationFcIds = <String>{};
    bool consumedInCurrentTurn = false;

    for (int i = 0; i < events.length; i += 1) {
      final Event event = events[i];
      for (final FunctionCall call in event.getFunctionCalls()) {
        if (call.name == flow_functions.requestConfirmationFunctionCallName &&
            call.id != null &&
            call.id!.isNotEmpty) {
          final FunctionCall? originalCall = _readOriginalFunctionCall(
            call.args,
          );
          if (originalCall?.id != null && originalCall!.id!.isNotEmpty) {
            originalIdByConfirmationFcId[call.id!] = originalCall.id!;
          }
        }
      }
      if (event.author == 'user') {
        for (final FunctionResponse response in event.getFunctionResponses()) {
          if (response.name ==
                  flow_functions.requestConfirmationFunctionCallName &&
              response.id != null &&
              response.id!.isNotEmpty) {
            answeredConfirmationFcIds.add(response.id!);
          }
        }
      } else {
        for (final FunctionResponse response in event.getFunctionResponses()) {
          final String? respId = response.id;
          if (respId == null || respId.isEmpty) {
            continue;
          }
          for (final String confFcId in answeredConfirmationFcIds) {
            if (originalIdByConfirmationFcId[confFcId] == respId) {
              consumedConfirmationFcIds.add(confFcId);
              if (i > confirmationEventIndex) {
                consumedInCurrentTurn = true;
              }
            }
          }
        }
      }
    }

    confirmationByRequestId.removeWhere(
      (String reqId, _) => consumedConfirmationFcIds.contains(reqId),
    );
    if (confirmationByRequestId.isEmpty) {
      if (!consumedInCurrentTurn && !hasNonConfirmationResponse) {
        invocationContext.endInvocation = true;
      }
      return;
    }

    final Map<String, AuthConfig> missingCredentials =
        await resolveToolsetCredentials(invocationContext, agent);
    final List<String> toolsetsMissingCredential = missingCredentials.keys
        .map(
          (String id) => id.startsWith(toolsetAuthCredentialIdPrefix)
              ? id.substring(toolsetAuthCredentialIdPrefix.length)
              : id,
        )
        .toList(growable: false);

    final List<BaseTool> tools = await agent.canonicalTools(
      ReadonlyContext(invocationContext),
    );
    final Map<String, BaseTool> toolsDict = <String, BaseTool>{
      for (final BaseTool tool in tools) tool.name: tool,
    };
    final List<BaseAgent> transferTargets = getTransferTargets(agent);
    if (transferTargets.isNotEmpty) {
      final TransferToAgentTool transferTool = TransferToAgentTool(
        agentNames: transferTargets
            .map((BaseAgent target) => target.name)
            .toList(growable: false),
      );
      toolsDict[transferTool.name] = transferTool;
    }

    final (
      Map<String, ToolConfirmation> toolsToResumeWithConfirmation,
      Map<String, FunctionCall> toolsToResumeWithArgs,
    ) = await _resolveConfirmationTargets(
      invocationContext: invocationContext,
      agent: agent,
      events: events,
      confirmationByRequestId: confirmationByRequestId,
      toolsDict: toolsDict,
      toolsetsMissingCredential: toolsetsMissingCredential,
    );

    if (toolsToResumeWithConfirmation.isEmpty) {
      return;
    }

    final Event? functionResponseEvent = await flow_functions
        .handleFunctionCallListAsync(
          invocationContext,
          toolsToResumeWithArgs.values.toList(growable: false),
          toolsDict,
          filters: toolsToResumeWithConfirmation.keys.toSet(),
          toolConfirmationDict: toolsToResumeWithConfirmation,
        );
    if (functionResponseEvent != null) {
      yield functionResponseEvent;
    }
  }

  Future<(Map<String, ToolConfirmation>, Map<String, FunctionCall>)>
  _resolveConfirmationTargets({
    required InvocationContext invocationContext,
    required LlmAgent agent,
    required List<Event> events,
    required Map<String, ToolConfirmation> confirmationByRequestId,
    required Map<String, BaseTool> toolsDict,
    List<String> toolsetsMissingCredential = const <String>[],
  }) async {
    final Map<String, ToolConfirmation> toolConfirmationDict =
        <String, ToolConfirmation>{};
    final Map<String, FunctionCall> originalFcsDict = <String, FunctionCall>{};

    final Map<String, ({FunctionCall fc, Event event})> historyFcs =
        <String, ({FunctionCall fc, Event event})>{};
    for (final Event ev in events) {
      for (final FunctionCall fc in ev.getFunctionCalls()) {
        final String? fcId = fc.id;
        if (fcId != null &&
            fcId.isNotEmpty &&
            fc.name != flow_functions.requestConfirmationFunctionCallName) {
          historyFcs[fcId] = (fc: fc, event: ev);
        }
      }
    }

    final Set<String> dynamicallyRequestedFcIds = <String>{};
    for (final Event ev in events) {
      final Map<String, Object> requestedToolConfirmations =
          ev.actions.requestedToolConfirmations;
      if (requestedToolConfirmations.isEmpty) {
        continue;
      }
      for (final FunctionResponse fr in ev.getFunctionResponses()) {
        final String? frId = fr.id;
        if (frId != null && requestedToolConfirmations.containsKey(frId)) {
          dynamicallyRequestedFcIds.add(frId);
        }
      }
    }

    for (final Event event in events) {
      // If this confirmation request was authored by another agent, skip it to
      // let that agent's processor handle it.
      if (event.author.isNotEmpty && event.author != agent.name) {
        continue;
      }
      final List<FunctionCall> eventFunctionCalls = event.getFunctionCalls();
      if (eventFunctionCalls.isEmpty) {
        continue;
      }

      for (final FunctionCall call in eventFunctionCalls) {
        final String? requestId = call.id;
        if (requestId == null ||
            !confirmationByRequestId.containsKey(requestId)) {
          continue;
        }
        if (call.name != flow_functions.requestConfirmationFunctionCallName) {
          continue;
        }

        final Object? rawOriginal = call.args['originalFunctionCall'];
        if (rawOriginal is! Map) {
          continue;
        }
        final FunctionCall parsedOriginal = _parseOriginalFunctionCallMap(
          rawOriginal,
        );
        final String? originalId = parsedOriginal.id;
        if (originalId == null || originalId.isEmpty) {
          throw ArgumentError('Original function call ID is missing.');
        }
        final String toolName = parsedOriginal.name;
        if (toolName.isEmpty) {
          throw ArgumentError('Original function call name is missing.');
        }

        // Check 1: Does original FC exist in history and belong to this agent?
        final ({FunctionCall fc, Event event})? originalFcInfo =
            historyFcs[originalId];
        if (originalFcInfo == null) {
          throw ArgumentError(
            "Original function call for ID '$originalId' not found in session history.",
          );
        }
        if (originalFcInfo.event.author != agent.name) {
          continue;
        }

        final BaseTool? tool = toolsDict[toolName];
        if (tool == null) {
          final StringBuffer message = StringBuffer(
            "Tool '$toolName' is not registered.",
          );
          if (toolsetsMissingCredential.isNotEmpty) {
            message.write(
              ' Toolsets with no credential, whose tools may be missing: '
              '${toolsetsMissingCredential.join(', ')}.',
            );
          }
          throw ArgumentError(message.toString());
        }

        // Check 2: Does the tool require confirmation statically or dynamically?
        final ToolContext tempToolContext = Context(
          invocationContext,
          functionCallId: originalId,
        );
        final bool requiresConfirmation = await tool.checkRequireConfirmation(
          parsedOriginal.args,
          tempToolContext,
        );
        final bool requestedInHistory = dynamicallyRequestedFcIds.contains(
          originalId,
        );
        if (!requiresConfirmation && !requestedInHistory) {
          throw ArgumentError("Tool '$toolName' does not require confirmation.");
        }

        // Check 3: Does the original function call match name and arguments?
        final FunctionCall originalFcInHistory = originalFcInfo.fc;
        if (originalFcInHistory.name != toolName) {
          throw ArgumentError(
            "Function call name mismatch for ID '$originalId': "
            "history has '${originalFcInHistory.name}', "
            "confirmation has '$toolName'.",
          );
        }
        if (!_deepEquals(originalFcInHistory.args, parsedOriginal.args)) {
          throw ArgumentError(
            "Function call arguments mismatch for ID '$originalId'.",
          );
        }

        toolConfirmationDict[originalId] = confirmationByRequestId[requestId]!;
        originalFcsDict[originalId] = parsedOriginal;
      }
    }

    return (toolConfirmationDict, originalFcsDict);
  }

  FunctionCall _parseOriginalFunctionCallMap(Map<Object?, Object?> raw) {
    final Map<String, dynamic> copied = <String, dynamic>{
      for (final MapEntry<Object?, Object?> entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };
    final Object? nameRaw = copied['name'];
    final Object? idRaw = copied['id'];
    final Object? argsRaw = copied['args'];
    return FunctionCall(
      name: nameRaw is String ? nameRaw : '',
      id: idRaw is String && idRaw.isNotEmpty ? idRaw : null,
      args: argsRaw is Map
          ? <String, dynamic>{
              for (final MapEntry<Object?, Object?> entry in argsRaw.entries)
                if (entry.key is String) entry.key as String: entry.value,
            }
          : <String, dynamic>{},
    );
  }

  bool _deepEquals(Object? a, Object? b) {
    if (identical(a, b)) {
      return true;
    }
    if (a is Map && b is Map) {
      if (a.length != b.length) {
        return false;
      }
      for (final Object? key in a.keys) {
        if (!b.containsKey(key) || !_deepEquals(a[key], b[key])) {
          return false;
        }
      }
      return true;
    }
    if (a is List && b is List) {
      if (a.length != b.length) {
        return false;
      }
      for (int i = 0; i < a.length; i += 1) {
        if (!_deepEquals(a[i], b[i])) {
          return false;
        }
      }
      return true;
    }
    return a == b;
  }

  FunctionCall? _readOriginalFunctionCall(Map<String, dynamic> args) {
    final Object? raw = args['originalFunctionCall'];
    if (raw is! Map) {
      return null;
    }

    final Object? nameRaw = raw['name'];
    if (nameRaw is! String || nameRaw.isEmpty) {
      return null;
    }

    final Map<String, dynamic> copied = <String, dynamic>{
      for (final MapEntry<Object?, Object?> entry in raw.entries)
        if (entry.key is String) entry.key as String: entry.value,
    };

    final Object? idRaw = copied['id'];
    final Object? argsRaw = copied['args'];
    return FunctionCall(
      name: nameRaw,
      id: idRaw is String && idRaw.isNotEmpty ? idRaw : null,
      args: argsRaw is Map
          ? <String, dynamic>{
              for (final MapEntry<Object?, Object?> entry in argsRaw.entries)
                if (entry.key is String) entry.key as String: entry.value,
            }
          : <String, dynamic>{},
    );
  }

  ToolConfirmation? _parseToolConfirmation(Map<String, dynamic> payload) {
    Object? source = payload;
    if (payload.length == 1 && payload.containsKey('response')) {
      source = payload['response'];
      if (source is String) {
        try {
          source = jsonDecode(source);
        } catch (_) {
          source = <String, dynamic>{'confirmed': source == 'true'};
        }
      }
    }

    if (source is ToolConfirmation) {
      return ToolConfirmation(
        hint: source.hint,
        payload: source.payload,
        confirmed: source.confirmed,
      );
    }

    if (source is! Map) {
      return null;
    }

    final Map<Object?, Object?> map = source;
    final Object? confirmedRaw = map['confirmed'];
    bool? confirmed;
    if (confirmedRaw is bool) {
      confirmed = confirmedRaw;
    } else if (confirmedRaw is String) {
      if (confirmedRaw.toLowerCase() == 'true') {
        confirmed = true;
      } else if (confirmedRaw.toLowerCase() == 'false') {
        confirmed = false;
      }
    }

    return ToolConfirmation(
      hint: map['hint'] is String ? map['hint'] as String : null,
      payload: map['payload'],
      confirmed: confirmed,
    );
  }
}
