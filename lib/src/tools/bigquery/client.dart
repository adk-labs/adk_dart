/// BigQuery REST client models and request helpers.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../_google_access_token.dart';
import '../_google_auth_token.dart';
import '../../version.dart';

/// Default ADK user-agent string for BigQuery requests.
const String bigQueryUserAgent = 'adk-bigquery-tool google-adk/$adkVersion';

/// Default ADK user-agent string for Dataplex catalog requests.
const String dataplexUserAgent = 'adk-dataplex-tool google-adk/$adkVersion';

/// Default per-request HTTP timeout for BigQuery metadata calls.
const Duration defaultBigQueryMetadataTimeout = Duration(seconds: 60);

/// Default total retry deadline across attempts for BigQuery metadata calls.
const Duration defaultBigQueryMetadataRetryDeadline = Duration(seconds: 120);

/// Per-request HTTP timeout and retry deadline options for BigQuery calls.
class BigQueryRequestOptions {
  /// Creates BigQuery request options.
  const BigQueryRequestOptions({this.timeout, this.retryDeadline});

  /// Per-attempt HTTP request timeout.
  final Duration? timeout;

  /// Total wall-clock deadline across retry attempts.
  final Duration? retryDeadline;
}

final Object _bigQueryRequestOptionsZoneKey = Object();

/// Runs [body] with [options] active in the current [Zone] for BigQuery calls.
T runWithBigQueryRequestOptions<T>(
  BigQueryRequestOptions options,
  T Function() body,
) {
  return runZoned<T>(
    body,
    zoneValues: <Object?, Object?>{_bigQueryRequestOptionsZoneKey: options},
  );
}

/// Returns the active [BigQueryRequestOptions] from [Zone.current], if any.
BigQueryRequestOptions? currentBigQueryRequestOptions() {
  final Object? value = Zone.current[_bigQueryRequestOptionsZoneKey];
  return value is BigQueryRequestOptions ? value : null;
}

/// BigQuery dataset identifier with project scope.
class BigQueryDatasetReference {
  /// Creates a dataset reference.
  const BigQueryDatasetReference({
    required this.projectId,
    required this.datasetId,
  });

  /// BigQuery project identifier.
  final String projectId;

  /// Dataset identifier.
  final String datasetId;
}

/// BigQuery table identifier with dataset scope.
class BigQueryTableReference {
  /// Creates a table reference.
  const BigQueryTableReference({required this.dataset, required this.tableId});

  /// Parent dataset reference.
  final BigQueryDatasetReference dataset;

  /// Table identifier.
  final String tableId;

  /// Project identifier derived from [dataset].
  String get projectId => dataset.projectId;

  /// Dataset identifier derived from [dataset].
  String get datasetId => dataset.datasetId;
}

/// Session information returned by query jobs.
class BigQuerySessionInfo {
  /// Creates session information.
  const BigQuerySessionInfo({required this.sessionId});

  /// BigQuery session id.
  final String sessionId;
}

/// Query connection property key-value pair.
class BigQueryConnectionProperty {
  /// Creates a connection property.
  const BigQueryConnectionProperty(this.key, this.value);

  /// Property key.
  final String key;

  /// Property value.
  final String value;
}

/// Configuration options for BigQuery query jobs.
class BigQueryQueryJobConfig {
  /// Creates query job configuration.
  const BigQueryQueryJobConfig({
    this.dryRun = false,
    this.createSession = false,
    this.connectionProperties = const <BigQueryConnectionProperty>[],
    this.labels = const <String, String>{},
    this.maximumBytesBilled,
  });

  /// Whether this query runs in dry-run mode.
  final bool dryRun;

  /// Whether BigQuery should create a reusable session.
  final bool createSession;

  /// Connection properties forwarded to the query configuration.
  final List<BigQueryConnectionProperty> connectionProperties;

  /// Job labels.
  final Map<String, String> labels;

  /// Maximum billed bytes limit.
  final int? maximumBytesBilled;
}

/// Dataset list item abstraction.
abstract class BigQueryDatasetListItem {
  /// Dataset identifier.
  String get datasetId;
}

/// Table list item abstraction.
abstract class BigQueryTableListItem {
  /// Table identifier.
  String get tableId;
}

/// BigQuery resource metadata abstraction.
abstract class BigQueryResourceInfo {
  /// API-style representation of this resource.
  Map<String, Object?> toApiRepr();
}

