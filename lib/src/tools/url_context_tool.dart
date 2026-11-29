/// Built-in URL context retrieval tool wiring.
library;

import '../models/llm_request.dart';
import '../utils/model_name_utils.dart';
import 'base_tool.dart';
import 'tool_context.dart';

/// Built-in URL context retrieval tool for supported Gemini models.
class UrlContextTool extends BaseTool {
  /// Creates a URL context tool.
  UrlContextTool({bool Function()? modelIdCheckDisabledResolver})
    : _modelIdCheckDisabledResolver =
          modelIdCheckDisabledResolver ?? isGeminiModelIdCheckDisabled,
      super(name: 'url_context', description: 'url_context');

  final bool Function() _modelIdCheckDisabledResolver;

  /// Returns `null` because execution is handled as a built-in retrieval tool.
  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    return null;
  }

  /// Adds URL context built-in tool declaration to [llmRequest].
  @override
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    final bool modelCheckDisabled = _modelIdCheckDisabledResolver();
    final String model = (llmRequest.model ?? '').trim();

    if (!modelCheckDisabled && isGemini1Model(model)) {
      throw ArgumentError('Url context tool cannot be used in Gemini 1.x.');
    }
    if (!modelCheckDisabled &&
        !isGeminiEapOr2OrAbove(model) &&
        !llmRequest.isManagedAgent) {
      throw ArgumentError('Url context tool is not supported for model $model');
    }

    llmRequest.config.tools ??= <ToolDeclaration>[];
    llmRequest.config.tools!.add(
      ToolDeclaration(urlContext: const <String, Object?>{}),
    );
  }
}

/// Shared URL context tool instance.
final UrlContextTool urlContext = UrlContextTool();
