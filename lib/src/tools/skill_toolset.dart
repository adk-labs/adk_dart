/// Toolset that exposes local skill loading and execution tools.
library;

import 'dart:convert';
import 'dart:developer' as developer;
import '../utils/platform_io/file_io.dart';
import 'dart:math' show Random;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../agents/readonly_context.dart';
import '../code_executors/base_code_executor.dart';
import '../code_executors/code_execution_utils.dart';
import '../models/llm_request.dart';
import '../skills/skill_runtime.dart';
import '../telemetry/tracing.dart';
import '../types/content.dart';
import '../utils/instructions_utils.dart';
import 'base_tool.dart';
import 'base_toolset.dart';
import 'environment/base_environment.dart';
import 'environment/environment_toolset.dart'
    show closeIfInitialized, ensureInitialized, workingDirPathOrNone;
import 'tool_context.dart';

const int _defaultScriptTimeout = 300;
const int _maxSkillPayloadBytes = 16 * 1024 * 1024;
const String _legacyBinaryFileDetectedMsg =
    'Binary file detected. The runtime will attach it to the next model request.';
const String _skillHashMarkerFile = '.adk_skill_hash';

const String _binaryFileDetectedMsg =
    'Binary file detected. The content has been injected into the conversation history for you to analyze.';

/// Default system instruction injected when skill tools are enabled.
const String defaultSkillSystemInstruction =
    """You can use specialized 'skills' to help you with complex tasks. You MUST use the skill tools to interact with these skills.

Skills are folders of instructions and resources that extend your capabilities for specialized tasks. Each skill folder contains:
- **SKILL.md** (required): The main instruction file with skill metadata and detailed markdown instructions.
- **references/** (Optional): Additional documentation or examples for skill usage.
- **assets/** (Optional): Templates, scripts or other resources used by the skill.
- **scripts/** (Optional): Executable scripts that can be run via bash.

This is very important:

1. If a skill seems relevant to the current user query, you MUST use the `load_skill` tool with `skill_name="<SKILL_NAME>"` to read its full instructions before proceeding.
2. Once you have read the instructions, follow them exactly as documented before replying to the user. For example, If the instruction lists multiple steps, please make sure you complete all of them in order.
3. The `load_skill_resource` tool is for viewing files within a skill's directory (e.g., `references/*`, `assets/*`, `scripts/*`). It is ONLY for skill-bundled files — do NOT use it to access documents or files provided by the user at runtime. Do NOT use other tools to access skill files.
4. Use `run_skill_script` to run scripts from a skill's `scripts/` directory. Use `load_skill_resource` to view script content first if needed.
5. If `load_skill_resource` returns any error, do not retry any path. Report the error to the user and stop.
6. If `run_skill_script` returns an error (for example `SCRIPT_NOT_FOUND`), do not retry the same script or guess a different script path. Report the error to the user and stop.
7. Loading a skill only retrieves its instructions; it does NOT complete your turn. After a `load_skill` call returns, continue in the SAME turn: call whatever tools the skill's steps require (search, data retrieval, render), then write your reply. Never end your turn with an empty response right after loading a skill.
""";

/// Tool name constant for [ListSkillsTool].
const String listSkillsToolName = 'list_skills';

/// Tool name constant for [SearchSkillsTool].
const String searchSkillsToolName = 'search_skills';

/// Tool name constant for [LoadSkillTool].
const String loadSkillToolName = 'load_skill';

/// Tool name constant for [LoadSkillResourceTool].
const String loadSkillResourceToolName = 'load_skill_resource';

/// Tool name constant for [RunSkillScriptTool].
const String runSkillScriptToolName = 'run_skill_script';

/// Tool name constant for [UnloadSkillTool].
const String unloadSkillToolName = 'unload_skill';

/// Modes for managing the lifecycle of an active skill.
enum SkillLifecycleMode {
  /// The skill remains active indefinitely across turns until explicitly unloaded.
  persistent,

  /// The skill remains active until evicted by [SkillLifecycleConfig.maxActiveSkills] (FIFO).
  bounded,

  /// The skill is active only for the turn (invocation) in which it was loaded.
  ephemeral,
}

/// Configuration for skill lifecycle management in [SkillToolset].
class SkillLifecycleConfig {
  /// Creates a skill lifecycle configuration.
  SkillLifecycleConfig({
    this.enabled = true,
    this.defaultMode = SkillLifecycleMode.persistent,
    this.maxActiveSkills = 5,
    this.revalidateSkills = false,
    Map<String, SkillLifecycleMode>? skillOverrides,
  }) : skillOverrides = skillOverrides == null
           ? const <String, SkillLifecycleMode>{}
           : Map<String, SkillLifecycleMode>.unmodifiable(skillOverrides) {
    if (maxActiveSkills < 1) {
      throw ArgumentError('maxActiveSkills must be at least 1.');
    }
  }

  /// Whether lifecycle management is enabled.
  final bool enabled;

  /// Default lifecycle mode applied to skills without an override.
  final SkillLifecycleMode defaultMode;

  /// Maximum number of active bounded skills allowed simultaneously.
  final int maxActiveSkills;

  /// Whether to revalidate active skills against their source definition on each request.
  final bool revalidateSkills;

  /// Per-skill lifecycle mode overrides.
  final Map<String, SkillLifecycleMode> skillOverrides;
}

/// Discovery mode for how skills are presented to the model.
enum SkillDiscoveryMode {
  /// Skills catalog is available via [ListSkillsTool] tool call.
  lazy,

  /// Skills catalog is inlined in system instructions, omitting [ListSkillsTool].
  eager,
}

/// Builds the system instruction for skill tools.
String buildSkillSystemInstruction({
  String? prefix,
  Set<String>? allowedTools,
  String? skillsFolder,
  bool scriptExecutionEnabled = true,
}) {
  final String p = prefix == null || prefix.isEmpty ? '' : '${prefix}_';
  final String? skillsFolderPosix = skillsFolder?.replaceAll(r'\', '/');

  final String scriptsDesc = scriptExecutionEnabled
      ? '- **scripts/** (Optional): Executable scripts that can be run via bash.\n\n'
      : '- **scripts/** (Optional): Scripts bundled with the skill. You cannot run them; '
            'use `$p$loadSkillResourceToolName` to read one and follow it yourself.\n\n';

  final List<String> steps = <String>[
    'If a skill seems relevant to the current user query, you MUST use '
        'the `$p$loadSkillToolName` tool with `skill_name="<SKILL_NAME>"` to read '
        'its full instructions before proceeding.',
    'Once you have read the instructions, follow them exactly as '
        'documented before replying to the user. For example, If the '
        'instruction lists multiple steps, please make sure you complete all '
        'of them in order.',
    'The `$p$loadSkillResourceToolName` tool is for viewing files within a '
        "skill's directory (e.g., `references/*`, `assets/*`, `scripts/*`). "
        'It is ONLY for skill-bundled files — do NOT use it to access '
        'documents or files provided by the user at runtime. Do NOT use '
        'other tools to access skill files.',
  ];

  if (scriptExecutionEnabled) {
    steps.add(
      'Use `$p$runSkillScriptToolName` to run scripts from a skill\'s '
      '`scripts/` directory. Use `$p$loadSkillResourceToolName` to view '
      'script content first if needed.',
    );
  }

  steps.add(
    'If `$p$loadSkillResourceToolName` returns any error, do not retry any '
    'path. Report the error to the user and stop.',
  );

  if (scriptExecutionEnabled) {
    steps.add(
      'If `$p$runSkillScriptToolName` returns an error (for example '
      '`SCRIPT_NOT_FOUND`), do not retry the same script or guess a '
      'different script path. Report the error to the user and stop.',
    );
  }

  steps.add(
    'Loading a skill only retrieves its instructions; it does NOT complete '
    'your turn. After a `$p$loadSkillToolName` call returns, continue in the '
    'SAME turn: call whatever tools the skill\'s steps require (search, data '
    'retrieval, render), then write your reply. Never end your turn with an '
    'empty response right after loading a skill.',
  );

  if (scriptExecutionEnabled && skillsFolderPosix != null) {
    steps.add(
      'NOTE ON ENVIRONMENT EXECUTION: When using '
      '`$p$runSkillScriptToolName`, all '
      'skill resources (including scripts and assets) are materialized in the '
      'execution environment under `$skillsFolderPosix/<skill_name>/` and '
      'scripts execute with that skill directory as their working directory '
      '(e.g., reference bundled assets as `assets/<asset_name>`).',
    );
  }

  final StringBuffer buffer = StringBuffer()
    ..write(
      "You can use specialized 'skills' to help you with complex tasks. "
      'You MUST use the skill tools to interact with these skills.\n\n'
      'Skills are folders of instructions and resources that extend your '
      'capabilities for specialized tasks. Each skill folder contains:\n'
      '- **SKILL.md** (required): The main instruction file with skill '
      'metadata and detailed markdown instructions.\n'
      '- **references/** (Optional): Additional documentation or examples '
      'for skill usage.\n'
      '- **assets/** (Optional): Templates, scripts or other resources '
      'used by the skill.\n',
    )
    ..write(scriptsDesc)
    ..write('This is very important:\n\n');

  for (var i = 0; i < steps.length; i++) {
    buffer.write('${i + 1}. ${steps[i]}\n');
  }

  String instruction = buffer.toString();

  if (allowedTools != null) {
    final List<String> banned = <String>[];
    for (final String toolName in <String>[
      runSkillScriptToolName,
      loadSkillResourceToolName,
      loadSkillToolName,
      listSkillsToolName,
    ]) {
      if (!allowedTools.contains(toolName)) {
        banned.add('`$p$toolName`');
      }
    }
    if (banned.isNotEmpty) {
      final String bannedCsv = banned.join(', ');
      instruction +=
          '\n\nNote: The following tools are NOT available: $bannedCsv. '
          'Do NOT call them. After loading a skill (if available), apply '
          'its instructions in context and write your final reply as '
          'normal model text. Never wrap the user-facing answer inside a '
          'tool call.\n';
    }
  }

  return instruction;
}

String? _detectSkillToolError(Object? response) {
  if (response is Map && response['error'] != null) {
    final Object? errorCode = response['error_code'];
    return errorCode is String && errorCode.isNotEmpty
        ? errorCode
        : 'TOOL_ERROR';
  }
  return null;
}

/// Tool to list all locally available skills.
class ListSkillsTool extends BaseTool {
  /// Canonical tool name.
  static const String toolName = listSkillsToolName;

  /// Creates a list-skills tool backed by [toolset].
  ListSkillsTool(SkillToolset toolset)
    : _toolset = toolset,
      super(
        name: toolName,
        description:
            'Lists all available skills with their names and descriptions.',
      );

  final SkillToolset _toolset;

  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{},
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    return formatSkillsAsXml(_toolset._listSkills());
  }
}

/// Tool to search a configured skill registry for relevant skills.
class SearchSkillsTool extends BaseTool {
  /// Canonical tool name.
  static const String toolName = searchSkillsToolName;

