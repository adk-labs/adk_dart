/// BigQuery Data Insights API wrappers and stream helpers.
library;

import 'dart:convert';
import 'dart:io';

import '../../auth/auth_credential.dart';
import '../_google_credentials.dart';
import '../data_agent/gda_headers.dart';
import 'config.dart';

export '../data_agent/gda_headers.dart' show gdaClientId, gdaHeaders;

const int _maxSearchScopeEntries = 100;

const Map<String, String> _searchScopeKeys = <String, String>{
  'includeProjectIds': 'includeProjectIds',
  'include_project_ids': 'includeProjectIds',
  'includeDatasetReferences': 'includeDatasetReferences',
  'include_dataset_references': 'includeDatasetReferences',
};

const Map<String, String> _datasetReferenceKeys = <String, String>{
  'projectId': 'projectId',
  'project_id': 'projectId',
  'datasetId': 'datasetId',
  'dataset_id': 'datasetId',
};

/// Signature for stream providers used by BigQuery insights tools.
typedef BigQueryInsightsStreamProvider =
    Future<Stream<String>> Function({
      required Uri url,
      required Map<String, Object?> payload,
      required Map<String, String> headers,
    });

BigQueryInsightsStreamProvider _insightsStreamProvider =
    _defaultInsightsStreamProvider;

/// Executes a BigQuery Data Insights request for [userQueryWithContext].
///
/// Provide [tableReferences] when exact tables are known, [searchScope] when
/// only the BigQuery projects or datasets holding relevant tables are known,
/// or both. When [settings] configures `computeProjectId`, [projectId] must
/// match it.
Future<Map<String, Object?>> askDataInsights({
  required String projectId,
  required String userQueryWithContext,
  List<Map<String, String>>? tableReferences,
  Object? credentials,
  Object? settings,
  Object? searchScope,
}) async {
  try {
    validateProjectId(projectId);
    final BigQueryToolConfig toolSettings = settings == null
        ? BigQueryToolConfig()
        : BigQueryToolConfig.fromObject(settings);
    if (toolSettings.computeProjectId != null &&
        toolSettings.computeProjectId!.isNotEmpty &&
        projectId != toolSettings.computeProjectId) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details':
            'Cannot execute ask_data_insights in the project $projectId, '
            'as the tool is restricted to execute queries only in the '
            'project ${toolSettings.computeProjectId}.',
      };
    }
    final Map<String, Object?> bqDatasourceReferences =
        _buildBqDatasourceReferences(tableReferences, searchScope);
    if (credentials == null) {
      throw ArgumentError(
        'credentials are required to call the Conversational Analytics API.',
      );
    }

    final String? accessToken = _extractAccessToken(credentials);
    if (accessToken == null || accessToken.isEmpty) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details': 'ask_data_insights requires a valid access token.',
      };
    }

    final Map<String, String> headers = <String, String>{
      'Authorization': 'Bearer $accessToken',
      ...gdaHeaders('ask_data_insights'),
    };

    final Uri uri = Uri.parse(
      'https://geminidataanalytics.googleapis.com/v1beta/projects/'
      '$projectId/locations/global:chat',
    );

    const String instructions =
        '**INSTRUCTIONS - FOLLOW THESE RULES:**\n'
        '1.  **CONTENT:** Your answer should present the supporting data and then provide a conclusion based on that data, including relevant details and observations where possible.\n'
        '2.  **ANALYSIS DEPTH:** Your analysis must go beyond surface-level observations. Crucially, you must prioritize metrics that measure impact or outcomes over metrics that simply measure volume or raw counts. For open-ended questions, explore the topic from multiple perspectives to provide a holistic view.\n'
        '3.  **OUTPUT FORMAT:** Your entire response MUST be in plain text format ONLY.\n'
        '4.  **NO CHARTS:** You are STRICTLY FORBIDDEN from generating any charts, graphs, images, or any other form of visualization.\n';

    final Map<String, Object?> payload = <String, Object?>{
      'project': 'projects/$projectId',
      'messages': <Map<String, Object?>>[
        <String, Object?>{
          'userMessage': <String, Object?>{'text': userQueryWithContext},
        },
      ],
      'inlineContext': <String, Object?>{
        'datasourceReferences': <String, Object?>{
          'bq': bqDatasourceReferences,
        },
        'systemInstruction': instructions,
        'options': <String, Object?>{
          'chart': <String, Object?>{
            'image': <String, Object?>{'noImage': <String, Object?>{}},
          },
        },
      },
      'clientIdEnum': gdaClientId,
    };

    final List<Map<String, Object?>> response = await _getStream(
      uri: uri,
      payload: payload,
      headers: headers,
      maxQueryResultRows: toolSettings.maxQueryResultRows,
    );

    return <String, Object?>{'status': 'SUCCESS', 'response': response};
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