/// BigQuery job metadata abstraction.
abstract class BigQueryJobInfo {
  /// Raw job properties.
  Map<String, Object?> get properties;
}

/// BigQuery query job abstraction.
abstract class BigQueryQueryJob {
  /// Statement type returned by query statistics.
  String? get statementType;

  /// Destination table for materialized results.
  BigQueryTableReference? get destination;

  /// Session info when session mode is enabled.
  BigQuerySessionInfo? get sessionInfo;

  /// API-style representation of this query job.
  Map<String, Object?> toApiRepr();
}

/// One Dataplex catalog search result projected into ADK fields.
class DataplexSearchEntryResult {
  /// Creates a Dataplex catalog search result.
  const DataplexSearchEntryResult({
    required this.name,
    required this.displayName,
    required this.entryType,
    required this.updateTime,
    required this.linkedResource,
    required this.description,
    required this.location,
  });

  /// Dataplex entry resource name.
  final String name;

  /// Human-readable display name.
  final String displayName;

  /// Entry type identifier.
  final String entryType;

  /// Update timestamp string returned by Dataplex.
  final String updateTime;

  /// Linked BigQuery resource path.
  final String linkedResource;

  /// Entry description.
  final String description;

  /// Entry location.
  final String location;

  /// Encodes this result into the public tool payload shape.
  Map<String, Object?> toApiRepr() {
    return <String, Object?>{
      'name': name,
      'display_name': displayName,
      'entry_type': entryType,
      'update_time': updateTime,
      'linked_resource': linkedResource,
      'description': description,
      'location': location,
    };
  }
}

/// Dataplex catalog client interface.
abstract class DataplexCatalogClient {
  /// Searches catalog entries under [name] using [query].
  FutureOr<Iterable<DataplexSearchEntryResult>> searchEntries({
    required String name,
    required String query,
    int pageSize = 10,
    bool semanticSearch = true,
  });
}

/// BigQuery client interface.
abstract class BigQueryClient {
  /// Lists datasets in [projectId].
  FutureOr<Iterable<BigQueryDatasetListItem>> listDatasets(String projectId);

  /// Fetches dataset metadata.
  FutureOr<BigQueryResourceInfo> getDataset(BigQueryDatasetReference reference);

  /// Lists tables in [reference].
  FutureOr<Iterable<BigQueryTableListItem>> listTables(
    BigQueryDatasetReference reference,
  );

  /// Fetches table metadata.
  FutureOr<BigQueryResourceInfo> getTable(BigQueryTableReference reference);

  /// Fetches job metadata by [jobId].
  FutureOr<BigQueryJobInfo> getJob(String jobId);

  /// Submits a query job.
  FutureOr<BigQueryQueryJob> query({
    required String query,
    required String project,
    required BigQueryQueryJobConfig jobConfig,
  });

  /// Submits a query and returns rows after completion.
  FutureOr<Iterable<Map<String, Object?>>> queryAndWait({
    required String query,
    required String project,
    required BigQueryQueryJobConfig jobConfig,
    required int maxResults,
  });
}

/// Factory for creating [BigQueryClient] instances.
typedef BigQueryClientFactory =
    BigQueryClient Function({
      required String? project,
      required Object credentials,
      String? location,
      required List<String> userAgent,
    });

BigQueryClientFactory _bigQueryClientFactory = _defaultBigQueryClientFactory;
DataplexCatalogClientFactory _dataplexCatalogClientFactory =
    _defaultDataplexCatalogClientFactory;

/// Factory for creating [DataplexCatalogClient] instances.
typedef DataplexCatalogClientFactory =
    DataplexCatalogClient Function({
      required Object credentials,
      required List<String> userAgent,
    });

/// Returns a configured BigQuery client.
BigQueryClient getBigQueryClient({
  required String? project,
  required Object credentials,
  String? location,
  Object? userAgent,
}) {
  return _bigQueryClientFactory(
    project: project,
    credentials: credentials,
    location: location,
    userAgent: _resolveUserAgents(userAgent),
  );
}

/// Overrides the BigQuery client factory.
///
/// This is primarily used by tests.
void setBigQueryClientFactory(BigQueryClientFactory factory) {
  _bigQueryClientFactory = factory;
}

/// Restores the default BigQuery client factory.
void resetBigQueryClientFactory() {
  _bigQueryClientFactory = _defaultBigQueryClientFactory;
}

