import '../agents/llm_agent.dart';
import '../flows/llm_flows/agent_transfer.dart';
import '../models/base_llm.dart';
import '../models/lite_llm.dart';
import 'model_name_utils.dart';
import 'variant_utils.dart';

/// Whether [agent] has function tools, including transfer tools injected by
/// `AgentTransferLlmRequestProcessor`.
bool hasFunctionTools(LlmAgent agent) {
  return agent.tools.isNotEmpty || getTransferTargets(agent).isNotEmpty;
}

/// Single source of truth for whether output schema can be set natively on LlmRequest.
bool canSetNativeOutputSchema(LlmAgent agent, {BaseLlm? model}) {
  if (agent.outputSchema == null) {
    return false;
  }
  if (!hasFunctionTools(agent)) {
    return true;
  }
  return canUseOutputSchemaWithTools(model ?? agent.canonicalModel);
}

/// Whether [model] can use output schema together with tool calling.
///
/// This requires Vertex AI variant and Gemini 2+ models.
bool canUseOutputSchemaWithTools(
  Object model, {
  Map<String, String>? environment,
}) {
  final String modelString = switch (model) {
    String value => value,
    BaseLlm llm => llm.model,
    _ => '',
  };
  if (modelString.trim().toLowerCase().startsWith('gemini-1.')) {
    return false;
  }
  if (model is BaseLlm) {
    if (model.capabilities.outputSchemaAndTools) {
      return true;
    }
  }
  if (model is LiteLlm) {
    return true;
  }
  return getGoogleLlmVariant(environment: environment) ==
          GoogleLLMVariant.vertexAi &&
      isGeminiEapOr2OrAbove(modelString);
}
