/// Provider that selects user simulator implementations.
library;

import '../conversation_scenarios.dart';
import '../eval_case.dart';
import '../eval_config.dart';
import 'llm_audio_user_simulator.dart';
import 'llm_backed_user_simulator.dart';
import 'static_user_simulator.dart';
import 'user_simulator.dart';

/// Factory signature for building a [UserSimulator] from config and scenario.
typedef UserSimulatorFactory =
    UserSimulator Function(
      BaseUserSimulatorConfig config,
      ConversationScenario scenario,
    );

/// Selects the appropriate simulator implementation for an eval case.
class UserSimulatorProvider {
  /// Creates a simulator provider with optional shared config.
  UserSimulatorProvider({BaseUserSimulatorConfig? userSimulatorConfig})
    : _userSimulatorConfig = userSimulatorConfig ?? BaseUserSimulatorConfig() {
    registerUserSimulator(
      'llm_backed',
      (BaseUserSimulatorConfig config, ConversationScenario scenario) =>
          LlmBackedUserSimulator(config: config, conversationScenario: scenario),
    );
    registerUserSimulator(
      'llm_audio',
      (BaseUserSimulatorConfig config, ConversationScenario scenario) =>
          LlmAudioUserSimulator(config: config, conversationScenario: scenario),
    );
  }

  final BaseUserSimulatorConfig _userSimulatorConfig;
  final Map<String, UserSimulatorFactory> _registry =
      <String, UserSimulatorFactory>{};

  /// Registers a [UserSimulatorFactory] for discriminator [type].
  void registerUserSimulator(String type, UserSimulatorFactory factory) {
    _registry[type] = factory;
  }

  String _resolveSimulatorType(BaseUserSimulatorConfig config) {
    if (config is LlmAudioUserSimulatorConfig) {
      return config.type;
    }
    if (config is LlmBackedUserSimulatorConfig) {
      return config.type;
    }
    final Object? rawType = config.values['type'];
    if (rawType is String && rawType.isNotEmpty) {
      return rawType;
    }
    return 'llm_backed';
  }

  /// Builds a simulator for [evalCase].
  ///
  /// Static conversations use [StaticUserSimulator]. Scenario-based
  /// simulations dispatch via the `type` discriminator on
  /// [_userSimulatorConfig] (defaulting to `'llm_backed'`).
  UserSimulator provide(EvalCase evalCase) {
    if (evalCase.conversation == null) {
      if (evalCase.conversationScenario == null) {
        throw ArgumentError(
          'Neither static invocations nor conversation scenario provided in '
          'EvalCase. Provide exactly one.',
        );
      }
      final String simulatorType = _resolveSimulatorType(_userSimulatorConfig);
      final UserSimulatorFactory? factory = _registry[simulatorType];
      if (factory == null) {
        throw ArgumentError(
          'No user simulator registered for type `$simulatorType`.',
        );
      }
      return factory(_userSimulatorConfig, evalCase.conversationScenario!);
    }

    if (evalCase.conversationScenario != null) {
      throw ArgumentError(
        'Both static invocations and conversation scenario provided in '
        'EvalCase. Provide exactly one.',
      );
    }

    final StaticUserSimulator staticSimulator = StaticUserSimulator(
      staticConversation: evalCase.conversation!,
    );
    if (_resolveSimulatorType(_userSimulatorConfig) == 'llm_audio') {
      return LlmAudioUserSimulator(
        config: _userSimulatorConfig,
        textSimulator: staticSimulator,
      );
    }
    return staticSimulator;
  }
}
