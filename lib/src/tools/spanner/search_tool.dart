/// Spanner vector-search helpers and query builders.
library;

import 'dart:convert';

import 'client.dart';
import 'settings.dart';
import 'utils.dart' as utils;

const String _spannerGsqlEmbeddingModelNameKey =
    'spanner_googlesql_embedding_model_name';
const String _spannerPgVertexAiEmbeddingModelEndpointKey =
    'spanner_postgresql_vertex_ai_embedding_model_endpoint';
const String _vertexAiEmbeddingModelNameKey = 'vertex_ai_embedding_model_name';
const String _outputDimensionalityKey = 'output_dimensionality';

const String _vertexAiModelIdPattern = r'[A-Za-z0-9][A-Za-z0-9._@-]*';
final RegExp _vertexAiModelIdRe = RegExp('^$_vertexAiModelIdPattern\$');
final RegExp _pgVertexAiEndpointRe = RegExp(
  '^projects/[A-Za-z0-9_-]+/locations/[A-Za-z0-9_-]+'
  '/publishers/google/models/$_vertexAiModelIdPattern\$',
);

String? _optionalStrOption(Map<String, Object?> options, String key) {
  if (!options.containsKey(key) || options[key] == null) {
    return null;
  }
  final Object? value = options[key];
  if (value is! String) {
    throw ArgumentError("Option '$key' must be a string, got $value.");
  }
  return value;
}

const String _topKKey = 'top_k';
const String _distanceTypeKey = 'distance_type';
const String _nearestNeighborsAlgorithmKey = 'nearest_neighbors_algorithm';
const String _numLeavesToSearchKey = 'num_leaves_to_search';

const String _distanceAlias = 'distance';
const String _googlesqlParameterTextQuery = 'query';
const String _postgresqlParameterTextQuery = '1';
const String _googlesqlParameterQueryEmbedding = 'embedding';
const String _postgresqlParameterQueryEmbedding = '1';

String _generateGooglesqlForEmbeddingQuery(
  String spannerGsqlEmbeddingModelName,
) {
  return '''
    SELECT embeddings.values
    FROM ML.PREDICT(
      MODEL $spannerGsqlEmbeddingModelName,
      (SELECT CAST(@$_googlesqlParameterTextQuery AS STRING) as content)
    )
  ''';
}

String _generatePostgresqlForEmbeddingQuery(
  String vertexAiEmbeddingModelEndpoint,
  int? outputDimensionality,
) {
  const String instancesJson =
      '''
      'instances',
      JSONB_BUILD_ARRAY(
          JSONB_BUILD_OBJECT(
              'content',
              \$$_postgresqlParameterTextQuery::TEXT
          )
      )
  ''';

  final List<String> paramsList = <String>[];
  if (outputDimensionality != null) {
    paramsList.add('''
        'parameters',
        JSONB_BUILD_OBJECT(
            'outputDimensionality',
            $outputDimensionality
        )
    ''');
  }

  final String jsonbBuildArgs = <String>[
    instancesJson,
    ...paramsList,
  ].join(',\n');

  return '''
      SELECT spanner.FLOAT32_ARRAY(
          spanner.ML_PREDICT_ROW(
              '$vertexAiEmbeddingModelEndpoint',
              JSONB_BUILD_OBJECT(
                  $jsonbBuildArgs
              )
          ) -> 'predictions' -> 0 -> 'embeddings' -> 'values'
      )
  ''';
}

Future<List<double>> _getEmbeddingForQuery({
  required SpannerDatabase database,
  required SpannerDatabaseDialect dialect,
  required String? spannerGsqlEmbeddingModelName,
  required String? spannerPgVertexAiEmbeddingModelEndpoint,
  required String query,
  int? outputDimensionality,
}) async {
  late final String embeddingQuery;
  late final Map<String, Object?> params;

  if (dialect == SpannerDatabaseDialect.postgresql) {
    embeddingQuery = _generatePostgresqlForEmbeddingQuery(
      '$spannerPgVertexAiEmbeddingModelEndpoint',
      outputDimensionality,
    );
    params = <String, Object?>{'p$_postgresqlParameterTextQuery': query};
  } else {
    embeddingQuery = _generateGooglesqlForEmbeddingQuery(
      '$spannerGsqlEmbeddingModelName',
    );
    params = <String, Object?>{_googlesqlParameterTextQuery: query};
  }

  final SpannerSnapshot snapshot = database.snapshot();
  final SpannerResultSet resultSet = await snapshot.executeSql(
    sql: embeddingQuery,
    params: params,
  );
  final Object? one = resultSet.one();
  final List<Object?> values = _asRow(one);
  if (values.isEmpty) {
    return <double>[];
  }
  return _asDoubleList(values[0]);
}

