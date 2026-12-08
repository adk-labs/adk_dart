/// Data Agent API integration helpers for tool-call workflows.
library;

import 'dart:convert';
import 'dart:io';

import '../../auth/auth_credential.dart';
import '../_google_credentials.dart';
import '../tool_context.dart';
import 'config.dart';
import 'gda_headers.dart';

export 'gda_headers.dart' show gdaClientId, gdaHeaders;

/// Base REST endpoint for Data Agent API calls.
const String dataAgentBaseUrl = 'https://geminidataanalytics.googleapis.com/v1';

/// Client identifier value sent in Data Agent request headers.
const String dataAgentClientId = gdaClientId;

final RegExp _segmentRe = RegExp(r'^[a-zA-Z0-9][a-zA-Z0-9_.-]*$');
final RegExp _dataAgentNameRe = RegExp(
  r'^projects/[a-zA-Z0-9][a-zA-Z0-9_.-]*/locations/[a-zA-Z0-9][a-zA-Z0-9_.-]*/dataAgents/[a-zA-Z0-9][a-zA-Z0-9_.-]*$',
);
final RegExp _updateMaskFieldRe = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_.]*$');

Map<String, Object?>? _validatePathSegment(String value, String fieldName) {
  if (!_segmentRe.hasMatch(value)) {
    return <String, Object?>{
      'status': 'ERROR',
      'error_details':
          'Invalid $fieldName format. Expected alphanumeric characters, '
          "hyphens, underscores, or periods, got: '$value'",
    };
  }
  return null;
}

Map<String, Object?>? _validateDataAgentName(String dataAgentName) {
  if (!_dataAgentNameRe.hasMatch(dataAgentName)) {
    return <String, Object?>{
      'status': 'ERROR',
      'error_details':
          'Invalid data_agent_name format. Expected format: '
          'projects/{project}/locations/{location}/dataAgents/{agent}, '
          "got: '$dataAgentName'",
    };
  }
  return null;
}

Future<Map<String, Object?>> _awaitLro({
  required Map<String, Object?> operation,
  required Map<String, String> headers,
  DataAgentHttpGet? httpGet,
  Duration pollInterval = const Duration(milliseconds: 500),
  Duration totalTimeout = const Duration(minutes: 2),
}) async {
  if (operation['done'] == true) {
    if (operation['error'] != null) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details': jsonEncode(operation['error']),
      };
    }
    return <String, Object?>{
      'status': 'SUCCESS',
      'response': operation['response'] ?? operation,
    };
  }

  final Object? opNameObj = operation['name'];
  final String opName = opNameObj is String ? opNameObj : '';
  if (opName.isEmpty || !opName.contains('/operations/')) {
    if (operation.containsKey('done') && operation['done'] == false) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details':
            'Operation is not completed and does not contain a pollable '
            "'/operations/' name: $operation",
      };
    }
    return <String, Object?>{'status': 'SUCCESS', 'response': operation};
  }

  final DataAgentHttpGet getFn = httpGet ?? _defaultHttpGet;
  final DateTime deadline = DateTime.now().add(totalTimeout);
  final Uri pollUri = Uri.parse('$dataAgentBaseUrl/$opName');

  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(pollInterval);
    final Map<String, Object?> polled = await getFn(
      uri: pollUri,
      headers: headers,
    );
    if (polled['done'] == true) {
      if (polled['error'] != null) {
        return <String, Object?>{
          'status': 'ERROR',
          'error_details': jsonEncode(polled['error']),
        };
      }
      return <String, Object?>{
        'status': 'SUCCESS',
        'response': polled['response'] ?? polled,
      };
    }
  }

  return <String, Object?>{
    'status': 'ERROR',
    'error_details': 'Timed out waiting for operation $opName to complete.',
  };
}

/// Performs a Data Agent HTTP GET request.
typedef DataAgentHttpGet =
    Future<Map<String, Object?>> Function({
      required Uri uri,
      required Map<String, String> headers,
    });

/// Performs a Data Agent JSON POST request.
typedef DataAgentHttpPost =
    Future<Map<String, Object?>> Function({
      required Uri uri,
      required Map<String, Object?> payload,
      required Map<String, String> headers,
    });

/// Performs a Data Agent streaming POST request and returns raw lines.
typedef DataAgentStreamPost =
    Future<List<String>> Function({
      required Uri uri,
      required Map<String, Object?> payload,
      required Map<String, String> headers,
    });