Map<String, Object?> _buildBqDatasourceReferences(
  List<Map<String, String>>? tableReferences,
  Object? searchScope,
) {
  if (tableReferences == null && searchScope == null) {
    throw ArgumentError(
      'At least one of table_references or search_scope must be provided.',
    );
  }
  final Map<String, Object?> bqReferences = <String, Object?>{};
  if (tableReferences != null) {
    bqReferences['tableReferences'] = tableReferences;
  }
  if (searchScope != null) {
    bqReferences['searchScope'] = _normalizeSearchScope(searchScope);
  }
  return bqReferences;
}

Map<String, Object?> _normalizeSearchScope(Object searchScope) {
  if (searchScope is! Map) {
    throw ArgumentError('search_scope must be a dictionary.');
  }
  final Map<String, Object?> scope = _toRestKeys(
    searchScope,
    _searchScopeKeys,
    'search_scope',
  );
  final Map<String, Object?> normalized = <String, Object?>{};

  final Object? projectIds = scope['includeProjectIds'];
  if (projectIds != null) {
    if (projectIds is! List || !projectIds.every(_isNonBlankString)) {
      throw ArgumentError(
        'includeProjectIds must be a list of non-blank project IDs.',
      );
    }
    if (projectIds.length > _maxSearchScopeEntries) {
      throw ArgumentError(
        'includeProjectIds must not contain more than '
        '$_maxSearchScopeEntries project IDs.',
      );
    }
    if (projectIds.isNotEmpty) {
      normalized['includeProjectIds'] = <String>[
        for (final Object? projectId in projectIds)
          (projectId! as String).trim(),
      ];
    }
  }

  final Object? datasetReferences = scope['includeDatasetReferences'];
  if (datasetReferences != null) {
    if (datasetReferences is! List ||
        !datasetReferences.every((Object? ref) => ref is Map)) {
      throw ArgumentError(
        'includeDatasetReferences must be a list of dictionaries, each with '
        'a projectId and a datasetId.',
      );
    }
    if (datasetReferences.length > _maxSearchScopeEntries) {
      throw ArgumentError(
        'includeDatasetReferences must not contain more than '
        '$_maxSearchScopeEntries dataset references.',
      );
    }
    final List<Map<String, String>> restReferences = <Map<String, String>>[];
    for (final Object? reference in datasetReferences) {
      final Map<String, Object?> restReference = _toRestKeys(
        reference! as Map,
        _datasetReferenceKeys,
        'includeDatasetReferences entry',
      );
      if (!_isNonBlankString(restReference['projectId']) ||
          !_isNonBlankString(restReference['datasetId'])) {
        throw ArgumentError(
          'Each includeDatasetReferences entry must have a non-blank '
          'projectId and datasetId.',
        );
      }
      restReferences.add(<String, String>{
        'projectId': (restReference['projectId']! as String).trim(),
        'datasetId': (restReference['datasetId']! as String).trim(),
      });
    }
    if (restReferences.isNotEmpty) {
      normalized['includeDatasetReferences'] = restReferences;
    }
  }

  if (normalized.isEmpty) {
    throw ArgumentError(
      'search_scope must contain non-empty includeProjectIds or '
      'includeDatasetReferences.',
    );
  }
  return normalized;
}

Map<String, Object?> _toRestKeys(
  Map<Object?, Object?> value,
  Map<String, String> restKeys,
  String label,
) {
  final Map<String, Object?> renamed = <String, Object?>{};
  for (final MapEntry<Object?, Object?> entry in value.entries) {
    final Object? key = entry.key;
    final String? restKey = key is String ? restKeys[key] : null;
    if (restKey == null) {
      final List<String> supported = restKeys.values.toSet().toList()..sort();
      throw ArgumentError(
        '$label has unsupported key $key; supported keys: '
        '${supported.join(', ')}.',
      );
    }
    if (renamed.containsKey(restKey)) {
      throw ArgumentError('$label sets $restKey more than once.');
    }
    renamed[restKey] = entry.value;
  }
  return renamed;
}

bool _isNonBlankString(Object? value) {
  return value is String && value.trim().isNotEmpty;
}

