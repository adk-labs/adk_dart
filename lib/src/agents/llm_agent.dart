/// LLM-backed agent implementation and callback contracts.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import '../events/event.dart';
import '../flows/llm_flows/agent_transfer.dart';
import '../flows/llm_flows/auto_flow.dart';
import '../flows/llm_flows/base_llm_flow.dart';
import '../flows/llm_flows/single_flow.dart';
import '../models/base_llm.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../models/registry.dart';
import '../planners/built_in_planner.dart';
import '../tools/agent_tool.dart';
import '../tools/base_tool.dart';
import '../tools/base_toolset.dart';
import '../tools/function_tool.dart';
import '../tools/google_search_agent_tool.dart';
import '../tools/google_search_tool.dart';
import '../tools/node_tool.dart';
import '../tools/tool_context.dart';
import '../tools/vertex_ai_search_tool.dart';
import '../types/content.dart';
import '../utils/schema_utils.dart';
import '../workflow/workflow.dart';
import 'agent_state.dart';
import 'base_agent.dart';
import 'callback_context.dart';
import 'invocation_context.dart';
import 'llm/task/finish_task_tool.dart';
import 'managed_agent.dart';
import 'readonly_context.dart';
import 'remote_a2a_agent.dart';

/// Callback invoked before model generation.
typedef BeforeModelCallback =
    FutureOr<LlmResponse?> Function(
      CallbackContext callbackContext,
      LlmRequest llmRequest,
    );

/// Callback invoked after model generation.
typedef AfterModelCallback =
    FutureOr<LlmResponse?> Function(
      CallbackContext callbackContext,
      LlmResponse llmResponse,
    );

/// Callback invoked when model generation throws.
typedef OnModelErrorCallback =
    FutureOr<LlmResponse?> Function(
      CallbackContext callbackContext,
      LlmRequest llmRequest,
      Exception error,
    );

/// Callback invoked before a tool call executes.
typedef BeforeToolCallback =
    FutureOr<Map<String, dynamic>?> Function(
      BaseTool tool,
      Map<String, dynamic> args,
      ToolContext toolContext,
    );

/// Callback invoked after a tool call succeeds.
typedef AfterToolCallback =
    FutureOr<Map<String, dynamic>?> Function(
      BaseTool tool,
      Map<String, dynamic> args,
      ToolContext toolContext,
      Map<String, dynamic> toolResponse,
    );

/// Callback invoked when a tool call throws.
typedef OnToolErrorCallback =
    FutureOr<Map<String, dynamic>?> Function(
      BaseTool tool,
      Map<String, dynamic> args,
      ToolContext toolContext,
      Exception error,
    );

/// Dynamic instruction provider callback.
typedef InstructionProvider =
    FutureOr<String> Function(ReadonlyContext context);

/// Core LLM agent that drives model and tool orchestration flows.
///
/// ```dart
/// final weatherTool = FunctionTool(
///   name: 'get_weather',
///   description: 'Returns the current weather for a city.',
///   func: ({required String city}) => 'Sunny in $city',
/// );
///
/// final agent = LlmAgent(
///   name: 'weather_assistant',
///   model: 'gemini-2.5-flash',
///   instruction: 'Help users check the weather.',
///   tools: [weatherTool],
/// );
/// ```
class LlmAgent extends BaseAgent {
  /// Creates an LLM agent.
  LlmAgent({
    required super.name,
    super.description,
    super.subAgents,
    super.beforeAgentCallback,
    super.afterAgentCallback,
    this.model = '',
    this.instruction = '',
    this.globalInstruction = '',
    this.staticInstruction,
    List<Object>? tools,
    this.generateContentConfig,
    this.disallowTransferToParent = false,
    this.disallowTransferToPeers = false,
    this.mode,
    this.includeContents = 'default',
    this.inputSchema,
    this.outputSchema,
    this.outputKey,
    this.planner,
    this.codeExecutor,
    this.beforeModelCallback,
    this.afterModelCallback,
    this.onModelErrorCallback,
    this.beforeToolCallback,
    this.afterToolCallback,
    this.onToolErrorCallback,
    this.parallelWorker = false,
    this.maxParallelWorkers,
    Map<String, Object?>? modelFields,
    Map<String, Object?>? extraData,
  }) : tools = _adaptTools(tools) {
    if (extraData != null) {
      rejectMisplacedGenerateContentKwargs(extraData, modelFields: modelFields);
    }
    if (modelFields != null && extraData != null) {
      for (final MapEntry<String, Object?> entry in modelFields.entries) {
        final (bool matched, Object? value) = resolveFieldInputValue(
          entry.key,
          entry.value,
          extraData,
        );
        if (matched) {
          customFields[entry.key] = value;
        }
      }
    }
    if (maxParallelWorkers != null && maxParallelWorkers! < 1) {
      throw ArgumentError.value(
        maxParallelWorkers,
        'maxParallelWorkers',
        'max_parallel_workers must be >= 1.',
      );
    }
    if (maxParallelWorkers != null && !parallelWorker) {
      throw ArgumentError(
        'max_parallel_workers can only be set when parallel_worker is true.',
      );
    }
    _validateGenerateContentConfig(generateContentConfig);
    _warnOnThinkingConfigPrecedence();
    _installInitialModeTools(rawTools: tools);
  }