/// Returns a configured Dataplex catalog client.
DataplexCatalogClient getDataplexCatalogClient({
  required Object credentials,
  Object? userAgent,
}) {
  return _dataplexCatalogClientFactory(
    credentials: credentials,
    userAgent: _resolveDataplexUserAgents(userAgent),
  );
}

/// Overrides the Dataplex catalog client factory.
void setDataplexCatalogClientFactory(DataplexCatalogClientFactory factory) {
  _dataplexCatalogClientFactory = factory;
}

/// Restores the default Dataplex catalog client factory.
void resetDataplexCatalogClientFactory() {
  _dataplexCatalogClientFactory = _defaultDataplexCatalogClientFactory;
}

BigQueryClient _defaultBigQueryClientFactory({
  required String? project,
  required Object credentials,
  String? location,
  required List<String> userAgent,
}) {
  return _RestBigQueryClient(
    project: project,
    credentials: credentials,
    location: location,
    userAgents: userAgent,
  );
}

List<String> _resolveUserAgents(Object? userAgent) {
  final List<String> userAgents = <String>[bigQueryUserAgent];
  if (userAgent is String) {
    final String trimmed = userAgent.trim();
    if (trimmed.isNotEmpty) {
      userAgents.add(trimmed);
    }
    return userAgents;
  }

  if (userAgent is Iterable) {
    for (final Object? value in userAgent) {
      final String text = '$value'.trim();
      if (text.isNotEmpty) {
        userAgents.add(text);
      }
    }
  }

  return userAgents;
}

List<String> _resolveDataplexUserAgents(Object? userAgent) {
  final List<String> userAgents = <String>[dataplexUserAgent];
  if (userAgent is String) {
    final String trimmed = userAgent.trim();
    if (trimmed.isNotEmpty) {
      userAgents.add(trimmed);
    }
    return userAgents;
  }

  if (userAgent is Iterable) {
    for (final Object? value in userAgent) {
      final String text = '$value'.trim();
      if (text.isNotEmpty) {
        userAgents.add(text);
      }
    }
  }

  return userAgents;
}

const List<String> _bigQueryScopes = <String>[
  'https://www.googleapis.com/auth/bigquery',
  'https://www.googleapis.com/auth/cloud-platform',
];

const List<String> _dataplexScopes = <String>[
  'https://www.googleapis.com/auth/dataplex',
  'https://www.googleapis.com/auth/cloud-platform',
];

/// Exception thrown when a Dataplex Catalog API request fails.
class DataplexCatalogApiException implements Exception {
  /// Creates a Dataplex API exception.
  DataplexCatalogApiException(this.message);

  /// Human-readable error details.
  final String message;

  @override
  String toString() => message;
}

class _RestBigQueryClient implements BigQueryClient {
  _RestBigQueryClient({
    required this.project,
    required this.credentials,
    required this.location,
    required this.userAgents,
  });

  final String? project;
  final Object credentials;
  final String? location;
  final List<String> userAgents;

  static const String _baseApiUrl = 'https://bigquery.googleapis.com';

  @override
  Future<Iterable<BigQueryDatasetListItem>> listDatasets(
    String projectId,
  ) async {
    final List<Map<String, Object?>> items = await _collectListEntries(
      listKey: 'datasets',
      path: '/bigquery/v2/projects/${Uri.encodeComponent(projectId)}/datasets',
    );
    final List<BigQueryDatasetListItem> results = <BigQueryDatasetListItem>[];
    for (final Map<String, Object?> item in items) {
      final Map<String, Object?> reference = _map(item['datasetReference']);
      final String datasetId = _string(reference['datasetId']) ?? '';
      if (datasetId.isNotEmpty) {
        results.add(_RestBigQueryDatasetListItem(datasetId));
      }
    }
    return results;
  }

  @override
  Future<BigQueryResourceInfo> getDataset(
    BigQueryDatasetReference reference,
  ) async {
    final Map<String, Object?> payload = await _requestJson(
      method: 'GET',
      path:
          '/bigquery/v2/projects/${Uri.encodeComponent(reference.projectId)}'
          '/datasets/${Uri.encodeComponent(reference.datasetId)}',
    );
    return _RestBigQueryResourceInfo(payload);
  }

