/// LLM-backed user simulator for evaluation conversations.
library;

import '../../events/event.dart';
import '../../models/base_llm.dart';
import '../../models/google_llm.dart';
import '../../models/llm_request.dart';
import '../../models/llm_response.dart';
import '../../models/registry.dart';
import '../../types/content.dart';
import '../../utils/model_name_utils.dart';
import '../_retry_options_utils.dart';
import '../conversation_scenarios.dart';
import '../eval_config.dart';
import '../eval_metrics.dart';
import '../evaluator.dart';
import 'llm_backed_user_simulator_prompts.dart';
import 'per_turn_user_simulator_quality_v1.dart';
import 'user_simulator.dart';
import 'user_simulator_personas.dart';

const String _authorUser = 'user';
const String _stopSignal = '</finished>';
const Map<String, Object?> _defaultThinkingConfig = <String, Object?>{
  'include_thoughts': true,
  'thinking_budget': 10240,
};

/// Configuration for an LLM-backed user simulator.
class LlmBackedUserSimulatorConfig extends BaseUserSimulatorConfig {
  /// Creates configuration for an LLM-backed user simulator.
  LlmBackedUserSimulatorConfig({
    this.type = 'llm_backed',
    this.model = 'gemini-2.5-flash',
    GenerateContentConfig? modelConfiguration,
    this.maxAllowedInvocations = 20,
    this.customInstructions,
    this.includeFunctionCalls = false,
    super.values,
  }) : modelConfiguration =
           modelConfiguration ??
           GenerateContentConfig(
             thinkingConfig: <String, Object?>{
               'include_thoughts': true,
               'thinking_budget': 10240,
             },
           ) {
    if (customInstructions != null &&
        !isValidUserSimulatorTemplate(
          customInstructions!,
          requiredParams: <String>[
            'stop_signal',
            'conversation_plan',
            'conversation_history',
          ],
        )) {
      throw ArgumentError(
        'customInstructions must include placeholders: '
        '{{ stop_signal }}, {{ conversation_plan }}, '
        '{{ conversation_history }}',
      );
    }
  }

  /// Discriminator identifying this simulator config type.
  final String type;

  /// Model id used to generate simulated user turns.
  final String model;

  /// Generation configuration used for simulator requests.
  final GenerateContentConfig modelConfiguration;

  /// Maximum number of simulator invocations before stopping.
  final int maxAllowedInvocations;

  /// Optional custom instruction template for turn generation.
  final String? customInstructions;

  /// Whether tool calls and responses are included in conversation history.
  final bool includeFunctionCalls;

  /// Builds a simulator config from [config].
  factory LlmBackedUserSimulatorConfig.fromBase(
    BaseUserSimulatorConfig config,
  ) {
    if (config is LlmBackedUserSimulatorConfig) {
      return config;
    }

    final Map<String, Object?> raw = config.toJson();
    final Object? rawModelConfig =
        raw['modelConfiguration'] ?? raw['model_configuration'];
    GenerateContentConfig? parsedModelConfig;
    if (rawModelConfig is GenerateContentConfig) {
      parsedModelConfig = rawModelConfig;
    } else if (rawModelConfig is Map) {
      final Map<String, Object?> configMap = rawModelConfig.map(
        (Object? k, Object? v) => MapEntry('$k', v),
      );
      parsedModelConfig = GenerateContentConfig(
        temperature: (configMap['temperature'] as num?)?.toDouble(),
        topP: ((configMap['topP'] ?? configMap['top_p']) as num?)?.toDouble(),
        topK: ((configMap['topK'] ?? configMap['top_k']) as num?)?.toInt(),
        maxOutputTokens:
            ((configMap['maxOutputTokens'] ?? configMap['max_output_tokens'])
                    as num?)
                ?.toInt(),
        systemInstruction:
            (configMap['systemInstruction'] ??
                    configMap['system_instruction'])
                as String?,
        thinkingConfig:
            (configMap['thinkingConfig'] ?? configMap['thinking_config'])
                is Map
            ? ((configMap['thinkingConfig'] ?? configMap['thinking_config'])
                      as Map)
                  .map((Object? k, Object? v) => MapEntry('$k', v))
            : null,
      );
    }
    return LlmBackedUserSimulatorConfig(
      type: (raw['type'] as String?) ?? 'llm_backed',
      model:
          (raw['model'] as String?) ??
          (raw['model_name'] as String?) ??
          'gemini-2.5-flash',
      modelConfiguration: parsedModelConfig,
      maxAllowedInvocations: _asInt(
        raw['maxAllowedInvocations'] ?? raw['max_allowed_invocations'],
        fallback: 20,
      ),
      customInstructions:
          (raw['customInstructions'] ?? raw['custom_instructions']) as String?,
      includeFunctionCalls:
          ((raw['includeFunctionCalls'] ?? raw['include_function_calls'])
              as bool?) ??
          false,
      values: raw,
    );
  }

