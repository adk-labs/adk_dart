/// Toolset exposing Spanner metadata, query, and search tools.
library;

import '../../agents/readonly_context.dart';
import '../../features/_feature_registry.dart';
import '../../models/llm_request.dart';
import '../base_tool.dart';
import '../base_toolset.dart';
import '../google_tool.dart';
import 'metadata_tool.dart' as metadata_tool;
import 'query_tool.dart' as query_tool;
import 'search_tool.dart' as search_tool;
import 'settings.dart';
import 'spanner_credentials.dart';

/// The default prefix used to namespace Spanner tool names.
const String defaultSpannerToolNamePrefix = 'spanner';

/// A [BaseToolset] that exposes Spanner metadata, query, and search tools.
class SpannerToolset extends BaseToolset {
  /// Creates a Spanner toolset with optional credentials and feature settings.
  SpannerToolset({
    super.toolFilter,
    SpannerCredentialsConfig? credentialsConfig,
    SpannerToolSettings? spannerToolSettings,
  }) : _credentialsConfig = credentialsConfig,
       _toolSettings = spannerToolSettings ?? SpannerToolSettings(),
       super(toolNamePrefix: defaultSpannerToolNamePrefix);

  final SpannerCredentialsConfig? _credentialsConfig;
  final SpannerToolSettings _toolSettings;

  /// Returns enabled Spanner tools filtered by [readonlyContext].
  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    isFeatureEnabled(FeatureName.spannerToolset);