Future<List<Map<String, Object?>>> _getStream({
  required Uri uri,
  required Map<String, Object?> payload,
  required Map<String, String> headers,
  required int maxQueryResultRows,
}) async {
  final Stream<String> responseStream = await _insightsStreamProvider(
    url: uri,
    payload: payload,
    headers: headers,
  );

  String accumulator = '';
  final List<Map<String, Object?>> messages = <Map<String, Object?>>[];
  int dataMessageIndex = -1;

  await for (final String rawLine in responseStream) {
    if (rawLine.isEmpty) {
      continue;
    }
    final String decodedLine = rawLine;

    if (decodedLine == '[{') {
      accumulator = '{';
    } else if (decodedLine == '}]') {
      accumulator += '}';
    } else if (decodedLine == ',') {
      continue;
    } else {
      accumulator += decodedLine;
    }

    if (!_isJson(accumulator)) {
      continue;
    }

    final Object? decoded = jsonDecode(accumulator);
    accumulator = '';

    if (decoded is! Map) {
      continue;
    }

    final Map<String, Object?> dataJson = decoded.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );

    if (!dataJson.containsKey('systemMessage')) {
      if (dataJson['error'] is Map) {
        dataMessageIndex = _appendMessage(
          messages,
          _handleError(Map<String, Object?>.from(dataJson['error'] as Map)),
          dataMessageIndex: dataMessageIndex,
        );
      }
      continue;
    }

    if (dataJson['systemMessage'] is! Map) {
      continue;
    }

    final Map<String, Object?> systemMessage = Map<String, Object?>.from(
      dataJson['systemMessage'] as Map,
    );

    if (systemMessage['text'] is Map) {
      dataMessageIndex = _appendMessage(
        messages,
        _handleTextResponse(
          Map<String, Object?>.from(systemMessage['text'] as Map),
        ),
        dataMessageIndex: dataMessageIndex,
      );
    } else if (systemMessage['schema'] is Map) {
      dataMessageIndex = _appendMessage(
        messages,
        _handleSchemaResponse(
          Map<String, Object?>.from(systemMessage['schema'] as Map),
        ),
        dataMessageIndex: dataMessageIndex,
      );
    } else if (systemMessage['data'] is Map) {
      dataMessageIndex = _appendMessage(
        messages,
        _handleDataResponse(
          Map<String, Object?>.from(systemMessage['data'] as Map),
          maxQueryResultRows,
        ),
        dataMessageIndex: dataMessageIndex,
      );
    }
  }

  return messages;
}

bool _isJson(String source) {
  try {
    jsonDecode(source);
    return true;
  } catch (_) {
    return false;
  }
}

Object _getProperty(
  Map<String, Object?> data,
  String fieldName, {
  Object defaultValue = '',
}) {
  return data[fieldName] ?? defaultValue;
}

String _formatBqTableRef(Map<String, Object?> tableRef) {
  return '${tableRef['projectId']}.${tableRef['datasetId']}.${tableRef['tableId']}';
}

Map<String, Object?> _formatSchemaAsDict(Map<String, Object?> data) {
  final Object? rawFields = data['fields'];
  if (rawFields is! List || rawFields.isEmpty) {
    return <String, Object?>{'columns': <Object?>[]};
  }

  final List<List<String>> rows = <List<String>>[];
  for (final Object? field in rawFields) {
    if (field is! Map) {
      continue;
    }
    final Map<String, Object?> fieldMap = Map<String, Object?>.from(field);
    rows.add(<String>[
      '${_getProperty(fieldMap, 'name')}',
      '${_getProperty(fieldMap, 'type')}',
      '${_getProperty(fieldMap, 'description', defaultValue: '')}',
      '${_getProperty(fieldMap, 'mode')}',
    ]);
  }

  return <String, Object?>{
    'headers': <String>['Column', 'Type', 'Description', 'Mode'],
    'rows': rows,
  };
}

Map<String, Object?> _formatDatasourceAsDict(Map<String, Object?> datasource) {
  final Map<String, Object?> tableRef = Map<String, Object?>.from(
    datasource['bigqueryTableReference'] as Map,
  );
  final Map<String, Object?> schema = Map<String, Object?>.from(
    datasource['schema'] as Map,
  );

  return <String, Object?>{
    'source_name': _formatBqTableRef(tableRef),
    'schema': _formatSchemaAsDict(schema),
  };
}

Map<String, Object?> _handleTextResponse(Map<String, Object?> response) {
  final Object? partsRaw = response['parts'];
  final List<Object?> parts = partsRaw is List ? partsRaw : <Object?>[];
  final String answer = parts
      .where((Object? value) => value != null)
      .map((Object? part) => '$part')
      .join();
  return <String, Object?>{'Answer': answer};
}

Map<String, Object?> _handleSchemaResponse(Map<String, Object?> response) {
  if (response['query'] is Map) {
    final Map<String, Object?> query = Map<String, Object?>.from(
      response['query'] as Map,
    );
    return <String, Object?>{'Question': '${query['question'] ?? ''}'};
  }

  if (response['result'] is Map) {
    final Map<String, Object?> result = Map<String, Object?>.from(
      response['result'] as Map,
    );
    final Object? datasourcesRaw = result['datasources'];
    final List<Map<String, Object?>> datasources = datasourcesRaw is List
        ? datasourcesRaw
              .whereType<Map>()
              .map((Map source) => Map<String, Object?>.from(source))
              .toList(growable: false)
        : <Map<String, Object?>>[];

    return <String, Object?>{
      'Schema Resolved': datasources
          .map(_formatDatasourceAsDict)
          .toList(growable: false),
    };
  }

  return <String, Object?>{};
}

