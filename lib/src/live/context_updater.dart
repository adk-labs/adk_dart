/// Live connection context updater for instructions and tool declarations.
library;

import 'dart:developer' as developer;

import '../agents/invocation_context.dart';
import '../agents/run_config.dart';
import '../flows/llm_flows/base_llm_flow.dart';
import '../models/base_llm_connection.dart';
import '../models/llm_request.dart';
import '../sessions/session.dart';
import '../types/content.dart';

const Set<String> _contextProcessors = <String>{
  'instructions',
  'identity',
  'nl_planning',
  'agent_transfer',
  'agent_tools',
  'dynamic_instructions',
};

const Set<String> _skippedProcessors = <String>{
  'basic',
  'auth',
  'code_execution',
  'request_confirmation',
  'compaction',
  'interactions',
  'contents',
  'context_cache',
  'output_schema',
  'toolset_auth',
};

/// Updates the instruction and tools of one live connection.
class ContextUpdater {
  /// Creates a context updater bound to [flow], [llmConnection],
  /// [invocationContext], and [llmRequest].
  ContextUpdater({
    required BaseLlmFlow flow,
    required BaseLlmConnection llmConnection,
    required InvocationContext invocationContext,
    required LlmRequest llmRequest,
  }) : _flow = flow,
       _llmConnection = llmConnection,
       _invocationContext = invocationContext,
       _llmRequest = llmRequest {
    final RunConfig? runConfig = invocationContext.runConfig;
    _updatesEnabled =
        runConfig == null ||
        (runConfig.enableLiveContextUpdates && !runConfig.supportCfc);

    if (_updatesEnabled) {
      final List<String> unknown = _unknownProcessors(flow);
      if (unknown.isNotEmpty) {
        developer.log(
          'Live context updates are off: a rebuild cannot rerun request '
          'processors $unknown.',
          name: 'adk_dart.live.context_updater',
        );
        _updatesEnabled = false;
      }
    }

    if (_updatesEnabled && !llmConnection.supportsContextUpdate) {
      developer.log(
        '${llmConnection.runtimeType} cannot update the instruction or tools '
        'in place: it does not implement sendContextUpdate.',
        name: 'adk_dart.live.context_updater',
      );
      _updatesEnabled = false;
    }
  }

  final BaseLlmFlow _flow;
  final BaseLlmConnection _llmConnection;
  final InvocationContext _invocationContext;
  final LlmRequest _llmRequest;

  // The first call always rebuilds, so state saved while reconnecting applies.
  bool _turnEnded = true;
  int _eventsSeen = 0;
  Map<String, Object?>? _stateSeen;
  late bool _updatesEnabled;

  /// Makes the next [updateContext] call rebuild.
  ///
  /// The receive loop calls this as soon as the model ends a turn, before the
  /// turn's end is saved to the session. A request sent in between still gets
  /// the new instruction and tools.
  void markTurnEnded() {
    _turnEnded = true;
  }