    final List<GoogleTool> allTools = <GoogleTool>[
      GoogleTool(
        func: metadata_tool.listTableNames,
        name: 'list_table_names',
        description: 'List table names in a Cloud Spanner database.',
        declaration: _spDecl(
          name: 'list_table_names',
          description: 'List table names in a Cloud Spanner database.',
          properties: <String, Object?>{
            'project_id': _spStr('The Google Cloud project ID.'),
            'instance_id': _spStr('The Spanner instance ID.'),
            'database_id': _spStr('The Spanner database ID.'),
            'named_schema': _spStr('Optional named schema to filter tables.'),
          },
          required: <String>['project_id', 'instance_id', 'database_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: metadata_tool.listTableIndexes,
        name: 'list_table_indexes',
        description: 'List indexes for a table in a Cloud Spanner database.',
        declaration: _spDecl(
          name: 'list_table_indexes',
          description:
              'List indexes for a table in a Cloud Spanner database.',
          properties: <String, Object?>{
            'project_id': _spStr('The Google Cloud project ID.'),
            'instance_id': _spStr('The Spanner instance ID.'),
            'database_id': _spStr('The Spanner database ID.'),
            'table_id': _spStr('The Spanner table ID.'),
          },
          required: <String>[
            'project_id',
            'instance_id',
            'database_id',
            'table_id',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: metadata_tool.listTableIndexColumns,
        name: 'list_table_index_columns',
        description:
            'List index columns for a table in a Cloud Spanner database.',
        declaration: _spDecl(
          name: 'list_table_index_columns',
          description:
              'List index columns for a table in a Cloud Spanner database.',
          properties: <String, Object?>{
            'project_id': _spStr('The Google Cloud project ID.'),
            'instance_id': _spStr('The Spanner instance ID.'),
            'database_id': _spStr('The Spanner database ID.'),
            'table_id': _spStr('The Spanner table ID.'),
          },
          required: <String>[
            'project_id',
            'instance_id',
            'database_id',
            'table_id',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: metadata_tool.listNamedSchemas,
        name: 'list_named_schemas',
        description: 'List named schemas in a Cloud Spanner database.',
        declaration: _spDecl(
          name: 'list_named_schemas',
          description: 'List named schemas in a Cloud Spanner database.',
          properties: <String, Object?>{
            'project_id': _spStr('The Google Cloud project ID.'),
            'instance_id': _spStr('The Spanner instance ID.'),
            'database_id': _spStr('The Spanner database ID.'),
          },
          required: <String>['project_id', 'instance_id', 'database_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      GoogleTool(
        func: metadata_tool.getTableSchema,
        name: 'get_table_schema',
        description:
            'Get schema details and metadata for a Cloud Spanner table.',
        declaration: _spDecl(
          name: 'get_table_schema',
          description:
              'Get schema details and metadata for a Cloud Spanner table.',
          properties: <String, Object?>{
            'project_id': _spStr('The Google Cloud project ID.'),
            'instance_id': _spStr('The Spanner instance ID.'),
            'database_id': _spStr('The Spanner database ID.'),
            'table_name': _spStr('The Spanner table name.'),
          },
          required: <String>[
            'project_id',
            'instance_id',
            'database_id',
            'table_name',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
    ];

    if (_toolSettings.capabilities.contains(Capabilities.dataRead)) {
      allTools.add(
        GoogleTool(
          func: query_tool.getExecuteSql(_toolSettings),
          name: 'execute_sql',
          description: 'Execute a SQL query against a Cloud Spanner database.',
          declaration: _spDecl(
            name: 'execute_sql',
            description:
                'Execute a SQL query against a Cloud Spanner database.',
            properties: <String, Object?>{
              'project_id': _spStr('The Google Cloud project ID.'),
              'instance_id': _spStr('The Spanner instance ID.'),
              'database_id': _spStr('The Spanner database ID.'),
              'query': _spStr('The SQL query to execute.'),
              'params': <String, Object?>{
                'type': 'object',
                'description': 'Optional query parameter values.',
              },
              'params_types': <String, Object?>{
                'type': 'object',
                'description': 'Optional query parameter types.',
              },
            },
            required: <String>[
              'project_id',
              'instance_id',
              'database_id',
              'query',
            ],
          ),
          credentialsConfig: _credentialsConfig,
          toolSettings: _toolSettings,
        ),
      );
      allTools.add(
        GoogleTool(
          func: search_tool.similaritySearch,
          name: 'similarity_search',
          description:
              'Perform vector similarity search on a Cloud Spanner table.',
          declaration: _spDecl(
            name: 'similarity_search',
            description:
                'Perform vector similarity search on a Cloud Spanner table.',
            properties: <String, Object?>{
              'project_id': _spStr('The Google Cloud project ID.'),
              'instance_id': _spStr('The Spanner instance ID.'),
              'database_id': _spStr('The Spanner database ID.'),
              'table_name': _spStr('The Spanner table name.'),
              'query': _spStr('The search query text.'),
              'embedding_column_to_search': _spStr(
                'The vector embedding column name.',
              ),
              'columns': <String, Object?>{
                'type': 'array',
                'description': 'Columns to return in the search results.',
                'items': <String, Object?>{'type': 'string'},
              },
              'embedding_options': <String, Object?>{
                'type': 'object',
                'description': 'Optional embedding model options.',
              },
              'additional_filter': _spStr('Optional SQL WHERE filter.'),
              'search_options': <String, Object?>{
                'type': 'object',
                'description': 'Optional search options (top_k, distance_type).',
              },
            },
            required: <String>[
              'project_id',
              'instance_id',
              'database_id',
              'table_name',
              'query',
              'embedding_column_to_search',
              'columns',
              'embedding_options',
            ],
          ),
          credentialsConfig: _credentialsConfig,
          toolSettings: _toolSettings,
        ),
      );
      if (_toolSettings.vectorStoreSettings != null) {
        allTools.add(
          GoogleTool(
            func: search_tool.vectorStoreSimilaritySearch,
            name: 'vector_store_similarity_search',
            description:
                'Perform vector similarity search using configured Spanner vector store settings.',
            declaration: _spDecl(
              name: 'vector_store_similarity_search',
              description:
                  'Perform vector similarity search using configured Spanner vector store settings.',
              properties: <String, Object?>{
                'query': _spStr('The search query text.'),
                'top_k': <String, Object?>{
                  'type': 'integer',
                  'description': 'Maximum number of results to return.',
                },
                'additional_filter': _spStr('Optional SQL WHERE filter.'),
              },
              required: <String>['query'],
            ),
            credentialsConfig: _credentialsConfig,
            toolSettings: _toolSettings,
          ),
        );
      }
    }

    return allTools
        .where((GoogleTool tool) => isToolSelected(tool, readonlyContext))
        .toList(growable: false);
  }

  /// Closes the toolset and releases any retained resources.
  @override
  Future<void> close() async {}
}

FunctionDeclaration _spDecl({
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

Map<String, Object?> _spStr(String description) => <String, Object?>{
  'type': 'string',
  'description': description,
};