/// Performs a Data Agent JSON PATCH request.
typedef DataAgentHttpPatch =
    Future<Map<String, Object?>> Function({
      required Uri uri,
      required Map<String, Object?> payload,
      required Map<String, String> headers,
    });

/// Performs a Data Agent HTTP DELETE request.
typedef DataAgentHttpDelete =
    Future<Map<String, Object?>> Function({
      required Uri uri,
      required Map<String, String> headers,
    });

/// Creates a new data agent resource for [projectId].
Future<Map<String, Object?>> createDataAgent({
  required String projectId,
  required String displayName,
  required Object credentials,
  String? description,
  Map<String, Object?>? dataSource,
  String? location,
  Object? settings,
  ToolContext? toolContext,
  DataAgentHttpPost? httpPost,
  DataAgentHttpGet? httpGet,
}) async {
  try {
    final DataAgentToolConfig config = settings is DataAgentToolConfig
        ? settings
        : DataAgentToolConfig.fromObject(settings);
    if (!config.enableDataAgentModification) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details':
            'Data agent mutation is disabled. Enable it by setting '
            '`enable_data_agent_modification=True` in DataAgentToolConfig.',
      };
    }
    final Map<String, Object?>? projectError = _validatePathSegment(
      projectId,
      'project_id',
    );
    if (projectError != null) {
      return projectError;
    }
    final String effectiveLocation = location ?? config.location ?? 'global';
    final Map<String, Object?>? locationError = _validatePathSegment(
      effectiveLocation,
      'location',
    );
    if (locationError != null) {
      return locationError;
    }
    final Map<String, String> headers = _getHttpHeaders(
      credentials,
      toolName: 'create_data_agent',
    );
    final Uri uri = Uri.parse(
      '$dataAgentBaseUrl/projects/$projectId/locations/$effectiveLocation/dataAgents',
    );
    final Map<String, Object?> payload = <String, Object?>{
      'displayName': displayName,
      'description': ?description,
      'dataSource': ?dataSource,
    };
    final Map<String, Object?> response = await (httpPost ?? _defaultHttpPost)(
      uri: uri,
      payload: payload,
      headers: headers,
    );
    return await _awaitLro(
      operation: response,
      headers: headers,
      httpGet: httpGet,
    );
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Lists accessible data agents for [projectId].
Future<Map<String, Object?>> listAccessibleDataAgents({
  required String projectId,
  required Object credentials,
  String? location,
  int? pageSize,
  String? pageToken,
  Object? settings,
  ToolContext? toolContext,
  DataAgentHttpGet? httpGet,
}) async {
  try {
    final Map<String, Object?>? projectError = _validatePathSegment(
      projectId,
      'project_id',
    );
    if (projectError != null) {
      return projectError;
    }
    if (pageSize != null && pageSize <= 0) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details': 'page_size must be a positive integer.',
      };
    }
    final DataAgentToolConfig config = settings is DataAgentToolConfig
        ? settings
        : DataAgentToolConfig.fromObject(settings);
    final String effectiveLocation = location ?? config.location ?? 'global';
    final Map<String, Object?>? locationError = _validatePathSegment(
      effectiveLocation,
      'location',
    );
    if (locationError != null) {
      return locationError;
    }
    final Map<String, String> headers = _getHttpHeaders(
      credentials,
      toolName: 'list_accessible_data_agents',
    );
    final Uri baseUri = Uri.parse(
      '$dataAgentBaseUrl/projects/$projectId/locations/$effectiveLocation/dataAgents:listAccessible',
    );
    final DataAgentHttpGet getFn = httpGet ?? _defaultHttpGet;

    if (pageSize != null || pageToken != null) {
      final Map<String, String> queryParams = <String, String>{
        if (pageSize != null) 'pageSize': '$pageSize',
        'pageToken': ?pageToken,
      };
      final Map<String, Object?> response = await getFn(
        uri: baseUri.replace(
          queryParameters: queryParams.isEmpty ? null : queryParams,
        ),
        headers: headers,
      );
      final List<Object?> agents = _readList(response['dataAgents']);
      final String? nextPageToken = response['nextPageToken'] is String
          ? (response['nextPageToken'] as String)
          : null;
      return <String, Object?>{
        'status': 'SUCCESS',
        'response': agents,
        if (nextPageToken != null && nextPageToken.isNotEmpty)
          'nextPageToken': nextPageToken,
      };
    }

    final List<Object?> allAgents = <Object?>[];
    String? currentToken;
    final Set<String> seenTokens = <String>{};
    const int maxPages = 50;
    for (int page = 0; page < maxPages; page += 1) {
      final Uri pageUri = currentToken == null || currentToken.isEmpty
          ? baseUri
          : baseUri.replace(
              queryParameters: <String, String>{'pageToken': currentToken},
            );
      final Map<String, Object?> response = await getFn(
        uri: pageUri,
        headers: headers,
      );
      allAgents.addAll(_readList(response['dataAgents']));
      final Object? rawNext = response['nextPageToken'];
      final String? next = rawNext is String && rawNext.isNotEmpty
          ? rawNext
          : null;
      if (next == null) {
        currentToken = null;
        break;
      }
      if (!seenTokens.add(next)) {
        return <String, Object?>{
          'status': 'SUCCESS',
          'response': allAgents,
          'paginationWarning': 'API cycled page tokens; stopped early.',
        };
      }
      currentToken = next;
    }

    return <String, Object?>{
      'status': 'SUCCESS',
      'response': allAgents,
      'nextPageToken': ?currentToken,
    };
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Deletes an existing data agent resource.
Future<Map<String, Object?>> deleteDataAgent({
  required String dataAgentName,
  required Object credentials,
  Object? settings,
  ToolContext? toolContext,
  DataAgentHttpDelete? httpDelete,
  DataAgentHttpGet? httpGet,
}) async {
  try {
    final DataAgentToolConfig config = settings is DataAgentToolConfig
        ? settings
        : DataAgentToolConfig.fromObject(settings);
    if (!config.enableDataAgentModification) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details':
            'Data agent mutation is disabled. Enable it by setting '
            '`enable_data_agent_modification=True` in DataAgentToolConfig.',
      };
    }
    final Map<String, Object?>? nameError = _validateDataAgentName(
      dataAgentName,
    );
    if (nameError != null) {
      return nameError;
    }
    final Map<String, String> headers = _getHttpHeaders(
      credentials,
      toolName: 'delete_data_agent',
    );
    final Uri uri = Uri.parse('$dataAgentBaseUrl/$dataAgentName');
    final Map<String, Object?> response =
        await (httpDelete ?? _defaultHttpDelete)(uri: uri, headers: headers);
    return await _awaitLro(
      operation: response,
      headers: headers,
      httpGet: httpGet,
    );
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Updates an existing data agent resource.
Future<Map<String, Object?>> updateDataAgent({
  required String dataAgentName,
  required Object agentConfig,
  required String updateMask,
  required Object credentials,
  Object? settings,
  ToolContext? toolContext,
  DataAgentHttpPatch? httpPatch,
  DataAgentHttpGet? httpGet,
}) async {
  try {
    final DataAgentToolConfig config = settings is DataAgentToolConfig
        ? settings
        : DataAgentToolConfig.fromObject(settings);
    if (!config.enableDataAgentModification) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details':
            'Data agent mutation is disabled. Enable it by setting '
            '`enable_data_agent_modification=True` in DataAgentToolConfig.',
      };
    }
    final Map<String, Object?>? nameError = _validateDataAgentName(
      dataAgentName,
    );
    if (nameError != null) {
      return nameError;
    }
    final List<String> fields = updateMask
        .split(',')
        .map((String f) => f.trim())
        .where((String f) => f.isNotEmpty)
        .toList();
    if (fields.isEmpty) {
      return <String, Object?>{
        'status': 'ERROR',
        'error_details':
            'update_mask must be a non-empty comma-separated list of fields, e.g. "displayName,description".',
      };
    }
    for (final String field in fields) {
      if (!_updateMaskFieldRe.hasMatch(field)) {
        return <String, Object?>{
          'status': 'ERROR',
          'error_details':
              "Invalid update_mask field '$field'. Expected field path like 'displayName'.",
        };
      }
    }
    final Map<String, Object?> payload = agentConfig is String
        ? (_tryDecodeJson(agentConfig) as Map<String, Object?>? ??
              <String, Object?>{})
        : _readMap(agentConfig);

    final Map<String, String> headers = _getHttpHeaders(
      credentials,
      toolName: 'update_data_agent',
    );
    final String cleanMask = fields.join(',');
    final Uri uri = Uri.parse(
      '$dataAgentBaseUrl/$dataAgentName',
    ).replace(queryParameters: <String, String>{'updateMask': cleanMask});
    final Map<String, Object?> response =
        await (httpPatch ?? _defaultHttpPatch)(
          uri: uri,
          payload: payload,
          headers: headers,
        );
    return await _awaitLro(
      operation: response,
      headers: headers,
      httpGet: httpGet,
    );
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Fetches metadata for a single data agent resource.
Future<Map<String, Object?>> getDataAgentInfo({
  required String dataAgentName,
  required Object credentials,
  Object? settings,
  ToolContext? toolContext,
  DataAgentHttpGet? httpGet,
  String toolName = 'get_data_agent_info',
}) async {
  try {
    final Map<String, Object?>? nameError = _validateDataAgentName(
      dataAgentName,
    );
    if (nameError != null) {
      return nameError;
    }
    final Map<String, String> headers = _getHttpHeaders(
      credentials,
      toolName: toolName,
    );
    final Uri uri = Uri.parse('$dataAgentBaseUrl/$dataAgentName');
    final Map<String, Object?> response = await (httpGet ?? _defaultHttpGet)(
      uri: uri,
      headers: headers,
    );
    return <String, Object?>{'status': 'SUCCESS', 'response': response};
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

/// Sends [query] to a data agent chat endpoint and returns normalized output.
Future<Map<String, Object?>> askDataAgent({
  required String dataAgentName,
  required String query,
  required Object credentials,
  Object? settings,
  required ToolContext toolContext,
  DataAgentHttpGet? httpGet,
  DataAgentStreamPost? streamPost,
}) async {
  try {
    final DataAgentToolConfig config = DataAgentToolConfig.fromObject(settings);
    final Map<String, String> headers = _getHttpHeaders(
      credentials,
      toolName: 'ask_data_agent',
    );

    final Map<String, Object?> agentInfo = await getDataAgentInfo(
      dataAgentName: dataAgentName,
      credentials: credentials,
      httpGet: httpGet,
      toolName: 'ask_data_agent',
    );
    if (agentInfo['status'] == 'ERROR') {
      return agentInfo;
    }

    final String parent = _extractParentResource(dataAgentName);
    final Uri chatUri = Uri.parse('$dataAgentBaseUrl/$parent:chat');
    final Map<String, Object?> chatPayload = <String, Object?>{
      'messages': <Object?>[
        <String, Object?>{
          'userMessage': <String, Object?>{'text': query},
        },
      ],
      'dataAgentContext': <String, Object?>{'dataAgent': dataAgentName},
      'clientIdEnum': dataAgentClientId,
    };

    final List<String> lines = await (streamPost ?? _defaultStreamPost)(
      uri: chatUri,
      payload: chatPayload,
      headers: headers,
    );
    final List<Map<String, Object?>> response = _getStream(
      lines: lines,
      maxQueryResultRows: config.maxQueryResultRows,
    );
    return <String, Object?>{'status': 'SUCCESS', 'response': response};
  } catch (error) {
    return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
  }
}

Map<String, String> _getHttpHeaders(
  Object credentials, {
  required String toolName,
}) {
  final String? token = _extractAccessToken(credentials);
  if (token == null || token.isEmpty) {
    throw ArgumentError(
      'The provided credentials object does not have a valid access token.',
    );
  }
  final Map<String, String> baseHeaders = gdaHeaders(toolName);
  return <String, String>{
    'authorization': 'Bearer $token',
    'content-type': baseHeaders['Content-Type']!,
    'x-goog-api-client': baseHeaders['x-goog-api-client']!,
  };
}

String _extractParentResource(String dataAgentName) {
  final int marker = dataAgentName.lastIndexOf('/dataAgents/');
  if (marker <= 0) {
    return dataAgentName;
  }
  return dataAgentName.substring(0, marker);
}

List<Map<String, Object?>> _getStream({
  required List<String> lines,
  required int maxQueryResultRows,
}) {
  String accumulator = '';
  final List<Map<String, Object?>> messages = <Map<String, Object?>>[];

  for (final String rawLine in lines) {
    final String decodedLine = rawLine.trim();
    if (decodedLine.isEmpty) {
      continue;
    }

    if (decodedLine == '[{') {
      accumulator = '{';
    } else if (decodedLine == '}]') {
      accumulator = '$accumulator}';
    } else if (decodedLine == ',') {
      continue;
    } else {
      accumulator += decodedLine;
    }

    final Object? decoded = _tryDecodeJson(accumulator);
    if (decoded is! Map) {
      continue;
    }
    final Map<String, Object?> dataJson = _readMap(decoded);
    if (!dataJson.containsKey('systemMessage')) {
      if (dataJson.containsKey('error')) {
        _appendMessage(messages, _handleError(_readMap(dataJson['error'])));
      }
      continue;
    }

    final Map<String, Object?> systemMessage = _readMap(
      dataJson['systemMessage'],
    );
    if (systemMessage.containsKey('text')) {
      _appendMessage(
        messages,
        _handleTextResponse(_readMap(systemMessage['text'])),
      );
    } else if (systemMessage.containsKey('schema')) {
      _appendMessage(
        messages,
        _handleSchemaResponse(_readMap(systemMessage['schema'])),
      );
    } else if (systemMessage.containsKey('data')) {
      _appendMessage(
        messages,
        _handleDataResponse(
          _readMap(systemMessage['data']),
          maxQueryResultRows,
        ),
      );
    }
    accumulator = '';
  }

  return messages;
}

String _formatBqTableRef(Map<String, Object?> tableRef) {
  final String projectId = _readString(tableRef['projectId']) ?? '';
  final String datasetId = _readString(tableRef['datasetId']) ?? '';
  final String tableId = _readString(tableRef['tableId']) ?? '';
  return '$projectId.$datasetId.$tableId';
}

Map<String, Object?> _formatSchemaAsDict(Map<String, Object?> data) {
  final List<Object?> fields = _readList(data['fields']);
  if (fields.isEmpty) {
    return <String, Object?>{'columns': <Object?>[]};
  }

  final List<List<String>> rows = <List<String>>[];
  for (final Object? item in fields) {
    final Map<String, Object?> field = _readMap(item);
    rows.add(<String>[
      _readString(field['name']) ?? '',
      _readString(field['type']) ?? '',
      _readString(field['description']) ?? '',
      _readString(field['mode']) ?? '',
    ]);
  }
  return <String, Object?>{
    'headers': const <String>['Column', 'Type', 'Description', 'Mode'],
    'rows': rows,
  };
}

Map<String, Object?> _formatDatasourceAsDict(Map<String, Object?> datasource) {
  final Map<String, Object?> tableRef = _readMap(
    datasource['bigqueryTableReference'],
  );
  final Map<String, Object?> schema = _formatSchemaAsDict(
    _readMap(datasource['schema']),
  );
  return <String, Object?>{
    'source_name': _formatBqTableRef(tableRef),
    'schema': schema,
  };
}

Map<String, Object?> _handleTextResponse(Map<String, Object?> response) {
  final List<Object?> parts = _readList(response['parts']);
  return <String, Object?>{
    'Answer': parts.map((Object? part) => '$part').join(),
  };
}

Map<String, Object?> _handleSchemaResponse(Map<String, Object?> response) {
  if (response.containsKey('query')) {
    final Map<String, Object?> query = _readMap(response['query']);
    return <String, Object?>{'Question': _readString(query['question']) ?? ''};
  }

  if (response.containsKey('result')) {
    final Map<String, Object?> result = _readMap(response['result']);
    final List<Object?> datasources = _readList(result['datasources']);
    final List<Map<String, Object?>> formattedSources = datasources
        .map((Object? item) => _formatDatasourceAsDict(_readMap(item)))
        .toList();
    return <String, Object?>{'Schema Resolved': formattedSources};
  }

  return <String, Object?>{};
}

Map<String, Object?> _handleDataResponse(
  Map<String, Object?> response,
  int maxQueryResultRows,
) {
  if (response.containsKey('query')) {
    final Map<String, Object?> query = _readMap(response['query']);
    return <String, Object?>{
      'Retrieval Query': <String, Object?>{
        'Query Name': _readString(query['name']) ?? 'N/A',
        'Question': _readString(query['question']) ?? 'N/A',
      },
    };
  }

  if (response.containsKey('generatedSql')) {
    return <String, Object?>{
      'SQL Generated': _readString(response['generatedSql']) ?? '',
    };
  }

  if (response.containsKey('result')) {
    final Map<String, Object?> result = _readMap(response['result']);
    final Map<String, Object?> schema = _readMap(result['schema']);
    final List<Object?> schemaFields = _readList(schema['fields']);
    final List<String> headers = schemaFields
        .map((Object? field) => _readString(_readMap(field)['name']) ?? '')
        .toList();

    final List<Object?> allRows = _readList(result['data']);
    final int totalRows = allRows.length;
    final int cap = maxQueryResultRows < 0 ? 0 : maxQueryResultRows;
    final List<List<Object?>> compactRows = <List<Object?>>[];
    for (final Object? rowValue in allRows.take(cap)) {
      final Map<String, Object?> row = _readMap(rowValue);
      compactRows.add(
        headers.map((String header) => row[header]).toList(growable: false),
      );
    }

    String summary = 'Showing all $totalRows rows.';
    if (totalRows > maxQueryResultRows) {
      summary =
          'Showing the first ${compactRows.length} of $totalRows total rows.';
    }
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

void _appendMessage(
  List<Map<String, Object?>> messages,
  Map<String, Object?> newMessage,
) {
  if (newMessage.isEmpty) {
    return;
  }
  messages.add(newMessage);
}

Future<Map<String, Object?>> _defaultHttpGet({
  required Uri uri,
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.getUrl(uri);
    headers.forEach(request.headers.set);
    final HttpClientResponse response = await request.close();
    final String body = await utf8.decodeStream(response);
    if (response.statusCode >= 400) {
      throw HttpException('GET $uri failed (${response.statusCode}): $body');
    }
    final Object? decoded = body.isEmpty
        ? <String, Object?>{}
        : _tryDecodeJson(body);
    return _readMap(decoded);
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Object?>> _defaultHttpPost({
  required Uri uri,
  required Map<String, Object?> payload,
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.postUrl(uri);
    headers.forEach(request.headers.set);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(payload));
    final HttpClientResponse response = await request.close();
    final String body = await utf8.decodeStream(response);
    if (response.statusCode >= 400) {
      throw HttpException('POST $uri failed (${response.statusCode}): $body');
    }
    final Object? decoded = body.isEmpty
        ? <String, Object?>{}
        : _tryDecodeJson(body);
    return _readMap(decoded);
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Object?>> _defaultHttpPatch({
  required Uri uri,
  required Map<String, Object?> payload,
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.patchUrl(uri);
    headers.forEach(request.headers.set);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(payload));
    final HttpClientResponse response = await request.close();
    final String body = await utf8.decodeStream(response);
    if (response.statusCode >= 400) {
      throw HttpException('PATCH $uri failed (${response.statusCode}): $body');
    }
    final Object? decoded = body.isEmpty
        ? <String, Object?>{}
        : _tryDecodeJson(body);
    return _readMap(decoded);
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, Object?>> _defaultHttpDelete({
  required Uri uri,
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.deleteUrl(uri);
    headers.forEach(request.headers.set);
    final HttpClientResponse response = await request.close();
    final String body = await utf8.decodeStream(response);
    if (response.statusCode >= 400) {
      throw HttpException('DELETE $uri failed (${response.statusCode}): $body');
    }
    final Object? decoded = body.isEmpty
        ? <String, Object?>{}
        : _tryDecodeJson(body);
    return _readMap(decoded);
  } finally {
    client.close(force: true);
  }
}

Future<List<String>> _defaultStreamPost({
  required Uri uri,
  required Map<String, Object?> payload,
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.postUrl(uri);
    headers.forEach(request.headers.set);
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(payload));

    final HttpClientResponse response = await request.close();
    final String body = await utf8.decodeStream(response);
    if (response.statusCode >= 400) {
      throw HttpException('POST $uri failed (${response.statusCode}): $body');
    }

    final List<String> lines = <String>[];
    for (final String line in const LineSplitter().convert(body)) {
      if (line.startsWith('data:')) {
        final String content = line.substring(5).trimLeft();
        if (content == '[DONE]') {
          continue;
        }
        lines.add(content);
      } else {
        lines.add(line);
      }
    }
    return lines;
  } finally {
    client.close(force: true);
  }
}

String? _extractAccessToken(Object credentials) {
  if (credentials is GoogleOAuthCredential) {
    return credentials.accessToken;
  }
  if (credentials is AuthCredential) {
    return credentials.oauth2?.accessToken;
  }
  if (credentials is Map) {
    return _readString(credentials['token']) ??
        _readString(credentials['access_token']);
  }
  if (credentials is String && credentials.isNotEmpty) {
    return credentials;
  }
  return null;
}

Object? _tryDecodeJson(String value) {
  try {
    return jsonDecode(value);
  } catch (_) {
    return null;
  }
}

Map<String, Object?> _readMap(Object? value) {
  if (value is Map<String, Object?>) {
    return value;
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

List<Object?> _readList(Object? value) {
  if (value is List<Object?>) {
    return value;
  }
  if (value is List) {
    return value.cast<Object?>();
  }
  return <Object?>[];
}

String? _readString(Object? value) {
  if (value == null) {
    return null;
  }
  return '$value';
}
