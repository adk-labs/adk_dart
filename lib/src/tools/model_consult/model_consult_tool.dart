/// Model consultation tool for querying an advisor model from an active agent.
library;

import 'dart:async';
import 'dart:convert';

import '../../agents/callback_context.dart';
import '../../agents/invocation_context.dart';
import '../../events/event.dart';
import '../../models/base_llm.dart';
import '../../models/llm_request.dart';
import '../../models/llm_response.dart';
import '../../models/registry.dart';
import '../../telemetry/metrics.dart';
import '../../telemetry/tracing.dart';
import '../../types/content.dart';
import '../../utils/client_labels_utils.dart' show modelConsultClientLabel;
import '../base_tool.dart';
import '../tool_context.dart';

export '../../utils/client_labels_utils.dart' show modelConsultClientLabel;

/// Default tool name for [ModelConsultTool].
const String defaultConsultModelToolName = 'model_consult';

/// Legacy alias for [defaultConsultModelToolName].
const String legacyConsultModelToolName = 'consult_model';

/// Supported SDK thinking level names mapped from lowercase name to wire value.
const Map<String, String> supportedAdvisorThinkingLevels = <String, String>{
  'minimal': 'MINIMAL',
  'low': 'LOW',
  'medium': 'MEDIUM',
  'high': 'HIGH',
  'xhigh': 'XHIGH',
};

/// Maps a user-supplied thinking [level] to its canonical wire value, or `null`.
///
/// Accepts case-insensitive SDK thinking level names (such as `'minimal'`,
/// `'low'`, `'medium'`, `'high'`, or `'xhigh'`), `'none'` / `'off'` / `''` /
/// `null` to leave thinking unset, or an [Enum] whose name matches a supported
/// thinking level.
String? resolveThinkingLevel(Object? level) {
  if (level == null) {
    return null;
  }
  final String raw;
  if (level is Enum) {
    raw = level.name;
  } else if (level is String) {
    raw = level;
  } else {
    throw ArgumentError.value(
      level,
      'level',
      'Unsupported thinking_level type: ${level.runtimeType}.',
    );
  }
  final String normalized = raw.trim().toLowerCase();
  if (normalized.isEmpty || normalized == 'none' || normalized == 'off') {
    return null;
  }
  final String? resolved = supportedAdvisorThinkingLevels[normalized];
  if (resolved == null) {
    throw ArgumentError.value(
      level,
      'level',
      'Invalid thinking_level "$level". Expected one of '
          '${supportedAdvisorThinkingLevels.keys.toList()}, "none", "off", or null.',
    );
  }
  return resolved;
}

String? _sentThinkingLevel(Object? thinkingConfig) {
  if (thinkingConfig is! Map) {
    return null;
  }
  final Object? raw =
      thinkingConfig['thinking_level'] ?? thinkingConfig['thinkingLevel'];
  final String? resolved = resolveThinkingLevel(raw);
  return resolved?.toLowerCase();
}

/// Default system instruction passed to the advisor model.
const String defaultAdvisorSystemInstruction =
    'You are an expert advisor assisting an AI agent. '
    'Review the provided conversation context and question, and give a clear, '
    'actionable, and concise recommendation to help the agent proceed.';

final Object _clientLabelZoneKey = Object();

/// Runs [action] in a zone tagged with [label] for tracking header attribution.
Future<T> withModelConsultClientLabel<T>(
  String label,
  Future<T> Function() action,
) {
  return runZoned(action, zoneValues: <Object?, Object?>{_clientLabelZoneKey: label});
}

/// Returns the active model-consult client label in the current [Zone], if any.
String? get currentModelConsultClientLabel =>
    Zone.current[_clientLabelZoneKey] as String?;

/// Controls how conversation history is formatted for the advisor model.
class ModelConsultContextConfig {
  /// Creates a context configuration for [ModelConsultTool].
  const ModelConsultContextConfig({
    this.includeConversationHistory = true,
    this.maxEvents = 20,
    this.includeToolCalls = true,
    this.includeThoughts = false,
    this.maxTurnCharacters = 4000,
  });

  /// Whether recent session events should be included in the advisor prompt.
  final bool includeConversationHistory;

  /// Maximum number of recent session events to include.
  final int maxEvents;

