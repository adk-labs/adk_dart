/// Toolset that exposes BigQuery operations through Google tools.
library;

import '../../agents/readonly_context.dart';
import '../../features/_feature_registry.dart';
import '../../models/llm_request.dart';
import '../base_tool.dart';
import '../base_toolset.dart';
import '_bigquery_tool.dart';
import 'bigquery_credentials.dart';
import 'bigquery_skill.dart';
import 'config.dart';
import 'data_insights_tool.dart' as data_insights_tool;
import 'metadata_tool.dart' as metadata_tool;
import 'query_tool.dart' as query_tool;
import 'search_tool.dart' as search_tool;

/// Toolset that exposes BigQuery query, metadata, and insights tools.
///
/// Pair with [getBigQuerySkill] (for example via `SkillToolset`) to equip
/// agents with BigQuery AI/ML and Graph (GQL) SQL generation skills.
class BigQueryToolset extends BaseToolset {
  /// Creates a BigQuery toolset with optional credential and tool settings.
  BigQueryToolset({
    super.toolFilter,
    BigQueryCredentialsConfig? credentialsConfig,
    BigQueryToolConfig? bigqueryToolConfig,
  }) : _credentialsConfig = credentialsConfig,
       _toolSettings = bigqueryToolConfig ?? BigQueryToolConfig();

  final BigQueryCredentialsConfig? _credentialsConfig;
  final BigQueryToolConfig _toolSettings;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    isFeatureEnabled(FeatureName.bigQueryToolset);