String _getPostgresqlDistanceFunction(String distanceType, {bool ann = false}) {
  if (ann) {
    return <String, String>{
          'COSINE': 'spanner.approx_cosine_distance',
          'EUCLIDEAN': 'spanner.approx_euclidean_distance',
          'DOT_PRODUCT': 'spanner.approx_dot_product',
        }[distanceType] ??
        (throw ArgumentError('Unsupported distance type: $distanceType'));
  }
  return <String, String>{
        'COSINE': 'spanner.cosine_distance',
        'EUCLIDEAN': 'spanner.euclidean_distance',
        'DOT_PRODUCT': 'spanner.dot_product',
      }[distanceType] ??
      (throw ArgumentError('Unsupported distance type: $distanceType'));
}

String _getGooglesqlDistanceFunction(String distanceType, bool ann) {
  if (ann) {
    return <String, String>{
          'COSINE': 'APPROX_COSINE_DISTANCE',
          'EUCLIDEAN': 'APPROX_EUCLIDEAN_DISTANCE',
          'DOT_PRODUCT': 'APPROX_DOT_PRODUCT',
        }[distanceType] ??
        (throw ArgumentError('Unsupported distance type: $distanceType'));
  }
  return <String, String>{
        'COSINE': 'COSINE_DISTANCE',
        'EUCLIDEAN': 'EUCLIDEAN_DISTANCE',
        'DOT_PRODUCT': 'DOT_PRODUCT',
      }[distanceType] ??
      (throw ArgumentError('Unsupported distance type: $distanceType'));
}

String _generateSqlForKnn({
  required SpannerDatabaseDialect dialect,
  required String tableName,
  required String embeddingColumnToSearch,
  required List<String> columns,
  required String? additionalFilter,
  required String distanceType,
  required int topK,
}) {
  final String distanceFunction;
  final String embeddingParameter;
  if (dialect == SpannerDatabaseDialect.postgresql) {
    distanceFunction = _getPostgresqlDistanceFunction(distanceType);
    embeddingParameter = '\$$_postgresqlParameterQueryEmbedding';
  } else {
    distanceFunction = _getGooglesqlDistanceFunction(distanceType, false);
    embeddingParameter = '@$_googlesqlParameterQueryEmbedding';
  }

  final List<String> selectColumns = <String>[
    ...columns,
    '''$distanceFunction(
      $embeddingColumnToSearch,
      $embeddingParameter) AS $_distanceAlias
  ''',
  ];

  final String filter = additionalFilter ?? '1=1';
  final String optionalLimitClause = topK > 0 ? 'LIMIT $topK' : '';

  return '''
    SELECT ${selectColumns.join(', ')}
    FROM $tableName
    WHERE $filter
    ORDER BY $_distanceAlias
    $optionalLimitClause
  ''';
}

