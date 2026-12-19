/// Tool adapter for delegating execution to nested agents.
library;

import 'dart:convert';

import '../agents/abort_signal.dart';
import '../agents/base_agent.dart';
import '../agents/common_configs.dart';
import '../agents/config_agent_utils.dart';
import '../agents/context_cache_config.dart';
import '../agents/invocation_context.dart';
import '../agents/llm_agent.dart';
import '../agents/remote_a2a_agent.dart';
import '../agents/run_config.dart';
import '../apps/app.dart';
import '../apps/llm_event_summarizer.dart';
import '../errors/input_validation_error.dart';
import '../events/event.dart';
import '../events/interrupts.dart';
import '../events/node_path_builder.dart';
import '../events/rewind_events.dart';
import '../flows/llm_flows/persist_barrier.dart';
import '../agents/llm/task/finish_task_tool.dart';
import '../models/base_llm.dart';
import '../models/llm_request.dart';
import '../memory/in_memory_memory_service.dart';
import '../platform/uuid.dart';
import '../plugins/base_plugin.dart';
import '../plugins/plugin_manager.dart';
import '../runners/runner.dart';
import '../sessions/in_memory_session_service.dart';
import '../sessions/state.dart';
import '../types/content.dart';
import '../utils/variant_utils.dart';
import '../workflow/workflow.dart';
import 'base_tool.dart';
import 'tool_configs.dart';
import '_forwarding_artifact_service.dart';
import 'tool_context.dart';

EventsCompactionConfig? _nestedCompactionConfig(
  InvocationContext? invocationContext,
) {
  final EventsCompactionConfig? config =
      invocationContext?.eventsCompactionConfig;
  if (config == null ||
      config.tokenThreshold == null ||
      config.eventRetentionSize == null) {
    return null;
  }
  return EventsCompactionConfig(
    compactionInterval: 0,
    overlapSize: 0,
    tokenThreshold: config.tokenThreshold,
    eventRetentionSize: config.eventRetentionSize,
    summarizer: config.summarizer,
  );
}

class _NestedCompactionPlugin extends BasePlugin {
  _NestedCompactionPlugin(this.compactionConfig)
    : super(name: '_adk_agent_tool_nested_compaction');

  final EventsCompactionConfig compactionConfig;

  @override
  Future<Content?> onUserMessageCallback({
    required InvocationContext invocationContext,
    required Content userMessage,
  }) async {
    invocationContext.eventsCompactionConfig = compactionConfig;
    return null;
  }

  @override
  Future<Content?> beforeRunCallback({
    required InvocationContext invocationContext,
  }) async {
    invocationContext.eventsCompactionConfig = compactionConfig;
    return null;
  }

  @override
  Future<Content?> beforeAgentCallback({
    required BaseAgent agent,
    required Object callbackContext,
  }) async {
    if (compactionConfig.summarizer == null &&
        agent is LlmAgent &&
        agent.model is BaseLlm) {
      compactionConfig.summarizer = LlmEventSummarizer(
        llm: agent.canonicalModel,
      );
    }
    return null;
  }

  @override
  Future<void> afterRunCallback({
    required InvocationContext invocationContext,
  }) async {
    invocationContext.eventsCompactionConfig = null;
  }
}

class _NestedParentInvocationPlugin extends BasePlugin {
  _NestedParentInvocationPlugin({
    required this.parentInvocationId,
    required this.parentSessionId,
  }) : super(name: '_adk_agent_tool_parent_invocation');

  final String parentInvocationId;
  final String parentSessionId;

  void _stamp(InvocationContext invocationContext) {
    invocationContext.parentInvocationId = parentInvocationId;
    if (parentSessionId.isNotEmpty) {
      invocationContext.privateMetadata['_adk_parent_session_id'] =
          parentSessionId;
    }
  }

  @override
  Future<Content?> onUserMessageCallback({
    required InvocationContext invocationContext,
    required Content userMessage,
  }) async {
    _stamp(invocationContext);
    return null;
  }

  @override
  Future<Content?> beforeRunCallback({
    required InvocationContext invocationContext,
  }) async {
    _stamp(invocationContext);
    return null;
  }
}

String _toCamelAlias(String snakeCase) {
  final List<String> parts = snakeCase.split('_');
  if (parts.length <= 1) {
    return snakeCase;
  }
  final StringBuffer buffer = StringBuffer(parts.first);
  for (int i = 1; i < parts.length; i += 1) {
    final String part = parts[i];
    if (part.isEmpty) {
      continue;
    }
    buffer.write(part[0].toUpperCase());
    if (part.length > 1) {
      buffer.write(part.substring(1));
    }
  }
  return buffer.toString();
}

String? _applyAliasGenerator(Object? generator, String fieldName) {
  if (generator is String Function(String)) {
    return generator(fieldName);
  }
  if (generator is String) {
    final String normalized = generator.trim().toLowerCase();
    if (normalized == 'to_camel' ||
        normalized == 'tocamel' ||
        normalized == 'camel' ||
        normalized == 'camel_case') {
      return _toCamelAlias(fieldName);
    }
  }
  return null;
}

String _canonicalFieldName(String propertyKey, Map? propSchema) {
  if (propSchema != null) {
    final Object? explicitFieldName =
        propSchema['field_name'] ?? propSchema['fieldName'];
    if (explicitFieldName is String && explicitFieldName.isNotEmpty) {
      return explicitFieldName;
    }
  }
  return propertyKey;
}