  @override
  Map<String, Object?> toJson() {
    final Map<String, Object?> result = <String, Object?>{
      ...values,
      'type': type,
      'model': model,
      'max_allowed_invocations': maxAllowedInvocations,
      'include_function_calls': includeFunctionCalls,
    };
    if (customInstructions != null) {
      result['custom_instructions'] = customInstructions;
    }
    result['model_configuration'] = _generateContentConfigToJson(
      modelConfiguration,
    );
    return result;
  }

  static Map<String, Object?> _generateContentConfigToJson(
    GenerateContentConfig config,
  ) {
    return <String, Object?>{
      if (config.temperature != null) 'temperature': config.temperature,
      if (config.topP != null) 'top_p': config.topP,
      if (config.topK != null) 'top_k': config.topK,
      if (config.maxOutputTokens != null)
        'max_output_tokens': config.maxOutputTokens,
      if (config.systemInstruction != null)
        'system_instruction': config.systemInstruction,
      if (config.thinkingConfig != null)
        'thinking_config': config.thinkingConfig,
      if (config.speechConfig != null) 'speech_config': config.speechConfig,
    };
  }
}

/// User simulator implementation driven by an LLM.
class LlmBackedUserSimulator
    extends UserSimulator<LlmBackedUserSimulatorConfig> {
  /// Creates an LLM-backed simulator for [conversationScenario].
  LlmBackedUserSimulator({
    required super.config,
    required ConversationScenario conversationScenario,
    BaseLlm Function(String model)? llmFactory,
  }) : _conversationScenario = conversationScenario,
       _userPersona = conversationScenario.userPersona,
       _llmFactory = llmFactory ?? _defaultLlmFactory,
       _invocationCount = 0,
       super(configDecoder: LlmBackedUserSimulatorConfig.fromBase) {
    _llm = _llmFactory(config.model);
  }

  final ConversationScenario _conversationScenario;
  final UserPersona? _userPersona;
  final BaseLlm Function(String model) _llmFactory;
  late final BaseLlm _llm;
  int _invocationCount;

  /// Converts conversation [events] to plain transcript text.
  String summarizeConversation(List<Event> events) {
    final List<String> rewrittenDialogue = <String>[];
    for (final Event event in events) {
      if (event.content == null || event.content!.parts.isEmpty) {
        continue;
      }
      final String author = event.author;
      for (final Part part in event.content!.parts) {
        if ((part.text ?? '').isEmpty || part.thought) {
          continue;
        }
        rewrittenDialogue.add('$author: ${part.text!}');
      }
    }
    return rewrittenDialogue.join('\n\n');
  }

  /// Produces the next simulator message from [rewrittenDialogue].
  Future<String> getLlmResponse(String rewrittenDialogue) async {
    final ({String response, String? errorReason}) result =
        await _getLlmResponseWithReason(rewrittenDialogue);
    return result.response;
  }

  Future<({String response, String? errorReason})> _getLlmResponseWithReason(
    String rewrittenDialogue,
  ) async {
    if (_invocationCount == 0) {
      return (
        response: _conversationScenario.startingPrompt,
        errorReason: null,
      );
    }

    final String prompt = getLlmBackedUserSimulatorPrompt(
      conversationPlan: _conversationScenario.conversationPlan,
      conversationHistory: rewrittenDialogue,
      stopSignal: _stopSignal,
      customInstructions: config.customInstructions,
      userPersona: _userPersona,
    );

    final LlmRequest llmRequest = LlmRequest(
      model: config.model,
      config: withGemini4ThinkingLevel(
        config.modelConfiguration.copyWith(),
        model: config.model,
        defaultThinkingConfig: _defaultThinkingConfig,
        thinkingLevel: 'MEDIUM',
      ),
      contents: <Content>[
        Content(role: _authorUser, parts: <Part>[Part.text(prompt)]),
      ],
    );
    addDefaultRetryOptionsIfNotPresent(llmRequest);

    final StringBuffer response = StringBuffer();
    String? errorReason;
    bool hasThoughtTokens = false;
    await for (final LlmResponse llmResponse in _llm.generateContent(
      llmRequest,
      stream: true,
    )) {
      final String? errorCode = llmResponse.errorCode;
      if (errorCode != null && errorCode.isNotEmpty) {
        errorReason = 'safety filters or other error (code=$errorCode)';
        response.clear();
        break;
      }

      final Content? generated = llmResponse.content;
      if (generated == null || generated.parts.isEmpty) {
        continue;
      }
      for (final Part part in generated.parts) {
        if (part.thought) {
          hasThoughtTokens = true;
          continue;
        }
        final String? text = part.text;
        if (text == null || text.isEmpty) {
          continue;
        }
        response.write(text);
      }
    }

    final String text = response.toString();
    if (text.isEmpty && errorReason == null && _llm is Gemini) {
      await for (final LlmResponse fallbackResponse in _llm.generateContent(
        llmRequest,
        stream: false,
      )) {
        final String? fallbackError = fallbackResponse.errorCode;
        if (fallbackError != null && fallbackError.isNotEmpty) {
          errorReason = 'safety filters or other error (code=$fallbackError)';
          response.clear();
          break;
        }
        final Content? generated = fallbackResponse.content;
        if (generated == null || generated.parts.isEmpty) {
          continue;
        }
        for (final Part part in generated.parts) {
          if (part.thought) {
            hasThoughtTokens = true;
            continue;
          }
          final String? partText = part.text;
          if (partText != null && partText.isNotEmpty) {
            response.write(partText);
          }
        }
      }
    }

    final String finalText = response.toString();
    if (finalText.isEmpty && errorReason == null) {
      errorReason = hasThoughtTokens
          ? 'LLM returned only thinking tokens'
          : 'LLM returned empty response';
    }
    return (response: finalText, errorReason: errorReason);
  }

  @override
  Future<NextUserMessage> getNextUserMessage(List<Event> events) async {
    final int invocationLimit = config.maxAllowedInvocations;
    if (invocationLimit >= 0 && _invocationCount >= invocationLimit) {
      return NextUserMessage(status: Status.turnLimitReached);
    }

    final String rewrittenDialogue = summarizeConversation(events);
    final ({String response, String? errorReason}) llmResult =
        await _getLlmResponseWithReason(rewrittenDialogue);
    final String response = llmResult.response;
    _invocationCount += 1;

    if (response.isNotEmpty &&
        response.toLowerCase().contains(_stopSignal.toLowerCase())) {
      return NextUserMessage(status: Status.stopSignalDetected);
    }

    if (response.trim().isNotEmpty) {
      return NextUserMessage(
        status: Status.success,
        userMessage: Content(
          role: _authorUser,
          parts: <Part>[Part.text(response)],
        ),
      );
    }

    if (config.values['return_status_on_empty'] == true) {
      return NextUserMessage(
        status: Status.noMessageGenerated,
        errorMessage: llmResult.errorReason,
      );
    }

    throw StateError(
      'Failed to generate a user message: ${llmResult.errorReason}',
    );
  }

  @override
  Evaluator? getSimulationEvaluator() {
    return PerTurnUserSimulatorQualityV1(
      EvalMetricSpec(
        metricName: 'per_turn_user_simulator_quality_v1',
        criterion: LlmBackedUserSimulatorCriterion(
          threshold: 0.5,
          stopSignal: _stopSignal,
        ),
      ),
    );
  }

  static BaseLlm _defaultLlmFactory(String model) {
    try {
      return LLMRegistry.newLlm(model);
    } on StateError {
      return Gemini(model: model);
    }
  }
}

int _asInt(Object? value, {required int fallback}) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? fallback;
  }
  return fallback;
}