  /// Mode tools added during construction, tracked by identity so [clone] can
  /// rebuild them for the cloned agent and its own sub-agents.
  List<BaseTool> _constructedModeTools = <BaseTool>[];

  /// Mode-derived tools auto-built for this agent.
  List<BaseTool> get constructedModeTools =>
      List<BaseTool>.unmodifiable(_constructedModeTools);

  /// Subclass custom fields resolved via `modelFields` and validation aliases.
  final Map<String, Object?> customFields = <String, Object?>{};

  static const Set<String> _baseAgentFieldKeys = <String>{
    'name',
    'description',
    'sub_agents',
    'subAgents',
    'before_agent_callback',
    'beforeAgentCallback',
    'after_agent_callback',
    'afterAgentCallback',
    'model',
    'instruction',
    'global_instruction',
    'globalInstruction',
    'static_instruction',
    'staticInstruction',
    'tools',
    'generate_content_config',
    'generateContentConfig',
    'disallow_transfer_to_parent',
    'disallowTransferToParent',
    'disallow_transfer_to_peers',
    'disallowTransferToPeers',
    'mode',
    'include_contents',
    'includeContents',
    'input_schema',
    'inputSchema',
    'output_schema',
    'outputSchema',
    'output_key',
    'outputKey',
    'planner',
    'code_executor',
    'codeExecutor',
    'before_model_callback',
    'beforeModelCallback',
    'after_model_callback',
    'afterModelCallback',
    'on_model_error_callback',
    'onModelErrorCallback',
    'before_tool_callback',
    'beforeToolCallback',
    'after_tool_callback',
    'afterToolCallback',
    'on_tool_error_callback',
    'onToolErrorCallback',
    'parallel_worker',
    'parallelWorker',
    'max_parallel_workers',
    'maxParallelWorkers',
  };

  static const Set<String> _generateContentConfigFieldKeys = <String>{
    'http_options',
    'httpOptions',
    'system_instruction',
    'systemInstruction',
    'temperature',
    'top_p',
    'topP',
    'top_k',
    'topK',
    'candidate_count',
    'candidateCount',
    'max_output_tokens',
    'maxOutputTokens',
    'stop_sequences',
    'stopSequences',
    'response_logprobs',
    'responseLogprobs',
    'logprobs',
    'presence_penalty',
    'presencePenalty',
    'frequency_penalty',
    'frequencyPenalty',
    'seed',
    'response_mime_type',
    'responseMimeType',
    'response_schema',
    'responseSchema',
    'response_json_schema',
    'responseJsonSchema',
    'routing_config',
    'routingConfig',
    'model_selection_config',
    'modelSelectionConfig',
    'safety_settings',
    'safetySettings',
    'tools',
    'tool_config',
    'toolConfig',
    'labels',
    'cached_content',
    'cachedContent',
    'response_modalities',
    'responseModalities',
    'media_resolution',
    'mediaResolution',
    'speech_config',
    'speechConfig',
    'audio_timestamp',
    'audioTimestamp',
    'automatic_function_calling',
    'automaticFunctionCalling',
    'thinking_config',
    'thinkingConfig',
    'image_config',
    'imageConfig',
    'model_armor_config',
    'modelArmorConfig',
    'service_tier',
    'serviceTier',
    'audio_transcription_config',
    'audioTranscriptionConfig',
    'continuation_token',
    'continuationToken',
    'automatic_continuation',
    'automaticContinuation',
    'generation_output_config',
    'generationOutputConfig',
    'enable_enhanced_civic_answers',
    'enableEnhancedCivicAnswers',
    'store',
    'enable_affective_dialog',
    'enableAffectiveDialog',
  };

  /// Rejects misplaced `GenerateContentConfig` kwargs passed at the top level
  /// of `LlmAgent`, while honoring subclass [modelFields] and validation aliases.
  static Map<String, Object?> rejectMisplacedGenerateContentKwargs(
    Map<String, Object?> data, {
    Map<String, Object?>? modelFields,
  }) {
    final Set<String> agentFields = <String>{
      ..._baseAgentFieldKeys,
      if (modelFields != null) ...topLevelInputKeys(modelFields),
    };
    final List<String> misplaced =
        data.keys
            .where(
              (String k) =>
                  _generateContentConfigFieldKeys.contains(k) &&
                  !agentFields.contains(k),
            )
            .toList()
          ..sort();
    if (misplaced.isNotEmpty) {
      final String argsStr = misplaced
          .map((String k) => '$k=${jsonEncode(data[k])}')
          .join(', ');
      final String names = misplaced.map((String k) => "'$k'").join(', ');
      final String verb = misplaced.length == 1 ? 'belongs' : 'belong';
      throw ArgumentError(
        '$names $verb on GenerateContentConfig, not LlmAgent. Pass: '
        'LlmAgent(..., generate_content_config=types.GenerateContentConfig('
        '$argsStr))',
      );
    }
    final List<String> unknown = data.keys
        .where((String k) => !agentFields.contains(k))
        .toList();
    if (unknown.isNotEmpty) {
      throw ArgumentError(
        'Extra inputs are not permitted: ${unknown.join(', ')}',
      );
    }
    return data;
  }

