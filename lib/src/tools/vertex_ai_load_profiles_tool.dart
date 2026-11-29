/// Tool that loads structured profiles from Vertex AI Memory Bank.
library;

import '../features/_feature_registry.dart';
import '../memory/vertex_ai_memory_bank_service.dart';
import '../models/llm_request.dart';
import '_function_tool_declarations.dart';
import 'base_tool.dart';
import 'tool_context.dart';

/// A tool that loads a user's structured profiles from Vertex Memory Bank.
class VertexAiLoadProfilesTool extends BaseTool {
  /// Initializes the [VertexAiLoadProfilesTool].
  VertexAiLoadProfilesTool({
    required VertexAiMemoryBankService memoryService,
    super.name = 'load_profiles',
    super.description = 'Loads structured user profiles for the current user.',
  }) : _memoryService = memoryService;

  final VertexAiMemoryBankService _memoryService;

  /// Loads structured user profiles for the current session scope.
  Future<Map<String, Object?>> loadProfiles(ToolContext toolContext) async {
    final List<VertexAiMemoryProfile> profiles = await _memoryService
        .retrieveProfiles(
          appName: toolContext.session.appName,
          userId: toolContext.userId,
        );
    return <String, Object?>{
      'profiles': <Map<String, Object?>>[
        for (final VertexAiMemoryProfile profile in profiles)
          if (profile.profile != null && profile.profile!.isNotEmpty)
            Map<String, Object?>.from(profile.profile!),
      ],
    };
  }

  @override
  FunctionDeclaration? getDeclaration() {
    if (isFeatureEnabled(FeatureName.jsonSchemaForFuncDecl)) {
      return buildFunctionDeclarationWithJsonSchema(
        name: name,
        description: description,
        parametersJsonSchema: const <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{},
        },
      );
    }
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: const <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
    );
  }

  @override
  Future<Map<String, Object?>> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) {
    return loadProfiles(toolContext);
  }
}
