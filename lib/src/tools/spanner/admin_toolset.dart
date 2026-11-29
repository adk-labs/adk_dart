/// Toolset exposing experimental Spanner admin tools.
library;

import '../../agents/readonly_context.dart';
import '../../features/_feature_registry.dart';
import '../../models/llm_request.dart';
import '../base_tool.dart';
import '../base_toolset.dart';
import '../google_tool.dart';
import 'admin_tool.dart' as admin_tool;
import 'settings.dart';
import 'spanner_credentials.dart';
import 'spanner_toolset.dart';

/// Experimental toolset for Spanner admin operations.
class SpannerAdminToolset extends BaseToolset {
  /// Creates a Spanner admin toolset.
  SpannerAdminToolset({
    super.toolFilter,
    SpannerCredentialsConfig? credentialsConfig,
    SpannerToolSettings? spannerToolSettings,
  }) : _credentialsConfig = credentialsConfig,
       _toolSettings = spannerToolSettings ?? SpannerToolSettings(),
       super(toolNamePrefix: defaultSpannerToolNamePrefix);

  final SpannerCredentialsConfig? _credentialsConfig;
  final SpannerToolSettings _toolSettings;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    isFeatureEnabled(FeatureName.spannerAdminToolset);

    final List<GoogleTool> allTools = <GoogleTool>[
      GoogleTool(
        func: admin_tool.listInstances,
        name: 'list_instances',
        description: 'List Spanner instance IDs in a Google Cloud project.',
        declaration: _saDecl(
          name: 'list_instances',
          description: 'List Spanner instance IDs in a Google Cloud project.',
          properties: <String, Object?>{
            'project_id': _saStr('The Google Cloud project ID.'),
          },
          required: <String>['project_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: admin_tool.getInstance,
        name: 'get_instance',
        description: 'Get details for a Cloud Spanner instance.',
        declaration: _saDecl(
          name: 'get_instance',
          description: 'Get details for a Cloud Spanner instance.',
          properties: <String, Object?>{
            'project_id': _saStr('The Google Cloud project ID.'),
            'instance_id': _saStr('The Spanner instance ID.'),
          },
          required: <String>['project_id', 'instance_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: admin_tool.createDatabase,
        name: 'create_database',
        description: 'Create a new database in a Cloud Spanner instance.',
        declaration: _saDecl(
          name: 'create_database',
          description: 'Create a new database in a Cloud Spanner instance.',
          properties: <String, Object?>{
            'project_id': _saStr('The Google Cloud project ID.'),
            'instance_id': _saStr('The Spanner instance ID.'),
            'database_id': _saStr('The Spanner database ID to create.'),
          },
          required: <String>['project_id', 'instance_id', 'database_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: admin_tool.listDatabases,
        name: 'list_databases',
        description: 'List database IDs in a Cloud Spanner instance.',
        declaration: _saDecl(
          name: 'list_databases',
          description: 'List database IDs in a Cloud Spanner instance.',
          properties: <String, Object?>{
            'project_id': _saStr('The Google Cloud project ID.'),
            'instance_id': _saStr('The Spanner instance ID.'),
          },
          required: <String>['project_id', 'instance_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: admin_tool.createInstance,
        name: 'create_instance',
        description: 'Create a new Cloud Spanner instance.',
        declaration: _saDecl(
          name: 'create_instance',
          description: 'Create a new Cloud Spanner instance.',
          properties: <String, Object?>{
            'project_id': _saStr('The Google Cloud project ID.'),
            'instance_id': _saStr('The Spanner instance ID to create.'),
            'config_id': _saStr('The Spanner instance config ID.'),
            'display_name': _saStr('Human-readable display name.'),
            'nodes': <String, Object?>{
              'type': 'integer',
              'description': 'Number of nodes allocated to the instance.',
            },
          },
          required: <String>[
            'project_id',
            'instance_id',
            'config_id',
            'display_name',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: admin_tool.listInstanceConfigs,
        name: 'list_instance_configs',
        description: 'List Spanner instance config IDs in a project.',
        declaration: _saDecl(
          name: 'list_instance_configs',
          description: 'List Spanner instance config IDs in a project.',
          properties: <String, Object?>{
            'project_id': _saStr('The Google Cloud project ID.'),
          },
          required: <String>['project_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: admin_tool.getInstanceConfig,
        name: 'get_instance_config',
        description: 'Get details for a Spanner instance config.',
        declaration: _saDecl(
          name: 'get_instance_config',
          description: 'Get details for a Spanner instance config.',
          properties: <String, Object?>{
            'project_id': _saStr('The Google Cloud project ID.'),
            'config_id': _saStr('The Spanner instance config ID.'),
          },
          required: <String>['project_id', 'config_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
    ];

    return allTools
        .where((GoogleTool tool) => isToolSelected(tool, readonlyContext))
        .toList(growable: false);
  }

  @override
  Future<void> close() async {}
}

FunctionDeclaration _saDecl({
  required String name,
  required String description,
  required Map<String, Object?> properties,
  required List<String> required,
}) {
  return FunctionDeclaration(
    name: name,
    description: description,
    parameters: <String, Object?>{
      'type': 'object',
      'properties': properties,
      if (required.isNotEmpty) 'required': required,
    },
  );
}

Map<String, Object?> _saStr(String description) => <String, Object?>{
  'type': 'string',
  'description': description,
};