List<Object> _propertyAliases(
  String propertyKey,
  String canonicalName,
  Map? propSchema,
  Object? aliasGenerator,
) {
  final List<Object> aliases = <Object>[propertyKey, canonicalName];
  final String? generated = _applyAliasGenerator(aliasGenerator, canonicalName);
  if (generated != null && generated.isNotEmpty) {
    aliases.add(generated);
  }
  if (propSchema != null) {
    for (final String key in const <String>[
      'alias',
      'validation_alias',
      'validationAlias',
      'serialization_alias',
      'serializationAlias',
    ]) {
      final Object? rawAlias = propSchema[key];
      if (rawAlias is String && rawAlias.isNotEmpty) {
        aliases.add(rawAlias);
      } else if (rawAlias is List && rawAlias.isNotEmpty) {
        aliases.add(rawAlias);
      } else if (rawAlias is Map && rawAlias['path'] is List) {
        aliases.add(rawAlias['path'] as List);
      }
    }
  }
  return aliases;
}

(bool, Object?) _lookupPath(Map<String, Object?> source, List path) {
  Object? current = source;
  for (final Object? segment in path) {
    if (segment is String) {
      if (current is Map && current.containsKey(segment)) {
        current = current[segment];
      } else {
        return (false, null);
      }
    } else if (segment is int) {
      if (current is List && segment >= 0 && segment < current.length) {
        current = current[segment];
      } else {
        return (false, null);
      }
    } else {
      return (false, null);
    }
  }
  return (true, current);
}

/// Canonicalizes [data] against [schema], resolving field aliases, applying
/// defaults, and stripping `null` values (`exclude_none=True, by_alias=False`).
Object? _canonicalizeInputForSchema(Object? schema, Object? data) {
  if (schema is! Map || data == null) {
    return data;
  }
  final Map<String, Object?> schemaMap = <String, Object?>{
    for (final MapEntry<Object?, Object?> entry in schema.entries)
      '${entry.key}': entry.value,
  };
  final Object? rawType = schemaMap['type'];
  final String? type = rawType is String ? rawType.toLowerCase() : null;
  if (type == 'array' && data is List) {
    final Object? itemsSchema = schemaMap['items'];
    return <Object?>[
      for (final Object? item in data)
        _canonicalizeInputForSchema(itemsSchema, item),
    ];
  }
  if (data is! Map) {
    return data;
  }
  final Map<String, Object?> inputMap = <String, Object?>{
    for (final MapEntry<Object?, Object?> entry in data.entries)
      '${entry.key}': entry.value,
  };
  final Object? rawProperties = schemaMap['properties'];
  if (rawProperties is! Map) {
    final Map<String, Object?> cleaned = <String, Object?>{};
    inputMap.forEach((String k, Object? v) {
      if (v != null) {
        cleaned[k] = v;
      }
    });
    return cleaned;
  }

  final Object? aliasGenerator =
      schemaMap['alias_generator'] ?? schemaMap['aliasGenerator'];
  final Map<String, Object?> result = <String, Object?>{};
  final Set<String> consumedKeys = <String>{};

  for (final MapEntry<Object?, Object?> propEntry in rawProperties.entries) {
    final String propKey = '${propEntry.key}';
    final Map? propSchema = propEntry.value is Map
        ? propEntry.value as Map
        : null;
    final String canonicalName = _canonicalFieldName(propKey, propSchema);
    final List<Object> candidates = _propertyAliases(
      propKey,
      canonicalName,
      propSchema,
      aliasGenerator,
    );

    bool found = false;
    Object? rawValue;
    for (final Object candidate in candidates) {
      if (candidate is String && inputMap.containsKey(candidate)) {
        found = true;
        rawValue = inputMap[candidate];
        consumedKeys.add(candidate);
        break;
      } else if (candidate is List && candidate.isNotEmpty) {
        final (bool matched, Object? extracted) = _lookupPath(
          inputMap,
          candidate,
        );
        if (matched) {
          found = true;
          rawValue = extracted;
          if (candidate.first is String) {
            consumedKeys.add(candidate.first as String);
          }
          break;
        }
      }
    }

    if (!found && propSchema != null && propSchema.containsKey('default')) {
      found = true;
      rawValue = propSchema['default'];
    }

    if (found) {
      final Object? canonicalValue = _canonicalizeInputForSchema(
        propSchema,
        rawValue,
      );
      if (canonicalValue != null) {
        result[canonicalName] = canonicalValue;
      }
    }
  }

  // Preserve any extra keys not matched by schema properties if non-null.
  inputMap.forEach((String key, Object? value) {
    if (!consumedKeys.contains(key) &&
        !result.containsKey(key) &&
        value != null) {
      result[key] = value;
    }
  });

  return result;
}

Object? _normalizeInputSchemaForValidation(Object? schema) {
  if (schema is! Map) {
    return schema;
  }
  final Map<String, Object?> normalized = <String, Object?>{
    for (final MapEntry<Object?, Object?> entry in schema.entries)
      '${entry.key}': entry.value,
  };
  final Object? rawType = normalized['type'];
  if (rawType is String) {
    normalized['type'] = rawType.toLowerCase();
  } else if (rawType == null &&
      (normalized.containsKey('properties') ||
          normalized.containsKey('required'))) {
    normalized['type'] = 'object';
  }
  final Object? aliasGenerator =
      normalized['alias_generator'] ?? normalized['aliasGenerator'];
  final Map<String, String> aliasToCanonical = <String, String>{};
  final Object? properties = normalized['properties'];
  if (properties is Map) {
    final Map<String, Object?> normalizedProps = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in properties.entries) {
      final String propKey = '${entry.key}';
      final Map? propSchema = entry.value is Map ? entry.value as Map : null;
      final String canonicalName = _canonicalFieldName(propKey, propSchema);
      for (final Object alias in _propertyAliases(
        propKey,
        canonicalName,
        propSchema,
        aliasGenerator,
      )) {
        if (alias is String) {
          aliasToCanonical[alias] = canonicalName;
        }
      }
      normalizedProps[canonicalName] = _normalizeInputSchemaForValidation(
        entry.value,
      );
    }
    normalized['properties'] = normalizedProps;
  }
  final Object? required = normalized['required'];
  if (required is List) {
    normalized['required'] = <String>[
      for (final Object? req in required)
        aliasToCanonical['$req'] ?? '$req',
    ];
  }
  return normalized;
}