  /// Validates and constructs an [LlmAgent] from a map, honoring [modelFields].
  static LlmAgent modelValidate(
    Map<String, Object?> data, {
    Map<String, Object?>? modelFields,
  }) {
    rejectMisplacedGenerateContentKwargs(data, modelFields: modelFields);
    final String name = (data['name'] as String?) ?? '';
    return LlmAgent(
      name: name,
      description: (data['description'] as String?) ?? '',
      model: data['model'] ?? '',
      instruction: data['instruction'] ?? '',
      globalInstruction:
          data['globalInstruction'] ?? data['global_instruction'] ?? '',
      staticInstruction:
          data['staticInstruction'] ?? data['static_instruction'],
      tools: (data['tools'] as List?)?.cast<Object>(),
      generateContentConfig:
          (data['generateContentConfig'] ?? data['generate_content_config'])
              as GenerateContentConfig?,
      outputSchema: data['outputSchema'] ?? data['output_schema'],
      modelFields: modelFields,
      extraData: data,
    );
  }

  static List<Object> _adaptTools(List<Object>? rawTools) {
    if (rawTools == null) {
      return <Object>[];
    }
    bool needsAdapt = false;
    for (final Object t in rawTools) {
      if (t is BaseAgent || t is BaseNode) {
        needsAdapt = true;
        break;
      }
    }
    if (!needsAdapt) {
      return rawTools;
    }
    final List<Object> adapted = <Object>[];
    for (final Object t in rawTools) {
      if (t is BaseAgent) {
        throw ArgumentError(
          "Agent '${t.name}' cannot be used directly as a tool. "
          'Agents should be invoked as sub-agents.',
        );
      } else if (t is BaseNode) {
        adapted.add(NodeTool(node: t, description: t.description));
      } else {
        adapted.add(t);
      }
    }
    return adapted;
  }

  /// Built-in default model name.
  static const String defaultModel = 'gemini-3.5-flash';
  static Object _defaultModel = defaultModel;

  /// Built-in default live model name.
  static const String defaultLiveModel = 'gemini-live-2.5-flash-native-audio';
  static Object _defaultLiveModel = defaultLiveModel;

  /// Model configuration as a model name or [BaseLlm].
  Object model;

  /// Primary instruction as text or [InstructionProvider].
  Object instruction;

  /// Global instruction as text or [InstructionProvider].
  Object globalInstruction;

  /// Optional static instruction payload.
  Object? staticInstruction;

  /// Tool/toolset/function unions used by this agent.
  List<Object> tools;

  /// Additional generation configuration.
  ///
  /// When the app configures `contextCacheConfig`, ADK uses
  /// `cachedContent` as the first-turn cache seed (stripping
  /// `systemInstruction`, `tools`, and `toolConfig` from requests that
  /// attach it, so the pre-created cache must already hold them) and rolls over
  /// to its own session cache after `cacheIntervals`, `ttlSeconds`, or a
  /// fingerprint change.
  GenerateContentConfig? generateContentConfig;

  /// Whether transfers to parent agents are disallowed.
  bool disallowTransferToParent;

  /// Whether transfers to peer agents are disallowed.
  bool disallowTransferToPeers;

  /// Delegation mode for this agent (`chat`, `task`, or `single_turn`).
  String? mode;

  /// Content inclusion mode for prompts and responses.
  String includeContents;

  /// Optional input schema.
  Object? inputSchema;

  /// Optional output schema.
  ///
  /// Tools remain available during the thought loop; structure is enforced on
  /// the final output.
  Object? outputSchema;

  /// Optional state key to store final response output.
  String? outputKey;

  /// Optional planner implementation.
  Object? planner;

  /// Optional code-execution backend.
  Object? codeExecutor;

  /// Before-model callback(s).
  Object? beforeModelCallback;

  /// After-model callback(s).
  Object? afterModelCallback;

  /// Model-error callback(s).
  Object? onModelErrorCallback;

  /// Before-tool callback(s).
  Object? beforeToolCallback;

  /// After-tool callback(s).
  Object? afterToolCallback;

  /// Tool-error callback(s).
  Object? onToolErrorCallback;

  /// Whether this agent executes as a parallel worker node in a workflow.
  bool parallelWorker;

  /// Optional upper bound on concurrent workers when [parallelWorker] is true.
  int? maxParallelWorkers;

  static const Map<String, String> _llmCloneFieldAliases = <String, String>{
    'global_instruction': 'globalInstruction',
    'static_instruction': 'staticInstruction',
    'generate_content_config': 'generateContentConfig',
    'disallow_transfer_to_parent': 'disallowTransferToParent',
    'disallow_transfer_to_peers': 'disallowTransferToPeers',
    'include_contents': 'includeContents',
    'input_schema': 'inputSchema',
    'output_schema': 'outputSchema',
    'output_key': 'outputKey',
    'code_executor': 'codeExecutor',
    'before_model_callback': 'beforeModelCallback',
    'after_model_callback': 'afterModelCallback',
    'on_model_error_callback': 'onModelErrorCallback',
    'before_tool_callback': 'beforeToolCallback',
    'after_tool_callback': 'afterToolCallback',
    'on_tool_error_callback': 'onToolErrorCallback',
    'parallel_worker': 'parallelWorker',
    'max_parallel_workers': 'maxParallelWorkers',
  };

