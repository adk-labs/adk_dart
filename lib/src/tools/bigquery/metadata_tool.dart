/// BigQuery metadata query helpers used by tool handlers.
library;

import 'client.dart';
import 'config.dart';

const BigQueryRequestOptions _defaultMetadataRequestOptions =
    BigQueryRequestOptions(
      timeout: defaultBigQueryMetadataTimeout,
      retryDeadline: defaultBigQueryMetadataRetryDeadline,
    );

/// Lists dataset ids available in [projectId].
Future<Object> listDatasetIds({
  required String projectId,
  required Object credentials,
  required Object settings,
}) async {
  try {
    final BigQueryToolConfig toolSettings = BigQueryToolConfig.fromObject(
      settings,
    );
    final BigQueryClient bqClient = getBigQueryClient(
      project: projectId,
      credentials: credentials,
      location: toolSettings.location,
      userAgent: <String?>[
        toolSettings.applicationName,
        'list_dataset_ids',
      ].whereType<String>(),
    );

    final Iterable<BigQueryDatasetListItem> datasets =
        await runWithBigQueryRequestOptions(
          _defaultMetadataRequestOptions,
          () => bqClient.listDatasets(projectId),
        );
    return datasets
        .map((BigQueryDatasetListItem dataset) => dataset.datasetId)
        .toList(growable: false);
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Returns dataset metadata for [datasetId].
Future<Map<String, Object?>> getDatasetInfo({
  required String projectId,
  required String datasetId,
  required Object credentials,
  required Object settings,
}) async {
  try {
    final BigQueryToolConfig toolSettings = BigQueryToolConfig.fromObject(
      settings,
    );
    final BigQueryClient bqClient = getBigQueryClient(
      project: projectId,
      credentials: credentials,
      location: toolSettings.location,
      userAgent: <String?>[
        toolSettings.applicationName,
        'get_dataset_info',
      ].whereType<String>(),
    );

    final BigQueryResourceInfo datasetInfo =
        await runWithBigQueryRequestOptions(
          _defaultMetadataRequestOptions,
          () => bqClient.getDataset(
            BigQueryDatasetReference(
              projectId: projectId,
              datasetId: datasetId,
            ),
          ),
        );
    return datasetInfo.toApiRepr();
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Lists table ids in [datasetId].
Future<Object> listTableIds({
  required String projectId,
  required String datasetId,
  required Object credentials,
  required Object settings,
}) async {
  try {
    final BigQueryToolConfig toolSettings = BigQueryToolConfig.fromObject(
      settings,
    );
    final BigQueryClient bqClient = getBigQueryClient(
      project: projectId,
      credentials: credentials,
      location: toolSettings.location,
      userAgent: <String?>[
        toolSettings.applicationName,
        'list_table_ids',
      ].whereType<String>(),
    );

    final Iterable<BigQueryTableListItem> tables =
        await runWithBigQueryRequestOptions(
          _defaultMetadataRequestOptions,
          () => bqClient.listTables(
            BigQueryDatasetReference(
              projectId: projectId,
              datasetId: datasetId,
            ),
          ),
        );
    return tables
        .map((BigQueryTableListItem table) => table.tableId)
        .toList(growable: false);
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Returns table metadata for [tableId].
Future<Map<String, Object?>> getTableInfo({
  required String projectId,
  required String datasetId,
  required String tableId,
  required Object credentials,
  required Object settings,
}) async {
  try {
    final BigQueryToolConfig toolSettings = BigQueryToolConfig.fromObject(
      settings,
    );
    final BigQueryClient bqClient = getBigQueryClient(
      project: projectId,
      credentials: credentials,
      location: toolSettings.location,
      userAgent: <String?>[
        toolSettings.applicationName,
        'get_table_info',
      ].whereType<String>(),
    );

    final BigQueryResourceInfo tableInfo = await runWithBigQueryRequestOptions(
      _defaultMetadataRequestOptions,
      () => bqClient.getTable(
        BigQueryTableReference(
          dataset: BigQueryDatasetReference(
            projectId: projectId,
            datasetId: datasetId,
          ),
          tableId: tableId,
        ),
      ),
    );
    return tableInfo.toApiRepr();
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Returns job metadata for [jobId].
Future<Map<String, Object?>> getJobInfo({
  required String projectId,
  required String jobId,
  required Object credentials,
  required Object settings,
}) async {
  try {
    final BigQueryToolConfig toolSettings = BigQueryToolConfig.fromObject(
      settings,
    );
    final BigQueryClient bqClient = getBigQueryClient(
      project: projectId,
      credentials: credentials,
      location: toolSettings.location,
      userAgent: <String?>[
        toolSettings.applicationName,
        'get_job_info',
      ].whereType<String>(),
    );

    final BigQueryJobInfo jobInfo = await runWithBigQueryRequestOptions(
      _defaultMetadataRequestOptions,
      () => bqClient.getJob(jobId),
    );
    return jobInfo.properties;
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}