  @override
  Future<Iterable<BigQueryTableListItem>> listTables(
    BigQueryDatasetReference reference,
  ) async {
    final List<Map<String, Object?>> items = await _collectListEntries(
      listKey: 'tables',
      path:
          '/bigquery/v2/projects/${Uri.encodeComponent(reference.projectId)}'
          '/datasets/${Uri.encodeComponent(reference.datasetId)}/tables',
    );
    final List<BigQueryTableListItem> results = <BigQueryTableListItem>[];
    for (final Map<String, Object?> item in items) {
      final Map<String, Object?> tableReference = _map(item['tableReference']);
      final String tableId = _string(tableReference['tableId']) ?? '';
      if (tableId.isNotEmpty) {
        results.add(_RestBigQueryTableListItem(tableId));
      }
    }
    return results;
  }

  @override
  Future<BigQueryResourceInfo> getTable(
    BigQueryTableReference reference,
  ) async {
    final Map<String, Object?> payload = await _requestJson(
      method: 'GET',
      path:
          '/bigquery/v2/projects/${Uri.encodeComponent(reference.projectId)}'
          '/datasets/${Uri.encodeComponent(reference.datasetId)}'
          '/tables/${Uri.encodeComponent(reference.tableId)}',
    );
    return _RestBigQueryResourceInfo(payload);
  }

  @override
  Future<BigQueryJobInfo> getJob(String jobId) async {
    final String resolvedProject = _requiredProject();
    final _ParsedJobId parsed = _parseJobId(jobId);
    final Map<String, Object?> payload = await _requestJson(
      method: 'GET',
      path:
          '/bigquery/v2/projects/${Uri.encodeComponent(resolvedProject)}'
          '/jobs/${Uri.encodeComponent(parsed.jobId)}',
      queryParameters: <String, String>{
        if (parsed.location != null) 'location': parsed.location!,
      },
    );
    return _RestBigQueryJobInfo(payload);
  }

  @override
  Future<BigQueryQueryJob> query({
    required String query,
    required String project,
    required BigQueryQueryJobConfig jobConfig,
  }) async {
    final Map<String, Object?> payload = await _insertQueryJob(
      queryText: query,
      projectId: project,
      jobConfig: jobConfig,
    );
    return _RestBigQueryQueryJob.fromPayload(payload);
  }

  @override
  Future<Iterable<Map<String, Object?>>> queryAndWait({
    required String query,
    required String project,
    required BigQueryQueryJobConfig jobConfig,
    required int maxResults,
  }) async {
    final Map<String, Object?> jobPayload = await _insertQueryJob(
      queryText: query,
      projectId: project,
      jobConfig: jobConfig,
    );
    final Map<String, Object?> jobReference = _map(jobPayload['jobReference']);
    final String jobId = _string(jobReference['jobId']) ?? '';
    if (jobId.isEmpty) {
      throw StateError(
        'BigQuery job submission did not return a valid job id.',
      );
    }
    final String? resolvedLocation =
        _string(jobReference['location']) ?? location;

    await _waitForQueryJobDone(
      projectId: project,
      jobId: jobId,
      location: resolvedLocation,
    );

    return _readQueryResults(
      projectId: project,
      jobId: jobId,
      location: resolvedLocation,
      maxResults: maxResults,
    );
  }

  String _requiredProject() {
    final String resolved = (project ?? '').trim();
    if (resolved.isEmpty) {
      throw ArgumentError('A BigQuery project id is required.');
    }
    return resolved;
  }