Map<String, Object?> _argValidationError(String toolName, Object error) {
  return <String, Object?>{
    'error':
        'Invoking `$toolName()` failed due to argument validation errors:\n'
        '$error\n'
        'You could retry calling this tool with corrected argument types.',
  };
}

String _partToText(Part part) {
  final String? text = part.text;
  if (text != null && text.isNotEmpty) {
    return text;
  }

  final Object? codeExecutionResult = part.codeExecutionResult;
  if (codeExecutionResult != null) {
    final Map<String, Object?> result = _objectMap(codeExecutionResult);
    final String output =
        _stringValue(result['output']) ??
        _stringValue(result['result']) ??
        '$codeExecutionResult';
    return output.replaceFirst(RegExp(r'\n+$'), '');
  }

  final Object? executableCode = part.executableCode;
  if (executableCode != null) {
    final Map<String, Object?> code = _objectMap(executableCode);
    return _stringValue(code['code']) ?? '$executableCode';
  }

  return '';
}

Map<String, Object?> _objectMap(Object? value) {
  if (value is Map<String, Object?>) {
    return value;
  }
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
    );
  }
  return <String, Object?>{};
}

String? _stringValue(Object? value) => value is String ? value : null;

const int _agentToolMaxCacheTtlSeconds = 300;

const String _taskAgentToolSuffix =
    'IMPORTANT: This tool delegates execution to a specialized agent. '
    'Do NOT call this tool in parallel with any other tools.';

Map<String, dynamic> _defaultTaskInputSchema() {
  return <String, dynamic>{
    'type': 'object',
    'properties': <String, dynamic>{
      'request': <String, dynamic>{
        'type': 'string',
        'description':
            'Detailed instructions or context for the task sub-agent.',
      },
    },
    'required': <String>['request'],
  };
}

/// Configuration model for [AgentTool].
class AgentToolConfig extends BaseToolConfig {
  /// Creates an [AgentTool] configuration.
  AgentToolConfig({
    required this.agent,
    this.skipSummarization = false,
    this.includePlugins = true,
    this.propagateGroundingMetadata = false,
    super.extras,
  });

  /// Target agent reference (`AgentRefConfig`, path, code, or [BaseAgent]).
  final Object agent;

  /// Whether model-side summarization is skipped after tool execution.
  final bool skipSummarization;

  /// Whether parent runner plugins are inherited by the child runner.
  final bool includePlugins;

  /// Whether child grounding metadata is made available to the parent response.
  final bool propagateGroundingMetadata;

  /// Decodes an [AgentToolConfig] from JSON/YAML [json] map.
  factory AgentToolConfig.fromJson(Map<String, Object?> json) {
    final Object? rawAgent = json['agent'];
    if (rawAgent == null) {
      throw ArgumentError('AgentToolConfig requires an `agent` field.');
    }
    final Object agentRef = rawAgent is Map
        ? AgentRefConfig.fromJson(
            rawAgent.map((Object? k, Object? v) => MapEntry('$k', v)),
          )
        : rawAgent;
    return AgentToolConfig(
      agent: agentRef,
      skipSummarization:
          (json['skip_summarization'] ?? json['skipSummarization']) == true,
      includePlugins:
          (json['include_plugins'] ?? json['includePlugins']) as bool? ?? true,
      propagateGroundingMetadata:
          (json['propagate_grounding_metadata'] ??
              json['propagateGroundingMetadata']) ==
          true,
    );
  }

  /// Encodes this config into a JSON-compatible map.
  Map<String, Object?> toJson() {
    final Object serializedAgent = switch (agent) {
      AgentRefConfig ref => ref.toJson(),
      BaseAgent baseAgent => baseAgent.name,
      _ => agent,
    };
    return <String, Object?>{
      'agent': serializedAgent,
      'skip_summarization': skipSummarization,
      'include_plugins': includePlugins,
      'propagate_grounding_metadata': propagateGroundingMetadata,
    };
  }
}

/// Tool adapter that executes another agent as a tool call.
///
/// ```dart
/// final mathSpecialist = LlmAgent(
///   name: 'math_specialist',
///   description: 'Solves arithmetic and algebra problems.',
///   model: 'gemini-2.5-flash',
/// );
///
/// final rootAgent = LlmAgent(
///   name: 'coordinator',
///   model: 'gemini-2.5-flash',
///   tools: [AgentTool(agent: mathSpecialist)],
/// );
/// ```
class AgentTool extends BaseTool {
  /// Creates a tool wrapper that delegates execution to [agent].
  AgentTool({
    required this.agent,
    this.skipSummarization = false,
    this.includePlugins = true,
    this.propagateGroundingMetadata = false,
  }) : super(name: agent.name, description: agent.description);

  /// Agent invoked by this tool.
  final BaseAgent agent;

  /// Whether model-side summarization is skipped after tool execution.
  final bool skipSummarization;

  /// Whether parent runner plugins are inherited by the child runner.
  final bool includePlugins;

  /// Whether child grounding metadata is made available to the parent response.
  @override
  final bool propagateGroundingMetadata;