  /// Creates a registry-backed skill search tool.
  SearchSkillsTool(this._toolset)
    : super(
        name: toolName,
        description:
            _toolset._registry?.getSearchDescription() ??
            'Searches for relevant skills in the registry based on a semantic or keyword query.',
      ) {
    if (_toolset._registry == null) {
      throw ArgumentError('SearchSkillsTool requires a configured registry.');
    }
  }

  final SkillToolset _toolset;

  @override
  FunctionDeclaration? getDeclaration() {
    final Map<String, Object?> properties = <String, Object?>{
      'query': <String, Object?>{
        'type': 'string',
        'description': 'Semantic or keyword search query.',
      },
    };
    final Map<String, Object?>? filterSchema = _toolset._registry
        ?.getFilterSchema();
    if (filterSchema != null) {
      properties['filters'] = filterSchema;
    }
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': properties,
        'required': <String>['query'],
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? query = args['query'];
    if (query is! String || query.trim().isEmpty) {
      return <String, Object?>{
        'error': "Argument 'query' is required.",
        'error_code': 'INVALID_ARGUMENTS',
      };
    }
    final Object? rawFilters = args['filters'];
    final Map<String, Object?>? filters = rawFilters is Map
        ? rawFilters.map(
            (Object? key, Object? value) => MapEntry('$key', value),
          )
        : null;

    try {
      final List<Frontmatter> results = await _toolset._registry!.searchSkills(
        query: query.trim(),
        filters: filters,
      );
      final List<Map<String, Object?>> formatted = <Map<String, Object?>>[];
      for (final Frontmatter frontmatter in results) {
        if (_toolset._skills.containsKey(frontmatter.name)) {
          developer.log(
            "Skill naming conflict: skill '${frontmatter.name}' already exists locally. Registry skill is filtered.",
            name: 'adk_dart.skill_toolset',
          );
          continue;
        }
        formatted.add(frontmatter.toMap());
      }
      return formatted;
    } catch (error) {
      return <String, Object?>{
        'error': 'Failed to search skills from registry: $error',
        'error_code': 'REGISTRY_ERROR',
      };
    }
  }

  @override
  String? detectErrorInResponse(Object? response) {
    final String? baseError = _detectSkillToolError(response);
    if (baseError != null) {
      return baseError;
    }
    if (response is Map && response['status'] == 'error') {
      return 'SKILL_SCRIPT_EXECUTION_ERROR';
    }
    return null;
  }
}

List<String> _listSkillResources(Skill skill) {
  final Resources resources = skill.resources;
  return <String>[
    for (final String name in resources.listReferences()) 'references/$name',
    for (final String name in resources.listAssets()) 'assets/$name',
    for (final String name in resources.listScripts()) 'scripts/$name',
  ];
}

/// Tool to load a skill's main instructions.
class LoadSkillTool extends BaseTool {
  /// Canonical tool name.
  static const String toolName = loadSkillToolName;

  /// Creates a load-skill tool backed by [toolset].
  LoadSkillTool(SkillToolset toolset)
    : _toolset = toolset,
      super(
        name: toolName,
        description: 'Loads the SKILL.md instructions for a given skill.',
      );

  final SkillToolset _toolset;

  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'skill_name': <String, Object?>{
            'type': 'string',
            'description': 'The name of the skill to load.',
          },
        },
        'required': <String>['skill_name'],
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? skillName = args['skill_name'] ?? args['name'];
    if (skillName is! String || skillName.trim().isEmpty) {
      return <String, Object?>{
        'error': "Argument 'skill_name' is required.",
        'error_code': 'INVALID_ARGUMENTS',
      };
    }

    Skill? skill;
    try {
      skill = await _toolset._getOrFetchSkill(
        skillName.trim(),
        invocationId: toolContext.invocationId,
      );
    } catch (error) {
      return <String, Object?>{
        'error':
            "Failed to fetch skill '${skillName.trim()}' from registry: $error",
        'error_code': 'REGISTRY_ERROR',
      };
    }
    if (skill == null) {
      return <String, Object?>{
        'error': "Skill '${skillName.trim()}' not found.",
        'error_code': 'SKILL_NOT_FOUND',
      };
    }

    SkillTelemetry.updateCurrentSpanName(
      toolName: name,
      confirmedSkillName: skill.name,
    );

    final List<String> unloadedSkills = _toolset._recordActivation(
      toolContext.state,
      toolContext.agentName,
      skill.name,
      toolContext.invocationId,
      skill,
    );

    String instructions = skill.instructions;
    if (skill.frontmatter.metadata['adk_inject_state'] == true) {
      instructions = await injectSessionState(instructions, toolContext);
    }

    final Map<String, Object?> result = <String, Object?>{
      'skill_name': skillName.trim(),
      'instructions': instructions,
      'frontmatter': skill.frontmatter.toMap(),
    };
    final List<String> resources = _listSkillResources(skill);
    if (resources.isNotEmpty) {
      result['resources'] = resources;
    }
    if (unloadedSkills.isNotEmpty) {
      result['unloaded_skills'] = unloadedSkills;
    }
    final SkillLifecycleMode lifecycle = _toolset._lifecycleFor(skill.name);
    if (lifecycle == SkillLifecycleMode.ephemeral) {
      result['lifecycle_notice'] =
          'This skill is ephemeral and its dynamic tools will be released at the end of the current turn.';
    }

    return result;
  }

  @override
  String? detectErrorInResponse(Object? response) {
    final String? baseError = _detectSkillToolError(response);
    if (baseError != null) {
      return baseError;
    }
    if (response is Map && response['status'] == 'error') {
      return 'SKILL_SCRIPT_EXECUTION_ERROR';
    }
    return null;
  }
}

/// Tool to unload an active skill, releasing its additional tools.
class UnloadSkillTool extends BaseTool {
  /// Canonical tool name.
  static const String toolName = unloadSkillToolName;

  /// Creates an unload-skill tool backed by [toolset].
  UnloadSkillTool(SkillToolset toolset)
    : _toolset = toolset,
      super(
        name: toolName,
        description:
            'Unloads an active skill once its task is complete, releasing its dynamic tools from the context.',
      );

  final SkillToolset _toolset;

  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'skill_name': <String, Object?>{
            'type': 'string',
            'description': 'The name of the skill to unload.',
          },
        },
        'required': <String>['skill_name'],
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? skillName = args['skill_name'] ?? args['name'];
    if (skillName is! String || skillName.trim().isEmpty) {
      return <String, Object?>{
        'error': "Argument 'skill_name' is required.",
        'error_code': 'INVALID_ARGUMENTS',
      };
    }

    final String name = skillName.trim();
    if (!_toolset.unloadSkill(toolContext, name)) {
      return <String, Object?>{
        'error': "Skill '$name' is not active.",
        'error_code': 'SKILL_NOT_ACTIVE',
      };
    }

    return <String, Object?>{
      'skill_name': name,
      'unloaded': true,
      'active_skills': _toolset.listActiveSkills(toolContext),
    };
  }

  @override
  String? detectErrorInResponse(Object? response) {
    final String? baseError = _detectSkillToolError(response);
    if (baseError != null) {
      return baseError;
    }
    if (response is Map && response['status'] == 'error') {
      return 'SKILL_SCRIPT_EXECUTION_ERROR';
    }
    return null;
  }
}

/// Tool to load a resource from a skill bundle.
class LoadSkillResourceTool extends BaseTool {
  /// Canonical tool name.
  static const String toolName = loadSkillResourceToolName;

  /// Creates a load-skill-resource tool backed by [toolset].
  LoadSkillResourceTool(SkillToolset toolset)
    : _toolset = toolset,
      super(
        name: toolName,
        description:
            'Loads a resource file (from references/, assets/, or scripts/) from within a skill.',
      );

  final SkillToolset _toolset;

  @override
  FunctionDeclaration? getDeclaration() {
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'skill_name': <String, Object?>{
            'type': 'string',
            'description': 'The name of the skill.',
          },
          'file_path': <String, Object?>{
            'type': 'string',
            'description':
                "The relative path to the resource (e.g., 'references/my_doc.md', 'assets/template.txt', or 'scripts/setup.sh').",
          },
        },
        'required': <String>['skill_name', 'file_path'],
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? rawSkillName = args['skill_name'];
    final Object? rawPath = args['file_path'] ?? args['path'];

    final List<String> errors = <String>[];
    if (rawSkillName is! String || rawSkillName.trim().isEmpty) {
      errors.add("Argument 'skill_name' is required.");
    }
    if (rawPath is! String || rawPath.trim().isEmpty) {
      errors.add("Argument 'file_path' is required.");
    }
    if (errors.isNotEmpty) {
      return <String, Object?>{
        'error': errors.join('\n'),
        'error_code': 'INVALID_ARGUMENTS',
      };
    }

    final String skillName = (rawSkillName as String).trim();
    final String resourcePath = (rawPath as String).trim();
    Skill? skill;
    try {
      skill = await _toolset._getOrFetchSkill(
        skillName,
        invocationId: toolContext.invocationId,
      );
    } catch (error) {
      return <String, Object?>{
        'error': "Failed to fetch skill '$skillName' from registry: $error",
        'error_code': 'REGISTRY_ERROR',
      };
    }
    if (skill == null) {
      return <String, Object?>{
        'error': "Skill '$skillName' not found.",
        'error_code': 'SKILL_NOT_FOUND',
      };
    }

    SkillTelemetry.updateCurrentSpanName(
      toolName: name,
      confirmedSkillName: skill.name,
    );

    Object? content;
    if (resourcePath.startsWith('references/')) {
      final String referenceName = resourcePath.substring('references/'.length);
      content = skill.resources.getReferenceData(referenceName);
    } else if (resourcePath.startsWith('assets/')) {
      final String assetName = resourcePath.substring('assets/'.length);
      content = skill.resources.getAssetData(assetName);
    } else if (resourcePath.startsWith('scripts/')) {
      final String scriptName = resourcePath.substring('scripts/'.length);
      final Script? script = skill.resources.getScript(scriptName);
      if (script != null) {
        content = script.src;
      }
    } else {
      return <String, Object?>{
        'error':
            "Path must start with 'references/', 'assets/', or 'scripts/'.",
        'error_code': 'INVALID_RESOURCE_PATH',
      };
    }

    if (content == null) {
      final String counterKey =
          'temp:_adk_skill_resource_not_found_count_${toolContext.invocationId}';
      final Object? rawCount = toolContext.state[counterKey];
      final int failCount = rawCount is num ? rawCount.toInt() + 1 : 1;
      toolContext.state[counterKey] = failCount;
      if (failCount > 1) {
        return <String, Object?>{
          'error':
              "Resource '$resourcePath' not found in skill '$skillName'. This is resource lookup failure #$failCount this invocation. Do not retry any path — report the error to the user and stop.",
          'error_code': 'RESOURCE_NOT_FOUND_FATAL',
        };
      }
      return <String, Object?>{
        'error': "Resource '$resourcePath' not found in skill '$skillName'.",
        'error_code': 'RESOURCE_NOT_FOUND',
      };
    }