String _generateSqlForAnn({
  required SpannerDatabaseDialect dialect,
  required String tableName,
  required String embeddingColumnToSearch,
  required List<String> columns,
  required String? additionalFilter,
  required String distanceType,
  required int topK,
  required int numLeavesToSearch,
}) {
  final List<String> selectColumns = <String>[...columns];

  if (dialect == SpannerDatabaseDialect.postgresql) {
    final String distanceFunction = _getPostgresqlDistanceFunction(
      distanceType,
      ann: true,
    );
    selectColumns.add('''$distanceFunction(
      $embeddingColumnToSearch,
      \$$_postgresqlParameterQueryEmbedding,
      JSONB_BUILD_OBJECT('num_leaves_to_search', $numLeavesToSearch)
  ) AS $_distanceAlias
  ''');
  } else {
    final String distanceFunction = _getGooglesqlDistanceFunction(
      distanceType,
      true,
    );
    selectColumns.add('''$distanceFunction(
      $embeddingColumnToSearch,
      @$_googlesqlParameterQueryEmbedding,
      options => JSON '{"num_leaves_to_search": $numLeavesToSearch}'
  ) AS $_distanceAlias
  ''');
  }

  String queryFilter = '$embeddingColumnToSearch IS NOT NULL';
  if (additionalFilter != null) {
    queryFilter = '$queryFilter AND $additionalFilter';
  }

  return '''
    SELECT ${selectColumns.join(', ')}
    FROM $tableName
    WHERE $queryFilter
    ORDER BY $_distanceAlias
    LIMIT $topK
  ''';
}

final RegExp _identifierPartRe = RegExp(
  r'^(?:[A-Za-z_][A-Za-z0-9_]*|`[^`\\]+`|"[^"\\]+")$',
);

String _validateIdentifier(String identifier, String fieldName) {
  final String trimmed = identifier.trim();
  if (trimmed.isEmpty) {
    throw ArgumentError("Invalid SQL identifier for $fieldName: '$identifier'");
  }
  final List<String> parts = trimmed.split('.');
  for (final String part in parts) {
    if (!_identifierPartRe.hasMatch(part)) {
      throw ArgumentError(
        "Invalid SQL identifier for $fieldName: '$identifier'",
      );
    }
  }
  return trimmed;
}

List<String> _validateColumnList(List<String> columns, String fieldName) {
  return columns
      .map((String col) => _validateIdentifier(col, fieldName))
      .toList();
}

final RegExp _unsafeSqlPatternsRe = RegExp(
  r'(?:;|--|/\*|\*/|#|\bUNION\b|\bINSERT\b|\bUPDATE\b|\bDELETE\b|\bDROP\b|\bALTER\b|\bCREATE\b|\bEXEC\b|\bEXECUTE\b|\bTRUNCATE\b)',
  caseSensitive: false,
);

String? _validateAdditionalFilter(String? filterStr) {
  if (filterStr == null) {
    return null;
  }
  final String trimmed = filterStr.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  if (_unsafeSqlPatternsRe.hasMatch(trimmed)) {
    throw ArgumentError(
      "additional_filter contains unsafe or unsupported patterns: '$filterStr'",
    );
  }
  return trimmed;
}