  /// Returns a cloned LLM agent with optional field overrides, rebuilding its
  /// mode tools (`finish_task` and `single_turn`/`task` sub-agent tools) for
  /// the clone and its own sub-agents.
  @override
  LlmAgent clone({Map<String, Object?>? update}) {
    final Map<String, Object?> baseNormalized = normalizeCloneUpdate(update);
    final Map<String, Object?> cloneUpdate = <String, Object?>{
      for (final MapEntry<String, Object?> entry in baseNormalized.entries)
        (_llmCloneFieldAliases[entry.key] ?? entry.key): entry.value,
    };
    validateCloneUpdateFields(
      update: cloneUpdate,
      allowedFields: <String>{
        ...BaseAgent.baseCloneUpdateFields,
        'model',
        'instruction',
        'globalInstruction',
        'staticInstruction',
        'tools',
        'generateContentConfig',
        'disallowTransferToParent',
        'disallowTransferToPeers',
        'mode',
        'includeContents',
        'inputSchema',
        'outputSchema',
        'outputKey',
        'planner',
        'codeExecutor',
        'beforeModelCallback',
        'afterModelCallback',
        'onModelErrorCallback',
        'beforeToolCallback',
        'afterToolCallback',
        'onToolErrorCallback',
        'parallelWorker',
        'maxParallelWorkers',
      },
    );

    final List<BaseAgent> clonedSubAgents = cloneSubAgentsField(cloneUpdate);
    final bool hasToolsUpdate = cloneUpdate.containsKey('tools');
    final List<Object> rawCloneTools = hasToolsUpdate
        ? cloneListFieldValue<Object>(
            update: cloneUpdate,
            fieldName: 'tools',
            currentValue: tools,
          )
        : List<Object>.from(tools);
    final Set<Object> constructedIds = Set<Object>.identity()
      ..addAll(_constructedModeTools);
    final Set<Object> currentIds = Set<Object>.identity()..addAll(tools);
    final List<Object> keptTools = <Object>[
      for (final Object tool in rawCloneTools)
        if (!constructedIds.contains(tool)) tool,
    ];
    final Set<String> takenNames = <String>{
      for (final Object tool in keptTools)
        if (tool is BaseTool) tool.name,
      for (final BaseTool tool in _constructedModeTools)
        if (!currentIds.contains(tool)) tool.name,
    };

    final LlmAgent clonedAgent = LlmAgent(
      name: cloneFieldValue<String>(
        update: cloneUpdate,
        fieldName: 'name',
        currentValue: name,
      ),
      description: cloneFieldValue<String>(
        update: cloneUpdate,
        fieldName: 'description',
        currentValue: description,
      ),
      subAgents: <BaseAgent>[],
      beforeAgentCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'beforeAgentCallback',
        currentValue: beforeAgentCallback,
      ),
      afterAgentCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'afterAgentCallback',
        currentValue: afterAgentCallback,
      ),
      model:
          cloneObjectFieldValue(
                update: cloneUpdate,
                fieldName: 'model',
                currentValue: model,
              )
              as Object,
      instruction:
          cloneObjectFieldValue(
                update: cloneUpdate,
                fieldName: 'instruction',
                currentValue: instruction,
              )
              as Object,
      globalInstruction:
          cloneObjectFieldValue(
                update: cloneUpdate,
                fieldName: 'globalInstruction',
                currentValue: globalInstruction,
              )
              as Object,
      staticInstruction: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'staticInstruction',
        currentValue: staticInstruction,
      ),
      tools: <Object>[],
      generateContentConfig: cloneFieldValue<GenerateContentConfig?>(
        update: cloneUpdate,
        fieldName: 'generateContentConfig',
        currentValue: generateContentConfig,
      ),
      disallowTransferToParent: cloneFieldValue<bool>(
        update: cloneUpdate,
        fieldName: 'disallowTransferToParent',
        currentValue: disallowTransferToParent,
      ),
      disallowTransferToPeers: cloneFieldValue<bool>(
        update: cloneUpdate,
        fieldName: 'disallowTransferToPeers',
        currentValue: disallowTransferToPeers,
      ),
      mode: cloneFieldValue<String?>(
        update: cloneUpdate,
        fieldName: 'mode',
        currentValue: mode,
      ),
      includeContents: cloneFieldValue<String>(
        update: cloneUpdate,
        fieldName: 'includeContents',
        currentValue: includeContents,
      ),
      inputSchema: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'inputSchema',
        currentValue: inputSchema,
      ),
      outputSchema: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'outputSchema',
        currentValue: outputSchema,
      ),
      outputKey: cloneFieldValue<String?>(
        update: cloneUpdate,
        fieldName: 'outputKey',
        currentValue: outputKey,
      ),
      planner: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'planner',
        currentValue: planner,
      ),
      codeExecutor: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'codeExecutor',
        currentValue: codeExecutor,
      ),
      beforeModelCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'beforeModelCallback',
        currentValue: beforeModelCallback,
      ),
      afterModelCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'afterModelCallback',
        currentValue: afterModelCallback,
      ),
      onModelErrorCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'onModelErrorCallback',
        currentValue: onModelErrorCallback,
      ),
      beforeToolCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'beforeToolCallback',
        currentValue: beforeToolCallback,
      ),
      afterToolCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'afterToolCallback',
        currentValue: afterToolCallback,
      ),
      onToolErrorCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'onToolErrorCallback',
        currentValue: onToolErrorCallback,
      ),
      parallelWorker: cloneFieldValue<bool>(
        update: cloneUpdate,
        fieldName: 'parallelWorker',
        currentValue: parallelWorker,
      ),
      maxParallelWorkers: cloneFieldValue<int?>(
        update: cloneUpdate,
        fieldName: 'maxParallelWorkers',
        currentValue: maxParallelWorkers,
      ),
    );
    clonedAgent.subAgents = clonedSubAgents;
    relinkClonedSubAgents(clonedAgent);
    final List<BaseTool> rebuiltTools = <BaseTool>[
      for (final BaseTool tool in clonedAgent._buildModeTools())
        if (!takenNames.contains(tool.name)) tool,
    ];
    if (hasToolsUpdate && constructedIds.isEmpty && rebuiltTools.isEmpty) {
      clonedAgent.tools = _adaptTools(rawCloneTools);
    } else {
      clonedAgent.tools = <Object>[..._adaptTools(keptTools), ...rebuiltTools];
    }
    clonedAgent._constructedModeTools = rebuiltTools;
    return clonedAgent;
  }

  @override
  Future<Event?> handleBeforeAgentCallback(InvocationContext context) async {
    final Event? event = await super.handleBeforeAgentCallback(context);
    if (event != null) {
      _maybeSaveOutputToState(event);
    }
    return event;
  }

  /// Runs async LLM flow execution for this agent.
  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    if (context.isAborted) {
      return;
    }

    final BaseAgentState? agentState = loadAgentState(context);

    if (agentState != null) {
      final BaseAgent? agentToResume = _getSubagentToResume(context);
      if (agentToResume != null) {
        bool shouldPause = false;
        await for (final Event event in agentToResume.runAsync(context)) {
          if (context.isAborted) {
            return;
          }
          yield event;
          if (context.shouldPauseInvocation(event)) {
            shouldPause = true;
          }
        }
        if (shouldPause || context.isAborted) {
          return;
        }
        context.setAgentState(name, endOfAgent: true);
        yield createAgentStateEvent(context);
        return;
      }
    }

    bool shouldPause = false;
    String outputAccumulator = '';
    await for (final Event event in llmFlow.runAsync(context)) {
      if (context.isAborted) {
        return;
      }
      _maybeSaveOutputToState(event);
      outputAccumulator = _maybeAccumulateStreamingOutput(
        event,
        outputAccumulator,
      );
      yield event;
      if (context.shouldPauseInvocation(event)) {
        shouldPause = true;
      }
    }

    if (shouldPause || context.isAborted) {
      return;
    }

    if (context.isResumable) {
      final List<Event> events = context.getEvents(
        currentInvocation: true,
        currentBranch: true,
      );
      if (events.isNotEmpty &&
          events
              .skip(events.length > 2 ? events.length - 2 : 0)
              .any(context.shouldPauseInvocation)) {
        return;
      }
      context.setAgentState(name, endOfAgent: true);
      yield createAgentStateEvent(context);
    }
  }

  /// Runs live LLM flow execution for this agent.
  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {
    String outputAccumulator = '';
    await for (final Event event in llmFlow.runLive(context)) {
      if (context.isAborted) {
        return;
      }
      _maybeSaveOutputToState(event);
      outputAccumulator = _maybeAccumulateStreamingOutput(
        event,
        outputAccumulator,
      );
      yield event;
    }
  }

  String? _cachedModelKey;
  BaseLlm? _cachedModel;
  String? _cachedLiveModelKey;
  BaseLlm? _cachedLiveModel;

  /// Canonical [BaseLlm] resolved from local, ancestor, or default config.
  BaseLlm get canonicalModel {
    if (model is BaseLlm) {
      return model as BaseLlm;
    }

    if (model is String && (model as String).isNotEmpty) {
      final String modelName = model as String;
      if (_cachedModelKey == modelName && _cachedModel != null) {
        return _cachedModel!;
      }
      final BaseLlm resolved = LLMRegistry.newLlm(modelName);
      _cachedModelKey = modelName;
      _cachedModel = resolved;
      return resolved;
    }

    BaseAgent? ancestor = parentAgent;
    while (ancestor != null) {
      if (ancestor is LlmAgent) {
        return ancestor.canonicalModel;
      }
      ancestor = ancestor.parentAgent;
    }

    return _resolveDefaultModel();
  }

  /// Canonical live [BaseLlm] resolved from local, ancestor, or default config.
  BaseLlm get canonicalLiveModel {
    if (model is BaseLlm) {
      return model as BaseLlm;
    }

    if (model is String && (model as String).isNotEmpty) {
      final String modelName = model as String;
      if (_cachedLiveModelKey == modelName && _cachedLiveModel != null) {
        return _cachedLiveModel!;
      }
      final BaseLlm resolved = LLMRegistry.newLlm(modelName);
      _cachedLiveModelKey = modelName;
      _cachedLiveModel = resolved;
      return resolved;
    }

    BaseAgent? ancestor = parentAgent;
    while (ancestor != null) {
      if (ancestor is LlmAgent) {
        return ancestor.canonicalLiveModel;
      }
      ancestor = ancestor.parentAgent;
    }

    return _resolveDefaultLiveModel();
  }

  /// Resolves [canonicalModel] asynchronously for one invocation.
  Future<BaseLlm> canonicalModelAsync(ReadonlyContext context) async {
    return canonicalModel;
  }

  /// Resolves [canonicalLiveModel] asynchronously for one invocation.
  Future<BaseLlm> canonicalLiveModelAsync(ReadonlyContext context) async {
    return canonicalLiveModel;
  }

  /// Sets the process-wide default model.
  static void setDefaultModel(Object model) {
    if (model is! String && model is! BaseLlm) {
      throw ArgumentError('Default model must be a model name or BaseLlm.');
    }
    if (model is String && model.isEmpty) {
      throw ArgumentError('Default model must be a non-empty string.');
    }
    _defaultModel = model;
  }

  /// Sets the process-wide default live model.
  static void setDefaultLiveModel(Object model) {
    if (model is! String && model is! BaseLlm) {
      throw ArgumentError(
        'Default live model must be a model name or BaseLlm.',
      );
    }
    if (model is String && model.isEmpty) {
      throw ArgumentError('Default live model must be a non-empty string.');
    }
    _defaultLiveModel = model;
  }

  static BaseLlm _resolveDefaultModel() {
    final Object defaultValue = _defaultModel;
    if (defaultValue is BaseLlm) {
      return defaultValue;
    }
    return LLMRegistry.newLlm(defaultValue as String);
  }

  static BaseLlm _resolveDefaultLiveModel() {
    final Object defaultValue = _defaultLiveModel;
    if (defaultValue is BaseLlm) {
      return defaultValue;
    }
    return LLMRegistry.newLlm(defaultValue as String);
  }

  /// Resolves primary instruction text and whether it was dynamic.
  Future<(String, bool)> canonicalInstruction(ReadonlyContext context) async {
    final Object value = instruction;
    if (value is String) {
      return (value, false);
    }
    if (value is InstructionProvider) {
      return (await Future<String>.value(value(context)), true);
    }
    throw ArgumentError('instruction must be String or InstructionProvider.');
  }

  /// Resolves global instruction text and whether it was dynamic.
  Future<(String, bool)> canonicalGlobalInstruction(
    ReadonlyContext context,
  ) async {
    final Object value = globalInstruction;
    if (value is String) {
      return (value, false);
    }
    if (value is InstructionProvider) {
      return (await Future<String>.value(value(context)), true);
    }
    throw ArgumentError(
      'globalInstruction must be String or InstructionProvider.',
    );
  }

  /// Resolves configured tools into canonical [BaseTool] instances.
  Future<List<BaseTool>> canonicalTools([
    ReadonlyContext? context,
    BaseLlm? model,
  ]) async {
    final bool multipleTools =
        tools.length > 1 || getTransferTargets(this).isNotEmpty;
    final BaseLlm resolvedModel = model ?? canonicalModel;
    final List<Future<List<BaseTool>>> futures = tools
        .map(
          (Object toolUnion) => _convertToolUnionToTools(
            toolUnion,
            context,
            resolvedModel,
            multipleTools,
          ),
        )
        .toList();

    final List<List<BaseTool>> resolved = await Future.wait(futures);
    return resolved.expand((List<BaseTool> list) => list).toList();
  }

  /// Canonical before-model callbacks.
  List<BeforeModelCallback> get canonicalBeforeModelCallbacks {
    return _coerceCallbacks<BeforeModelCallback>(beforeModelCallback);
  }

  /// Canonical after-model callbacks.
  List<AfterModelCallback> get canonicalAfterModelCallbacks {
    return _coerceCallbacks<AfterModelCallback>(afterModelCallback);
  }

  /// Canonical model-error callbacks.
  List<OnModelErrorCallback> get canonicalOnModelErrorCallbacks {
    return _coerceCallbacks<OnModelErrorCallback>(onModelErrorCallback);
  }

  /// Canonical before-tool callbacks.
  List<BeforeToolCallback> get canonicalBeforeToolCallbacks {
    return _coerceCallbacks<BeforeToolCallback>(beforeToolCallback);
  }

  /// Canonical after-tool callbacks.
  List<AfterToolCallback> get canonicalAfterToolCallbacks {
    return _coerceCallbacks<AfterToolCallback>(afterToolCallback);
  }

  /// Canonical tool-error callbacks.
  List<OnToolErrorCallback> get canonicalOnToolErrorCallbacks {
    return _coerceCallbacks<OnToolErrorCallback>(onToolErrorCallback);
  }

  /// LLM flow implementation selected from transfer constraints.
  BaseLlmFlow get llmFlow {
    if (disallowTransferToParent &&
        disallowTransferToPeers &&
        subAgents.isEmpty) {
      return SingleFlow();
    } else {
      return AutoFlow();
    }
  }

  BaseAgent? _getSubagentToResume(InvocationContext context) {
    final List<Event> events = context.getEvents(
      currentInvocation: true,
      currentBranch: true,
    );
    if (events.isEmpty) {
      return null;
    }

    final Event last = events.last;
    if (last.author == name) {
      return _getTransferToAgentOrNone(last, name);
    }

    if (last.author == 'user') {
      final Event? functionCallEvent = context.findMatchingFunctionCall(last);
      if (functionCallEvent == null) {
        throw StateError(
          'No agent to transfer to for resuming agent from function response $name',
        );
      }
      if (functionCallEvent.author == name) {
        return null;
      }
    }

    for (final Event event in events.reversed) {
      final BaseAgent? found = _getTransferToAgentOrNone(event, name);
      if (found != null) {
        return found;
      }
    }

    return null;
  }

  BaseAgent? _getTransferToAgentOrNone(Event event, String fromAgent) {
    final List<FunctionResponse> responses = event.getFunctionResponses();
    if (responses.isEmpty) {
      return null;
    }

    for (final FunctionResponse response in responses) {
      if (response.name == 'transfer_to_agent' &&
          event.author == fromAgent &&
          event.actions.transferToAgent != fromAgent) {
        final String? transferTo = event.actions.transferToAgent;
        if (transferTo == null) {
          return null;
        }
        return _getAgentToRun(transferTo);
      }
    }

    return null;
  }

  BaseAgent _getAgentToRun(String agentName) {
    for (final BaseAgent target in getTransferTargets(this)) {
      if (target.name == agentName) {
        return target;
      }
    }

    if (rootAgent.findAgent(agentName) == null) {
      throw StateError('Agent `$agentName` not found.');
    }

    throw ArgumentError(
      'Agent $name is not allowed to transfer to agent $agentName.',
    );
  }

  void _maybeSaveOutputToState(Event event) {
    if (event.author != name) {
      return;
    }

    if (outputKey == null ||
        mode == 'task' ||
        !event.isFinalResponse() ||
        event.content == null ||
        event.content!.parts.isEmpty) {
      return;
    }

    final bool hasTextPart = event.content!.parts.any(
      (Part part) => part.text != null && !part.thought,
    );
    if (!hasTextPart) {
      return;
    }

    final String value = event.content!.parts
        .where((Part part) => part.text != null && !part.thought)
        .map((Part part) => part.text!)
        .join();

    if (outputSchema != null) {
      if (value.trim().isEmpty) {
        return;
      }
      event.actions.stateDelta[outputKey!] = validateSchema(
        outputSchema!,
        value,
      );
      return;
    }

    event.actions.stateDelta[outputKey!] = value;
  }

  String _maybeAccumulateStreamingOutput(Event event, String accumulator) {
    if (outputKey == null ||
        mode == 'task' ||
        outputSchema != null ||
        event.author != name ||
        event.partial == true ||
        event.content == null ||
        event.content!.parts.isEmpty) {
      return accumulator;
    }

    final String text = event.content!.parts
        .where(
          (Part part) =>
              part.text != null && part.text!.isNotEmpty && !part.thought,
        )
        .map((Part part) => part.text!)
        .join();

    if (text.isEmpty) {
      return accumulator;
    }

    final String newAccumulator = accumulator + text;
    event.actions.stateDelta[outputKey!] = newAccumulator;
    return newAccumulator;
  }

  List<T> _coerceCallbacks<T>(Object? value) {
    if (value == null) {
      return <T>[];
    }
    if (value is T) {
      return <T>[value as T];
    }
    if (value is List<T>) {
      return value;
    }
    if (value is List) {
      final List<T> callbacks = <T>[];
      for (final Object? item in value) {
        if (item is! T) {
          throw ArgumentError(
            'Invalid callback entry type `${item.runtimeType}`.',
          );
        }
        callbacks.add(item);
      }
      return callbacks;
    }
    throw ArgumentError('Invalid callback value type `${value.runtimeType}`.');
  }

  void _validateGenerateContentConfig(GenerateContentConfig? config) {
    if (config == null) {
      return;
    }

    if (config.tools != null && config.tools!.isNotEmpty) {
      throw ArgumentError(
        'All tools must be set via LlmAgent.tools. Move your tools to the LlmAgent(tools=[...]) parameter.',
      );
    }

    if (config.systemInstruction != null &&
        config.systemInstruction!.isNotEmpty) {
      throw ArgumentError(
        'System instruction must be set via LlmAgent.instruction. Move your instruction to LlmAgent(instruction="...").',
      );
    }

    if (config.responseSchema != null) {
      throw ArgumentError(
        'Response schema must be set via LlmAgent.outputSchema. Move your schema to LlmAgent(output_schema=...).',
      );
    }
  }

  void _warnOnThinkingConfigPrecedence() {
    if (generateContentConfig?.thinkingConfig == null) {
      return;
    }
    final Object? plannerConfig = planner;
    if (plannerConfig == null) {
      return;
    }

    Object? plannerThinkingConfig;
    if (plannerConfig is BuiltInPlanner) {
      plannerThinkingConfig = plannerConfig.thinkingConfig;
    } else {
      final dynamic dynamicPlanner = plannerConfig;
      try {
        plannerThinkingConfig = dynamicPlanner.thinkingConfig;
      } catch (_) {
        plannerThinkingConfig = null;
      }
    }

    if (plannerThinkingConfig != null) {
      developer.log(
        'Both `thinkingConfig` in `generateContentConfig` and planner '
        '`thinkingConfig` are provided. Planner thinkingConfig takes '
        'precedence.',
        name: 'adk_dart.agents',
      );
    }
  }

  void _installInitialModeTools({required List<Object>? rawTools}) {
    bool hasExplicitFinishTask = false;
    if (mode == 'task') {
      for (int index = 0; index < tools.length; index += 1) {
        final Object tool = tools[index];
        if (tool is FinishTaskTool) {
          hasExplicitFinishTask = true;
          if (tool.taskAgentName != name) {
            if (identical(tools, rawTools)) {
              tools = List<Object>.from(tools);
            }
            tools[index] = FinishTaskTool.fromSchema(
              taskAgentName: name,
              outputSchema: outputSchema,
            );
          }
          break;
        }
        if ((tool is BaseTool && tool.name == finishTaskToolName) ||
            '$tool'.contains(finishTaskToolName)) {
          hasExplicitFinishTask = true;
          break;
        }
      }
    }

    final List<BaseTool> builtTools = <BaseTool>[
      for (final BaseTool candidate in _buildModeTools())
        if (!(candidate.name == finishTaskToolName && hasExplicitFinishTask) &&
            !_hasToolNamed(candidate.name))
          candidate,
    ];
    _constructedModeTools = builtTools;
    if (builtTools.isNotEmpty) {
      if (identical(tools, rawTools)) {
        tools = List<Object>.from(tools);
      }
      tools.addAll(builtTools);
    }
  }

  /// Builds the tools implied by this agent's [mode] and its [subAgents]' modes.
  List<BaseTool> _buildModeTools() {
    final List<BaseTool> built = <BaseTool>[];
    if (mode == 'task') {
      built.add(
        FinishTaskTool.fromSchema(
          taskAgentName: name,
          outputSchema: outputSchema,
        ),
      );
    }

    for (final BaseAgent subAgent in subAgents) {
      // `mode` participates for any agent class that declares it (LlmAgent,
      // ManagedAgent, RemoteA2aAgent); a sub-agent without a mode is never
      // wrapped and stays an LLM-transfer target. LlmAgent sub-agents default
      // to chat mode.
      String? subAgentMode;
      if (subAgent is LlmAgent) {
        subAgentMode = subAgent.mode;
        if (subAgentMode == null) {
          subAgent.mode = 'chat';
          subAgentMode = 'chat';
        }
      } else if (subAgent is ManagedAgent) {
        subAgentMode = subAgent.mode;
      } else if (subAgent is RemoteA2aAgent) {
        subAgentMode = subAgent.mode;
      }

      if (subAgentMode == 'single_turn') {
        built.add(SingleTurnAgentTool(agent: subAgent));
      } else if (subAgentMode == 'task') {
        built.add(TaskAgentTool(agent: subAgent));
      }
    }
    return built;
  }

  bool _hasToolNamed(String toolName) {
    for (final Object tool in tools) {
      if (tool is BaseTool && tool.name == toolName) {
        return true;
      }
      if ('$tool' == toolName) {
        return true;
      }
    }
    return false;
  }
}