    SkillTelemetry.updateCurrentSpanName(
      toolName: name,
      confirmedSkillName: skill.name,
      confirmedResourceOrScriptPath: resourcePath,
    );

    if (content is List<int>) {
      return <String, Object?>{
        'skill_name': skillName,
        'file_path': resourcePath,
        'status': _binaryFileDetectedMsg,
      };
    }

    return <String, Object?>{
      'skill_name': skillName,
      'file_path': resourcePath,
      'content': content,
    };
  }

  @override
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    await super.processLlmRequest(
      toolContext: toolContext,
      llmRequest: llmRequest,
    );

    if (llmRequest.contents.isEmpty) {
      return;
    }

    for (final Part part in llmRequest.contents.last.parts) {
      final FunctionResponse? functionResponse = part.functionResponse;
      if (functionResponse == null || functionResponse.name != name) {
        continue;
      }
      final Map<String, dynamic> response = functionResponse.response;
      final Object? status = response['status'];
      if (status != _binaryFileDetectedMsg &&
          status != _legacyBinaryFileDetectedMsg) {
        continue;
      }

      final String? skillName = response['skill_name'] as String?;
      final String? resourcePath =
          response['file_path'] as String? ?? response['path'] as String?;
      if (skillName == null || resourcePath == null) {
        continue;
      }

      Skill? skill;
      try {
        skill = await _toolset._getOrFetchSkill(
          skillName,
          invocationId: toolContext.invocationId,
        );
      } catch (error, stackTrace) {
        developer.log(
          "Failed to fetch skill '$skillName' from registry during LLM request processing.",
          name: 'adk_dart.skill_toolset',
          error: error,
          stackTrace: stackTrace,
        );
        continue;
      }
      if (skill == null) {
        continue;
      }

      List<int>? bytes;
      if (resourcePath.startsWith('references/')) {
        bytes = skill.resources.getReferenceBytes(
          resourcePath.substring('references/'.length),
        );
      } else if (resourcePath.startsWith('assets/')) {
        bytes = skill.resources.getAssetBytes(
          resourcePath.substring('assets/'.length),
        );
      }
      if (bytes == null) {
        continue;
      }

      llmRequest.contents.add(
        Content(
          role: 'user',
          parts: <Part>[
            Part.text("The content of binary file '$resourcePath' is:"),
            Part.fromInlineData(
              mimeType: _guessMimeType(resourcePath),
              data: bytes,
            ),
          ],
        ),
      );
    }
  }

  @override
  String? detectErrorInResponse(Object? response) {
    final String? baseError = _detectSkillToolError(response);
    if (baseError != null) {
      return baseError;
    }
    if (response is Map && response['status'] == 'error') {
      return 'SKILL_SCRIPT_EXECUTION_ERROR';
    }
    return null;
  }
}

const String _generatedFilesMarkerStartPrefix =
    '__ADK_SKILL_GENERATED_FILES_START_';
const String _generatedFilesMarkerEndPrefix =
    '__ADK_SKILL_GENERATED_FILES_END_';
const int _maxGeneratedArtifactBytes = 5 * 1024 * 1024;
const int _maxTotalGeneratedArtifactBytes = 16 * 1024 * 1024;
const int _maxGeneratedArtifactCount = 50;