    final List<BigQueryTool> allTools = <BigQueryTool>[
      BigQueryTool(
        func: metadata_tool.getDatasetInfo,
        name: 'get_dataset_info',
        description: 'Get metadata information about a BigQuery dataset.',
        declaration: _decl(
          name: 'get_dataset_info',
          description: 'Get metadata information about a BigQuery dataset.',
          properties: <String, Object?>{
            'project_id': _strProp('The Google Cloud project ID.'),
            'dataset_id': _strProp('The BigQuery dataset ID.'),
          },
          required: <String>['project_id', 'dataset_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: metadata_tool.getTableInfo,
        name: 'get_table_info',
        description:
            'Get metadata information about a BigQuery table including schema.',
        declaration: _decl(
          name: 'get_table_info',
          description:
              'Get metadata information about a BigQuery table including schema.',
          properties: <String, Object?>{
            'project_id': _strProp('The Google Cloud project ID.'),
            'dataset_id': _strProp('The BigQuery dataset ID.'),
            'table_id': _strProp('The BigQuery table ID.'),
          },
          required: <String>['project_id', 'dataset_id', 'table_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: metadata_tool.listDatasetIds,
        name: 'list_dataset_ids',
        description: 'List BigQuery dataset IDs in a Google Cloud project.',
        declaration: _decl(
          name: 'list_dataset_ids',
          description: 'List BigQuery dataset IDs in a Google Cloud project.',
          properties: <String, Object?>{
            'project_id': _strProp('The Google Cloud project ID.'),
          },
          required: <String>['project_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: metadata_tool.listTableIds,
        name: 'list_table_ids',
        description: 'List BigQuery table IDs in a dataset.',
        declaration: _decl(
          name: 'list_table_ids',
          description: 'List BigQuery table IDs in a dataset.',
          properties: <String, Object?>{
            'project_id': _strProp('The Google Cloud project ID.'),
            'dataset_id': _strProp('The BigQuery dataset ID.'),
          },
          required: <String>['project_id', 'dataset_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: metadata_tool.getJobInfo,
        name: 'get_job_info',
        description: 'Get metadata information about a BigQuery job.',
        declaration: _decl(
          name: 'get_job_info',
          description: 'Get metadata information about a BigQuery job.',
          properties: <String, Object?>{
            'project_id': _strProp('The Google Cloud project ID.'),
            'job_id': _strProp('The BigQuery job ID.'),
          },
          required: <String>['project_id', 'job_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: query_tool.getExecuteSql(_toolSettings),
        name: 'execute_sql',
        description: 'Run a SQL query in BigQuery and return the result rows.',
        declaration: _decl(
          name: 'execute_sql',
          description:
              'Run a SQL query in BigQuery and return the result rows.',
          properties: <String, Object?>{
            'project_id': _strProp(
              'The GCP project ID in which the query should be executed.',
            ),
            'query': _strProp('The BigQuery SQL query to execute.'),
            'dry_run': <String, Object?>{
              'type': 'boolean',
              'description':
                  'If true, dry run the query without executing it.',
            },
          },
          required: <String>['project_id', 'query'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: query_tool.forecast,
        name: 'forecast',
        description:
            'Run a BigQuery AI time series forecast using AI.FORECAST.',
        declaration: _decl(
          name: 'forecast',
          description:
              'Run a BigQuery AI time series forecast using AI.FORECAST.',
          properties: <String, Object?>{
            'project_id': _strProp('The GCP project ID.'),
            'history_data': _strProp(
              'The table ID or SQL query containing historical time series data.',
            ),
            'timestamp_col': _strProp('The timestamp column name.'),
            'data_col': _strProp('The numeric data column to forecast.'),
            'horizon': <String, Object?>{
              'type': 'integer',
              'description': 'Number of future time steps to forecast.',
            },
            'id_cols': _strArrayProp(
              'Optional list of series identifier column names.',
            ),
          },
          required: <String>[
            'project_id',
            'history_data',
            'timestamp_col',
            'data_col',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: query_tool.analyzeContribution,
        name: 'analyze_contribution',
        description:
            'Run BigQuery ML contribution analysis to explain metric changes.',
        declaration: _decl(
          name: 'analyze_contribution',
          description:
              'Run BigQuery ML contribution analysis to explain metric changes.',
          properties: <String, Object?>{
            'project_id': _strProp('The GCP project ID.'),
            'input_data': _strProp(
              'The table ID or SQL query containing test and control data.',
            ),
            'contribution_metric': _strProp(
              'The contribution metric expression (for example SUM(revenue)).',
            ),
            'dimension_id_cols': _strArrayProp(
              'List of dimension column names to analyze.',
            ),
            'is_test_col': _strProp(
              'Boolean column distinguishing test from control rows.',
            ),
            'top_k_insights': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum number of insights to return.',
            },
            'pruning_method': _strProp(
              'Pruning method: NO_PRUNING or PRUNE_REDUNDANT_INSIGHTS.',
            ),
          },
          required: <String>[
            'project_id',
            'input_data',
            'contribution_metric',
            'dimension_id_cols',
            'is_test_col',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: query_tool.detectAnomalies,
        name: 'detect_anomalies',
        description:
            'Detect anomalies in time series data using BigQuery ML ARIMA_PLUS.',
        declaration: _decl(
          name: 'detect_anomalies',
          description:
              'Detect anomalies in time series data using BigQuery ML ARIMA_PLUS.',
          properties: <String, Object?>{
            'project_id': _strProp('The GCP project ID.'),
            'history_data': _strProp(
              'The table ID or SQL query containing historical time series data.',
            ),
            'times_series_timestamp_col': _strProp(
              'The timestamp column name.',
            ),
            'times_series_data_col': _strProp('The data value column name.'),
            'horizon': <String, Object?>{
              'type': 'integer',
              'description': 'Forecast horizon used by the ARIMA_PLUS model.',
            },
            'target_data': _strProp(
              'Optional table ID or SQL query of target data to evaluate.',
            ),
            'times_series_id_cols': _strArrayProp(
              'Optional list of time series identifier column names.',
            ),
            'anomaly_prob_threshold': <String, Object?>{
              'type': 'number',
              'description': 'Anomaly probability threshold (0 to 1).',
            },
          },
          required: <String>[
            'project_id',
            'history_data',
            'times_series_timestamp_col',
            'times_series_data_col',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: data_insights_tool.askDataInsights,
        name: 'ask_data_insights',
        description:
            'Ask natural-language data questions over BigQuery tables using Data Insights.',
        declaration: _decl(
          name: 'ask_data_insights',
          description:
              'Ask natural-language data questions over BigQuery tables using Data Insights.',
          properties: <String, Object?>{
            'project_id': _strProp('The GCP project ID.'),
            'user_query_with_context': _strProp(
              'The user question with relevant context.',
            ),
            'table_references': <String, Object?>{
              'type': 'array',
              'description': 'List of BigQuery table references to query.',
              'items': <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'project_id': _strProp('Table GCP project ID.'),
                  'dataset_id': _strProp('Table dataset ID.'),
                  'table_id': _strProp('Table ID.'),
                },
                'required': <String>['project_id', 'dataset_id', 'table_id'],
              },
            },
          },
          required: <String>[
            'project_id',
            'user_query_with_context',
            'table_references',
          ],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
      BigQueryTool(
        func: search_tool.searchCatalog,
        name: 'search_catalog',
        description:
            'Search BigQuery tables and datasets in Dataplex Catalog.',
        declaration: _decl(
          name: 'search_catalog',
          description:
              'Search BigQuery tables and datasets in Dataplex Catalog.',
          properties: <String, Object?>{
            'prompt': _strProp('Natural language or keyword search query.'),
            'project_id': _strProp('The GCP project ID.'),
            'location': _strProp('Optional Dataplex search location.'),
            'page_size': <String, Object?>{
              'type': 'integer',
              'description': 'Maximum number of catalog entries to return.',
            },
            'project_ids_filter': _strArrayProp(
              'Optional list of project IDs to filter by.',
            ),
            'dataset_ids_filter': _strArrayProp(
              'Optional list of dataset IDs to filter by.',
            ),
            'types_filter': _strArrayProp(
              'Optional list of entry types to filter by.',
            ),
          },
          required: <String>['prompt', 'project_id'],
        ),
        credentialsConfig: _credentialsConfig,
        toolSettings: _toolSettings,
      ),
    ];

    return allTools
        .where((BigQueryTool tool) => isToolSelected(tool, readonlyContext))
        .toList(growable: false);
  }

  @override
  Future<void> close() async {}
}

FunctionDeclaration _decl({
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

Map<String, Object?> _strProp(String description) => <String, Object?>{
  'type': 'string',
  'description': description,
};

Map<String, Object?> _strArrayProp(String description) => <String, Object?>{
  'type': 'array',
  'description': description,
  'items': <String, Object?>{'type': 'string'},
};
