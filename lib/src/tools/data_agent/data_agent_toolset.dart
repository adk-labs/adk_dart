/// Toolset that exposes Data Agent APIs through Google tools.
library;

import '../../agents/readonly_context.dart';
import '../../features/_feature_registry.dart';
import '../../models/llm_request.dart';
import '../base_tool.dart';
import '../base_toolset.dart';
import '../google_tool.dart';
import 'config.dart';
import 'credentials.dart';
import 'data_agent_tool.dart' as data_agent_tool;

/// Toolset that exposes Data Agent capabilities as tools.
class DataAgentToolset extends BaseToolset {
  /// Creates a Data Agent toolset with optional credential and tool settings.
  DataAgentToolset({
    super.toolFilter,
    DataAgentCredentialsConfig? credentialsConfig,
    DataAgentToolConfig? dataAgentToolConfig,
  }) : _credentialsConfig = credentialsConfig,
       _toolSettings = dataAgentToolConfig ?? DataAgentToolConfig();

  final DataAgentCredentialsConfig? _credentialsConfig;
  final DataAgentToolConfig _toolSettings;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    isFeatureEnabled(FeatureName.dataAgentToolset);

    final List<GoogleTool> allTools = <GoogleTool>[
      GoogleTool(
        func: data_agent_tool.listAccessibleDataAgents,
        name: 'list_accessible_data_agents',
        description:
            'List accessible Gemini Data Analytics data agents in a project.',
        declaration: _daDecl(
          name: 'list_accessible_data_agents',
          description:
              'List accessible Gemini Data Analytics data agents in a project.',
          properties: <String, Object?>{
            'project_id': _daStr('The Google Cloud project ID.'),
            'location': _daStr('Optional Google Cloud location.'),
            'page_size': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum number of data agents per page.',
            },
            'page_token': _daStr('Optional page token for manual pagination.'),
          },
          required: <String>['project_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: data_agent_tool.getDataAgentInfo,
        name: 'get_data_agent_info',
        description: 'Get metadata information for a specific data agent.',
        declaration: _daDecl(
          name: 'get_data_agent_info',
          description: 'Get metadata information for a specific data agent.',
          properties: <String, Object?>{
            'data_agent_name': _daStr(
              'Full resource name: projects/{project}/locations/{location}/dataAgents/{agent}.',
            ),
          },
          required: <String>['data_agent_name'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: data_agent_tool.askDataAgent,
        name: 'ask_data_agent',
        description: 'Ask a natural-language question to a data agent.',
        declaration: _daDecl(
          name: 'ask_data_agent',
          description: 'Ask a natural-language question to a data agent.',
          properties: <String, Object?>{
            'data_agent_name': _daStr(
              'Full resource name: projects/{project}/locations/{location}/dataAgents/{agent}.',
            ),
            'query': _daStr('The natural-language query to send.'),
          },
          required: <String>['data_agent_name', 'query'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      if (_toolSettings.enableDataAgentModification) ...<GoogleTool>[
        GoogleTool(
          func: data_agent_tool.createDataAgent,
          name: 'create_data_agent',
          description: 'Create a new Gemini Data Analytics data agent.',
          declaration: _daDecl(
            name: 'create_data_agent',
            description: 'Create a new Gemini Data Analytics data agent.',
            properties: <String, Object?>{
              'project_id': _daStr('The Google Cloud project ID.'),
              'display_name': _daStr('Display name for the data agent.'),
              'description': _daStr('Optional description for the data agent.'),
              'data_source': <String, Object?>{
                'type': 'object',
                'description': 'Optional data source configuration.',
              },
              'location': _daStr('Optional Google Cloud location.'),
            },
            required: <String>['project_id', 'display_name'],
          ),
          credentialsConfig: _credentialsConfig,
          toolSettings: _toolSettings,
        ),
        GoogleTool(
          func: data_agent_tool.deleteDataAgent,
          name: 'delete_data_agent',
          description: 'Delete an existing Gemini Data Analytics data agent.',
          declaration: _daDecl(
            name: 'delete_data_agent',
            description:
                'Delete an existing Gemini Data Analytics data agent.',
            properties: <String, Object?>{
              'data_agent_name': _daStr(
                'Full resource name: projects/{project}/locations/{location}/dataAgents/{agent}.',
              ),
            },
            required: <String>['data_agent_name'],
          ),
          credentialsConfig: _credentialsConfig,
          toolSettings: _toolSettings,
        ),
        GoogleTool(
          func: data_agent_tool.updateDataAgent,
          name: 'update_data_agent',
          description: 'Update an existing Gemini Data Analytics data agent.',
          declaration: _daDecl(
            name: 'update_data_agent',
            description:
                'Update an existing Gemini Data Analytics data agent.',
            properties: <String, Object?>{
              'data_agent_name': _daStr(
                'Full resource name: projects/{project}/locations/{location}/dataAgents/{agent}.',
              ),
              'agent_config': _daStr(
                'JSON string or object of updated agent configuration fields.',
              ),
              'update_mask': _daStr(
                'Comma-separated list of fields to update (e.g. "displayName,description").',
              ),
            },
            required: <String>[
              'data_agent_name',
              'agent_config',
              'update_mask',
            ],
          ),
          credentialsConfig: _credentialsConfig,
          toolSettings: _toolSettings,
        ),
      ],
    ];

    return allTools
        .where((GoogleTool tool) => isToolSelected(tool, readonlyContext))
        .toList();
  }

  @override
  Future<void> close() async {}
}

FunctionDeclaration _daDecl({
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

Map<String, Object?> _daStr(String description) => <String, Object?>{
  'type': 'string',
  'description': description,
};