  _ParsedJobId _parseJobId(String jobId) {
    final String trimmed = jobId.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('jobId cannot be empty.');
    }
    if (!trimmed.contains(':')) {
      return _ParsedJobId(jobId: trimmed, location: location);
    }
    final List<String> parts = trimmed.split(':');
    if (parts.length != 2 || parts[0].trim().isEmpty) {
      return _ParsedJobId(jobId: trimmed, location: location);
    }
    return _ParsedJobId(
      jobId: parts[1].trim(),
      location: parts[0].trim().isEmpty ? location : parts[0].trim(),
    );
  }

  Future<List<Map<String, Object?>>> _collectListEntries({
    required String listKey,
    required String path,
  }) async {
    final List<Map<String, Object?>> entries = <Map<String, Object?>>[];
    String? nextPageToken;
    do {
      final Map<String, String> query = <String, String>{
        if (nextPageToken != null && nextPageToken.isNotEmpty)
          'pageToken': nextPageToken,
      };
      final Map<String, Object?> payload = await _requestJson(
        method: 'GET',
        path: path,
        queryParameters: query,
      );
      final List<Map<String, Object?>> pageEntries = _listOfMaps(
        payload[listKey],
      );
      entries.addAll(pageEntries);
      nextPageToken = _string(payload['nextPageToken']);
    } while (nextPageToken != null && nextPageToken.isNotEmpty);
    return entries;
  }

  Future<Map<String, Object?>> _insertQueryJob({
    required String queryText,
    required String projectId,
    required BigQueryQueryJobConfig jobConfig,
  }) async {
    final Map<String, Object?> queryConfiguration = <String, Object?>{
      'query': queryText,
      'useLegacySql': false,
      if (jobConfig.createSession) 'createSession': true,
      if (jobConfig.maximumBytesBilled != null)
        'maximumBytesBilled': '${jobConfig.maximumBytesBilled}',
      if (jobConfig.connectionProperties.isNotEmpty)
        'connectionProperties': jobConfig.connectionProperties
            .map(
              (BigQueryConnectionProperty item) => <String, Object?>{
                'key': item.key,
                'value': item.value,
              },
            )
            .toList(growable: false),
    };

    final Map<String, Object?> configuration = <String, Object?>{
      'query': queryConfiguration,
      if (jobConfig.dryRun) 'dryRun': true,
      if (jobConfig.labels.isNotEmpty)
        'labels': Map<String, Object?>.from(jobConfig.labels),
    };

    final Map<String, Object?> body = <String, Object?>{
      'configuration': configuration,
      if (location != null && location!.trim().isNotEmpty)
        'jobReference': <String, Object?>{'location': location},
    };

    return _requestJson(
      method: 'POST',
      path: '/bigquery/v2/projects/${Uri.encodeComponent(projectId)}/jobs',
      body: body,
    );
  }

  Future<void> _waitForQueryJobDone({
    required String projectId,
    required String jobId,
    required String? location,
  }) async {
    const int maxAttempts = 90;
    for (int attempt = 0; attempt < maxAttempts; attempt += 1) {
      final Map<String, Object?> payload = await _requestJson(
        method: 'GET',
        path:
            '/bigquery/v2/projects/${Uri.encodeComponent(projectId)}'
            '/jobs/${Uri.encodeComponent(jobId)}',
        queryParameters: <String, String>{
          if (location != null && location.isNotEmpty) 'location': location,
        },
      );
      final Map<String, Object?> status = _map(payload['status']);
      final String state = (_string(status['state']) ?? '').toUpperCase();
      if (state == 'DONE') {
        final Map<String, Object?> errorResult = _map(status['errorResult']);
        if (errorResult.isNotEmpty) {
          throw StateError('BigQuery job failed: ${jsonEncode(errorResult)}');
        }
        return;
      }
      final int delayMs = min(250 * (attempt + 1), 2000);
      await Future<void>.delayed(Duration(milliseconds: delayMs));
    }
    throw TimeoutException(
      'Timed out waiting for BigQuery query job `$jobId` to complete.',
    );
  }

  Future<List<Map<String, Object?>>> _readQueryResults({
    required String projectId,
    required String jobId,
    required String? location,
    required int maxResults,
  }) async {
    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    String? pageToken;

    do {
      final int remaining = maxResults - rows.length;
      if (remaining <= 0) {
        break;
      }

      final Map<String, String> query = <String, String>{
        'maxResults': '$remaining',
        if (location != null && location.isNotEmpty) 'location': location,
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      };

      final Map<String, Object?> payload = await _requestJson(
        method: 'GET',
        path:
            '/bigquery/v2/projects/${Uri.encodeComponent(projectId)}'
            '/queries/${Uri.encodeComponent(jobId)}',
        queryParameters: query,
      );

      final List<Map<String, Object?>> fields = _listOfMaps(
        _map(payload['schema'])['fields'],
      );
      final List<Map<String, Object?>> rawRows = _listOfMaps(payload['rows']);
      rows.addAll(_decodeRows(rawRows: rawRows, fields: fields));

      pageToken = _string(payload['pageToken']);
    } while (pageToken != null &&
        pageToken.isNotEmpty &&
        rows.length < maxResults);

    if (rows.length > maxResults) {
      return rows.take(maxResults).toList(growable: false);
    }
    return rows;
  }

  List<Map<String, Object?>> _decodeRows({
    required List<Map<String, Object?>> rawRows,
    required List<Map<String, Object?>> fields,
  }) {
    if (fields.isEmpty) {
      return rawRows;
    }

    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    for (final Map<String, Object?> row in rawRows) {
      final List<Object?> values = _list(_map(row)['f']);
      final Map<String, Object?> parsed = <String, Object?>{};
      for (int i = 0; i < fields.length; i += 1) {
        final Map<String, Object?> field = fields[i];
        final String name = _string(field['name']) ?? 'column_$i';
        final Object? value = i < values.length ? values[i] : null;
        parsed[name] = _decodeValue(value, field);
      }
      rows.add(parsed);
    }
    return rows;
  }

  Object? _decodeValue(Object? rawValue, Map<String, Object?> field) {
    Object? value = rawValue;
    if (value is Map && value.containsKey('v')) {
      value = value['v'];
    }

    final String mode = (_string(field['mode']) ?? '').toUpperCase();
    final String type = (_string(field['type']) ?? '').toUpperCase();

    if (mode == 'REPEATED') {
      final List<Object?> repeatedValues = _list(value);
      return repeatedValues
          .map((Object? item) {
            if (item is Map && item.containsKey('v')) {
              return _decodeValue(item, <String, Object?>{
                ...field,
                'mode': 'NULLABLE',
              });
            }
            return _decodeValue(
              <String, Object?>{'v': item},
              <String, Object?>{...field, 'mode': 'NULLABLE'},
            );
          })
          .toList(growable: false);
    }

    if (value == null) {
      return null;
    }

    if (type == 'RECORD' || type == 'STRUCT') {
      final List<Map<String, Object?>> nestedFields = _listOfMaps(
        field['fields'],
      );
      final List<Object?> nestedValues = _list(_map(value)['f']);
      final Map<String, Object?> nested = <String, Object?>{};
      for (int i = 0; i < nestedFields.length; i += 1) {
        final Map<String, Object?> nestedField = nestedFields[i];
        final String nestedName = _string(nestedField['name']) ?? 'field_$i';
        final Object? nestedValue = i < nestedValues.length
            ? nestedValues[i]
            : null;
        nested[nestedName] = _decodeValue(nestedValue, nestedField);
      }
      return nested;
    }

    final String text = '$value';
    switch (type) {
      case 'BOOL':
      case 'BOOLEAN':
        return text.toLowerCase() == 'true';
      case 'INT64':
      case 'INTEGER':
        return int.tryParse(text) ?? text;
      case 'FLOAT':
      case 'FLOAT64':
      case 'NUMERIC':
      case 'BIGNUMERIC':
        return num.tryParse(text) ?? text;
      case 'JSON':
        try {
          return jsonDecode(text);
        } on FormatException {
          return text;
        }
      default:
        return value;
    }
  }

  Future<Map<String, Object?>> _requestJson({
    required String method,
    required String path,
    Map<String, String>? queryParameters,
    Map<String, Object?>? body,
  }) async {
    final Uri uri = Uri.parse(_baseApiUrl).replace(
      path: path,
      queryParameters: queryParameters == null || queryParameters.isEmpty
          ? null
          : queryParameters,
    );
    final String accessToken = await _resolveAccessToken(
      credentials: credentials,
      scopes: _bigQueryScopes,
      serviceName: 'BigQuery',
    );
    final BigQueryRequestOptions? options = currentBigQueryRequestOptions();
    final Duration? timeout = options?.timeout;
    final Duration? retryDeadline = options?.retryDeadline;
    final DateTime? deadline = retryDeadline == null
        ? null
        : DateTime.now().add(retryDeadline);

    int attempt = 0;
    while (true) {
      Duration? attemptTimeout = timeout;
      if (deadline != null) {
        final Duration remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          throw TimeoutException(
            'BigQuery API request exceeded retry deadline.',
            retryDeadline,
          );
        }
        attemptTimeout = (timeout == null || remaining < timeout)
            ? remaining
            : timeout;
      }

      final HttpClient client = HttpClient();
      if (attemptTimeout != null) {
        client.connectionTimeout = attemptTimeout;
      }
      try {
        final Future<HttpClientRequest> openFuture = client.openUrl(
          method.toUpperCase(),
          uri,
        );
        final HttpClientRequest request = attemptTimeout != null
            ? await openFuture.timeout(attemptTimeout)
            : await openFuture;
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $accessToken',
        );
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        if (userAgents.isNotEmpty) {
          request.headers.set(
            HttpHeaders.userAgentHeader,
            userAgents.join(' '),
          );
        }
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(body));
        }
        final Future<HttpClientResponse> closeFuture = request.close();
        final HttpClientResponse response = attemptTimeout != null
            ? await closeFuture.timeout(attemptTimeout)
            : await closeFuture;
        final Future<String> readFuture = utf8.decoder.bind(response).join();
        final String bodyText = attemptTimeout != null
            ? await readFuture.timeout(attemptTimeout)
            : await readFuture;
        if (response.statusCode < 200 || response.statusCode >= 300) {
          final bool retryableStatus =
              response.statusCode == 429 ||
              response.statusCode == 500 ||
              response.statusCode == 502 ||
              response.statusCode == 503 ||
              response.statusCode == 504;
          if (retryableStatus &&
              deadline != null &&
              DateTime.now().isBefore(deadline)) {
            await _delayBeforeRetry(attempt, deadline);
            attempt += 1;
            continue;
          }
          throw HttpException(
            'BigQuery API request failed (${response.statusCode}): $bodyText',
            uri: uri,
          );
        }
        if (bodyText.trim().isEmpty) {
          return <String, Object?>{};
        }
        final Object? decoded = jsonDecode(bodyText);
        if (decoded is! Map) {
          throw StateError('BigQuery API response is not a JSON object.');
        }
        return decoded.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
      } on TimeoutException {
        if (deadline != null && DateTime.now().isBefore(deadline)) {
          await _delayBeforeRetry(attempt, deadline);
          attempt += 1;
          continue;
        }
        rethrow;
      } on SocketException {
        if (deadline != null && DateTime.now().isBefore(deadline)) {
          await _delayBeforeRetry(attempt, deadline);
          attempt += 1;
          continue;
        }
        rethrow;
      } finally {
        client.close(force: true);
      }
    }
  }

  Future<void> _delayBeforeRetry(int attempt, DateTime deadline) async {
    final int backoffMs = min(200 * (attempt + 1), 2000);
    final Duration remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      return;
    }
    final Duration delay = Duration(milliseconds: backoffMs) < remaining
        ? Duration(milliseconds: backoffMs)
        : remaining;
    await Future<void>.delayed(delay);
  }
}