Map<String, Object?> _handleDataResponse(
  Map<String, Object?> response,
  int maxQueryResultRows,
) {
  if (response['query'] is Map) {
    final Map<String, Object?> query = Map<String, Object?>.from(
      response['query'] as Map,
    );
    return <String, Object?>{
      'Retrieval Query': <String, Object?>{
        'Query Name': '${query['name'] ?? 'N/A'}',
        'Question': '${query['question'] ?? 'N/A'}',
      },
    };
  }

  if (response.containsKey('generatedSql')) {
    return <String, Object?>{'SQL Generated': '${response['generatedSql']}'};
  }

  if (response['result'] is Map) {
    final Map<String, Object?> result = Map<String, Object?>.from(
      response['result'] as Map,
    );

    final List<String> headers = <String>[];
    if (result['schema'] is Map) {
      final Map<String, Object?> schema = Map<String, Object?>.from(
        result['schema'] as Map,
      );
      if (schema['fields'] is List) {
        for (final Object? field in schema['fields'] as List) {
          if (field is Map && field['name'] != null) {
            headers.add('${field['name']}');
          }
        }
      }
    }

    final List<Map<String, Object?>> allRows = result['data'] is List
        ? (result['data'] as List)
              .whereType<Map>()
              .map((Map row) => Map<String, Object?>.from(row))
              .toList(growable: false)
        : <Map<String, Object?>>[];

    final List<List<Object?>> compactRows = allRows
        .take(maxQueryResultRows)
        .map(
          (Map<String, Object?> row) => headers
              .map((String header) => row[header])
              .toList(growable: false),
        )
        .toList(growable: false);

    final int totalRows = allRows.length;
    final String summary = totalRows > maxQueryResultRows
        ? 'Showing the first ${compactRows.length} of $totalRows total rows.'
        : 'Showing all $totalRows rows.';

    return <String, Object?>{
      'Data Retrieved': <String, Object?>{
        'headers': headers,
        'rows': compactRows,
        'summary': summary,
      },
    };
  }

  return <String, Object?>{};
}

Map<String, Object?> _handleError(Map<String, Object?> response) {
  return <String, Object?>{
    'Error': <String, Object?>{
      'Code': response['code'] ?? 'N/A',
      'Message': response['message'] ?? 'No message provided.',
    },
  };
}

int _appendMessage(
  List<Map<String, Object?>> messages,
  Map<String, Object?> newMessage, {
  required int dataMessageIndex,
}) {
  if (newMessage.isEmpty) {
    return dataMessageIndex;
  }

  if (newMessage.containsKey('Data Retrieved')) {
    if (dataMessageIndex >= 0 && dataMessageIndex < messages.length) {
      messages[dataMessageIndex] = <String, Object?>{
        'Data Retrieved': 'Intermediate result omitted',
      };
    }
    messages.add(newMessage);
    return messages.length - 1;
  }

  messages.add(newMessage);
  return dataMessageIndex;
}

String? _extractAccessToken(Object credentials) {
  if (credentials is GoogleOAuthCredential) {
    return credentials.accessToken;
  }
  if (credentials is AuthCredential) {
    final String? accessToken = credentials.oauth2?.accessToken;
    if (accessToken == null || accessToken.isEmpty) {
      return null;
    }
    return accessToken;
  }
  if (credentials is Map) {
    final Object? rawToken =
        credentials['token'] ??
        credentials['access_token'] ??
        credentials['accessToken'];
    if (rawToken != null) {
      final String text = '$rawToken'.trim();
      return text.isEmpty ? null : text;
    }
  }
  if (credentials is String) {
    final String text = credentials.trim();
    return text.isEmpty ? null : text;
  }
  return null;
}

Future<Stream<String>> _defaultInsightsStreamProvider({
  required Uri url,
  required Map<String, Object?> payload,
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.postUrl(url);
    headers.forEach(request.headers.set);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(payload));

    final HttpClientResponse response = await request.close();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final String body = await utf8.decodeStream(response);
      throw HttpException('POST $url failed (${response.statusCode}): $body');
    }

    final String body = await utf8.decodeStream(response);
    return Stream<String>.fromIterable(const LineSplitter().convert(body));
  } finally {
    client.close(force: true);
  }
}

/// Replaces the streaming provider used by [askDataInsights].
void setBigQueryInsightsStreamProvider(
  BigQueryInsightsStreamProvider provider,
) {
  _insightsStreamProvider = provider;
}

/// Restores the default BigQuery insights streaming provider.
void resetBigQueryInsightsStreamProvider() {
  _insightsStreamProvider = _defaultInsightsStreamProvider;
}