  /// Builds an [AgentTool] from serialized [config] (`AgentToolConfig`,
  /// `ToolArgsConfig`, or `Map<String, Object?>`).
  static AgentTool fromConfig(
    Object config, {
    String configAbsPath = '',
    AgentConfigResolvers? resolvers,
  }) {
    final AgentToolConfig parsed = switch (config) {
      AgentToolConfig c => c,
      ToolArgsConfig c => AgentToolConfig.fromJson(c.values),
      Map m => AgentToolConfig.fromJson(
        m.map((Object? k, Object? v) => MapEntry('$k', v)),
      ),
      _ => throw ArgumentError(
        'Unsupported AgentTool config type: ${config.runtimeType}',
      ),
    };

    final BaseAgent resolvedAgent;
    if (parsed.agent is BaseAgent) {
      resolvedAgent = parsed.agent as BaseAgent;
    } else if (parsed.agent is AgentRefConfig) {
      resolvedAgent = resolveAgentReference(
        parsed.agent as AgentRefConfig,
        configAbsPath,
        resolvers: resolvers ?? AgentConfigResolvers(),
      );
    } else if (parsed.agent is String) {
      final String refStr = (parsed.agent as String).trim();
      final bool looksLikePath =
          refStr.contains('/') ||
          refStr.contains(r'\') ||
          refStr.endsWith('.yaml') ||
          refStr.endsWith('.yml');
      final AgentRefConfig refConfig = looksLikePath
          ? AgentRefConfig(configPath: refStr)
          : AgentRefConfig(code: refStr);
      resolvedAgent = resolveAgentReference(
        refConfig,
        configAbsPath,
        resolvers: resolvers ?? AgentConfigResolvers(),
      );
    } else {
      throw ArgumentError(
        'Unsupported agent reference in AgentToolConfig: ${parsed.agent}',
      );
    }

    return AgentTool(
      agent: resolvedAgent,
      skipSummarization: parsed.skipSummarization,
      includePlugins: parsed.includePlugins,
      propagateGroundingMetadata: parsed.propagateGroundingMetadata,
    );
  }

  @override
  FunctionDeclaration? getDeclaration() {
    final Map<String, dynamic>? inputSchema = _schemaAsJsonMap(
      _getInputSchema(agent),
    );
    final Object? outputSchema = _getOutputSchema(agent);
    final Map<String, dynamic>? responseSchema =
        getGoogleLlmVariant() != GoogleLLMVariant.geminiApi
        ? (_schemaAsJsonMap(outputSchema) ??
              <String, dynamic>{
                'type': outputSchema != null ? 'object' : 'string',
              })
        : null;
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters:
          inputSchema ??
          <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'request': <String, dynamic>{'type': 'string'},
            },
            'required': <String>['request'],
          },
      response: responseSchema,
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? inputSchema = _getInputSchema(agent);
    final String requestText;
    if (inputSchema != null) {
      try {
        final Object? canonicalArgs = _canonicalizeInputForSchema(
          inputSchema,
          args,
        );
        final Object? validatedInput = validateNodeData(
          _normalizeInputSchemaForValidation(inputSchema),
          canonicalArgs,
        );
        requestText = jsonEncode(validatedInput);
      } on InputValidationError catch (error) {
        return _argValidationError(name, error);
      } on ArgumentError catch (error) {
        return _argValidationError(name, error);
      }
    } else {
      requestText = _resolveRequestText(args);
    }

    if (skipSummarization) {
      toolContext.actions.skipSummarization = true;
    }

    final Object? outputSchema = _getOutputSchema(agent);
    final invocationContext = toolContext.invocationContext;
    final String childAppName = invocationContext.appName.isEmpty
        ? agent.name
        : invocationContext.appName;
    final EventsCompactionConfig? nestedCompactionConfig =
        _nestedCompactionConfig(invocationContext);
    final Runner runner = Runner(
      appName: childAppName,
      agent: agent,
      artifactService: ForwardingArtifactService(toolContext),
      sessionService: InMemorySessionService(),
      memoryService: invocationContext.memoryService ?? InMemoryMemoryService(),
      credentialService: invocationContext.credentialService,
      skipPostInvocationCompaction: true,
      plugins: includePlugins
          ? <BasePlugin>[
              _NestedParentInvocationPlugin(
                parentInvocationId: invocationContext.invocationId,
                parentSessionId: invocationContext.session.id,
              ),
              ...invocationContext.pluginManager.plugins.where(
                (BasePlugin p) =>
                    p is! _NestedParentInvocationPlugin &&
                    p is! _NestedCompactionPlugin,
              ),
            ]
          : null,
    );
    if (includePlugins) {
      runner.pluginManager.setSkipClosingPlugins(true);
    }
    if (nestedCompactionConfig != null) {
      runner.pluginManager.registerPlugin(
        _NestedCompactionPlugin(nestedCompactionConfig),
      );
    }
    final Object? parentCacheConfig = invocationContext.contextCacheConfig;
    if (parentCacheConfig is ContextCacheConfig) {
      runner.contextCacheConfig = ContextCacheConfig(
        cacheIntervals: parentCacheConfig.cacheIntervals,
        ttlSeconds: parentCacheConfig.ttlSeconds > _agentToolMaxCacheTtlSeconds
            ? _agentToolMaxCacheTtlSeconds
            : parentCacheConfig.ttlSeconds,
        minTokens: parentCacheConfig.minTokens,
      );
    } else if (parentCacheConfig is Map<String, Object?>) {
      final ContextCacheConfig parsed = ContextCacheConfig.fromJson(
        parentCacheConfig,
      );
      runner.contextCacheConfig = ContextCacheConfig(
        cacheIntervals: parsed.cacheIntervals,
        ttlSeconds: parsed.ttlSeconds > _agentToolMaxCacheTtlSeconds
            ? _agentToolMaxCacheTtlSeconds
            : parsed.ttlSeconds,
        minTokens: parsed.minTokens,
      );
    } else if (parentCacheConfig != null) {
      runner.contextCacheConfig = parentCacheConfig;
    }