class _RestBigQueryDatasetListItem implements BigQueryDatasetListItem {
  _RestBigQueryDatasetListItem(this.datasetId);

  @override
  final String datasetId;
}

class _RestBigQueryTableListItem implements BigQueryTableListItem {
  _RestBigQueryTableListItem(this.tableId);

  @override
  final String tableId;
}

class _RestBigQueryResourceInfo implements BigQueryResourceInfo {
  _RestBigQueryResourceInfo(this.payload);

  final Map<String, Object?> payload;

  @override
  Map<String, Object?> toApiRepr() {
    return Map<String, Object?>.from(payload);
  }
}

class _RestBigQueryJobInfo implements BigQueryJobInfo {
  _RestBigQueryJobInfo(this.properties);

  @override
  final Map<String, Object?> properties;
}

class _RestBigQueryQueryJob implements BigQueryQueryJob {
  _RestBigQueryQueryJob({
    required this.statementType,
    required this.destination,
    required this.sessionInfo,
    required this.payload,
  });

  factory _RestBigQueryQueryJob.fromPayload(Map<String, Object?> payload) {
    final Map<String, Object?> statistics = _map(payload['statistics']);
    final Map<String, Object?> queryStats = _map(statistics['query']);
    final Map<String, Object?> configuration = _map(payload['configuration']);
    final Map<String, Object?> queryConfig = _map(configuration['query']);

    final Map<String, Object?> destinationTable = _map(
      queryConfig['destinationTable'],
    );
    final String? destinationProjectId = _string(destinationTable['projectId']);
    final String? destinationDatasetId = _string(destinationTable['datasetId']);
    final String? destinationTableId = _string(destinationTable['tableId']);

    final BigQueryTableReference? destination =
        destinationProjectId == null ||
            destinationDatasetId == null ||
            destinationTableId == null
        ? null
        : BigQueryTableReference(
            dataset: BigQueryDatasetReference(
              projectId: destinationProjectId,
              datasetId: destinationDatasetId,
            ),
            tableId: destinationTableId,
          );

    final Map<String, Object?> sessionInfoMap = _map(queryStats['sessionInfo']);
    final String? sessionId = _string(sessionInfoMap['sessionId']);

    return _RestBigQueryQueryJob(
      statementType:
          _string(queryStats['statementType']) ??
          _string(queryConfig['statementType']),
      destination: destination,
      sessionInfo: sessionId == null || sessionId.isEmpty
          ? null
          : BigQuerySessionInfo(sessionId: sessionId),
      payload: payload,
    );
  }