/// Executes vector similarity search against a Spanner table.
///
/// The [embeddingOptions] map must define exactly one embedding source:
/// `vertex_ai_embedding_model_name`,
/// `spanner_googlesql_embedding_model_name`, or
/// `spanner_postgresql_vertex_ai_embedding_model_endpoint`.
///
/// Returns a map with `status: SUCCESS` and `rows` on success.
/// Returns `status: ERROR` with error details for invalid options or runtime
/// failures.
Future<Map<String, Object?>> similaritySearch({
  required String projectId,
  required String instanceId,
  required String databaseId,
  required String tableName,
  required String query,
  required String embeddingColumnToSearch,
  required List<String> columns,
  required Map<String, Object?> embeddingOptions,
  required Object credentials,
  String? additionalFilter,
  Map<String, Object?>? searchOptions,
}) async {
  try {
    final String validatedTableName = _validateIdentifier(
      tableName,
      'table_name',
    );
    final String validatedEmbeddingCol = _validateIdentifier(
      embeddingColumnToSearch,
      'embedding_column_to_search',
    );
    final List<String> validatedColumns = _validateColumnList(
      columns,
      'columns',
    );
    final String? validatedFilter = _validateAdditionalFilter(additionalFilter);

    final String? gsqlModel = _optionalStrOption(
      embeddingOptions,
      _spannerGsqlEmbeddingModelNameKey,
    );
    if (gsqlModel != null) {
      _validateIdentifier(gsqlModel, _spannerGsqlEmbeddingModelNameKey);
    }
    final String? pgEndpoint = _optionalStrOption(
      embeddingOptions,
      _spannerPgVertexAiEmbeddingModelEndpointKey,
    );
    if (pgEndpoint != null && !_pgVertexAiEndpointRe.hasMatch(pgEndpoint)) {
      throw ArgumentError(
        "Invalid Vertex AI endpoint format: '$pgEndpoint'. Expected format: "
        'projects/\$project/locations/\$location/publishers/google/models/\$model',
      );
    }
    final String? vertexAiModel = _optionalStrOption(
      embeddingOptions,
      _vertexAiEmbeddingModelNameKey,
    );
    if (vertexAiModel != null && !_vertexAiModelIdRe.hasMatch(vertexAiModel)) {
      throw ArgumentError(
        "Invalid $_vertexAiEmbeddingModelNameKey: '$vertexAiModel'. "
        "Expected a bare model ID such as 'text-embedding-005'.",
      );
    }

    return await _similaritySearchInternal(
      projectId: projectId,
      instanceId: instanceId,
      databaseId: databaseId,
      tableName: validatedTableName,
      query: query,
      embeddingColumnToSearch: validatedEmbeddingCol,
      columns: validatedColumns,
      embeddingOptions: embeddingOptions,
      credentials: credentials,
      additionalFilter: validatedFilter,
      searchOptions: searchOptions,
    );
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

Future<Map<String, Object?>> _similaritySearchInternal({
  required String projectId,
  required String instanceId,
  required String databaseId,
  required String tableName,
  required String query,
  required String embeddingColumnToSearch,
  required List<String> columns,
  required Map<String, Object?> embeddingOptions,
  required Object credentials,
  String? additionalFilter,
  Map<String, Object?>? searchOptions,
}) async {
  try {
    final String validatedTableName = tableName;
    final String validatedEmbeddingCol = embeddingColumnToSearch;
    final List<String> validatedColumns = columns;
    final String? validatedFilter = additionalFilter;

    final SpannerClient spannerClient = getSpannerClient(
      project: projectId,
      credentials: credentials,
    );
    final SpannerInstance instance = spannerClient.instance(instanceId);
    final SpannerDatabase database = instance.database(databaseId);

    final SpannerDatabaseDialect dialect = database.databaseDialect;
    if (dialect != SpannerDatabaseDialect.googleStandardSql &&
        dialect != SpannerDatabaseDialect.postgresql) {
      return _structuredErrorResult(
        code: 'UNSUPPORTED_DIALECT',
        details: 'Unsupported database dialect: $dialect',
        context: <String, Object?>{'dialect': '$dialect'},
      );
    }

    final Map<String, Object?> embeddingOpts = Map<String, Object?>.from(
      embeddingOptions,
    );
    final Map<String, Object?> searchOpts = searchOptions == null
        ? <String, Object?>{}
        : Map<String, Object?>.from(searchOptions);

    const Set<String> exclusiveEmbeddingModelKeys = <String>{
      _vertexAiEmbeddingModelNameKey,
      _spannerGsqlEmbeddingModelNameKey,
      _spannerPgVertexAiEmbeddingModelEndpointKey,
    };

    final int matchedModelKeys = exclusiveEmbeddingModelKeys
        .where((String key) => embeddingOpts.containsKey(key))
        .length;
    if (matchedModelKeys != 1) {
      throw ArgumentError(
        'Exactly one embedding model option must be specified.',
      );
    }

    final String? vertexAiEmbeddingModelName = _readNullableString(
      embeddingOpts[_vertexAiEmbeddingModelNameKey],
    );
    final String? spannerGsqlEmbeddingModelName = _readNullableString(
      embeddingOpts[_spannerGsqlEmbeddingModelNameKey],
    );
    final String? spannerPgVertexAiEmbeddingModelEndpoint = _readNullableString(
      embeddingOpts[_spannerPgVertexAiEmbeddingModelEndpointKey],
    );

    if (dialect == SpannerDatabaseDialect.googleStandardSql &&
        vertexAiEmbeddingModelName == null &&
        spannerGsqlEmbeddingModelName == null) {
      throw ArgumentError(
        "embedding_options['$_vertexAiEmbeddingModelNameKey'] or "
        "embedding_options['$_spannerGsqlEmbeddingModelNameKey'] must be "
        'specified for GoogleSQL dialect Spanner database.',
      );
    }

    if (dialect == SpannerDatabaseDialect.postgresql &&
        vertexAiEmbeddingModelName == null &&
        spannerPgVertexAiEmbeddingModelEndpoint == null) {
      throw ArgumentError(
        "embedding_options['$_vertexAiEmbeddingModelNameKey'] or "
        "embedding_options['$_spannerPgVertexAiEmbeddingModelEndpointKey'] "
        'must be specified for PostgreSQL dialect Spanner database.',
      );
    }

    final int? outputDimensionality = _asInt(
      embeddingOpts[_outputDimensionalityKey],
    );
    if (outputDimensionality != null && spannerGsqlEmbeddingModelName != null) {
      throw ArgumentError(
        'embedding_options[$_outputDimensionalityKey] is not supported when '
        "embedding_options['$_spannerGsqlEmbeddingModelNameKey'] is specified.",
      );
    }

    final String distanceType =
        _readNullableString(searchOpts[_distanceTypeKey]) ?? 'COSINE';
    final int topK = _asInt(searchOpts[_topKKey]) ?? 4;
    final String nearestNeighborsAlgorithm =
        _readNullableString(searchOpts[_nearestNeighborsAlgorithmKey]) ??
        exactNearestNeighbors;

    if (nearestNeighborsAlgorithm != exactNearestNeighbors &&
        nearestNeighborsAlgorithm != approximateNearestNeighbors) {
      return _structuredErrorResult(
        code: 'UNSUPPORTED_NEAREST_NEIGHBORS_ALGORITHM',
        details:
            "Unsupported search_options['$_nearestNeighborsAlgorithmKey']: "
            '$nearestNeighborsAlgorithm',
        context: <String, Object?>{
          'nearest_neighbors_algorithm': nearestNeighborsAlgorithm,
          'supported_values': <String>[
            exactNearestNeighbors,
            approximateNearestNeighbors,
          ],
        },
      );
    }

    final List<double> embedding;
    if (vertexAiEmbeddingModelName != null) {
      final List<List<double>> embeddings = utils.embedContents(
        vertexAiEmbeddingModelName: vertexAiEmbeddingModelName,
        contents: <String>[query],
        outputDimensionality: outputDimensionality,
      );
      embedding = embeddings.first;
    } else {
      embedding = await _getEmbeddingForQuery(
        database: database,
        dialect: dialect,
        spannerGsqlEmbeddingModelName: spannerGsqlEmbeddingModelName,
        spannerPgVertexAiEmbeddingModelEndpoint:
            spannerPgVertexAiEmbeddingModelEndpoint,
        query: query,
        outputDimensionality: outputDimensionality,
      );
    }

    final String sql;
    if (nearestNeighborsAlgorithm == exactNearestNeighbors) {
      sql = _generateSqlForKnn(
        dialect: dialect,
        tableName: validatedTableName,
        embeddingColumnToSearch: validatedEmbeddingCol,
        columns: validatedColumns,
        additionalFilter: validatedFilter,
        distanceType: distanceType,
        topK: topK,
      );
    } else {
      final int numLeavesToSearch =
          _asInt(searchOpts[_numLeavesToSearchKey]) ?? 1000;
      sql = _generateSqlForAnn(
        dialect: dialect,
        tableName: validatedTableName,
        embeddingColumnToSearch: validatedEmbeddingCol,
        columns: validatedColumns,
        additionalFilter: validatedFilter,
        distanceType: distanceType,
        topK: topK,
        numLeavesToSearch: numLeavesToSearch,
      );
    }

    final Map<String, Object?> params =
        dialect == SpannerDatabaseDialect.postgresql
        ? <String, Object?>{'p$_postgresqlParameterQueryEmbedding': embedding}
        : <String, Object?>{_googlesqlParameterQueryEmbedding: embedding};

    final SpannerSnapshot snapshot = database.snapshot();
    final SpannerResultSet resultSet = await snapshot.executeSql(
      sql: sql,
      params: params,
    );

    final List<Object?> rows = <Object?>[];
    for (final Object? row in resultSet.rows) {
      rows.add(_ensureJsonEncodable(row));
    }

    return <String, Object?>{'status': 'SUCCESS', 'rows': rows};
  } on utils.SpannerEmbedderNotConfiguredException catch (error) {
    return _structuredErrorResult(
      code: error.code,
      details: error.message,
      context: <String, Object?>{
        'hint': 'Call setSpannerEmbedders() before similarity search.',
      },
    );
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

Map<String, Object?> _structuredErrorResult({
  required String code,
  required String details,
  Map<String, Object?>? context,
}) {
  return <String, Object?>{
    'status': 'ERROR',
    'error_code': code,
    'error_details': details,
    if (context != null && context.isNotEmpty)
      'error_context': Map<String, Object?>.from(context),
  };
}

/// Executes vector similarity search using [SpannerToolSettings] payload.
///
/// The [settings] object can be either [SpannerToolSettings] or a compatible
/// serialized map containing `vector_store_settings`.
///
/// Returns the same success and error payload shape as [similaritySearch].
Future<Map<String, Object?>> vectorStoreSimilaritySearch({
  required String query,
  required Object credentials,
  required Object settings,
}) async {
  try {
    final SpannerToolSettings toolSettings = SpannerToolSettings.fromObject(
      settings,
    );
    final SpannerVectorStoreSettings? vectorSettings =
        toolSettings.vectorStoreSettings;
    if (vectorSettings == null) {
      throw ArgumentError('Spanner vector store settings are not set.');
    }

    final Map<String, Object?> embeddingOptions = <String, Object?>{
      _vertexAiEmbeddingModelNameKey: vectorSettings.vertexAiEmbeddingModelName,
      _outputDimensionalityKey: vectorSettings.vectorLength,
    };

    final Map<String, Object?> searchOptions = <String, Object?>{
      _topKKey: vectorSettings.topK,
      _distanceTypeKey: vectorSettings.distanceType,
      _nearestNeighborsAlgorithmKey: vectorSettings.nearestNeighborsAlgorithm,
    };
    if (vectorSettings.nearestNeighborsAlgorithm ==
        approximateNearestNeighbors) {
      searchOptions[_numLeavesToSearchKey] = vectorSettings.numLeavesToSearch;
    }

    return await _similaritySearchInternal(
      projectId: vectorSettings.projectId,
      instanceId: vectorSettings.instanceId,
      databaseId: vectorSettings.databaseId,
      tableName: vectorSettings.tableName,
      query: query,
      embeddingColumnToSearch: vectorSettings.embeddingColumn,
      columns: vectorSettings.selectedColumns,
      embeddingOptions: embeddingOptions,
      credentials: credentials,
      additionalFilter: vectorSettings.additionalFilter,
      searchOptions: searchOptions,
    );
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

Object? _ensureJsonEncodable(Object? value) {
  try {
    jsonEncode(value);
    return value;
  } catch (_) {
    return '$value';
  }
}

String? _readNullableString(Object? value) {
  if (value == null) {
    return null;
  }
  final String text = '$value';
  return text.isEmpty ? null : text;
}

int? _asInt(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value.trim());
  }
  return null;
}

List<double> _asDoubleList(Object? value) {
  if (value == null) {
    return <double>[];
  }
  if (value is List) {
    return value
        .map((Object? item) => item is num ? item.toDouble() : 0.0)
        .toList(growable: false);
  }
  if (value is Iterable) {
    return value
        .map((Object? item) => item is num ? item.toDouble() : 0.0)
        .toList(growable: false);
  }
  return <double>[];
}

List<Object?> _asRow(Object? row) {
  if (row is List) {
    return row.cast<Object?>();
  }
  if (row is Iterable) {
    return row.cast<Object?>().toList(growable: false);
  }
  if (row is Map) {
    return row.values.cast<Object?>().toList(growable: false);
  }
  return <Object?>[row];
}
