/// Built-in model code executor implementation.
library;

import '../agents/invocation_context.dart';
import '../models/llm_request.dart';
import '../utils/model_name_utils.dart';
import 'base_code_executor.dart';
import 'code_execution_utils.dart';

/// A code executor that uses the model's built-in code execution capability.
///
/// Currently only supports Gemini models.
class BuiltInCodeExecutor extends BaseCodeExecutor {
  /// Creates a built-in code executor.
  BuiltInCodeExecutor({
    super.optimizeDataFile = false,
    super.stateful = false,
    super.errorRetryAttempts = 2,
    super.codeBlockDelimiters,
    super.executionResultDelimiters,
    super.timeoutSeconds,
  });

  /// No-op direct command execution; execution is delegated to the model.
  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    return CodeExecutionResult();
  }

  /// No-op code execution; execution is delegated to the model.
  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) async {
    return CodeExecutionResult();
  }

  /// Pre-processes [llmRequest] for Gemini models to enable built-in code execution.
  void processLlmRequest(LlmRequest llmRequest) {
    final bool modelCheckDisabled = isGeminiModelIdCheckDisabled();
    if (isGeminiModel(llmRequest.model) || modelCheckDisabled) {
      llmRequest.config.tools ??= <ToolDeclaration>[];
      llmRequest.config.tools!.add(
        ToolDeclaration(codeExecution: const <String, Object?>{}),
      );
      return;
    }
    throw ArgumentError(
      'Gemini code execution tool is not supported for model '
      '${llmRequest.model}',
    );
  }
}