  @override
  final String? statementType;

  @override
  final BigQueryTableReference? destination;

  @override
  final BigQuerySessionInfo? sessionInfo;

  final Map<String, Object?> payload;

  @override
  Map<String, Object?> toApiRepr() {
    return Map<String, Object?>.from(payload);
  }
}

class _ParsedJobId {
  _ParsedJobId({required this.jobId, this.location});

  final String jobId;
  final String? location;
}

Map<String, Object?> _map(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

List<Object?> _list(Object? value) {
  if (value is List<Object?>) {
    return List<Object?>.from(value);
  }
  if (value is List) {
    return value.cast<Object?>();
  }
  return <Object?>[];
}

List<Map<String, Object?>> _listOfMaps(Object? value) {
  if (value is! List) {
    return <Map<String, Object?>>[];
  }
  return value
      .whereType<Object?>()
      .map<Map<String, Object?>>((Object? item) => _map(item))
      .toList(growable: false);
}

String? _string(Object? value) {
  if (value == null) {
    return null;
  }
  final String text = '$value'.trim();
  return text.isEmpty ? null : text;
}

DataplexCatalogClient _defaultDataplexCatalogClientFactory({
  required Object credentials,
  required List<String> userAgent,
}) {
  return _RestDataplexCatalogClient(
    credentials: credentials,
    userAgents: userAgent,
  );
}

class _RestDataplexCatalogClient implements DataplexCatalogClient {
  _RestDataplexCatalogClient({
    required this.credentials,
    required this.userAgents,
  });

  static const String _baseApiUrl = 'https://dataplex.googleapis.com';

  final Object credentials;
  final List<String> userAgents;

  @override
  Future<Iterable<DataplexSearchEntryResult>> searchEntries({
    required String name,
    required String query,
    int pageSize = 10,
    bool semanticSearch = true,
  }) async {
    final Uri uri = Uri.parse(
      '$_baseApiUrl/v1/${Uri.encodeFull(name)}:searchEntries',
    );
    final String accessToken = await _resolveAccessToken(
      credentials: credentials,
      scopes: _dataplexScopes,
      serviceName: 'Dataplex',
    );
    final Map<String, Object?> requestBody = <String, Object?>{
      'query': query,
      'pageSize': pageSize,
      'semanticSearch': semanticSearch,
    };

    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.postUrl(uri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (userAgents.isNotEmpty) {
        request.headers.set(HttpHeaders.userAgentHeader, userAgents.join(' '));
      }
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(requestBody));
      final HttpClientResponse response = await request.close();
      final String bodyText = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw DataplexCatalogApiException('${response.statusCode} $bodyText');
      }
      if (bodyText.trim().isEmpty) {
        return const <DataplexSearchEntryResult>[];
      }
      final Object? decoded = jsonDecode(bodyText);
      if (decoded is! Map) {
        throw DataplexCatalogApiException(
          'Dataplex API response is not a JSON object.',
        );
      }

      final List<Map<String, Object?>> results = _listOfMaps(decoded['results']);
      final List<DataplexSearchEntryResult> entries =
          <DataplexSearchEntryResult>[];
      for (final Map<String, Object?> resultItem in results) {
        final Map<String, Object?> entry = _map(resultItem['dataplexEntry']);
        final Map<String, Object?> source = _map(entry['entrySource']);
        entries.add(
          DataplexSearchEntryResult(
            name: _string(entry['name']) ?? '',
            displayName: _string(source['displayName']) ?? '',
            entryType: _string(entry['entryType']) ?? '',
            updateTime: _string(entry['updateTime']) ?? '',
            linkedResource: _string(source['resource']) ?? '',
            description: _string(source['description']) ?? '',
            location: _string(source['location']) ?? '',
          ),
        );
      }
      return entries;
    } finally {
      client.close(force: true);
    }
  }
}

Future<String> _resolveAccessToken({
  required Object credentials,
  required List<String> scopes,
  required String serviceName,
}) async {
  final String? explicit = tryExtractGoogleAccessToken(credentials);
  if (explicit != null && explicit.isNotEmpty) {
    return explicit;
  }
  try {
    return await resolveDefaultGoogleAccessToken(scopes: scopes);
  } on StateError {
    throw StateError(
      'Unable to resolve $serviceName access token. '
      'Provide oauth2 credentials, set GOOGLE_OAUTH_ACCESS_TOKEN, '
      'or login with `gcloud auth application-default login`.',
    );
  }
}