    final Map<String, Object?> stateSnapshot = Map<String, Object?>.from(
      toolContext.state.toMap(),
    )..removeWhere(
        (String key, Object? _) =>
            key.startsWith('_adk') ||
            key.startsWith('${State.tempPrefix}_adk'),
      );
    // Session services strip `temp:` keys on createSession, so carry the
    // caller's invocation-scoped state into the child run via stateDelta.
    // Shallow-copy mutable containers so in-place edits inside the wrapped
    // agent do not mutate the caller's state despite `temp:` isolation.
    final Map<String, Object?> tempState = <String, Object?>{};
    for (final String key in stateSnapshot.keys.toList(growable: false)) {
      if (key.startsWith(State.tempPrefix)) {
        final Object? value = stateSnapshot.remove(key);
        if (value is Map) {
          tempState[key] = Map<Object?, Object?>.of(value);
        } else if (value is List) {
          tempState[key] = List<Object?>.of(value);
        } else if (value is Set) {
          tempState[key] = Set<Object?>.of(value);
        } else {
          tempState[key] = value;
        }
      }
    }

    Content? lastContent;
    String? lastErrorMessage;
    final Set<String> pendingToolIds = <String>{};
    Object? lastGroundingMetadata;
    try {
      final session = await runner.sessionService.createSession(
        appName: childAppName,
        userId: invocationContext.userId,
        state: stateSnapshot,
      );
      if (toolContext.abortSignal?.aborted == true) {
        return '';
      }
      await for (final Event event in runner.runAsync(
        userId: session.userId,
        sessionId: session.id,
        newMessage: Content.userText(requestText),
        stateDelta: tempState.isEmpty ? null : tempState,
        runConfig: invocationContext.runConfig?.copyWith(
          supportCfc: false,
          streamingMode: StreamingMode.none,
        ),
        abortSignal: toolContext.abortSignal,
      )) {
        if (toolContext.abortSignal?.aborted == true) {
          break;
        }
        if (event.actions.stateDelta.isNotEmpty) {
          toolContext.state.addAll(event.actions.stateDelta);
        }
        if (event.errorMessage != null && event.errorMessage!.isNotEmpty) {
          lastErrorMessage = event.errorMessage;
        }
        if (event.longRunningToolIds != null &&
            event.longRunningToolIds!.isNotEmpty) {
          pendingToolIds.addAll(event.longRunningToolIds!);
        }
        if (event.content != null) {
          for (final FunctionResponse functionResponse
              in event.getFunctionResponses()) {
            if (functionResponse.id != null &&
                functionResponse.id!.isNotEmpty) {
              pendingToolIds.remove(functionResponse.id);
            }
          }
          lastContent = event.content;
          lastGroundingMetadata = event.groundingMetadata;
        }
      }
    } finally {
      await runner.close();
    }

    if (pendingToolIds.isNotEmpty) {
      toolContext.actions.skipSummarization = false;
      final List<String> sortedIds = pendingToolIds.toList()..sort();
      return 'Error: agent ${agent.name} stopped waiting on unresolved '
          'long-running tool call(s) (pending call ids: $sortedIds), '
          'which AgentTool cannot resume.';
    }

    if (propagateGroundingMetadata && lastGroundingMetadata != null) {
      toolContext.state['temp:_adk_grounding_metadata'] = lastGroundingMetadata;
    }

    if (lastContent == null || lastContent.parts.isEmpty) {
      return lastErrorMessage ?? '';
    }

    final String mergedText = lastContent.parts
        .where((Part part) => !part.thought)
        .map(_partToText)
        .where((String text) => text.isNotEmpty)
        .join('\n');
    if (mergedText.isEmpty) {
      return lastErrorMessage ?? '';
    }
    if (outputSchema != null) {
      final Object? decoded = jsonDecode(mergedText);
      return validateNodeData(
        _normalizeInputSchemaForValidation(outputSchema),
        decoded,
      );
    }
    return mergedText;
  }
}

/// Tool adapter for a sub-agent configured with `mode: 'single_turn'`.
class SingleTurnAgentTool extends AgentTool {
  /// Creates a tool wrapper for a single-turn [agent].
  SingleTurnAgentTool({
    required super.agent,
    super.skipSummarization,
    super.includePlugins,
    super.propagateGroundingMetadata,
  });

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? inputSchema = _getInputSchema(agent);
    if (inputSchema != null) {
      try {
        final Object? canonicalArgs = _canonicalizeInputForSchema(
          inputSchema,
          args,
        );
        validateNodeData(
          _normalizeInputSchemaForValidation(inputSchema),
          canonicalArgs,
        );
      } on InputValidationError catch (error) {
        return _argValidationError(name, error);
      } on ArgumentError catch (error) {
        return _argValidationError(name, error);
      }
    }

    if (skipSummarization) {
      toolContext.actions.skipSummarization = true;
    }

    final String? fcId = toolContext.functionCallId;
    final String? baseBranch = toolContext.invocationContext.branch;
    final String segment = fcId != null && fcId.isNotEmpty
        ? '${agent.name}@$fcId'
        : '${toolContext.agentName}.${agent.name}';
    final String toolBranch = baseBranch != null && baseBranch.isNotEmpty
        ? '$baseBranch.$segment'
        : segment;

