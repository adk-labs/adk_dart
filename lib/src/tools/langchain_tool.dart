/// LangChain adapter tool and configuration models.
library;

import '../models/llm_request.dart';
import 'function_tool.dart';
import 'tool_configs.dart';
import 'tool_context.dart';

/// Resolves a LangChain tool path to an executable function.
typedef LangchainToolResolver = Function Function(String toolPath);

/// Resolves an optional JSON schema for a LangChain tool runner.
typedef LangchainSchemaResolver =
    Map<String, dynamic>? Function(Function toolRunner);

/// Resolves an optional metadata string (name or description) for a LangChain
/// tool runner.
typedef LangchainMetadataResolver = String? Function(Function toolRunner);

/// Configuration model for [LangchainTool].
class LangchainToolConfig extends BaseToolConfig {
  /// Creates a LangChain tool configuration.
  LangchainToolConfig({
    required this.tool,
    this.name = '',
    this.description = '',
    super.extras,
  });

  /// Path used by the resolver to locate the LangChain tool.
  final String tool;

  /// Optional override name for the ADK tool.
  final String name;

  /// Optional description for the ADK tool.
  final String description;
}

/// Adapter that exposes LangChain tools through ADK [FunctionTool].
class LangchainTool extends FunctionTool {
  /// Creates a LangChain tool adapter.
  ///
  /// Empty [name] or [description] strings are treated as omitted and fall back
  /// to [toolName] / [toolDescription] (or the default `'langchain_tool'` /
  /// `''`).
  LangchainTool({
    required Function toolRunner,
    String? name,
    String? description,
    String? toolName,
    String? toolDescription,
    Map<String, dynamic>? parametersJsonSchema,
    this.returnDirect = false,
  }) : _parametersJsonSchema = parametersJsonSchema,
       super(
         func: toolRunner,
         name: _firstNonEmpty(name, toolName) ?? 'langchain_tool',
         description: _firstNonEmpty(description, toolDescription) ?? '',
       );

  /// Whether tool execution should set `skipSummarization = true` on
  /// `toolContext.actions`.
  final bool returnDirect;

  static String? _firstNonEmpty(String? primary, String? fallback) {
    if (primary != null && primary.isNotEmpty) {
      return primary;
    }
    if (fallback != null && fallback.isNotEmpty) {
      return fallback;
    }
    return null;
  }

  final Map<String, dynamic>? _parametersJsonSchema;

  /// Removes `run_manager` arg before invoking the wrapped tool function.
  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    final Map<String, dynamic> sanitized = Map<String, dynamic>.from(args);
    sanitized.remove('run_manager');
    final Object? result = await super.run(
      args: sanitized,
      toolContext: toolContext,
    );
    if (returnDirect) {
      toolContext.actions.skipSummarization = true;
    }
    return result;
  }

  /// Returns the configured schema override when available, with `run_manager`
  /// stripped from `properties` and `required`.
  @override
  FunctionDeclaration? getDeclaration() {
    final FunctionDeclaration? base = _parametersJsonSchema != null
        ? FunctionDeclaration(
            name: name,
            description: description,
            parameters: Map<String, dynamic>.from(_parametersJsonSchema),
          )
        : super.getDeclaration();
    if (base == null) {
      return null;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      base.parameters,
    );
    final Object? props = params['properties'];
    if (props is Map) {
      final Map<String, dynamic> updatedProps = Map<String, dynamic>.from(
        props.map((Object? k, Object? v) => MapEntry('$k', v)),
      )..remove('run_manager');
      params['properties'] = updatedProps;
    }
    final Object? req = params['required'];
    if (req is List) {
      params['required'] = req
          .where((Object? item) => '$item' != 'run_manager')
          .toList();
    }
    return FunctionDeclaration(
      name: base.name,
      description: base.description,
      parameters: params,
      response: base.response,
    );
  }

  /// Resolves the callable runner for a LangChain tool descriptor, matching
  /// Python's `LangchainTool` (`func ?? coroutine` for plain/structured tools
  /// that do not override `_run`).
  static Function resolveToolRunner({
    Function? func,
    Function? coroutine,
    Function? run,
    bool isStructuredOrPlainTool = true,
    bool isStructuredTool = false,
    bool overridesRun = false,
  }) {
    if (isStructuredTool || (isStructuredOrPlainTool && !overridesRun)) {
      final Function? selected = func ?? coroutine;
      if (selected != null) {
        return selected;
      }
      throw ArgumentError(
        'This is not supported. A StructuredTool or Tool must have a func, '
        'a coroutine, or a subclass that overrides _run.',
      );
    }
    final Function? fallback = run ?? func ?? coroutine;
    if (fallback == null) {
      throw ArgumentError(
        'This is not supported. A StructuredTool or Tool must have a func, '
        'a coroutine, or a subclass that overrides _run.',
      );
    }
    return fallback;
  }

  /// Builds a [LangchainTool] from a tool descriptor's [func], [coroutine],
  /// and [run] handlers.
  factory LangchainTool.fromToolDescriptor({
    Function? func,
    Function? coroutine,
    Function? run,
    bool isStructuredOrPlainTool = true,
    bool isStructuredTool = false,
    bool overridesRun = false,
    String? name,
    String? description,
    String? toolName,
    String? toolDescription,
    Map<String, dynamic>? parametersJsonSchema,
    bool returnDirect = false,
  }) {
    return LangchainTool(
      toolRunner: resolveToolRunner(
        func: func,
        coroutine: coroutine,
        run: run,
        isStructuredOrPlainTool: isStructuredOrPlainTool,
        isStructuredTool: isStructuredTool,
        overridesRun: overridesRun,
      ),
      name: name,
      description: description,
      toolName: toolName,
      toolDescription: toolDescription,
      parametersJsonSchema: parametersJsonSchema,
      returnDirect: returnDirect,
    );
  }

  /// Builds a [LangchainTool] from serialized config values.
  static LangchainTool fromConfig(
    ToolArgsConfig config, {
    required LangchainToolResolver resolveTool,
    LangchainSchemaResolver? resolveSchema,
    LangchainMetadataResolver? resolveName,
    LangchainMetadataResolver? resolveDescription,
  }) {
    final String? toolPath = config['tool'] as String?;
    if (toolPath == null || toolPath.isEmpty) {
      throw ArgumentError(
        'LangchainTool config must contain non-empty `tool` path.',
      );
    }
    final String? name = config['name'] as String?;
    final String? description = config['description'] as String?;
    final Function runner = resolveTool(toolPath);
    return LangchainTool(
      toolRunner: runner,
      name: (name?.isNotEmpty ?? false) ? name : null,
      description: (description?.isNotEmpty ?? false) ? description : null,
      toolName: resolveName?.call(runner),
      toolDescription: resolveDescription?.call(runner),
      parametersJsonSchema: resolveSchema?.call(runner),
    );
  }
}
