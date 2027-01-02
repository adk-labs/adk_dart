/// Registry for resolving model IDs to concrete adapter implementations.
library;

import '../integrations/openai/openai.dart';
import 'anthropic_llm.dart';
import 'apigee_llm.dart';
import 'base_llm.dart';
import 'gemma_llm.dart';
import 'google_llm.dart';
import 'lite_llm.dart';

/// Factory function that creates an LLM adapter for a model string.
typedef LlmFactory = BaseLlm Function(String model);

class _RegistryEntry {
  _RegistryEntry({
    required this.pattern,
    required this.factory,
    this.className,
  });

  final RegExp pattern;
  final LlmFactory factory;
  final String? className;
}

/// Registry that maps model patterns to concrete LLM adapters.
class LLMRegistry {
  LLMRegistry._();

  static final List<_RegistryEntry> _entries = <_RegistryEntry>[];
  static bool _defaultsRegistered = false;
  static final RegExp _geminiResourceNamePattern = RegExp(r'^models/([^/:]+)$');
  static const Set<String> _nonGeminiBuiltinClassNames = <String>{
    'GemmaLlm',
    'Gemma3Ollama',
    'ApigeeLlm',
    'AnthropicLlm',
    'Claude',
    'OpenAILlm',
    'LiteLlm',
  };

  /// Registers a model [factory] for [supportedModels] regex patterns.
  static void register({
    required List<RegExp> supportedModels,
    required LlmFactory factory,
    String? className,
    bool replaceExisting = true,
  }) {
    for (final RegExp pattern in supportedModels) {
      final _RegistryEntry entry = _RegistryEntry(
        pattern: pattern,
        factory: factory,
        className: className,
      );
      final int existingIndex = _entries.indexWhere(
        (_RegistryEntry existing) => existing.pattern.pattern == pattern.pattern,
      );
      if (existingIndex >= 0) {
        if (replaceExisting) {
          _entries[existingIndex] = entry;
        }
      } else {
        _entries.add(entry);
      }
    }
  }

  static (String?, String) _parseModel(String model) {
    final int colonIndex = model.indexOf(':');
    if (colonIndex >= 0) {
      return (model.substring(0, colonIndex), model.substring(colonIndex + 1));
    }
    return (null, model);
  }

  static bool _matchPrefix(String prefix, String className) {
    final String prefixLower = prefix.toLowerCase();
    String normClassName = className.toLowerCase();
    if (normClassName.endsWith('llm')) {
      normClassName = normClassName.substring(0, normClassName.length - 3);
    }
    return prefixLower == normClassName || prefixLower == className.toLowerCase();
  }

  static bool _isGeminiResourceFallbackEligible(
    _RegistryEntry candidate,
    String innerModel,
  ) {
    final String? className = candidate.className;
    if (className == 'Gemini') {
      return true;
    }
    if (className != null && _nonGeminiBuiltinClassNames.contains(className)) {
      return false;
    }
    try {
      final BaseLlm probe = candidate.factory(innerModel);
      // The Gemma 3 workaround requires a bare gemma- name at call time.
      return probe is Gemini && probe is! GemmaLlm;
    } catch (_) {
      return false;
    }
  }

  static _RegistryEntry? _resolveEntry(
    String model, {
    bool allowGeminiResourceFallback = true,
  }) {
    ensureDefaultModelsRegistered();
    final (String? prefix, _) = _parseModel(model);
    if (prefix != null) {
      for (final _RegistryEntry entry in _entries) {
        final String? name = entry.className;
        if (name != null && _matchPrefix(prefix, name)) {
          return entry;
        }
      }
    }
    for (final _RegistryEntry entry in _entries) {
      if (entry.pattern.hasMatch(model) &&
          entry.pattern.stringMatch(model) == model) {
        return entry;
      }
    }
    // A Gemini API resource name is a fallback. An explicit registration
    // for the entire name must win, and newLlm keeps the original spelling.
    if (allowGeminiResourceFallback) {
      final RegExpMatch? resourceMatch = _geminiResourceNamePattern.firstMatch(
        model,
      );
      if (resourceMatch != null) {
        final String innerModel = resourceMatch.group(1)!;
        final _RegistryEntry? candidate = _resolveEntry(
          innerModel,
          allowGeminiResourceFallback: false,
        );
        if (candidate != null &&
            _isGeminiResourceFallbackEligible(candidate, innerModel)) {
          return candidate;
        }
      }
    }
    return null;
  }

  /// Creates a new adapter instance for [model].
  static BaseLlm newLlm(String model) {
    final (String? prefix, String actualModel) = _parseModel(model);
    final _RegistryEntry? entry = _resolveEntry(model);
    if (entry == null) {
      throw StateError('Model $model not found. Register it in LLMRegistry.');
    }
    if (prefix != null &&
        entry.className != null &&
        _matchPrefix(prefix, entry.className!)) {
      return entry.factory(actualModel);
    }
    return entry.factory(model);
  }

  /// Resolves the factory responsible for [model].
  ///
  /// Throws a [StateError] when no registered pattern matches [model].
  static LlmFactory resolve(String model) {
    final _RegistryEntry? entry = _resolveEntry(model);
    if (entry != null) {
      return entry.factory;
    }
    throw StateError('Model $model not found. Register it in LLMRegistry.');
  }

  /// Clears all registry entries, including built-in defaults.
  static void clear() {
    _entries.clear();
    _defaultsRegistered = false;
  }

  /// Registers built-in model families once.
  static void ensureDefaultModelsRegistered() {
    if (_defaultsRegistered) {
      return;
    }
    _defaultsRegistered = true;

    register(
      supportedModels: Gemini.supportedModels(),
      factory: (String model) => Gemini(model: model),
      className: 'Gemini',
      replaceExisting: false,
    );
    register(
      supportedModels: GemmaLlm.supportedModels(),
      factory: (String model) => GemmaLlm(model: model),
      className: 'GemmaLlm',
      replaceExisting: false,
    );
    register(
      supportedModels: Gemma3Ollama.supportedModels(),
      factory: (String model) => Gemma3Ollama(model: model),
      className: 'Gemma3Ollama',
      replaceExisting: false,
    );
    register(
      supportedModels: ApigeeLlm.supportedModels(),
      factory: (String model) => ApigeeLlm(model: model),
      className: 'ApigeeLlm',
      replaceExisting: false,
    );
    register(
      supportedModels: Claude.supportedModels(),
      factory: (String model) => Claude(model: model),
      className: 'Claude',
      replaceExisting: false,
    );
    register(
      supportedModels: <RegExp>[RegExp(r'gpt-.*'), RegExp(r'o\d+-.*')],
      factory: (String model) => OpenAILlm(model: model),
      className: 'OpenAILlm',
      replaceExisting: false,
    );
    register(
      supportedModels: LiteLlm.supportedModels(),
      factory: (String model) => LiteLlm(model: model),
      className: 'LiteLlm',
      replaceExisting: false,
    );
  }
}
