/// BigQuery tool wrapper that applies default project and dataset IDs.
library;

import '../../models/llm_request.dart';
import '../google_tool.dart';
import '../tool_context.dart';
import 'config.dart';

const Map<String, String> _snakeToCamelDefaults = <String, String>{
  'project_id': 'projectId',
  'dataset_id': 'datasetId',
};

/// A [GoogleTool] that applies `defaultProjectId` and `defaultDatasetId` from
/// [BigQueryToolConfig] when the model omits them.
class BigQueryTool extends GoogleTool {
  /// Creates a BigQuery tool wrapper.
  BigQueryTool({
    required super.func,
    super.credentialsConfig,
    BigQueryToolConfig? toolSettings,
    super.name,
    super.description,
    super.requireConfirmation,
    super.declaration,
  }) : _argDefaults = _resolveDefaults(toolSettings, declaration),
       super(toolSettings: toolSettings);

  final Map<String, String> _argDefaults;

  static Map<String, String> _resolveDefaults(
    BigQueryToolConfig? settings,
    FunctionDeclaration? declaration,
  ) {
    if (settings == null || declaration == null) {
      return const <String, String>{};
    }
    final Object? rawProps = declaration.parameters['properties'];
    if (rawProps is! Map) {
      return const <String, String>{};
    }
    final Map<String, String> defaults = <String, String>{};
    if (settings.defaultProjectId != null &&
        settings.defaultProjectId!.isNotEmpty &&
        rawProps.containsKey('project_id')) {
      defaults['project_id'] = settings.defaultProjectId!;
    }
    if (settings.defaultDatasetId != null &&
        settings.defaultDatasetId!.isNotEmpty &&
        rawProps.containsKey('dataset_id')) {
      defaults['dataset_id'] = settings.defaultDatasetId!;
    }
    return defaults;
  }

  @override
  FunctionDeclaration? getDeclaration() {
    final FunctionDeclaration? declaration = super.getDeclaration();
    if (declaration == null || _argDefaults.isEmpty) {
      return declaration;
    }

    final Map<String, dynamic> params = Map<String, dynamic>.from(
      declaration.parameters,
    );
    final Object? rawProps = params['properties'];
    if (rawProps is Map) {
      final Map<String, dynamic> updatedProps = Map<String, dynamic>.from(
        rawProps,
      );
      for (final MapEntry<String, String> entry in _argDefaults.entries) {
        final Object? propSchema = updatedProps[entry.key];
        if (propSchema is Map) {
          final Map<String, dynamic> schemaCopy = Map<String, dynamic>.from(
            propSchema,
          );
          final String? existing = schemaCopy['description'] as String?;
          final String sentence =
              "Defaults to '${entry.value}' when not provided.";
          schemaCopy['description'] = existing == null || existing.isEmpty
              ? sentence
              : '$existing $sentence';
          updatedProps[entry.key] = schemaCopy;
        }
      }
      params['properties'] = updatedProps;
    }

    final Object? rawRequired = params['required'];
    if (rawRequired is List) {
      final List<String> filtered = rawRequired
          .map((Object? item) => '$item')
          .where((String name) => !_argDefaults.containsKey(name))
          .toList(growable: false);
      if (filtered.isEmpty) {
        params.remove('required');
      } else {
        params['required'] = filtered;
      }
    }

    return declaration.copyWith(parameters: params);
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) {
    if (_argDefaults.isEmpty) {
      return super.run(args: args, toolContext: toolContext);
    }
    final Map<String, dynamic> effectiveArgs = Map<String, dynamic>.from(args);
    for (final MapEntry<String, String> entry in _argDefaults.entries) {
      final String snakeKey = entry.key;
      final String camelKey = _snakeToCamelDefaults[snakeKey] ?? snakeKey;
      final bool hasSnake =
          effectiveArgs.containsKey(snakeKey) &&
          effectiveArgs[snakeKey] != null;
      final bool hasCamel =
          effectiveArgs.containsKey(camelKey) &&
          effectiveArgs[camelKey] != null;
      if (!hasSnake && !hasCamel) {
        effectiveArgs[snakeKey] = entry.value;
      }
    }
    return super.run(args: effectiveArgs, toolContext: toolContext);
  }
}