  /// Sends the instruction and tools if they changed.
  ///
  /// Rebuilds only if a turn ended or an event changed state since the last
  /// call. A turn end covers changes outside state, such as an instruction
  /// provider's.
  Future<void> updateContext() async {
    if (!_updatesEnabled) {
      return;
    }

    final Session session = _invocationContext.session;
    final bool eventsAppended = session.events.length != _eventsSeen;
    if (!_turnEnded && !eventsAppended) {
      return;
    }
    _eventsSeen = session.events.length;
    if (!_turnEnded && _deepEquals(session.state, _stateSeen)) {
      return;
    }

    // Cleared before the rebuild awaits, so a turn end during it is kept.
    _turnEnded = false;
    try {
      _stateSeen = _deepCopyMap(session.state);
    } catch (_) {
      _stateSeen = null;
    }

    final LlmRequest scratch;
    try {
      scratch = await _buildLiveContext(
        _flow,
        _invocationContext,
        _llmRequest,
      );
    } catch (error, stackTrace) {
      developer.log(
        'Failed to rebuild the live instruction and tools.',
        name: 'adk_dart.live.context_updater',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }

    final String? instruction = scratch.config.systemInstruction;
    final List<ToolDeclaration> tools =
        scratch.config.tools ?? <ToolDeclaration>[];
    final GenerateContentConfig config = _llmRequest.config;
    final bool instructionChanged = instruction != config.systemInstruction;
    final bool toolsChanged = !_toolsListEquals(
      tools,
      config.tools ?? <ToolDeclaration>[],
    );
    if (!instructionChanged && !toolsChanged) {
      return;
    }

    final String? newInstruction = instructionChanged
        ? (instruction ?? '')
        : null;
    final List<ToolDeclaration>? newTools = toolsChanged ? tools : null;
    try {
      await _llmConnection.sendContextUpdate(
        systemInstruction: newInstruction,
        tools: newTools,
      );
    } on StateError catch (error) {
      developer.log(
        '${_llmConnection.runtimeType} cannot update the instruction or tools '
        'in place; changes apply from the next live run: $error',
        name: 'adk_dart.live.context_updater',
      );
      _updatesEnabled = false;
      return;
    } on UnsupportedError catch (error) {
      developer.log(
        '${_llmConnection.runtimeType} cannot update the instruction or tools '
        'in place; changes apply from the next live run: $error',
        name: 'adk_dart.live.context_updater',
      );
      _updatesEnabled = false;
      return;
    } catch (error, stackTrace) {
      developer.log(
        'Failed to send the live instruction and tools.',
        name: 'adk_dart.live.context_updater',
        error: error,
        stackTrace: stackTrace,
      );
      return;
    }

    // Reconnects build their setup from llmRequest.
    config.systemInstruction = instruction;
    config.tools = scratch.config.tools;
    _llmRequest.toolsDict = scratch.toolsDict;
  }
}

List<String> _unknownProcessors(BaseLlmFlow flow) {
  final Set<String> known = <String>{
    ..._contextProcessors,
    ..._skippedProcessors,
  };
  final List<String> unknown = <String>[];
  for (final BaseLlmRequestProcessor processor in flow.iterRequestProcessors()) {
    if (!known.contains(processor.name)) {
      unknown.add(
        processor.name.isNotEmpty
            ? processor.name
            : processor.runtimeType.toString(),
      );
    }
  }
  return unknown;
}

Future<LlmRequest> _buildLiveContext(
  BaseLlmFlow flow,
  InvocationContext invocationContext,
  LlmRequest llmRequest,
) async {
  final LlmRequest scratch = LlmRequest(
    model: llmRequest.model,
    config: llmRequest.config.copyWith(systemInstruction: null, tools: null),
    liveConnectConfig: llmRequest.liveConnectConfig.copyWith(),
  );
  for (final BaseLlmRequestProcessor processor in flow.iterRequestProcessors()) {
    if (!_contextProcessors.contains(processor.name)) {
      continue;
    }
    await for (final _ in processor.runAsync(invocationContext, scratch)) {
      // Drain processor stream without forwarding events.
    }
  }
  return scratch;
}

Map<String, Object?> _deepCopyMap(Map<String, Object?> source) {
  return <String, Object?>{
    for (final MapEntry<String, Object?> entry in source.entries)
      entry.key: _deepCopyValue(entry.value),
  };
}

Object? _deepCopyValue(Object? value) {
  if (value is Map) {
    return <Object?, Object?>{
      for (final MapEntry<Object?, Object?> entry in value.entries)
        entry.key: _deepCopyValue(entry.value),
    };
  }
  if (value is List) {
    return value.map(_deepCopyValue).toList();
  }
  if (value is Set) {
    return value.map(_deepCopyValue).toSet();
  }
  if (value is Content) {
    return value.copyWith();
  }
  return value;
}

bool _deepEquals(Object? a, Object? b) {
  if (identical(a, b)) {
    return true;
  }
  if (a == null || b == null) {
    return false;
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
  if (a is Set && b is Set) {
    if (a.length != b.length) {
      return false;
    }
    return a.every(b.contains);
  }
  return a == b;
}

bool _toolsListEquals(List<ToolDeclaration> a, List<ToolDeclaration> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i += 1) {
    if (!_toolEquals(a[i], b[i])) {
      return false;
    }
  }
  return true;
}

bool _toolEquals(ToolDeclaration a, ToolDeclaration b) {
  if (a.functionDeclarations.length != b.functionDeclarations.length) {
    return false;
  }
  for (int i = 0; i < a.functionDeclarations.length; i += 1) {
    final FunctionDeclaration fa = a.functionDeclarations[i];
    final FunctionDeclaration fb = b.functionDeclarations[i];
    if (fa.name != fb.name ||
        fa.description != fb.description ||
        fa.behavior != fb.behavior ||
        !_deepEquals(fa.parameters, fb.parameters) ||
        !_deepEquals(fa.response, fb.response)) {
      return false;
    }
  }
  return _deepEquals(a.googleSearch, b.googleSearch) &&
      _deepEquals(a.googleSearchRetrieval, b.googleSearchRetrieval) &&
      _deepEquals(a.urlContext, b.urlContext) &&
      _deepEquals(a.codeExecution, b.codeExecution) &&
      _deepEquals(a.googleMaps, b.googleMaps) &&
      _deepEquals(a.enterpriseWebSearch, b.enterpriseWebSearch) &&
      _deepEquals(a.retrieval, b.retrieval) &&
      _deepEquals(a.computerUse, b.computerUse);
}