  /// Whether tool calls and tool responses are included in the transcript.
  final bool includeToolCalls;

  /// Whether model thought parts are included in the transcript.
  final bool includeThoughts;

  /// Maximum character length per formatted event entry before truncation.
  final int maxTurnCharacters;
}

/// Token usage reported by the advisor model.
class AdvisorUsage {
  /// Creates an advisor token usage summary.
  const AdvisorUsage({
    this.promptTokenCount,
    this.candidatesTokenCount,
    this.totalTokenCount,
    this.thoughtsTokenCount,
  });

  /// Creates an [AdvisorUsage] from raw LLM usage metadata, if available.
  factory AdvisorUsage.fromUsageMetadata(Object? usageMetadata) {
    if (usageMetadata is Map) {
      return AdvisorUsage(
        promptTokenCount: _asInt(
          usageMetadata['prompt_token_count'] ??
              usageMetadata['promptTokenCount'],
        ),
        candidatesTokenCount: _asInt(
          usageMetadata['candidates_token_count'] ??
              usageMetadata['candidatesTokenCount'],
        ),
        totalTokenCount: _asInt(
          usageMetadata['total_token_count'] ??
              usageMetadata['totalTokenCount'],
        ),
        thoughtsTokenCount: _asInt(
          usageMetadata['thoughts_token_count'] ??
              usageMetadata['thoughtsTokenCount'],
        ),
      );
    }
    return const AdvisorUsage();
  }

  /// Number of prompt tokens consumed by the advisor call.
  final int? promptTokenCount;

  /// Number of completion tokens produced by the advisor call.
  final int? candidatesTokenCount;

  /// Total tokens consumed by the advisor call.
  final int? totalTokenCount;

  /// Number of reasoning/thought tokens consumed by the advisor call.
  final int? thoughtsTokenCount;

  /// Serializes this usage record to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      if (promptTokenCount != null) 'prompt_token_count': promptTokenCount,
      if (candidatesTokenCount != null)
        'candidates_token_count': candidatesTokenCount,
      if (totalTokenCount != null) 'total_token_count': totalTokenCount,
      if (thoughtsTokenCount != null)
        'thoughts_token_count': thoughtsTokenCount,
    };
  }
}

/// Successful response payload returned by [ModelConsultTool].
class AdvisorResult {
  /// Creates an advisor consultation result.
  const AdvisorResult({
    required this.advice,
    required this.model,
    this.thoughts,
    this.usage,
    this.thinkingLevel,
    this.consults,
  });

  /// Guidance text returned by the advisor model.
  final String advice;

  /// Identifier of the advisor model that generated [advice].
  final String model;

  /// Optional reasoning or thought summary returned by the advisor model.
  final String? thoughts;

  /// Optional token usage statistics for the consultation call.
  final AdvisorUsage? usage;

  /// Normalized lowercase thinking level actually sent on the request that
  /// produced [advice], or `null` if that request set none.
  final String? thinkingLevel;

  /// Optional consultation budget metadata (`{'remaining': ...}`).
  final Map<String, Object?>? consults;

  /// Serializes this result to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'status': 'ok',
      'model': model,
      'advice': advice,
      if (thoughts != null && thoughts!.isNotEmpty) 'thoughts': thoughts,
      if (usage != null) 'usage': usage!.toJson(),
      if (thinkingLevel != null) 'thinking_level': thinkingLevel,
      if (consults != null) 'consults': consults,
    };
  }
}

/// Error payload returned or thrown when an advisor model consultation fails.
class AdvisorError implements Exception {
  /// Creates an advisor consultation error record.
  const AdvisorError({
    required this.error,
    required this.errorCode,
    this.status = 'error',
    this.model,
    this.cause,
    this.consults,
  });

  /// Human-readable error message.
  final String error;

  /// Machine-readable error code.
  final String errorCode;

  /// Status string (`'error'`, `'limit_reached'`, or `'invalid_request'`).
  final String status;

  /// Identifier of the advisor model that was queried, if known.
  final String? model;

  /// Underlying exception or error cause, if any.
  final Object? cause;

  /// Optional consultation budget metadata.
  final Map<String, Object?>? consults;