String _generateNonceHex() {
  final Random rng = Random.secure();
  final StringBuffer sb = StringBuffer();
  for (int i = 0; i < 16; i += 1) {
    sb.write(rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
  }
  return sb.toString();
}

class _SkillScriptCodeExecutor {
  _SkillScriptCodeExecutor({
    required BaseCodeExecutor baseExecutor,
    required int scriptTimeout,
    this.saveOutputArtifacts = false,
  }) : _baseExecutor = baseExecutor,
       _scriptTimeout = scriptTimeout;

  final BaseCodeExecutor _baseExecutor;
  final int _scriptTimeout;
  final bool saveOutputArtifacts;

  Future<Map<String, Object?>> executeScript({
    required ToolContext toolContext,
    required Skill skill,
    required String scriptPath,
    required Object? scriptArgs,
    required Map<String, Object?> shortOptions,
    required List<Object?> positionalArgs,
  }) async {
    final String? nonce = saveOutputArtifacts ? _generateNonceHex() : null;
    final String? markerStart = nonce == null
        ? null
        : '$_generatedFilesMarkerStartPrefix${nonce}__';
    final String? markerEnd = nonce == null
        ? null
        : '$_generatedFilesMarkerEndPrefix${nonce}__';
    final String? code = _buildWrapperCode(
      skill: skill,
      scriptPath: scriptPath,
      scriptArgs: scriptArgs,
      shortOptions: shortOptions,
      positionalArgs: positionalArgs,
      markerStart: markerStart,
      markerEnd: markerEnd,
    );
    if (code == null) {
      final String extMsg = scriptPath.contains('.')
          ? "'.${scriptPath.split('.').last}'"
          : '(no extension)';
      return <String, Object?>{
        'error':
            'Unsupported script type $extMsg. Supported types: .py, .sh, .bash',
        'error_code': 'UNSUPPORTED_SCRIPT_TYPE',
      };
    }

    try {
      final CodeExecutionResult result = await _baseExecutor.executeCode(
        toolContext.invocationContext,
        CodeExecutionInput(code: code),
      );

      String stdout = result.stdout;
      String stderr = result.stderr;
      int returnCode = result.exitCode ?? (stderr.isNotEmpty ? 1 : 0);
      List<CodeExecutionFile> generatedFiles = List<CodeExecutionFile>.from(
        result.outputFiles,
      );

      if (saveOutputArtifacts &&
          markerStart != null &&
          markerEnd != null &&
          stdout.contains(markerStart)) {
        final ({String strippedStdout, List<CodeExecutionFile> extractedFiles})
        extracted = _extractGeneratedFilesFromStdout(
          stdout,
          markerStart: markerStart,
          markerEnd: markerEnd,
        );
        stdout = extracted.strippedStdout;
        generatedFiles.addAll(extracted.extractedFiles);
      }

      final String loweredPath = scriptPath.toLowerCase();
      final bool isShell =
          loweredPath.endsWith('.sh') || loweredPath.endsWith('.bash');

      if (isShell && stdout.isNotEmpty) {
        try {
          final Object? parsed = jsonDecode(stdout);
          if (parsed is Map && parsed['__shell_result__'] == true) {
            stdout = '${parsed['stdout'] ?? ''}';
            stderr = '${parsed['stderr'] ?? ''}';
            returnCode = _toInt(parsed['returncode']) ?? returnCode;
            if (returnCode != 0 && parsed['timeout'] != true) {
              final String exitCodeMessage = 'Exit code $returnCode';
              stderr = stderr.isNotEmpty
                  ? '${stderr.trimRight()}\n$exitCodeMessage'
                  : exitCodeMessage;
            }
          }
        } catch (_) {
          // Fall back to original stdout/stderr payload.
        }
      }

      List<Map<String, Object?>> savedArtifacts = const <Map<String, Object?>>[];
      final List<String> skippedArtifacts = <String>[];
      if (saveOutputArtifacts && generatedFiles.isNotEmpty) {
        savedArtifacts = await _saveGeneratedSkillArtifacts(
          toolContext: toolContext,
          skillName: skill.name,
          scriptPath: scriptPath,
          files: generatedFiles,
          skippedArtifacts: skippedArtifacts,
        );
      }

      String status = 'success';
      if (returnCode != 0) {
        status = 'error';
      } else if (stderr.isNotEmpty && stdout.isEmpty) {
        status = 'error';
      } else if (stderr.isNotEmpty) {
        status = 'warning';
      }

      return <String, Object?>{
        'skill_name': skill.name,
        'file_path': scriptPath,
        'stdout': stdout,
        'stderr': stderr,
        'status': status,
        if (savedArtifacts.isNotEmpty) 'saved_artifacts': savedArtifacts,
        if (skippedArtifacts.isNotEmpty) 'skipped_artifacts': skippedArtifacts,
      };
    } catch (error, stackTrace) {
      developer.log(
        "Error executing script '$scriptPath' from skill '${skill.name}'",
        name: 'adk_dart.skill_toolset',
        error: error,
        stackTrace: stackTrace,
      );
      String shortMessage = '$error';
      if (shortMessage.length > 200) {
        shortMessage = '${shortMessage.substring(0, 200)}...';
      }
      return <String, Object?>{
        'error':
            "Failed to execute script '$scriptPath':\n${error.runtimeType}: $shortMessage",
        'error_code': 'EXECUTION_ERROR',
      };
    }
  }

  ({String strippedStdout, List<CodeExecutionFile> extractedFiles})
  _extractGeneratedFilesFromStdout(
    String stdout, {
    required String markerStart,
    required String markerEnd,
  }) {
    final int startIdx = stdout.lastIndexOf(markerStart);
    if (startIdx < 0) {
      return (
        strippedStdout: stdout,
        extractedFiles: const <CodeExecutionFile>[],
      );
    }
    final int endIdx = stdout.indexOf(markerEnd, startIdx);
    if (endIdx < 0) {
      return (
        strippedStdout: stdout,
        extractedFiles: const <CodeExecutionFile>[],
      );
    }

    final String jsonPayload = stdout
        .substring(startIdx + markerStart.length, endIdx)
        .trim();
    String stripped =
        stdout.substring(0, startIdx) +
        stdout.substring(endIdx + markerEnd.length);
    if (stripped.endsWith('\n') && !stdout.substring(0, startIdx).endsWith('\n')) {
      stripped = stripped.substring(0, stripped.length - 1);
    }

    final List<CodeExecutionFile> files = <CodeExecutionFile>[];
    try {
      final Object? decoded = jsonDecode(jsonPayload);
      if (decoded is List) {
        for (final Object? entry in decoded) {
          if (entry is! Map) {
            continue;
          }
          final Object? name = entry['name'];
          final Object? contentB64 = entry['content_b64'] ?? entry['content'];
          if (name is! String || name.isEmpty || contentB64 is! String) {
            continue;
          }
          final Object? mimeType = entry['mime_type'] ?? entry['mimeType'];
          files.add(
            CodeExecutionFile(
              name: name,
              content: contentB64,
              mimeType: mimeType is String && mimeType.isNotEmpty
                  ? mimeType
                  : _guessMimeType(name),
            ),
          );
        }
      }
    } catch (_) {
      // Ignore malformed marker blocks.
    }
    return (strippedStdout: stripped, extractedFiles: files);
  }

  Future<List<Map<String, Object?>>> _saveGeneratedSkillArtifacts({
    required ToolContext toolContext,
    required String skillName,
    required String scriptPath,
    required List<CodeExecutionFile> files,
    List<String>? skippedArtifacts,
  }) async {
    if (toolContext.invocationContext.artifactService == null) {
      return const <Map<String, Object?>>[];
    }

    final List<Map<String, Object?>> saved = <Map<String, Object?>>[];
    int totalSavedBytes = 0;

    for (final CodeExecutionFile file in files) {
      final String rawName = file.name.trim();
      final String normalizedPosix = rawName.replaceAll(r'\', '/');
      if (rawName.isEmpty ||
          normalizedPosix.startsWith('/') ||
          normalizedPosix.startsWith('user:') ||
          rawName.startsWith('user:')) {
        if (skippedArtifacts != null && rawName.isNotEmpty) {
          skippedArtifacts.add(rawName);
        }
        continue;
      }
      final String sanitizedName = normalizedPosix
          .split('/')
          .where((String segment) => segment.isNotEmpty && segment != '.' && segment != '..')
          .join('_');
      if (sanitizedName.isEmpty || sanitizedName.startsWith('user:')) {
        if (skippedArtifacts != null && rawName.isNotEmpty) {
          skippedArtifacts.add(rawName);
        }
        continue;
      }
      if (saved.length >= _maxGeneratedArtifactCount) {
        if (skippedArtifacts != null) {
          skippedArtifacts.add(sanitizedName);
        }
        continue;
      }

      List<int> rawBytes;
      if (file.content is List<int>) {
        rawBytes = file.content as List<int>;
      } else if (file.content is String) {
        final String textOrB64 = file.content as String;
        try {
          rawBytes = base64Decode(textOrB64);
        } catch (_) {
          rawBytes = utf8.encode(textOrB64);
        }
      } else {
        continue;
      }

      if (rawBytes.length > _maxGeneratedArtifactBytes) {
        if (skippedArtifacts != null) {
          skippedArtifacts.add(sanitizedName);
        }
        continue;
      }
      if (totalSavedBytes + rawBytes.length > _maxTotalGeneratedArtifactBytes) {
        if (skippedArtifacts != null) {
          skippedArtifacts.add(sanitizedName);
        }
        continue;
      }

      final String mimeType = file.mimeType.isNotEmpty
          ? file.mimeType
          : _guessMimeType(sanitizedName);
      final Part artifactPart = Part.fromInlineData(
        mimeType: mimeType,
        data: rawBytes,
      );
      try {
        final int version = await toolContext.saveArtifact(
          sanitizedName,
          artifactPart,
          customMetadata: <String, Object?>{
            'skill_name': skillName,
            'script_path': scriptPath,
          },
        );
        totalSavedBytes += rawBytes.length;
        saved.add(<String, Object?>{
          'filename': sanitizedName,
          'version': version,
          'mime_type': mimeType,
          'size_bytes': rawBytes.length,
        });
      } catch (error, stackTrace) {
        developer.log(
          "Failed to save generated skill artifact '$sanitizedName': $error",
          name: 'adk_dart.skill_toolset',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }

    return saved;
  }

  String? _buildWrapperCode({
    required Skill skill,
    required String scriptPath,
    required Object? scriptArgs,
    required Map<String, Object?> shortOptions,
    required List<Object?> positionalArgs,
    String? markerStart,
    String? markerEnd,
  }) {
    final String normalizedFile = _validateSkillSubpath(
      scriptPath,
      subDir: 'scripts',
      stripSubDir: true,
    );
    final String normalizedScriptPath = 'scripts/$normalizedFile';

    final String extension = normalizedFile.contains('.')
        ? normalizedFile.split('.').last.toLowerCase()
        : '';
    if (extension != 'py' && extension != 'sh' && extension != 'bash') {
      return null;
    }

    final Map<String, Object> files = <String, Object>{};
    for (final String referenceName in skill.resources.listReferences()) {
      final Object? content = skill.resources.getReferenceData(referenceName);
      if (content != null) {
        files['references/$referenceName'] = content;
      }
    }
    for (final String assetName in skill.resources.listAssets()) {
      final Object? content = skill.resources.getAssetData(assetName);
      if (content != null) {
        files['assets/$assetName'] = content;
      }
    }
    for (final String scriptName in skill.resources.listScripts()) {
      final Script? script = skill.resources.getScript(scriptName);
      if (script != null) {
        files['scripts/$scriptName'] = script.src;
      }
    }

    int totalSize = 0;
    for (final Object value in files.values) {
      if (value is String) {
        totalSize += value.codeUnits.length;
      } else if (value is List<int>) {
        totalSize += value.length;
      }
    }
    if (totalSize > _maxSkillPayloadBytes) {
      developer.log(
        "Skill '${skill.name}' resources total $totalSize bytes, exceeding the recommended limit of $_maxSkillPayloadBytes bytes.",
        name: 'adk_dart.skill_toolset',
      );
    }

    final Map<String, Object?> encodedFiles = <String, Object?>{};
    files.forEach((String key, Object value) {
      if (value is List<int>) {
        encodedFiles[key] = <String, Object?>{'__b64__': base64Encode(value)};
      } else {
        encodedFiles[key] = '$value';
      }
    });
    final String filesJson = jsonEncode(encodedFiles);
    final List<String> lines = <String>[
      'import os',
      'import tempfile',
      'import sys',
      'import json as _json',
      'import base64 as _b64',
      'import subprocess',
      'import runpy',
      'from pathlib import PurePosixPath',
      'from pathlib import PureWindowsPath',
      '_files = _json.loads(${jsonEncode(filesJson)})',
      'def _materialize_and_run():',
      '  _orig_cwd = os.getcwd()',
      '  with tempfile.TemporaryDirectory() as td:',
      '    _real_base = os.path.realpath(td)',
      '    _seen_paths = set()',
      '    _initial_snapshots = {}',
      '    for rel_path, content in _files.items():',
      '      if isinstance(content, dict) and "__b64__" in content:',
      '        content = _b64.b64decode(content["__b64__"])',
      "      posix_rel = rel_path.replace('\\\\', '/')",
      "      _sub_dir, _sep, _name = posix_rel.partition('/')",
      '      if not _sep:',
      '        _name = _sub_dir',
      '      _p = PurePosixPath(_name)',
      '      _norm = _p.as_posix()',
      '      if (not _norm or _norm == "." or _p.is_absolute() or ".." in _p.parts',
      '          or PureWindowsPath(_name).is_absolute() or bool(PureWindowsPath(_name).drive)',
      '          or PureWindowsPath(_norm).is_absolute() or bool(PureWindowsPath(_norm).drive)):',
      '        raise PermissionError(f"Path traversal detected: {rel_path!r}")',
      '      _safe = os.path.realpath(os.path.join(td, posix_rel))',
      '      if _safe == _real_base or os.path.commonpath([_real_base, _safe]) != _real_base:',
      '        raise PermissionError(f"Path traversal detected: {rel_path!r}")',
      '      if _safe in _seen_paths:',
      '        raise ValueError(f"Duplicate normalized path detected: {_norm!r}")',
      '      _seen_paths.add(_safe)',
      '      full_path = _safe',
      '      os.makedirs(os.path.dirname(full_path), exist_ok=True)',
      "      mode = 'wb' if isinstance(content, bytes) else 'w'",
      "      with open(full_path, mode, encoding='utf-8' if mode == 'w' else None) as f:",
      '        f.write(content)',
      '      with open(full_path, \'rb\') as rf:',
      '        _initial_snapshots[os.path.relpath(full_path, td)] = rf.read()',
      '    os.chdir(td)',
      '    try:',
    ];

    if (extension == 'py') {
      final List<String> argv = <String>[
        normalizedScriptPath,
        ..._buildScriptCliArgs(scriptArgs, shortOptions, positionalArgs),
      ];
      lines.addAll(<String>[
        '      sys.argv = ${jsonEncode(argv)}',
        '      try:',
        "        runpy.run_path(${jsonEncode(normalizedScriptPath)}, run_name='__main__')",
        '      except SystemExit as e:',
        '        if e.code is not None and e.code != 0:',
        '          raise e',
      ]);
    } else {
      final List<String> command = <String>[
        'bash',
        normalizedScriptPath,
        ..._buildScriptCliArgs(scriptArgs, shortOptions, positionalArgs),
      ];
      lines.addAll(<String>[
        '      try:',
        '        _r = subprocess.run(',
        '          ${jsonEncode(command)},',
        '          capture_output=True, text=True,',
        '          encoding=\'utf-8\', errors=\'replace\',',
        '          timeout=$_scriptTimeout, cwd=td,',
        '        )',
        '        print(_json.dumps({',
        "            '__shell_result__': True,",
        "            'stdout': _r.stdout,",
        "            'stderr': _r.stderr,",
        "            'returncode': _r.returncode,",
        '        }))',
        '      except subprocess.TimeoutExpired as _e:',
        '        print(_json.dumps({',
        "            '__shell_result__': True,",
        "            'stdout': _e.stdout or '',",
        "            'stderr': 'Timed out after ${_scriptTimeout}s',",
        "            'returncode': -1,",
        "            'timeout': True,",
        '        }))',
      ]);
    }

    if (saveOutputArtifacts && markerStart != null && markerEnd != null) {
      lines.addAll(<String>[
        '      _generated = []',
        '      _total_bytes = 0',
        '      for _root, _dirs, _fnames in os.walk(td):',
        '        _dirs[:] = [d for d in _dirs if d != \'__pycache__\' and not d.startswith(\'.\')]',
        '        for _fn in sorted(_fnames):',
        '          if _fn.startswith(\'.\') or _fn.endswith(\'.pyc\'):',
        '            continue',
        '          _fp = os.path.join(_root, _fn)',
        '          if os.path.islink(_fp):',
        '            continue',
        '          _rel = os.path.relpath(_fp, td)',
        '          try:',
        '            with open(_fp, \'rb\') as _gf:',
        '              _data = _gf.read($_maxGeneratedArtifactBytes + 1)',
        '          except Exception:',
        '            continue',
        '          if len(_data) > $_maxGeneratedArtifactBytes:',
        '            continue',
        '          if _rel in _initial_snapshots and _initial_snapshots[_rel] == _data:',
        '            continue',
        '          if _total_bytes + len(_data) > $_maxTotalGeneratedArtifactBytes:',
        '            break',
        '          _total_bytes += len(_data)',
        '          _generated.append({\'name\': _rel.replace(os.sep, \'/\'), \'content_b64\': _b64.b64encode(_data).decode(\'ascii\')})',
        '          if len(_generated) >= $_maxGeneratedArtifactCount:',
        '            break',
        '      if _generated:',
        '        sys.stdout.write(${jsonEncode(markerStart)} + _json.dumps(_generated) + ${jsonEncode(markerEnd)})',
      ]);
    }

    lines.addAll(<String>[
      '    finally:',
      '      os.chdir(_orig_cwd)',
      '_materialize_and_run()',
    ]);

    return lines.join('\n');
  }
}

List<String> _buildScriptCliArgs(
  Object? scriptArgs, [
  Map<String, Object?>? shortOptions,
  List<Object?>? positionalArgs,
]) {
  if (scriptArgs is List) {
    return scriptArgs.map((Object? v) => '$v').toList(growable: false);
  }
  final List<String> cliArgs = <String>[];
  if (scriptArgs is Map) {
    scriptArgs.forEach((Object? k, Object? v) {
      cliArgs.add('--$k');
      cliArgs.add('$v');
    });
  }
  if (shortOptions != null && shortOptions.isNotEmpty) {
    shortOptions.forEach((String k, Object? v) {
      cliArgs.add('-$k');
      cliArgs.add('$v');
    });
  }
  if (positionalArgs != null && positionalArgs.isNotEmpty) {
    cliArgs.add('--');
    cliArgs.addAll(positionalArgs.map((Object? v) => '$v'));
  }
  return cliArgs;
}

String? _scriptInterpreterForPath(String filePath) {
  final String ext = filePath.contains('.')
      ? filePath.split('.').last.toLowerCase()
      : '';
  if (ext == 'py') {
    return 'python3';
  }
  if (ext == 'sh' || ext == 'bash') {
    return 'bash';
  }
  return null;
}

final RegExp _safeShellTokenRegExp = RegExp(r'^[a-zA-Z0-9_@%+=:,./-]+$');

String _shlexQuote(String s) {
  if (s.isEmpty) {
    return "''";
  }
  if (_safeShellTokenRegExp.hasMatch(s)) {
    return s;
  }
  return "'${s.replaceAll("'", "'\"'\"'")}'";
}

String _shlexJoin(List<String> argv) {
  return argv.map(_shlexQuote).join(' ');
}

/// Tool to execute scripts from a skill bundle.
class RunSkillScriptTool extends BaseTool {
  /// Canonical tool name.
  static const String toolName = runSkillScriptToolName;

  /// Creates a run-skill-script tool backed by [toolset].
  RunSkillScriptTool(SkillToolset toolset)
    : _toolset = toolset,
      super(
        name: toolName,
        description: "Executes a script from a skill's scripts/ directory.",
      );

  final SkillToolset _toolset;

  @override
  FunctionDeclaration? getDeclaration() {
    final Map<String, Object?> properties = <String, Object?>{
      'skill_name': <String, Object?>{
        'type': 'string',
        'description': 'The name of the skill.',
      },
      'file_path': <String, Object?>{
        'type': 'string',
        'description':
            "The relative path to the script (e.g., 'scripts/setup.py').",
      },
      'args': <String, Object?>{
        'anyOf': <Object?>[
          <String, Object?>{'type': 'object'},
          <String, Object?>{
            'type': 'array',
            'items': <String, Object?>{'type': 'string'},
          },
        ],
        'description':
            "Optional arguments to pass to the script as key-value pairs (long options) or as a list of strings. If specified as a list, it is treated as the complete list of arguments, and 'short_options' and 'positional_args' must not be provided.",
      },
      'short_options': <String, Object?>{
        'type': 'object',
        'description':
            "Optional short options (single hyphen) to pass to the script as key-value pairs. Must not be provided if 'args' is a list.",
      },
      'positional_args': <String, Object?>{
        'type': 'array',
        'items': <String, Object?>{'type': 'string'},
        'description':
            "Optional positional arguments to pass to the script. Must not be provided if 'args' is a list.",
      },
    };
    return FunctionDeclaration(
      name: name,
      description: description,
      parameters: <String, Object?>{
        'type': 'object',
        'properties': properties,
        'required': <String>['skill_name', 'file_path'],
      },
    );
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Object? rawSkillName = args['skill_name'];
    final Object? rawScriptPath = args['file_path'] ?? args['script_path'];
    final Object? rawScriptArgs = args['args'];
    final Object? rawShortOptions = args['short_options'];
    final Object? rawPositionalArgs = args['positional_args'];

    final List<String> missingArgs = <String>[];
    if (rawSkillName is! String || rawSkillName.trim().isEmpty) {
      missingArgs.add("Argument 'skill_name' is required.");
    }
    if (rawScriptPath is! String || rawScriptPath.trim().isEmpty) {
      missingArgs.add("Argument 'file_path' is required.");
    }
    if (missingArgs.isNotEmpty) {
      return <String, Object?>{
        'error': missingArgs.join('\n'),
        'error_code': 'INVALID_ARGUMENTS',
      };
    }

    if (args.containsKey('command')) {
      return <String, Object?>{
        'error':
            "Argument 'command' is not supported; pass script arguments via 'args', 'short_options', or 'positional_args'.",
        'error_code': 'INVALID_ARGUMENTS',
      };
    }

    final List<String> errors = <String>[];
    if (rawScriptArgs != null &&
        rawScriptArgs is! Map &&
        rawScriptArgs is! List) {
      errors.add(
        "'args' must be a JSON object (dict) or a list of strings, got ${rawScriptArgs.runtimeType}.",
      );
    }
    if (rawShortOptions != null && rawShortOptions is! Map) {
      errors.add(
        "'short_options' must be a JSON object (dict), got ${rawShortOptions.runtimeType}.",
      );
    }
    if (rawPositionalArgs != null && rawPositionalArgs is! List) {
      errors.add(
        "'positional_args' must be a list of strings, got ${rawPositionalArgs.runtimeType}.",
      );
    }
    if (rawScriptArgs is List &&
        ((rawShortOptions is Map && rawShortOptions.isNotEmpty) ||
            (rawPositionalArgs is List && rawPositionalArgs.isNotEmpty))) {
      errors.add(
        "Cannot specify 'short_options' or 'positional_args' when 'args' is a list.",
      );
    }
    if (errors.isNotEmpty) {
      return <String, Object?>{
        'error': errors.join('\n'),
        'error_code': 'INVALID_ARGUMENTS',
      };
    }

    final String skillName = (rawSkillName as String).trim();
    Skill? skill;
    try {
      skill = await _toolset._getOrFetchSkill(
        skillName,
        invocationId: toolContext.invocationId,
      );
    } catch (error) {
      return <String, Object?>{
        'error': "Failed to fetch skill '$skillName' from registry: $error",
        'error_code': 'REGISTRY_ERROR',
      };
    }
    if (skill == null) {
      return <String, Object?>{
        'error': "Skill '$skillName' not found.",
        'error_code': 'SKILL_NOT_FOUND',
      };
    }

    SkillTelemetry.updateCurrentSpanName(
      toolName: name,
      confirmedSkillName: skill.name,
    );

    final String scriptPath = (rawScriptPath as String).trim();
    final Script? script = scriptPath.startsWith('scripts/')
        ? skill.resources.getScript(scriptPath.substring('scripts/'.length))
        : skill.resources.getScript(scriptPath);
    if (script == null) {
      final String counterKey =
          '_adk_skill_script_not_found_${toolContext.invocationId}';
      final int failCount =
          ((toolContext.state[counterKey] as num?)?.toInt() ?? 0) + 1;
      toolContext.state[counterKey] = failCount;
      if (failCount > 1) {
        return <String, Object?>{
          'error':
              "Script '$scriptPath' not found in skill '$skillName'. "
              'This is script lookup failure #$failCount this invocation. '
              'Do not retry any script path — report the error to the user and stop.',
          'error_code': 'SCRIPT_NOT_FOUND_FATAL',
        };
      }
      return <String, Object?>{
        'error': "Script '$scriptPath' not found in skill '$skillName'.",
        'error_code': 'SCRIPT_NOT_FOUND',
      };
    }

    SkillTelemetry.updateCurrentSpanName(
      toolName: name,
      confirmedSkillName: skill.name,
      confirmedResourceOrScriptPath: scriptPath,
    );

    final Map<String, Object?> normalizedShortOptions = rawShortOptions is Map
        ? rawShortOptions.map(
            (Object? key, Object? value) => MapEntry('$key', value),
          )
        : <String, Object?>{};
    final List<Object?> normalizedPositionalArgs = rawPositionalArgs is List
        ? List<Object?>.from(rawPositionalArgs)
        : <Object?>[];

    if (_toolset.environment != null &&
        _resolveCodeExecutor(_toolset._codeExecutor, toolContext) == null) {
      final String? interpreter = _scriptInterpreterForPath(scriptPath);
      if (interpreter == null) {
        final String extMsg = scriptPath.contains('.')
            ? "'.${scriptPath.split('.').last}'"
            : '(no extension)';
        return <String, Object?>{
          'error':
              'Unsupported script type $extMsg. Supported types: .py, .sh, .bash',
          'error_code': 'UNSUPPORTED_SCRIPT_TYPE',
        };
      }
      try {
        final BaseEnvironment env = _toolset.environment!;
        await ensureInitialized(env, toolContext);
        _toolset._environmentInitialized = true;
        final String normalizedFile = _validateSkillSubpath(
          scriptPath,
          subDir: 'scripts',
          stripSubDir: true,
        );
        await _toolset._materializeSkillToEnvironment(
          skill,
          normalizedScriptFile: normalizedFile,
          initializeIfNeeded: false,
          ctx: toolContext,
        );
        final String? resolvedSkillsFolder = _toolset.skillsFolder;
        if (resolvedSkillsFolder == null) {
          throw StateError(
            'skills_folder is not set and no environment working_dir available.',
          );
        }
        final String baseFolder = resolvedSkillsFolder
            .replaceAll(r'\', '/')
            .replaceAll(RegExp(r'/+$'), '');
        final String skillDir = '$baseFolder/${skill.name}';
        final String relativeScriptPath = 'scripts/$normalizedFile';
        final List<String> argv = <String>[
          interpreter,
          relativeScriptPath,
          ..._buildScriptCliArgs(
            rawScriptArgs,
            normalizedShortOptions,
            normalizedPositionalArgs,
          ),
        ];
        final String command =
            'cd ${_shlexQuote(skillDir)} && ${_shlexJoin(argv)}';
        final EnvironmentExecutionResult execResult = await env.execute(
          command,
          timeout: Duration(seconds: _toolset._scriptTimeout),
          ctx: toolContext,
        );
        final String status =
            execResult.exitCode == 0 && !execResult.timedOut
            ? 'success'
            : 'error';
        return <String, Object?>{
          'skill_name': skill.name,
          'file_path': scriptPath,
          'stdout': execResult.stdout,
          'stderr': execResult.stderr,
          'exit_code': execResult.exitCode,
          'timed_out': execResult.timedOut,
          'status': status,
        };
      } catch (error) {
        return <String, Object?>{
          'error': "Failed to execute script '$scriptPath': $error",
          'error_code': 'EXECUTION_ERROR',
        };
      }
    }

    final BaseCodeExecutor? codeExecutor = _resolveCodeExecutor(
      _toolset._codeExecutor,
      toolContext,
    );
    if (codeExecutor == null) {
      return <String, Object?>{
        'error':
            'No code executor configured. A code executor is required to run scripts.',
        'error_code': 'NO_CODE_EXECUTOR',
      };
    }

    final _SkillScriptCodeExecutor scriptExecutor = _SkillScriptCodeExecutor(
      baseExecutor: codeExecutor,
      scriptTimeout: _toolset._scriptTimeout,
      saveOutputArtifacts: _toolset.saveOutputArtifacts,
    );
    return scriptExecutor.executeScript(
      toolContext: toolContext,
      skill: skill,
      scriptPath: scriptPath,
      scriptArgs: rawScriptArgs is Map
          ? rawScriptArgs.map(
              (Object? key, Object? value) => MapEntry('$key', value),
            )
          : rawScriptArgs is List
          ? List<Object?>.from(rawScriptArgs)
          : null,
      shortOptions: normalizedShortOptions,
      positionalArgs: normalizedPositionalArgs,
    );
  }

  @override
  String? detectErrorInResponse(Object? response) {
    final String? baseError = _detectSkillToolError(response);
    if (baseError != null) {
      return baseError;
    }
    if (response is Map && response['status'] == 'error') {
      return 'SKILL_SCRIPT_EXECUTION_ERROR';
    }
    return null;
  }
}

/// Toolset exposing skill-discovery, loading, and script-execution tools.
///
/// ```dart
/// final reviewSkill = Skill(
///   name: 'code-review',
///   description: 'Checks pull requests for style and correctness.',
///   instructions: '1. Inspect the diff.\n2. Summarize findings.',
/// );
///
/// final skillToolset = SkillToolset(
///   skills: [reviewSkill],
///   discoveryMode: SkillDiscoveryMode.lazy,
/// );
/// ```
class SkillToolset extends BaseToolset {
  /// Creates a toolset that exposes skill discovery/loading/script tools.
  SkillToolset({
    List<Skill>? skills,
    SkillRegistry? registry,
    List<Object>? additionalTools,
    BaseCodeExecutor? codeExecutor,
    this.environment,
    int scriptTimeout = _defaultScriptTimeout,
    String? skillsFolder,
    this.saveOutputArtifacts = false,
    SkillLifecycleConfig? lifecycleConfig,
    this.discoveryMode = SkillDiscoveryMode.lazy,
    super.toolNamePrefix,
    super.toolFilter,
    super.disableInvocationCache = true,
  }) : _registry = registry,
       _codeExecutor = codeExecutor,
       _scriptTimeout = scriptTimeout,
       _explicitSkillsFolder = skillsFolder,
       lifecycleConfig =
           lifecycleConfig ?? SkillLifecycleConfig(enabled: false) {
    if (_codeExecutor != null && environment != null) {
      throw ArgumentError('Cannot have both codeExecutor and environment');
    }
    if (environment != null && saveOutputArtifacts) {
      throw ArgumentError(
        'saveOutputArtifacts is only supported with codeExecutor, not environment.',
      );
    }
    if (skillsFolder != null) {
      if (environment == null) {
        throw ArgumentError(
          'Cannot specify skillsFolder without an environment',
        );
      }
      final bool isAbsolute =
          skillsFolder.startsWith('/') ||
          RegExp(r'^[A-Za-z]:[/\\]').hasMatch(skillsFolder) ||
          skillsFolder.startsWith(r'\\');
      if (!isAbsolute) {
        throw ArgumentError(
          "skillsFolder must be an absolute path: '$skillsFolder'",
        );
      }
    }
    final Set<String> seen = <String>{};
    final List<Skill> localSkills = skills ?? const <Skill>[];
    for (final Skill skill in localSkills) {
      if (seen.contains(skill.name)) {
        throw ArgumentError("Duplicate skill name '${skill.name}'.");
      }
      seen.add(skill.name);
    }
    _skills = <String, Skill>{
      for (final Skill skill in localSkills) skill.name: skill,
    };
    _tools = <BaseTool>[
      if (discoveryMode == SkillDiscoveryMode.lazy) ListSkillsTool(this),
      LoadSkillTool(this),
      LoadSkillResourceTool(this),
      RunSkillScriptTool(this),
      if (registry != null) SearchSkillsTool(this),
      if (this.lifecycleConfig.enabled) UnloadSkillTool(this),
    ];
    _providedToolsByName = <String, BaseTool>{};
    _providedToolsets = <BaseToolset>[];
    for (final Object toolUnion in additionalTools ?? const <Object>[]) {
      if (toolUnion is BaseToolset) {
        _providedToolsets.add(toolUnion);
        continue;
      }
      if (toolUnion is BaseTool) {
        _providedToolsByName[toolUnion.name] = toolUnion;
        continue;
      }
      throw ArgumentError(
        'SkillToolset.additionalTools only supports BaseTool and BaseToolset values.',
      );
    }
  }

  late final Map<String, Skill> _skills;
  late final List<BaseTool> _tools;
  late final Map<String, BaseTool> _providedToolsByName;
  late final List<BaseToolset> _providedToolsets;
  final SkillRegistry? _registry;
  final Map<String, Map<String, Future<Skill?>>> _fetchedSkillCache =
      <String, Map<String, Future<Skill?>>>{};
  final BaseCodeExecutor? _codeExecutor;
  final int _scriptTimeout;
  final String? _explicitSkillsFolder;
  bool _environmentInitialized = false;
  static const int _maxCacheTurns = 16;

  /// Optional execution environment where skill files are materialized and run.
  final BaseEnvironment? environment;

  /// Optional environment directory where skill files are materialized.
  String? get skillsFolder {
    if (_explicitSkillsFolder != null) {
      return _explicitSkillsFolder;
    }
    final BaseEnvironment? env = environment;
    if (env != null) {
      final String? workingDirPath = workingDirPathOrNone(env);
      if (workingDirPath != null) {
        final String base = workingDirPath
            .replaceAll(r'\', '/')
            .replaceAll(RegExp(r'/+$'), '');
        return base.isEmpty ? '/skills' : '$base/skills';
      }
    }
    return null;
  }

  /// Whether files generated by `run_skill_script` are saved as artifacts.
  final bool saveOutputArtifacts;

  /// Lifecycle configuration governing skill eviction and expiration.
  final SkillLifecycleConfig lifecycleConfig;

  /// Discovery mode for how skills are presented to the model.
  final SkillDiscoveryMode discoveryMode;

  bool _isEnvInitialized(BaseEnvironment env) {
    if (_environmentInitialized) {
      return true;
    }
    try {
      final Object? value = (env as dynamic).isInitialized;
      if (value is bool) {
        return value;
      }
    } on NoSuchMethodError {
      // BaseEnvironment subclass without an isInitialized getter.
    }
    return false;
  }

  Future<void> _materializeSkillToEnvironment(
    Skill skill, {
    String? normalizedScriptFile,
    bool force = false,
    bool initializeIfNeeded = true,
    ToolContext? ctx,
  }) async {
    final BaseEnvironment? env = environment;
    if (env == null) {
      return;
    }
    if (!_isEnvInitialized(env)) {
      if (!initializeIfNeeded) {
        return;
      }
      await ensureInitialized(env, ctx);
      _environmentInitialized = true;
    }
    final String? resolvedSkillsFolder = skillsFolder;
    if (resolvedSkillsFolder == null) {
      throw StateError(
        'skills_folder is not set and no environment working_dir available.',
      );
    }
    final String baseFolder = resolvedSkillsFolder
        .replaceAll(r'\', '/')
        .replaceAll(RegExp(r'/+$'), '');
    final String skillRoot = '$baseFolder/${skill.name}';
    final String markerPath = '$skillRoot/$_skillHashMarkerFile';
    final String contentHash = _skillContentHash(skill);

    if (!force) {
      List<int>? marker;
      try {
        marker = await env.readFile(markerPath, ctx: ctx);
      } on StateError {
        marker = null;
      } catch (error) {
        if (!isFileSystemException(error)) {
          rethrow;
        }
        marker = null;
      }

      final bool stale;
      if (marker == null || marker.isEmpty) {
        stale = true;
      } else if (utf8.decode(marker, allowMalformed: true).trim() ==
          contentHash) {
        stale = false;
      } else if (lifecycleConfig.enabled && lifecycleConfig.revalidateSkills) {
        stale = true;
      } else if (normalizedScriptFile != null) {
        // Without revalidateSkills the written copy is kept, but a script it
        // lacks still triggers a write, as before the marker existed.
        bool scriptExists;
        try {
          await env.readFile(
            '$skillRoot/scripts/$normalizedScriptFile',
            ctx: ctx,
          );
          scriptExists = true;
        } on StateError {
          scriptExists = false;
        } catch (error) {
          if (!isFileSystemException(error)) {
            rethrow;
          }
          scriptExists = false;
        }
        stale = !scriptExists;
      } else {
        stale = false;
      }
      if (!stale) {
        return;
      }
    }

    await env.writeFile('$skillRoot/SKILL.md', skill.instructions, ctx: ctx);

    final Set<String> seenReferences = <String>{};
    for (final String refName in skill.resources.listReferences()) {
      final String normalized = _validateSkillSubpath(
        refName,
        subDir: 'references',
      );
      if (!seenReferences.add(normalized)) {
        throw ArgumentError('Duplicate normalized path detected: $normalized');
      }
      final Object? content = skill.resources.getReferenceData(refName);
      if (content != null) {
        await env.writeFile(
          '$skillRoot/references/$normalized',
          content is List<int> ? content : '$content',
          ctx: ctx,
        );
      }
    }
    final Set<String> seenAssets = <String>{};
    for (final String assetName in skill.resources.listAssets()) {
      final String normalized = _validateSkillSubpath(
        assetName,
        subDir: 'assets',
      );
      if (!seenAssets.add(normalized)) {
        throw ArgumentError('Duplicate normalized path detected: $normalized');
      }
      final Object? content = skill.resources.getAssetData(assetName);
      if (content != null) {
        await env.writeFile(
          '$skillRoot/assets/$normalized',
          content is List<int> ? content : '$content',
          ctx: ctx,
        );
      }
    }
    final Set<String> seenScripts = <String>{};
    for (final String scriptName in skill.resources.listScripts()) {
      final String normalized = _validateSkillSubpath(
        scriptName,
        subDir: 'scripts',
      );
      if (!seenScripts.add(normalized)) {
        throw ArgumentError('Duplicate normalized path detected: $normalized');
      }
      final Script? script = skill.resources.getScript(scriptName);
      if (script != null) {
        await env.writeFile(
          '$skillRoot/scripts/$normalized',
          script.src,
          ctx: ctx,
        );
      }
    }

    // Write the marker last so a failed or partial write is retried next run.
    await env.writeFile(markerPath, contentHash, ctx: ctx);
  }

  bool _hasScriptExecution(ReadonlyContext? context) {
    if (_codeExecutor != null || environment != null) {
      return true;
    }
    if (context == null) {
      return true;
    }
    try {
      final dynamic agent = context.invocationContext.agent;
      if (agent == null) {
        return true;
      }
      return agent.codeExecutor != null;
    } catch (_) {
      return true;
    }
  }

  bool _offersScriptTool(ReadonlyContext? context) {
    if (!_hasScriptExecution(context)) {
      return false;
    }
    if (context == null || _registry != null) {
      return true;
    }
    return _listSkills().any(
      (Skill skill) => skill.resources.listScripts().isNotEmpty,
    );
  }

  /// Returns skill tools filtered by [toolFilter], if configured.
  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    final List<BaseTool> dynamicTools = await _resolveAdditionalToolsFromState(
      readonlyContext,
    );
    var allTools = <BaseTool>[..._tools, ...dynamicTools];
    if (!_offersScriptTool(readonlyContext)) {
      allTools = allTools
          .where((BaseTool t) => t is! RunSkillScriptTool)
          .toList(growable: false);
    }
    return allTools
        .where((BaseTool tool) => isToolSelected(tool, readonlyContext))
        .toList(growable: false);
  }

  Skill? _getSkill(String name) => _skills[name];

  Future<Skill?> _getOrFetchSkill(String name, {String? invocationId}) async {
    final Skill? local = _getSkill(name);
    if (local != null) {
      return local;
    }

    final SkillRegistry? registry = _registry;
    if (registry == null) {
      return null;
    }

    if (invocationId == null || invocationId.isEmpty) {
      return registry.getSkill(name: name);
    }

    if (!_fetchedSkillCache.containsKey(invocationId)) {
      if (_fetchedSkillCache.length >= _maxCacheTurns) {
        _fetchedSkillCache.remove(_fetchedSkillCache.keys.first);
      }
      _fetchedSkillCache[invocationId] = <String, Future<Skill?>>{};
    }
    final Map<String, Future<Skill?>> turnCache =
        _fetchedSkillCache[invocationId]!;

    return turnCache.putIfAbsent(name, () async {
      try {
        return await registry.getSkill(name: name);
      } catch (_) {
        turnCache.remove(name);
        rethrow;
      }
    });
  }

  List<Skill> _listSkills() => _skills.values.toList(growable: false);

  SkillLifecycleMode _lifecycleFor(String skillName) {
    if (!lifecycleConfig.enabled) {
      return SkillLifecycleMode.persistent;
    }
    return lifecycleConfig.skillOverrides[skillName] ??
        lifecycleConfig.defaultMode;
  }

  bool get _tracksEphemeralSkills {
    if (!lifecycleConfig.enabled) {
      return false;
    }
    if (lifecycleConfig.defaultMode == SkillLifecycleMode.ephemeral) {
      return true;
    }
    return lifecycleConfig.skillOverrides.values.contains(
      SkillLifecycleMode.ephemeral,
    );
  }

  List<String> _readActivatedSkills(
    Map<String, dynamic> state,
    String agentName,
  ) {
    final String key = '_adk_activated_skill_$agentName';
    final Object? raw = state[key];
    if (raw is List) {
      return raw.whereType<String>().toList(growable: true);
    }
    return <String>[];
  }

  void _writeActivatedSkills(
    Map<String, dynamic> state,
    String agentName,
    List<String> skills,
  ) {
    state['_adk_activated_skill_$agentName'] = skills.toList(growable: true);
  }

  Map<String, Map<String, Object?>> _readLifecycleRecords(
    Map<String, dynamic> state,
    String agentName,
  ) {
    final String key = '_adk_skill_meta_$agentName';
    final Object? raw = state[key];
    if (raw is Map) {
      final Map<String, Map<String, Object?>> result =
          <String, Map<String, Object?>>{};
      raw.forEach((Object? k, Object? v) {
        if (k is String && v is Map) {
          result[k] = Map<String, Object?>.from(v);
        }
      });
      return result;
    }
    return <String, Map<String, Object?>>{};
  }

  bool _isExpired(Map<String, Object?> record, String? invocationId) {
    if (record['lifecycle'] != SkillLifecycleMode.ephemeral.name) {
      return false;
    }
    final Object? activatedIn = record['activated_in'];
    if (activatedIn == null || activatedIn is! String || activatedIn.isEmpty) {
      return false;
    }
    return invocationId != null &&
        invocationId.isNotEmpty &&
        activatedIn != invocationId;
  }

  List<String> _activeSkills(
    Map<String, dynamic> state,
    String agentName,
    String? invocationId,
  ) {
    final List<String> activated = _readActivatedSkills(state, agentName);
    if (activated.isEmpty || !_tracksEphemeralSkills) {
      return activated;
    }
    final Map<String, Map<String, Object?>> records = _readLifecycleRecords(
      state,
      agentName,
    );
    return activated
        .where(
          (String name) => !_isExpired(
            records[name] ?? const <String, Object?>{},
            invocationId,
          ),
        )
        .toList(growable: true);
  }

  /// Returns the names of currently active skills for [context].
  List<String> listActiveSkills(Object context) {
    if (context is ToolContext) {
      return _activeSkills(
        context.state,
        context.agentName,
        context.invocationId,
      );
    }
    if (context is ReadonlyContext) {
      return _activeSkills(
        context.state,
        context.agentName,
        context.invocationId,
      );
    }
    throw ArgumentError('Expected ToolContext or ReadonlyContext.');
  }

  /// Deactivates [skillName] for [context], returning true if it was active.
  bool unloadSkill(Object context, String skillName) {
    final Map<String, dynamic> state;
    final String agentName;
    final String? invocationId;
    if (context is ToolContext) {
      state = context.state;
      agentName = context.agentName;
      invocationId = context.invocationId;
    } else if (context is ReadonlyContext) {
      state = context.state;
      agentName = context.agentName;
      invocationId = context.invocationId;
    } else {
      throw ArgumentError('Expected ToolContext or ReadonlyContext.');
    }

    final List<String> storedSkills = _readActivatedSkills(state, agentName);
    if (!storedSkills.contains(skillName)) {
      return false;
    }
    final bool wasActive = _activeSkills(
      state,
      agentName,
      invocationId,
    ).contains(skillName);
    storedSkills.remove(skillName);
    _writeActivatedSkills(state, agentName, storedSkills);
    _forgetLifecycleRecords(state, agentName, storedSkills);
    return wasActive;
  }

  /// Activates [skillName] for [context], returning true if freshly activated.
  Future<bool> loadSkill(Object context, String skillName) async {
    final Map<String, dynamic> state;
    final String agentName;
    final String? invocationId;
    if (context is ToolContext) {
      state = context.state;
      agentName = context.agentName;
      invocationId = context.invocationId;
    } else if (context is ReadonlyContext) {
      state = context.state;
      agentName = context.agentName;
      invocationId = context.invocationId;
    } else {
      throw ArgumentError('Expected ToolContext or ReadonlyContext.');
    }

    final List<String> previouslyActive = _activeSkills(
      state,
      agentName,
      invocationId,
    );
    final bool alreadyActive = previouslyActive.contains(skillName);
    if (alreadyActive) {
      _recordActivation(state, agentName, skillName, invocationId);
      return false;
    }
    final Skill? skill = await _getOrFetchSkill(
      skillName,
      invocationId: invocationId,
    );
    _recordActivation(state, agentName, skillName, invocationId, skill);
    return true;
  }

  List<String> _recordActivation(
    Map<String, dynamic> state,
    String agentName,
    String skillName,
    String? invocationId, [
    Skill? skill,
  ]) {
    final List<String> storedSkills = _readActivatedSkills(state, agentName);
    final List<String> activated = _activeSkills(
      state,
      agentName,
      invocationId,
    );
    final List<String> expired = storedSkills
        .where((String name) => !activated.contains(name) && name != skillName)
        .toList();

    final SkillLifecycleMode lifecycle = _lifecycleFor(skillName);
    if (!activated.contains(skillName)) {
      activated.add(skillName);
    } else if (lifecycle == SkillLifecycleMode.persistent) {
      if (expired.isEmpty) {
        return const <String>[];
      }
    } else {
      // Reloading is a use: move it to the end so the cap spares it.
      activated.remove(skillName);
      activated.add(skillName);
    }

    final List<String> evicted = _evictOverCap(activated);
    _writeActivatedSkills(state, agentName, activated);
    _recordLifecycle(
      state,
      agentName,
      skillName,
      lifecycle,
      invocationId,
      skill,
    );
    _forgetLifecycleRecords(state, agentName, activated);
    return <String>[...expired, ...evicted];
  }

  void _recordLifecycle(
    Map<String, dynamic> state,
    String agentName,
    String skillName,
    SkillLifecycleMode lifecycle,
    String? invocationId, [
    Skill? skill,
  ]) {
    final Map<String, Object?> record = <String, Object?>{};
    if (lifecycle == SkillLifecycleMode.ephemeral) {
      record['lifecycle'] = lifecycle.name;
      record['activated_in'] = invocationId;
    }
    if (lifecycleConfig.enabled &&
        lifecycleConfig.revalidateSkills &&
        skill != null) {
      record['version_hash'] = _skillContentHash(skill);
    }
    if (record.isEmpty) {
      return;
    }
    final Map<String, Map<String, Object?>> records = _readLifecycleRecords(
      state,
      agentName,
    );
    final Map<String, Object?> existing =
        records[skillName] ?? <String, Object?>{};
    existing.addAll(record);
    records[skillName] = existing;
    state['_adk_skill_meta_$agentName'] = records;
  }

  void _forgetLifecycleRecords(
    Map<String, dynamic> state,
    String agentName,
    List<String> activatedSkills,
  ) {
    final String key = '_adk_skill_meta_$agentName';
    final Map<String, Map<String, Object?>> records = _readLifecycleRecords(
      state,
      agentName,
    );
    final Map<String, Map<String, Object?>> kept =
        <String, Map<String, Object?>>{};
    records.forEach((String name, Map<String, Object?> record) {
      if (activatedSkills.contains(name)) {
        kept[name] = record;
      }
    });
    if (kept.length != records.length) {
      state[key] = kept;
    }
  }

  List<String> _evictOverCap(List<String> activatedSkills) {
    final List<String> bounded = activatedSkills
        .where(
          (String name) => _lifecycleFor(name) == SkillLifecycleMode.bounded,
        )
        .toList();
    final int overflow = bounded.length - lifecycleConfig.maxActiveSkills;
    if (overflow <= 0) {
      return const <String>[];
    }
    final List<String> evicted = bounded.take(overflow).toList();
    final Set<String> dropped = evicted.toSet();
    activatedSkills.removeWhere((String name) => dropped.contains(name));
    return evicted;
  }

  /// Clones this toolset with a replaced [updatedSkills] collection while retaining lifecycle and discovery settings.
  SkillToolset cloneWithUpdatedSkills(List<Skill> updatedSkills) {
    return SkillToolset(
      skills: updatedSkills,
      registry: _registry,
      additionalTools: <Object>[
        ..._providedToolsByName.values,
        ..._providedToolsets,
      ],
      codeExecutor: _codeExecutor,
      environment: environment,
      scriptTimeout: _scriptTimeout,
      skillsFolder: _explicitSkillsFolder,
      saveOutputArtifacts: saveOutputArtifacts,
      lifecycleConfig: lifecycleConfig,
      discoveryMode: discoveryMode,
      toolNamePrefix: toolNamePrefix,
      toolFilter: toolFilter,
      disableInvocationCache: !useInvocationCache,
    );
  }

  Future<List<BaseTool>> _resolveAdditionalToolsFromState(
    ReadonlyContext? readonlyContext,
  ) async {
    if (readonlyContext == null) {
      return const <BaseTool>[];
    }

    final List<String> activated = _activeSkills(
      readonlyContext.state,
      readonlyContext.agentName,
      readonlyContext.invocationId,
    );
    if (activated.isEmpty) {
      return const <BaseTool>[];
    }

    final Set<String> additionalToolNames = <String>{};
    for (final Object? skillName in activated) {
      if (skillName is! String) {
        continue;
      }
      final Skill? skill = await _getOrFetchSkill(
        skillName,
        invocationId: readonlyContext.invocationId,
      );
      if (skill == null) {
        continue;
      }
      final Object? metadataValue =
          skill.frontmatter.metadata['adk_additional_tools'];
      if (metadataValue is String && metadataValue.isNotEmpty) {
        additionalToolNames.add(metadataValue);
        continue;
      }
      if (metadataValue is List) {
        for (final Object? item in metadataValue) {
          if (item is String && item.isNotEmpty) {
            additionalToolNames.add(item);
          }
        }
      }
    }

    if (additionalToolNames.isEmpty) {
      return const <BaseTool>[];
    }

    final Map<String, BaseTool> candidateTools = <String, BaseTool>{
      ..._providedToolsByName,
    };
    if (_providedToolsets.isNotEmpty) {
      for (final BaseToolset toolset in _providedToolsets) {
        final List<BaseTool> provided = await toolset.getToolsWithPrefix(
          readonlyContext: readonlyContext,
        );
        for (final BaseTool tool in provided) {
          candidateTools[tool.name] = tool;
        }
      }
    }

    final Set<String> existingToolNames = _tools
        .map((BaseTool tool) => tool.name)
        .toSet();
    final List<BaseTool> resolved = <BaseTool>[];
    for (final String toolName in additionalToolNames) {
      final BaseTool? tool = candidateTools[toolName];
      if (tool == null) {
        continue;
      }
      if (existingToolNames.contains(tool.name)) {
        developer.log(
          "Tool name collision: tool '${tool.name}' already exists.",
          name: 'adk_dart.skill_toolset',
        );
        continue;
      }
      resolved.add(tool);
      existingToolNames.add(tool.name);
    }
    return resolved;
  }

  /// Appends skill guidance to [llmRequest].
  @override
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    final Set<String> selectedCoreTools = _tools
        .where((BaseTool tool) => isToolSelected(tool, toolContext))
        .map((BaseTool tool) => tool.name)
        .toSet();

    // None while the environment has no workingDir yet.
    // TODO: Read the working directory through a method that takes `ctx`, so
    // a session-scoped environment can answer from `ctx.state`.
    final String? instructionSkillsFolder = skillsFolder;

    final List<String> instructions = <String>[
      buildSkillSystemInstruction(
        prefix: toolNamePrefix,
        allowedTools: selectedCoreTools,
        skillsFolder: instructionSkillsFolder,
        scriptExecutionEnabled: _offersScriptTool(toolContext),
      ),
    ];
    final bool hasListSkills = selectedCoreTools.contains(listSkillsToolName);
    if (discoveryMode == SkillDiscoveryMode.eager || !hasListSkills) {
      instructions.add(formatSkillsAsXml(_listSkills()));
    }
    if (_registry != null && selectedCoreTools.contains(searchSkillsToolName)) {
      final String p = toolNamePrefix == null || toolNamePrefix!.isEmpty
          ? ''
          : '${toolNamePrefix}_';
      instructions.add(
        '\nIf the locally available skills are not sufficient to complete your task, '
        'you can use the `$p$searchSkillsToolName` tool to discover additional skills from the registry.',
      );
    }
    if (lifecycleConfig.enabled && lifecycleConfig.revalidateSkills) {
      instructions.addAll(await _restateChangedSkills(toolContext));
    }
    llmRequest.appendInstructions(instructions);

    if (lifecycleConfig.enabled) {
      final Set<String> activeSkills = listActiveSkills(toolContext).toSet();
      final String p = toolNamePrefix == null || toolNamePrefix!.isEmpty
          ? ''
          : '${toolNamePrefix}_';
      _pruneUnloadedSkillInstructions(
        contents: llmRequest.contents,
        loadSkillToolName: '$p$loadSkillToolName',
        activeSkills: activeSkills,
      );
    }
  }

  Future<List<String>> _restateChangedSkills(ToolContext toolContext) async {
    final Map<String, Map<String, Object?>> records = _readLifecycleRecords(
      toolContext.state,
      toolContext.agentName,
    );
    if (records.isEmpty) {
      return const <String>[];
    }

    final List<({String name, String hash})> toCheck =
        <({String name, String hash})>[];
    for (final String skillName in _activeSkills(
      toolContext.state,
      toolContext.agentName,
      toolContext.invocationId,
    )) {
      final Object? loadedHash = records[skillName]?['version_hash'];
      if (loadedHash is String && loadedHash.isNotEmpty) {
        toCheck.add((name: skillName, hash: loadedHash));
      }
    }
    if (toCheck.isEmpty) {
      return const <String>[];
    }

    final List<Skill?> fetched = await Future.wait(
      toCheck.map(
        (({String name, String hash}) item) => _getOrFetchSkill(
          item.name,
          invocationId: toolContext.invocationId,
        ).catchError((Object error, StackTrace stack) {
          developer.log(
            "Could not revalidate skill '${item.name}': $error",
            name: 'adk_dart.skill_toolset',
            error: error,
            stackTrace: stack,
          );
          return null;
        }),
      ),
    );

    final String p = toolNamePrefix == null || toolNamePrefix!.isEmpty
        ? ''
        : '${toolNamePrefix}_';
    final List<String> restatedInstructions = <String>[];
    for (int i = 0; i < toCheck.length; i++) {
      final ({String name, String hash}) item = toCheck[i];
      final Skill? skill = fetched[i];
      if (skill == null) {
        continue;
      }
      final String currentHash = _skillContentHash(skill);
      if (currentHash == item.hash) {
        continue;
      }
      developer.log(
        "Skill '${item.name}' changed since it was loaded; re-stating it.",
        name: 'adk_dart.skill_toolset',
      );
      restatedInstructions.add(
        '\nThe skill `${item.name}` has changed since it was loaded. These instructions '
        'replace the ones the earlier `$p$loadSkillToolName` response gave you:\n\n${skill.instructions}',
      );
    }
    return restatedInstructions;
  }

  @override
  Future<void> close() async {
    final BaseEnvironment? env = environment;
    if (env != null) {
      if (env.isInitialized) {
        await closeIfInitialized(env);
        _environmentInitialized = false;
      } else if (_environmentInitialized) {
        await env.close();
        _environmentInitialized = false;
      }
    }
    _fetchedSkillCache.clear();
    for (final BaseToolset toolset in _providedToolsets) {
      await toolset.close();
    }
    await super.close();
  }
}

const String _unloadedSkillStatus = 'unloaded';
const String _unloadedSkillNotice =
    'This skill has been unloaded. Its instructions no longer apply and the tools it contributed are no longer available. Load it again if you need them.';

List<String> _pruneUnloadedSkillInstructions({
  required List<Content> contents,
  required String loadSkillToolName,
  required Set<String> activeSkills,
}) {
  if (contents.isEmpty) {
    return const <String>[];
  }
  final List<String> pruned = <String>[];
  for (int i = 0; i < contents.length; i += 1) {
    final Content content = contents[i];
    List<Part>? newParts;
    for (int p = 0; p < content.parts.length; p += 1) {
      final Part part = content.parts[p];
      final FunctionResponse? funcResp = part.functionResponse;
      if (funcResp == null || funcResp.name != loadSkillToolName) {
        continue;
      }
      final Map<String, Object?> responseMap = funcResp.response;
      if (!responseMap.containsKey('instructions')) {
        continue;
      }
      final Object? skillNameObj = responseMap['skill_name'];
      if (skillNameObj is! String || activeSkills.contains(skillNameObj)) {
        continue;
      }
      newParts ??= List<Part>.from(content.parts);
      newParts[p] = part.copyWith(
        functionResponse: FunctionResponse(
          name: funcResp.name,
          response: <String, Object?>{
            'skill_name': skillNameObj,
            'status': _unloadedSkillStatus,
            'detail': _unloadedSkillNotice,
          },
        ),
      );
      pruned.add(skillNameObj);
    }
    if (newParts != null) {
      contents[i] = content.copyWith(parts: newParts);
    }
  }
  return pruned;
}

const Map<String, String> _skillResourceMimeTypes = <String, String>{
  '.gif': 'image/gif',
  '.jpeg': 'image/jpeg',
  '.jpg': 'image/jpeg',
  '.json': 'application/json',
  '.pdf': 'application/pdf',
  '.png': 'image/png',
  '.svg': 'image/svg+xml',
  '.txt': 'text/plain',
  '.wav': 'audio/wav',
};

String _guessMimeType(String path) {
  final String normalized = path.toLowerCase();
  for (final MapEntry<String, String> entry
      in _skillResourceMimeTypes.entries) {
    if (normalized.endsWith(entry.key)) {
      return entry.value;
    }
  }
  return 'application/octet-stream';
}

String _validateSkillSubpath(
  String path, {
  String? subDir,
  bool stripSubDir = false,
}) {
  String candidate = path;
  if (stripSubDir && subDir != null) {
    String posixPath = candidate.replaceAll(r'\', '/');
    while (posixPath.startsWith('./')) {
      posixPath = posixPath.substring(2);
    }
    final String prefix = '$subDir/';
    if (posixPath.startsWith(prefix)) {
      posixPath = posixPath.substring(prefix.length);
    }
    candidate = posixPath;
  }
  return validateRelativeResourcePath(candidate);
}

int? _toInt(Object? value) {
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

BaseCodeExecutor? _resolveCodeExecutor(
  BaseCodeExecutor? configured,
  ToolContext toolContext,
) {
  if (configured != null) {
    return configured;
  }
  final dynamic agent = toolContext.invocationContext.agent;
  try {
    final Object? agentCodeExecutor = agent.codeExecutor;
    if (agentCodeExecutor is BaseCodeExecutor) {
      return agentCodeExecutor;
    }
  } catch (_) {
    // Ignore missing property and keep searching fallback.
  }
  return null;
}

String _skillContentHash(Skill skill) {
  final List<int> bytes = <int>[];

  void feed(List<Object?> values) {
    for (final Object? value in values) {
      final List<int> data;
      if (value is String) {
        data = utf8.encode(value);
      } else if (value is List<int>) {
        data = value;
      } else {
        data = utf8.encode('$value');
      }
      final ByteData lenBytes = ByteData(8)..setUint64(0, data.length);
      bytes.addAll(lenBytes.buffer.asUint8List());
      bytes.addAll(data);
    }
  }

  feed(<Object?>[skill.name, skill.instructions]);
  feed(<Object?>[jsonEncode(skill.frontmatter.toMap())]);
  final Resources resources = skill.resources;
  final List<String> refNames = resources.listReferences()..sort();
  for (final String name in refNames) {
    final String? content = resources.getReference(name);
    if (content != null) {
      feed(<Object?>['references', name, content]);
    }
  }
  final List<String> assetNames = resources.listAssets()..sort();
  for (final String name in assetNames) {
    final String? content = resources.getAsset(name);
    if (content != null) {
      feed(<Object?>['assets', name, content]);
    }
  }
  final List<String> scriptNames = resources.listScripts()..sort();
  for (final String name in scriptNames) {
    final Script? script = resources.getScript(name);
    if (script != null) {
      feed(<Object?>['scripts', name, script.src]);
    }
  }

  return sha256.convert(bytes).toString();
}