Future<List<BaseTool>> _convertToolUnionToTools(
  Object toolUnion,
  ReadonlyContext? context,
  BaseLlm model,
  bool multipleTools,
) async {
  if (multipleTools && toolUnion is GoogleSearchTool) {
    if (toolUnion.bypassMultiToolsLimit) {
      return <BaseTool>[
        GoogleSearchAgentTool(agent: createGoogleSearchAgent(model)),
      ];
    }
  }

  if (multipleTools && toolUnion is VertexAiSearchTool) {
    if (toolUnion.bypassMultiToolsLimit) {
      return <BaseTool>[toolUnion.toDiscoveryEngineSearchTool()];
    }
  }

  if (toolUnion is BaseTool) {
    return <BaseTool>[toolUnion];
  }

  if (toolUnion is Function) {
    final String generatedName =
        'tool_${toolUnion.hashCode.toUnsigned(32).toRadixString(16)}';
    return <BaseTool>[FunctionTool(func: toolUnion, name: generatedName)];
  }

  if (toolUnion is BaseAgent) {
    throw ArgumentError(
      "Agent '${toolUnion.name}' cannot be used directly as a tool. "
      'Agents should be invoked as sub-agents.',
    );
  }

  if (toolUnion is BaseNode) {
    return <BaseTool>[
      NodeTool(
        node: toolUnion,
        name: toolUnion.name,
        description: toolUnion.description,
      ),
    ];
  }

  if (toolUnion is BaseToolset) {
    try {
      return await toolUnion.getToolsWithPrefix(readonlyContext: context);
    } catch (error) {
      developer.log(
        'Failed to get tools from toolset ${toolUnion.runtimeType}: $error',
        name: 'adk_dart.agents',
      );
      return const <BaseTool>[];
    }
  }

  throw ArgumentError(
    'Unsupported tool union type `${toolUnion.runtimeType}` for model `${model.model}`.',
  );
}

/// Alias for [LlmAgent] kept for API parity.
typedef Agent = LlmAgent;