    final _InlineAgentRunResult result;
    try {
      result = await _runAgentInCurrentSession(
        agent: agent,
        args: args,
        toolContext: toolContext,
        branch: toolBranch,
        appendUserContent: true,
        includePlugins: includePlugins,
      );
    } on Exception catch (error) {
      return <String, dynamic>{
        'error': 'Sub-agent ${agent.name} failed: $error',
      };
    }
    _propagateRunResult(
      result,
      toolContext,
      propagateGroundingMetadata: propagateGroundingMetadata,
    );

    return _resultFromLastContent(
      result.lastContent,
      outputSchema: _getOutputSchema(agent),
    );
  }
}

/// Tool adapter for a sub-agent configured with `mode: 'task'`.
class TaskAgentTool extends AgentTool {
  /// Creates a framework delegation marker for a task-mode [agent].
  TaskAgentTool({
    required super.agent,
    super.skipSummarization,
    super.includePlugins,
    super.propagateGroundingMetadata,
  }) {
    defersResponse = true;
  }

  @override
  FunctionDeclaration? getDeclaration() {
    final Map<String, dynamic> parameters =
        _schemaAsJsonMap(_getInputSchema(agent)) ?? _defaultTaskInputSchema();
    final String baseDescription = agent.description.trim();
    final String description = baseDescription.isEmpty
        ? _taskAgentToolSuffix
        : '$baseDescription\n$_taskAgentToolSuffix';
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: parameters,
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? inputSchema = _getInputSchema(agent);
    if (inputSchema != null) {
      try {
        final Object? canonicalArgs = _canonicalizeInputForSchema(
          inputSchema,
          args,
        );
        validateNodeData(
          _normalizeInputSchemaForValidation(inputSchema),
          canonicalArgs,
        );
      } on InputValidationError catch (error) {
        return _argValidationError(name, error);
      } on ArgumentError catch (error) {
        return _argValidationError(name, error);
      }
    }

    if (skipSummarization) {
      toolContext.actions.skipSummarization = true;
    }

    final _InlineAgentRunResult result;
    try {
      result = await _runAgentInCurrentSession(
        agent: agent,
        args: args,
        toolContext: toolContext,
        branch: toolContext.invocationContext.branch,
        isolationScope: toolContext.functionCallId,
        appendUserContent: false,
        includePlugins: includePlugins,
      );
    } on AdkAbortException {
      rethrow;
    } on NodeInterruptedError {
      rethrow;
    } on WorkflowConfigurationError {
      rethrow;
    } on WorkflowInvariantError {
      rethrow;
    } catch (error) {
      final Object unwrapped =
          error is DynamicNodeFailError ? error.error : error;
      if (unwrapped is WorkflowConfigurationError ||
          unwrapped is WorkflowInvariantError ||
          unwrapped is NodeInterruptedError ||
          unwrapped is AdkAbortException) {
        rethrow;
      }
      if (toolContext.invocationContext.liveRequestQueue?.closed == true) {
        rethrow;
      }
      if (await _hasOpenTaskInterrupt(
        toolContext,
        fcId: toolContext.functionCallId,
        targetName: agent.name,
      )) {
        rethrow;
      }
      return <String, Object?>{
        'error': '${unwrapped.runtimeType}: $unwrapped',
        'is_error': true,
      };
    }
    _propagateRunResult(
      result,
      toolContext,
      propagateGroundingMetadata: propagateGroundingMetadata,
    );

    if (result.taskOutput != null) {
      return result.taskOutput;
    }
    final Object? fallback = _resultFromLastContent(
      result.lastContent,
      outputSchema: _getOutputSchema(agent),
    );
    return fallback == '' ? null : fallback;
  }

  Future<bool> _hasOpenTaskInterrupt(
    ToolContext toolContext, {
    required String? fcId,
    required String targetName,
  }) async {
    final InvocationContext ctx = toolContext.invocationContext;
    final List<Event> activeEvents = applyRewinds(ctx.session.events);
    final Set<String> openIds = indexOpenInterrupts(activeEvents).keys.toSet();
    if (openIds.isEmpty) {
      return false;
    }
    final String taskPath = (fcId != null && fcId.isNotEmpty)
        ? joinNodePath(ctx.nodePath, targetName, fcId)
        : joinNodePath(ctx.nodePath, targetName);
    final String taskPathPrefix = '$taskPath/';
    for (final Event event in activeEvents) {
      if (event.invocationId != ctx.invocationId) {
        continue;
      }
      final bool matchesScope =
          fcId != null && fcId.isNotEmpty && event.isolationScope == fcId;
      final String path = event.nodeInfo.path;
      final bool matchesPath =
          path == taskPath || path.startsWith(taskPathPrefix);
      if (!matchesScope && !matchesPath) {
        continue;
      }
      if (extractEventInterruptIds(event).any(openIds.contains)) {
        return true;
      }
    }
    return false;
  }
}

class _InlineAgentRunResult {
  Content? lastContent;
  Object? lastGroundingMetadata;
  Object? taskOutput;
  String? transferToAgent;
}