  /// Serializes this error to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'status': status,
      'error': error,
      'error_code': errorCode,
      if (model != null) 'model': model,
      if (consults != null) 'consults': consults,
    };
  }

  @override
  String toString() => 'AdvisorError($errorCode): $error';
}

void _recordAdvisorTelemetry({
  required String agentName,
  required LlmRequest request,
  required List<LlmResponse> responses,
  required Duration duration,
  Object? error,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) {
  try {
    final TelemetryConfig effectiveConfig =
        telemetryConfig ?? const TelemetryConfig();
    final bool instrumentorRecords =
        isGeminiModelName(request.model) &&
        genaiInstrumentorRecordsInference(
          effectiveConfig,
          environment: environment,
        );
    final bool emitInferenceTokens = shouldEmitSemconvInferenceTokenMetrics(
      request.model,
      hasGenAiInstrumentor: isGenAiInstrumented(),
      instrumentorVersion: getGenAiInstrumentorVersionForTest(),
      environment: environment,
    );
    if (instrumentorRecords && !emitInferenceTokens) {
      return;
    }

    List<LlmResponse> normalizedResponses = responses;
    Object? lastUsageMeta;
    String? lastModelVersion;
    for (final LlmResponse response in responses) {
      if (response.usageMetadata != null) {
        lastUsageMeta = response.usageMetadata;
      }
      if (response.modelVersion != null && response.modelVersion!.isNotEmpty) {
        lastModelVersion = response.modelVersion;
      }
    }
    if (responses.isNotEmpty) {
      final LlmResponse last = responses.last;
      final Object? mergedUsage = last.usageMetadata ?? lastUsageMeta;
      final String? mergedModelVersion =
          (last.modelVersion != null && last.modelVersion!.isNotEmpty)
          ? last.modelVersion
          : lastModelVersion;
      if (!identical(mergedUsage, last.usageMetadata) ||
          mergedModelVersion != last.modelVersion) {
        final LlmResponse tail = last.copyWith(
          usageMetadata: mergedUsage,
          modelVersion: mergedModelVersion,
        );
        normalizedResponses = <LlmResponse>[
          ...responses.sublist(0, responses.length - 1),
          tail,
        ];
      }
    }

    if (!instrumentorRecords) {
      String? responseModel;
      final List<String> finishReasons = <String>[];
      for (final LlmResponse response in normalizedResponses) {
        if (response.modelVersion != null &&
            response.modelVersion!.isNotEmpty) {
          responseModel = response.modelVersion;
        }
        if (response.finishReason != null &&
            response.finishReason!.isNotEmpty) {
          final String lowered = response.finishReason!.toLowerCase();
          if (!finishReasons.contains(lowered)) {
            finishReasons.add(lowered);
          }
        }
      }
      final int schemaVer = resolveTelemetrySchemaVersion(
        environment: environment,
      );
      final String providerName = schemaVer < schemaVersionSemconvAligned
          ? resolveGenAiSystemNameV1(request.model, environment: environment)
          : resolveGenAiProviderName(request.model, environment: environment);
      recordClientOperationDuration(
        agentName,
        duration,
        requestModel: request.model,
        responseModel: responseModel ?? request.model,
        system: providerName,
        finishReasons: finishReasons.isEmpty ? null : finishReasons,
        error: error,
        recorder: recorder,
      );
      if (lastUsageMeta != null && normalizedResponses.isNotEmpty) {
        recordClientTokenUsage(
          agentName: agentName,
          llmRequest: request,
          responses: normalizedResponses,
          system: providerName,
          error: error,
          environment: environment,
          recorder: recorder,
        );
      }
    }

    if (emitInferenceTokens) {
      recordSemconvInferenceTokenUsage(
        llmRequest: request,
        responses: normalizedResponses,
        error: error,
        environment: environment,
        recorder: recorder,
      );
    }
  } catch (_) {
    // Telemetry errors must never break an advisor consultation.
  }
}

/// Calls [llm] as an advisor model over [contents] and records advisor metrics.
///
/// Throws [AdvisorError] if the model call fails or returns an error payload
/// without advice.
Future<AdvisorResult> callAdvisor(
  BaseLlm llm,
  List<Content> contents, {
  String systemInstruction = defaultAdvisorSystemInstruction,
  GenerateContentConfig? generateContentConfig,
  Object? thinkingLevel,
  Duration? timeout,
  String agentName = defaultConsultModelToolName,
  TelemetryConfig? telemetryConfig,
  Map<String, String>? environment,
  AdkMetricsRecorder? recorder,
}) async {
  final String? resolvedThinkingLevel = resolveThinkingLevel(thinkingLevel);
  final GenerateContentConfig requestConfig =
      (generateContentConfig?.copyWith() ?? GenerateContentConfig())
        ..systemInstruction = systemInstruction
        ..tools = null
        ..toolConfig = null;
  if (resolvedThinkingLevel != null && requestConfig.thinkingConfig == null) {
    requestConfig.thinkingConfig = <String, Object?>{
      'thinking_level': resolvedThinkingLevel,
    };
  }
  final Map<String, String> existingHeaders =
      requestConfig.httpOptions?.headers ?? const <String, String>{};
  final String existingApiClient = existingHeaders['x-goog-api-client'] ?? '';
  final String mergedApiClient = existingApiClient.isEmpty
      ? modelConsultClientLabel
      : '$existingApiClient $modelConsultClientLabel';
  requestConfig.httpOptions = HttpOptions(
    apiVersion: requestConfig.httpOptions?.apiVersion,
    retryOptions: requestConfig.httpOptions?.retryOptions,
    headers: <String, String>{
      ...existingHeaders,
      'x-goog-api-client': mergedApiClient,
    },
  );

  final LlmRequest request = LlmRequest(
    model: llm.model,
    contents: contents,
    config: requestConfig,
  );

  return withModelConsultClientLabel(modelConsultClientLabel, () async {
    final Stopwatch stopwatch = Stopwatch()..start();
    final List<LlmResponse> responses = <LlmResponse>[];
    final StringBuffer adviceBuffer = StringBuffer();
    final StringBuffer thoughtBuffer = StringBuffer();
    Object? usageMetadata;
    String? errorCode;
    String? errorMessage;

    Future<void> consumeStream(LlmRequest activeRequest) async {
      await for (final LlmResponse response in llm.generateContent(
        activeRequest,
        stream: false,
      )) {
        responses.add(response);
        if (response.errorCode != null || response.errorMessage != null) {
          errorCode = response.errorCode ?? 'MODEL_ERROR';
          errorMessage =
              response.errorMessage ?? 'Advisor model returned an error.';
        }
        if (response.usageMetadata != null) {
          usageMetadata = response.usageMetadata;
        }
        if (response.partial == true) {
          continue;
        }
        final Content? content = response.content;
        if (content == null) {
          continue;
        }
        for (final Part part in content.parts) {
          if (part.thought) {
            if (part.text != null && part.text!.isNotEmpty) {
              thoughtBuffer.write(part.text);
            }
            continue;
          }
          if (part.text != null && part.text!.isNotEmpty) {
            adviceBuffer.write(part.text);
          }
        }
      }
    }

    Future<void> runAttempt(LlmRequest activeRequest) async {
      if (timeout != null && timeout > Duration.zero) {
        await consumeStream(activeRequest).timeout(timeout);
      } else {
        await consumeStream(activeRequest);
      }
    }

    bool shouldRetryWithoutThinking(Object err) {
      if (request.config.thinkingConfig == null) {
        return false;
      }
      final String msg = '$err'.toLowerCase();
      return msg.contains('thinking') ||
          msg.contains('invalid_argument') ||
          msg.contains('400');
    }

    LlmRequest executedRequest = request;
    try {
      await runAttempt(executedRequest);
      if (errorMessage != null &&
          adviceBuffer.isEmpty &&
          shouldRetryWithoutThinking(errorMessage!)) {
        responses.clear();
        adviceBuffer.clear();
        thoughtBuffer.clear();
        usageMetadata = null;
        errorCode = null;
        errorMessage = null;
        executedRequest = LlmRequest(
          model: llm.model,
          contents: contents,
          config: requestConfig.copyWith()..thinkingConfig = null,
        );
        await runAttempt(executedRequest);
      }
    } catch (error) {
      if (shouldRetryWithoutThinking(error)) {
        try {
          responses.clear();
          adviceBuffer.clear();
          thoughtBuffer.clear();
          usageMetadata = null;
          errorCode = null;
          errorMessage = null;
          executedRequest = LlmRequest(
            model: llm.model,
            contents: contents,
            config: requestConfig.copyWith()..thinkingConfig = null,
          );
          await runAttempt(executedRequest);
        } catch (retryError) {
          stopwatch.stop();
          _recordAdvisorTelemetry(
            agentName: agentName,
            request: executedRequest,
            responses: responses,
            duration: stopwatch.elapsed,
            error: retryError,
            telemetryConfig: telemetryConfig,
            environment: environment,
            recorder: recorder,
          );
          if (retryError is AdvisorError) {
            rethrow;
          }
          throw AdvisorError(
            error: 'Advisor consultation failed: $retryError',
            errorCode: 'EXECUTION_ERROR',
            model: llm.model,
            cause: retryError,
          );
        }
      } else {
        stopwatch.stop();
        _recordAdvisorTelemetry(
          agentName: agentName,
          request: executedRequest,
          responses: responses,
          duration: stopwatch.elapsed,
          error: error,
          telemetryConfig: telemetryConfig,
          environment: environment,
          recorder: recorder,
        );
        if (error is AdvisorError) {
          rethrow;
        }
        throw AdvisorError(
          error: 'Advisor consultation failed: $error',
          errorCode: 'EXECUTION_ERROR',
          model: llm.model,
          cause: error,
        );
      }
    }

    stopwatch.stop();
    if (errorMessage != null && adviceBuffer.isEmpty) {
      final String resolvedErrorCode = errorCode ?? 'MODEL_ERROR';
      _recordAdvisorTelemetry(
        agentName: agentName,
        request: executedRequest,
        responses: responses,
        duration: stopwatch.elapsed,
        error: resolvedErrorCode,
        telemetryConfig: telemetryConfig,
        environment: environment,
        recorder: recorder,
      );
      throw AdvisorError(
        error: errorMessage!,
        errorCode: resolvedErrorCode,
        model: llm.model,
      );
    }

    final String advice = adviceBuffer.toString().trim();
    if (advice.isEmpty) {
      _recordAdvisorTelemetry(
        agentName: agentName,
        request: executedRequest,
        responses: responses,
        duration: stopwatch.elapsed,
        error: 'EMPTY_RESPONSE',
        telemetryConfig: telemetryConfig,
        environment: environment,
        recorder: recorder,
      );
      throw AdvisorError(
        error: 'Advisor model returned an empty response.',
        errorCode: 'EMPTY_RESPONSE',
        model: llm.model,
      );
    }

    _recordAdvisorTelemetry(
      agentName: agentName,
      request: executedRequest,
      responses: responses,
      duration: stopwatch.elapsed,
      telemetryConfig: telemetryConfig,
      environment: environment,
      recorder: recorder,
    );

    final String thoughts = thoughtBuffer.toString().trim();
    return AdvisorResult(
      advice: advice,
      model: llm.model,
      thoughts: thoughts.isEmpty ? null : thoughts,
      usage: usageMetadata != null
          ? AdvisorUsage.fromUsageMetadata(usageMetadata)
          : null,
      thinkingLevel: _sentThinkingLevel(executedRequest.config.thinkingConfig),
    );
  });
}

/// Tool that allows an agent to consult a secondary advisor LLM for guidance.
///
/// ```dart
/// final consultTool = ModelConsultTool(
///   model: 'gemini-2.5-pro',
///   advisorInstruction: 'Provide concise architectural guidance.',
/// );
/// ```
class ModelConsultTool extends BaseTool {
  /// Creates a tool that consults [model] when invoked by an agent.
  ModelConsultTool({
    required this.model,
    super.name = defaultConsultModelToolName,
    String? description,
    this.advisorInstruction = defaultAdvisorSystemInstruction,
    this.contextConfig = const ModelConsultContextConfig(),
    this.generateContentConfig,
    Object? thinkingLevel = 'high',
    int? maxConsultationsPerInvocation,
    int? maxUses,
    this.sessionMaxUses,
    this.environment,
    this.metricsRecorder,
  }) : thinkingLevel = resolveThinkingLevel(thinkingLevel)?.toLowerCase(),
       maxConsultationsPerInvocation = maxConsultationsPerInvocation ?? maxUses,
       super(
         description:
             description ??
             'Consults an expert advisor model for guidance on complex '
                 'questions, planning, debugging, or trade-off analysis.',
       ) {
    if (model is! String && model is! BaseLlm) {
      throw ArgumentError(
        'ModelConsultTool.model must be a model name String or BaseLlm instance.',
      );
    }
  }

  /// Default tool name for model consultation.
  static const String defaultToolName = defaultConsultModelToolName;

  /// Returns the state key for turn uses of [toolName].
  static String turnUsesStateKey({
    required String toolName,
    required String invocationId,
  }) =>
      'temp:model_consult:$toolName:$invocationId:uses';

  /// Returns the state key for session uses of [toolName].
  static String sessionUsesStateKey({required String toolName}) =>
      'model_consult:$toolName:session_uses';

  /// Advisor model specification, either a model name [String] or a [BaseLlm].
  final Object model;

  /// System instruction sent to the advisor model.
  final String advisorInstruction;

  /// Context formatting configuration for conversation history.
  final ModelConsultContextConfig contextConfig;

  /// Optional generation configuration overrides for the advisor request.
  final GenerateContentConfig? generateContentConfig;

  /// Normalized lowercase advisor thinking level (such as `minimal`, `low`,
  /// `medium`, `high`, or `xhigh`), or `null`.
  final String? thinkingLevel;

  /// Optional cap on how many consultations may occur in one invocation.
  final int? maxConsultationsPerInvocation;

  /// Optional cap on how many consultations may occur in one invocation (alias).
  int? get maxUses => maxConsultationsPerInvocation;

  /// Optional cap on how many consultations may occur across a multi-turn session.
  final int? sessionMaxUses;

  /// Optional environment overrides used when resolving advisor telemetry rules.
  final Map<String, String>? environment;

  /// Optional metrics recorder override used when recording advisor metrics.
  final AdkMetricsRecorder? metricsRecorder;

  /// Resolved advisor [BaseLlm] instance.
  BaseLlm get resolvedModel {
    if (model is BaseLlm) {
      return model as BaseLlm;
    }
    return LLMRegistry.newLlm(model as String);
  }

  /// Returns whether this tool still has remaining budget for [context].
  bool hasRemainingBudget(Object context) {
    if (sessionMaxUses != null && sessionUses(context) >= sessionMaxUses!) {
      return false;
    }
    final int? turnCap = maxConsultationsPerInvocation;
    if (turnCap != null && turnUses(context) >= turnCap) {
      return false;
    }
    return true;
  }

  /// Returns the number of consultations performed in the current turn for [context].
  int turnUses(Object context) {
    final String? invocationId = _extractInvocationId(context);
    final Map<String, Object?>? state = _extractState(context);
    if (invocationId == null || state == null) return 0;
    final String key = turnUsesStateKey(toolName: name, invocationId: invocationId);
    final Object? val = state[key];
    return val is num ? val.toInt() : 0;
  }

  /// Returns the number of consultations performed in the session for [context].
  int sessionUses(Object context) {
    final Map<String, Object?>? state = _extractState(context);
    if (state == null) return 0;
    final String key = sessionUsesStateKey(toolName: name);
    final Object? val = state[key];
    return val is num ? val.toInt() : 0;
  }

  static String? _extractInvocationId(Object context) {
    if (context is ToolContext) return context.invocationId;
    if (context is CallbackContext) return context.invocationId;
    if (context is InvocationContext) return context.invocationId;
    try {
      final dynamic dyn = context;
      final Object? id = dyn.invocationId;
      return id?.toString();
    } catch (_) {
      return null;
    }
  }

  static Map<String, Object?>? _extractState(Object context) {
    if (context is ToolContext) return context.state;
    if (context is CallbackContext) return context.state;
    if (context is InvocationContext) return context.session.state;
    if (context is Map<String, Object?>) return context;
    try {
      final dynamic dyn = context;
      final Object? state = dyn.state;
      if (state is Map<String, Object?>) return state;
      if (state != null) {
        final dynamic s = state;
        return s as Map<String, Object?>;
      }
    } catch (_) {}
    return null;
  }

  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'question': <String, Object?>{
            'type': 'string',
            'description':
                'The specific question, dilemma, or problem to ask the advisor model.',
          },
          'context': <String, Object?>{
            'type': 'string',
            'description':
                'Optional additional context, constraints, or findings to share with the advisor.',
          },
        },
        'required': <String>['question'],
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? rawQuestion = args['question'] ?? args['query'];
    if (rawQuestion is! String || rawQuestion.trim().isEmpty) {
      return const AdvisorError(
        status: 'invalid_request',
        error: "Argument 'question' is required and must be a non-empty string.",
        errorCode: 'INVALID_ARGUMENTS',
      ).toJson();
    }

    final BaseLlm advisorLlm;
    try {
      advisorLlm = resolvedModel;
    } catch (error) {
      return AdvisorError(
        error: 'Failed to resolve advisor model: $error',
        errorCode: 'MODEL_RESOLUTION_ERROR',
        model: '$model',
      ).toJson();
    }

    final String sessionKey = sessionUsesStateKey(toolName: name);
    final String turnKey = turnUsesStateKey(
      toolName: name,
      invocationId: toolContext.invocationId,
    );

    final int currentSessionUses = sessionUses(toolContext);
    if (sessionMaxUses != null && currentSessionUses >= sessionMaxUses!) {
      return AdvisorError(
        status: 'limit_reached',
        error:
            'Maximum number of model consultations ($sessionMaxUses) '
            'reached for this session.',
        errorCode: 'SESSION_CONSULTATION_LIMIT_EXCEEDED',
        model: advisorLlm.model,
        consults: const <String, Object?>{'remaining': 0},
      ).toJson();
    }

    final int currentTurnUses = turnUses(toolContext);
    if (maxConsultationsPerInvocation != null &&
        currentTurnUses >= maxConsultationsPerInvocation!) {
      return AdvisorError(
        status: 'limit_reached',
        error:
            'Maximum number of model consultations ($maxConsultationsPerInvocation) '
            'reached for this invocation.',
        errorCode: 'CONSULTATION_LIMIT_EXCEEDED',
        model: advisorLlm.model,
        consults: const <String, Object?>{'remaining': 0},
      ).toJson();
    }

    // Reserve budget slot before async advisor call.
    final int nextSessionUses = currentSessionUses + 1;
    final int nextTurnUses = currentTurnUses + 1;
    toolContext.state[sessionKey] = nextSessionUses;
    toolContext.state[turnKey] = nextTurnUses;

    int? remaining;
    if (sessionMaxUses != null) {
      remaining = (sessionMaxUses! - nextSessionUses).clamp(0, sessionMaxUses!);
    }
    if (maxConsultationsPerInvocation != null) {
      final int turnRem = (maxConsultationsPerInvocation! - nextTurnUses).clamp(
        0,
        maxConsultationsPerInvocation!,
      );
      remaining = remaining == null ? turnRem : (turnRem < remaining ? turnRem : remaining);
    }

    final String question = rawQuestion.trim();
    final String? extraContext =
        args['context'] is String && (args['context'] as String).trim().isNotEmpty
        ? (args['context'] as String).trim()
        : null;

    final String prompt = _buildAdvisorPrompt(
      question: question,
      extraContext: extraContext,
      toolContext: toolContext,
    );

    final TelemetryConfig? telemetryConfig = toolContext.runConfig?.telemetry;

    try {
      final AdvisorResult result = await callAdvisor(
        advisorLlm,
        <Content>[
          Content(role: 'user', parts: <Part>[Part.text(prompt)]),
        ],
        systemInstruction: advisorInstruction,
        generateContentConfig: generateContentConfig,
        thinkingLevel: thinkingLevel,
        agentName: name,
        telemetryConfig: telemetryConfig,
        environment: environment,
        recorder: metricsRecorder,
      );

      final Map<String, Object?> payload = result.toJson();
      if (remaining != null) {
        payload['consults'] = <String, Object?>{'remaining': remaining};
      }
      return payload;
    } on AdvisorError catch (error) {
      return error.toJson();
    } catch (error) {
      return AdvisorError(
        error: 'Advisor consultation failed: $error',
        errorCode: 'EXECUTION_ERROR',
        model: advisorLlm.model,
      ).toJson();
    }
  }

  @override
  String? detectErrorInResponse(Object? response) {
    if (response is Map && response['error'] != null) {
      final Object? code = response['error_code'];
      return code is String && code.isNotEmpty ? code : 'TOOL_ERROR';
    }
    return null;
  }

  String _buildAdvisorPrompt({
    required String question,
    required String? extraContext,
    required ToolContext toolContext,
  }) {
    final StringBuffer buffer = StringBuffer();
    if (contextConfig.includeConversationHistory) {
      final String history = _formatConversationHistory(
        toolContext.session.events,
      );
      if (history.isNotEmpty) {
        buffer.writeln('### Conversation Context');
        buffer.writeln(history);
        buffer.writeln();
      }
    }
    if (extraContext != null && extraContext.isNotEmpty) {
      buffer.writeln('### Additional Context');
      buffer.writeln(extraContext);
      buffer.writeln();
    }
    final List<String> toolNames = _availableToolNames(toolContext);
    if (toolNames.isNotEmpty) {
      buffer.writeln('### Available Tools');
      buffer.writeln(toolNames.join(', '));
      buffer.writeln();
    }
    buffer.writeln('### Question for Advisor');
    buffer.write(question);
    return buffer.toString();
  }

  List<String> _availableToolNames(ToolContext toolContext) {
    try {
      final dynamic agent = toolContext.invocationContext.agent;
      final Object? tools = agent.tools;
      if (tools is Iterable) {
        final List<String> names = <String>[];
        for (final Object? tool in tools) {
          if (tool is BaseTool && tool.name != name) {
            names.add(tool.name);
          }
        }
        return names;
      }
    } catch (_) {}
    return const <String>[];
  }

  String _formatConversationHistory(List<Event> events) {
    if (events.isEmpty || contextConfig.maxEvents <= 0) {
      return '';
    }
    final int start = events.length > contextConfig.maxEvents
        ? events.length - contextConfig.maxEvents
        : 0;
    final List<String> lines = <String>[];
    for (int i = start; i < events.length; i += 1) {
      final Event event = events[i];
      final Content? content = event.content;
      if (content == null || content.parts.isEmpty) {
        continue;
      }
      final String author = event.author.isNotEmpty
          ? event.author
          : (content.role ?? 'unknown');
      for (final Part part in content.parts) {
        if (part.thought && !contextConfig.includeThoughts) {
          continue;
        }
        if (part.text != null && part.text!.trim().isNotEmpty) {
          final String prefix = part.thought ? '[$author (thought)]' : '[$author]';
          lines.add('$prefix: ${_truncate(part.text!.trim())}');
        } else if (contextConfig.includeToolCalls && part.functionCall != null) {
          final FunctionCall call = part.functionCall!;
          if (call.name == name) {
            continue;
          }
          lines.add(
            '[$author -> tool:${call.name}]: ${_truncate(jsonEncode(call.args))}',
          );
        } else if (contextConfig.includeToolCalls &&
            part.functionResponse != null) {
          final FunctionResponse resp = part.functionResponse!;
          if (resp.name == name) {
            continue;
          }
          lines.add(
            '[tool:${resp.name} -> $author]: ${_truncate(jsonEncode(resp.response))}',
          );
        }
      }
    }
    return lines.join('\n');
  }

  String _truncate(String value) {
    final int limit = contextConfig.maxTurnCharacters;
    if (limit <= 0 || value.length <= limit) {
      return value;
    }
    return '${value.substring(0, limit)}...';
  }
}

/// Alias class for [ModelConsultTool] providing the `ConsultModelTool` name.
///
/// ```dart
/// final tool = ConsultModelTool(model: 'gemini-2.5-pro');
/// ```
class ConsultModelTool extends ModelConsultTool {
  /// Creates a [ConsultModelTool] that queries [model] for advice.
  ConsultModelTool({
    required super.model,
    super.name,
    super.description,
    super.advisorInstruction,
    super.contextConfig,
    super.generateContentConfig,
    super.thinkingLevel,
    super.maxConsultationsPerInvocation,
  });
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value);
  }
  return null;
}