Future<_InlineAgentRunResult> _runAgentInCurrentSession({
  required BaseAgent agent,
  required Map<String, dynamic> args,
  required ToolContext toolContext,
  required String? branch,
  required bool appendUserContent,
  required bool includePlugins,
  String? isolationScope,
}) async {
  final InvocationContext parentContext = toolContext.invocationContext;
  if (parentContext.isAborted) {
    return _InlineAgentRunResult();
  }

  final Object? nodeInput = _toolArgsToNodeInput(agent, args);
  final Content userContent = _nodeInputToContent(nodeInput);
  const String parentSessionMetaKey = '_adk_parent_session_id';
  const String tempParentSessionStateKey =
      '${State.tempPrefix}$parentSessionMetaKey';
  final bool hadParentMeta = parentContext.privateMetadata.containsKey(
    parentSessionMetaKey,
  );
  final Object? previousParentMeta =
      parentContext.privateMetadata[parentSessionMetaKey];
  final bool hadParentSessionState = parentContext.session.state.containsKey(
    parentSessionMetaKey,
  );
  final Object? previousParentSessionState =
      parentContext.session.state[parentSessionMetaKey];
  final bool hadTempParentSessionState = parentContext.session.state
      .containsKey(tempParentSessionStateKey);
  final Object? previousTempParentSessionState =
      parentContext.session.state[tempParentSessionStateKey];

  final InvocationContext childContext = parentContext.copyWith(
    invocationId: 'e-${newUuid()}',
    agent: agent,
    branch: branch,
    isolationScope: isolationScope,
    userContent: userContent,
  );
  if (includePlugins) {
    childContext.parentInvocationId = parentContext.invocationId;
    if (parentContext.session.id.isNotEmpty) {
      childContext.privateMetadata[parentSessionMetaKey] =
          parentContext.session.id;
    } else {
      childContext.privateMetadata.remove(parentSessionMetaKey);
    }
  } else {
    childContext.pluginManager = PluginManager();
    childContext.parentInvocationId = null;
    childContext.privateMetadata.remove(parentSessionMetaKey);
  }

  void mergeFilteredStateDelta(Map<String, Object?> stateDelta) {
    if (stateDelta.isEmpty) {
      return;
    }
    for (final MapEntry<String, Object?> entry in stateDelta.entries) {
      if (entry.key == parentSessionMetaKey ||
          entry.key == tempParentSessionStateKey) {
        continue;
      }
      toolContext.state[entry.key] = entry.value;
    }
  }

  try {
    if (appendUserContent) {
      await _appendInlineEvent(
        childContext,
        Event(
          invocationId: childContext.invocationId,
          author: 'user',
          branch: childContext.branch,
          isolationScope: childContext.isolationScope,
          content: userContent.copyWith(),
        ),
      );
    }

    final _InlineAgentRunResult result = _InlineAgentRunResult();
    Map<String, dynamic>? pendingFinishArgs;
    String? pendingFinishCallId;
    bool finished = false;

    await for (final Event emitted in agent.runAsync(childContext)) {
      if (childContext.isAborted) {
        return result;
      }

      if (finished) {
        // A sibling tool's pause/confirmation request would strand the finished result.
        if (emitted.getFunctionCalls().isNotEmpty) {
          return result;
        }
        final Event? trailing = await _appendInlineEvent(childContext, emitted);
        if (trailing != null && trailing.actions.stateDelta.isNotEmpty) {
          mergeFilteredStateDelta(trailing.actions.stateDelta);
        }
        continue;
      }

      final Event? event = await _appendInlineEvent(childContext, emitted);
      if (event == null || childContext.isAborted) {
        return result;
      }

      if (event.actions.stateDelta.isNotEmpty) {
        mergeFilteredStateDelta(event.actions.stateDelta);
      }
      if (event.partial != true && event.content != null) {
        result.lastContent = event.content;
      }
      if (event.partial != true && event.groundingMetadata != null) {
        result.lastGroundingMetadata = event.groundingMetadata;
      }

      for (final FunctionCall call in event.getFunctionCalls()) {
        if (call.name == finishTaskToolName) {
          pendingFinishCallId = call.id;
          pendingFinishArgs = Map<String, dynamic>.from(call.args);
        }
      }

      for (final FunctionResponse response in event.getFunctionResponses()) {
        if (response.name == finishTaskToolName &&
            (pendingFinishCallId == null ||
                response.id == pendingFinishCallId)) {
          if (_isFinishTaskError(response.response) ||
              (event.errorMessage != null && event.errorMessage!.isNotEmpty)) {
            result.taskOutput = <String, dynamic>{
              'error':
                  event.errorMessage ??
                  response.response['error'] ??
                  finishTaskErrorResult,
            };
            return result;
          }
          if (_isFinishTaskSuccess(response.response)) {
            final String? transferTarget = event.actions.transferToAgent;
            if (event.hasOutput) {
              result.taskOutput = event.output;
              if (transferTarget != null && transferTarget.isNotEmpty) {
                result.transferToAgent = transferTarget;
                return result;
              }
              finished = true;
              break;
            }
            if (pendingFinishArgs != null) {
              result.taskOutput = _extractTaskOutput(agent, pendingFinishArgs);
              if (transferTarget != null && transferTarget.isNotEmpty) {
                result.transferToAgent = transferTarget;
                return result;
              }
              finished = true;
              break;
            }
          }
        }
      }
    }

    return result;
  } finally {
    if (hadParentMeta) {
      parentContext.privateMetadata[parentSessionMetaKey] = previousParentMeta;
    } else {
      parentContext.privateMetadata.remove(parentSessionMetaKey);
    }
    if (hadParentSessionState) {
      parentContext.session.state[parentSessionMetaKey] =
          previousParentSessionState;
    } else {
      parentContext.session.state.remove(parentSessionMetaKey);
    }
    if (hadTempParentSessionState) {
      parentContext.session.state[tempParentSessionStateKey] =
          previousTempParentSessionState;
    } else {
      parentContext.session.state.remove(tempParentSessionStateKey);
    }
  }
}

Future<Event?> _appendInlineEvent(
  InvocationContext context,
  Event event,
) async {
  if (context.isAborted) {
    return null;
  }
  event.isolationScope ??= context.isolationScope;
  final Event? modified = await context.pluginManager.runOnEventCallback(
    invocationContext: context,
    event: event,
  );
  if (context.isAborted) {
    return null;
  }
  final Event outputEvent = _mergeModifiedEvent(event, modified);
  final Event persisted = await context.sessionService.appendEvent(
    session: context.session,
    event: outputEvent,
  );
  PersistBarrier.markPersisted(context, outputEvent.id);
  if (event.id != outputEvent.id) {
    PersistBarrier.markPersisted(context, event.id);
  }
  return persisted;
}

Event _mergeModifiedEvent(Event original, Event? modified) {
  if (modified == null) {
    return original;
  }
  final Event merged = modified.copyWith();
  merged.invocationId = original.invocationId;
  merged.author = original.author;
  merged.branch ??= original.branch;
  merged.isolationScope ??= original.isolationScope;
  merged.id = original.id;
  merged.timestamp = original.timestamp;
  return merged;
}

Object? _toolArgsToNodeInput(BaseAgent agent, Map<String, dynamic> args) {
  final Object? inputSchema = _getInputSchema(agent);
  if (inputSchema != null) {
    return _canonicalizeInputForSchema(inputSchema, args);
  }
  if (args.containsKey('request')) {
    return args['request'];
  }
  return args;
}

Content _nodeInputToContent(Object? nodeInput) {
  if (nodeInput is Content) {
    return nodeInput.copyWith(role: 'user');
  }
  if (nodeInput is String) {
    return Content.userText(nodeInput);
  }
  if (nodeInput is Map || nodeInput is List) {
    return Content.userText(jsonEncode(nodeInput));
  }
  if (nodeInput == null) {
    return Content.userText('');
  }
  return Content.userText('$nodeInput');
}

bool _isFinishTaskSuccess(Map<String, dynamic> response) {
  return response['result'] == finishTaskSuccessResult ||
      response['output'] == finishTaskSuccessResult;
}

bool _isFinishTaskError(Map<String, dynamic> response) {
  return response['result'] == finishTaskErrorResult ||
      response['output'] == finishTaskErrorResult;
}

Object? _extractTaskOutput(BaseAgent agent, Map<String, dynamic> args) {
  if (_usesObjectFinishTaskArgs(agent)) {
    return args;
  }
  return args['result'];
}

bool _usesObjectFinishTaskArgs(BaseAgent agent) {
  final Object? schema = _getOutputSchema(agent);
  if (schema == null) {
    return true;
  }
  final Map<String, dynamic>? map = _schemaAsJsonMap(schema);
  if (map != null) {
    final Object? type = map['type'];
    return type == null || '$type'.toLowerCase() == 'object';
  }
  if (schema is String) {
    return schema.toLowerCase() == 'object';
  }
  return schema == Map || schema == Object;
}

void _propagateRunResult(
  _InlineAgentRunResult result,
  ToolContext toolContext, {
  required bool propagateGroundingMetadata,
}) {
  if (propagateGroundingMetadata && result.lastGroundingMetadata != null) {
    toolContext.state['temp:_adk_grounding_metadata'] =
        result.lastGroundingMetadata;
  }
  if (result.transferToAgent != null && result.transferToAgent!.isNotEmpty) {
    toolContext.actions.transferToAgent = result.transferToAgent;
  }
}

Object? _resultFromLastContent(Content? content, {Object? outputSchema}) {
  if (content == null || content.parts.isEmpty) {
    return '';
  }

  final String mergedText = content.parts
      .where((Part part) => !part.thought)
      .map(_partToText)
      .where((String text) => text.isNotEmpty)
      .join('\n');
  if (outputSchema != null && mergedText.isNotEmpty) {
    final Object? decoded = jsonDecode(mergedText);
    return validateNodeData(
      _normalizeInputSchemaForValidation(outputSchema),
      decoded,
    );
  }
  return mergedText;
}

Object? _getInputSchema(BaseAgent agent) {
  if (agent is LlmAgent) {
    return agent.inputSchema;
  }
  if (agent.subAgents.isNotEmpty) {
    return _getInputSchema(agent.subAgents.first);
  }
  return null;
}

Object? _getOutputSchema(BaseAgent agent) {
  if (agent is LlmAgent) {
    return agent.outputSchema;
  }
  if (agent is RemoteA2aAgent) {
    return agent.outputSchema;
  }
  if (agent.subAgents.isNotEmpty) {
    return _getOutputSchema(agent.subAgents.last);
  }
  return null;
}

Map<String, dynamic>? _schemaAsJsonMap(Object? schema) {
  if (schema is! Map) {
    return null;
  }
  return _deepJsonMap(schema);
}

Map<String, dynamic> _deepJsonMap(Map schema) {
  return <String, dynamic>{
    for (final MapEntry<dynamic, dynamic> entry in schema.entries)
      '${entry.key}': _deepJsonValue(entry.value),
  };
}

Object? _deepJsonValue(Object? value) {
  if (value is Map) {
    return _deepJsonMap(value);
  }
  if (value is List) {
    return value.map(_deepJsonValue).toList(growable: false);
  }
  return value;
}

String _resolveRequestText(Map<String, dynamic> args) {
  if (args.containsKey('request')) {
    return '${args['request'] ?? ''}';
  }
  if (args.isEmpty) {
    return '';
  }
  final List<String> sortedKeys = args.keys.toList()..sort();
  final Map<String, dynamic> sorted = <String, dynamic>{
    for (final String key in sortedKeys) key: args[key],
  };
  return jsonEncode(sorted);
}
