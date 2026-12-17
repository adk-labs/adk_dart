import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:http/http.dart' as http;

const String _httpHeaderAccept = 'accept';
const String _httpHeaderContentType = 'content-type';
const int _httpStatusMethodNotAllowed = 405;
const int _httpStatusNotFound = 404;

/// Connection options for an MCP server that supports Streamable HTTP.
///
/// ```dart
/// final params = StreamableHTTPConnectionParams(
///   url: 'https://example.com/mcp',
///   headers: {'Authorization': 'Bearer token'},
/// );
/// ```
class StreamableHTTPConnectionParams {
  /// Creates connection options for a Streamable HTTP endpoint.
  StreamableHTTPConnectionParams({
    required this.url,
    Map<String, String>? headers,
  }) : headers = headers ?? <String, String>{};

  /// The MCP server endpoint URL.
  final String url;

  /// Additional HTTP headers sent with every request.
  final Map<String, String> headers;
}

/// Content returned by [`resources/read`](https://modelcontextprotocol.io/specification/2025-11-05/server/resources#reading-resources).
class McpResourceContent {
  /// Creates a parsed resource content item.
  McpResourceContent({this.text, this.blob, this.mimeType});

  /// The UTF-8 text payload, when the resource is text-based.
  final String? text;

  /// The base64-encoded payload, when the resource is binary.
  final String? blob;

  /// The MIME type associated with [text] or [blob].
  final String? mimeType;
}

/// A server-originated MCP message delivered by this client.
class McpServerMessage {
  /// Creates a server message wrapper.
  McpServerMessage({
    required this.url,
    required this.method,
    required this.params,
    this.id,
  });

  /// The remote endpoint URL that produced this message.
  final String url;

  /// The JSON-RPC method name.
  final String method;

  /// The method parameter object.
  final Map<String, Object?> params;

  /// The JSON-RPC id when this is a request; `null` for notifications.
  final Object? id;

  /// Whether this message is a JSON-RPC notification.
  bool get isNotification => id == null;

  /// Whether this message is a `resources/list_changed` notification.
  bool get isResourceListChangedNotification =>
      method == mcpMethodResourcesListChangedNotification;

  /// Whether this message is a `resources/updated` notification.
  bool get isResourceUpdatedNotification =>
      method == mcpMethodResourcesUpdatedNotification;

  /// Whether this message is a `prompts/list_changed` notification.
  bool get isPromptListChangedNotification =>
      method == mcpMethodPromptsListChangedNotification;

  /// Whether this message is a `tools/list_changed` notification.
  bool get isToolListChangedNotification =>
      method == mcpMethodToolsListChangedNotification;

  /// Whether this message is a `tasks/status` notification.
  bool get isTaskStatusNotification =>
      method == mcpMethodTasksStatusNotification;

  /// Whether this message is a logging message notification.
  bool get isLoggingMessageNotification =>
      method == mcpMethodLoggingMessageNotification;

  /// Whether this message is an elicitation completion notification.
  bool get isElicitationCompleteNotification =>
      method == mcpMethodElicitationCompleteNotification;
}

/// Handles server notifications and request-shaped messages.
typedef McpServerMessageHandler = void Function(McpServerMessage message);

/// Handles server-initiated requests and returns the JSON-serializable result.
typedef McpServerRequestHandler =
    FutureOr<Object?> Function(McpServerMessage request);

/// Builds an HTTP client instance used for MCP requests.
typedef HttpClientFactory = http.Client Function();

/// JSON-RPC client for MCP servers that expose the Streamable HTTP transport.
///
/// ```dart
/// final client = McpRemoteClient(
///   clientInfoName: 'adk-client',
///   clientInfoVersion: '1.0.0',
/// );
/// final params = StreamableHTTPConnectionParams(
///   url: 'https://example.com/mcp',
/// );
/// final tools = await client.listTools(connectionParams: params);
/// ```
class McpRemoteClient {
  /// Creates an MCP Streamable HTTP client.
  McpRemoteClient({
    required this.clientInfoName,
    required this.clientInfoVersion,
    this.onServerMessage,
    this.onServerRequest,
    this.latestProtocolVersion = mcpLatestProtocolVersion,
    Set<String>? supportedProtocolVersions,
    Map<String, Object?>? clientCapabilities,
    this.requestTimeout = const Duration(seconds: 30),
    HttpClientFactory? httpClientFactory,
  }) : supportedProtocolVersions =
           supportedProtocolVersions ?? mcpSupportedProtocolVersions,
       clientCapabilities = clientCapabilities ?? const <String, Object?>{},
       _httpClientFactory = httpClientFactory ?? http.Client.new;

  /// Name sent in the MCP `initialize.clientInfo.name` field.
  final String clientInfoName;

  /// Version sent in the MCP `initialize.clientInfo.version` field.
  final String clientInfoVersion;

  /// Callback invoked for server notifications and request-shaped messages.
  final McpServerMessageHandler? onServerMessage;

  /// Callback used to handle server-initiated requests.
  final McpServerRequestHandler? onServerRequest;

  /// Protocol version advertised during initialization.
  final String latestProtocolVersion;

  /// Protocol versions accepted from the server.
  final Set<String> supportedProtocolVersions;

  /// Capabilities advertised by the client during initialization.
  final Map<String, Object?> clientCapabilities;

  /// Timeout for individual HTTP requests.
  final Duration requestTimeout;
  final HttpClientFactory _httpClientFactory;

  final Set<String> _initializedUrls = <String>{};
  final Map<String, Future<void>> _initializationTasksByUrl =
      <String, Future<void>>{};
  final Map<String, String> _negotiatedProtocolVersionByUrl =
      <String, String>{};
  final Map<String, String> _sessionIdByUrl = <String, String>{};
  final Map<String, Map<String, Object?>> _capabilitiesByUrl =
      <String, Map<String, Object?>>{};
  final Map<String, StreamableHTTPConnectionParams> _connectionParamsByUrl =
      <String, StreamableHTTPConnectionParams>{};
  final Map<String, Map<String, String>> _lastRequestHeadersByUrl =
      <String, Map<String, String>>{};
  final Map<String, int> _sessionEpochByUrl = <String, int>{};
  int _requestSequence = 1;

  /// Whether [connectionParams] targets an `http` or `https` URL.
  bool isRemoteCapable(StreamableHTTPConnectionParams connectionParams) {
    final Uri? uri = Uri.tryParse(connectionParams.url);
    if (uri == null) {
      return false;
    }
    return uri.scheme == 'http' || uri.scheme == 'https';
  }

  /// Returns the negotiated protocol version for [connectionParams], if any.
  String? negotiatedProtocolVersion(
    StreamableHTTPConnectionParams connectionParams,
  ) {
    return _negotiatedProtocolVersionByUrl[connectionParams.url];
  }

  /// Returns the negotiated MCP session id for [connectionParams], if any.
  String? sessionId(StreamableHTTPConnectionParams connectionParams) {
    return _sessionIdByUrl[connectionParams.url];
  }

  /// Returns a copy of negotiated server capabilities for [connectionParams].
  Map<String, Object?> negotiatedCapabilities(
    StreamableHTTPConnectionParams connectionParams,
  ) {
    return Map<String, Object?>.from(
      _capabilitiesByUrl[connectionParams.url] ?? const <String, Object?>{},
    );
  }

  /// Whether [capabilityName] was negotiated for [connectionParams].
  bool hasNegotiatedCapability(
    StreamableHTTPConnectionParams connectionParams,
    String capabilityName,
  ) {
    final Map<String, Object?>? capabilities =
        _capabilitiesByUrl[connectionParams.url];
    if (capabilities == null) {
      return false;
    }
    final Object? raw = capabilities[capabilityName];
    if (raw is bool) {
      return raw;
    }
    return raw is Map;
  }

  /// Initializes the remote MCP session once per endpoint URL.
  ///
  /// Throws a [StateError] when the server returns an unsupported or missing
  /// protocol version.
  Future<void> ensureInitialized(
    StreamableHTTPConnectionParams connectionParams, {
    Map<String, String>? headers,
    Map<String, Object?>? clientCapabilitiesOverride,
  }) async {
    if (!isRemoteCapable(connectionParams)) {
      return;
    }

    final String url = connectionParams.url;
    if (_initializedUrls.contains(url)) {
      return;
    }

    final Future<void>? pending = _initializationTasksByUrl[url];
    if (pending != null) {
      await pending;
      return;
    }

    final int epoch = _sessionEpochByUrl[url] ?? 0;
    late final Future<void> task;
    task = () async {
      final _McpJsonRpcCallResponse initialized = await _jsonRpcCallInternal(
        connectionParams: connectionParams,
        method: 'initialize',
        params: <String, Object?>{
          'protocolVersion': latestProtocolVersion,
          'capabilities': clientCapabilitiesOverride ?? clientCapabilities,
          'clientInfo': <String, Object?>{
            'name': clientInfoName,
            'version': clientInfoVersion,
          },
        },
        headers: headers,
        includeSessionHeaders: false,
        includeProtocolHeader: false,
      );
      if ((_sessionEpochByUrl[url] ?? 0) != epoch) {
        throw StateError('MCP remote session was closed during initialization.');
      }

      final Map<String, Object?> result = _asStringObjectMap(
        initialized.result,
      );
      final String protocolVersion = _asString(
        result['protocolVersion'],
      ).trim();
      if (protocolVersion.isEmpty) {
        throw StateError(
          'MCP initialize response is missing `protocolVersion`.',
        );
      }
      if (!supportedProtocolVersions.contains(protocolVersion)) {
        throw StateError(
          'Unsupported MCP protocol version from server: $protocolVersion. '
          'Supported versions: ${supportedProtocolVersions.join(', ')}',
        );
      }
      _negotiatedProtocolVersionByUrl[url] = protocolVersion;

      _capabilitiesByUrl[url] = _asStringObjectMap(result['capabilities']);

      final String sessionId =
          initialized.sessionId ??
          _headerValue(initialized.headers, 'MCP-Session-Id') ??
          _asString(result['sessionId']).trim();
      if (sessionId.isNotEmpty) {
        _sessionIdByUrl[url] = sessionId;
      } else {
        _sessionIdByUrl.remove(url);
      }

      await _jsonRpcNotifyWithRecovery(
        connectionParams: connectionParams,
        method: 'notifications/initialized',
        params: const <String, Object?>{},
        headers: headers,
        allowSessionRecovery: true,
      );
      if ((_sessionEpochByUrl[url] ?? 0) != epoch) {
        _negotiatedProtocolVersionByUrl.remove(url);
        _capabilitiesByUrl.remove(url);
        _sessionIdByUrl.remove(url);
        throw StateError('MCP remote session was closed during initialization.');
      }

      _initializedUrls.add(url);
    }();

    _initializationTasksByUrl[url] = task;
    try {
      await task;
    } finally {
      if (identical(_initializationTasksByUrl[url], task)) {
        _initializationTasksByUrl.remove(url);
      }
    }
  }

  /// Sends a JSON-RPC request and returns the decoded `result`.
  ///
  /// This method automatically initializes the remote session for every method
  /// except `initialize`.
  Future<Object?> call({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
  }) async {
    if (method != 'initialize') {
      await ensureInitialized(connectionParams, headers: headers);
    }
    final _McpJsonRpcCallResponse response = await _jsonRpcCallWithRecovery(
      connectionParams: connectionParams,
      method: method,
      params: params,
      headers: headers,
      allowSessionRecovery: true,
    );
    return response.result;
  }

  /// Calls [call] and optionally suppresses handled errors by returning `null`.
  Future<Object?> tryCall({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
    Set<int> suppressJsonRpcErrorCodes = const <int>{},
    bool suppressErrors = false,
  }) async {
    try {
      return await call(
        connectionParams: connectionParams,
        method: method,
        params: params,
        headers: headers,
      );
    } on McpJsonRpcException catch (error) {
      if (suppressErrors) {
        return null;
      }
      if (error.code != null &&
          suppressJsonRpcErrorCodes.contains(error.code)) {
        return null;
      }
      rethrow;
    } catch (_) {
      if (suppressErrors) {
        return null;
      }
      rethrow;
    }
  }

  /// Collects paginated map results by following each `nextCursor` value.
  ///
  /// The method stops when no next cursor is returned, a cursor repeats,
  /// [maxPages] pages have been read, or the underlying request resolves to
  /// `null`.
  Future<List<Map<String, Object?>>> collectPaginatedMaps({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required String resultArrayField,
    Map<String, String>? headers,
    Set<int> suppressJsonRpcErrorCodes = const <int>{},
    bool suppressErrors = false,
    int maxPages = 100,
  }) async {
    final List<Map<String, Object?>> collected = <Map<String, Object?>>[];
    String? cursor;
    final Set<String> seenCursors = <String>{};

    for (int pageIndex = 0; pageIndex < maxPages; pageIndex += 1) {
      final Map<String, Object?> params = <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      };
      final Object? result = await tryCall(
        connectionParams: connectionParams,
        method: method,
        params: params,
        headers: headers,
        suppressJsonRpcErrorCodes: suppressJsonRpcErrorCodes,
        suppressErrors: suppressErrors,
      );
      if (result == null) {
        break;
      }

      final Map<String, Object?> map = _asStringObjectMap(result);
      final String nextCursor = _asString(map['nextCursor']).trim();
      if (nextCursor.isNotEmpty && seenCursors.contains(nextCursor)) {
        developer.log(
          'MCP server repeated pagination cursor "$nextCursor"; stopping after '
          '${collected.length} items.',
          name: 'adk_mcp.remote_client',
        );
        break;
      }
      for (final Object? raw in _asObjectList(map[resultArrayField])) {
        collected.add(_asStringObjectMap(raw));
      }

      if (nextCursor.isEmpty) {
        break;
      }
      seenCursors.add(nextCursor);
      cursor = nextCursor;
      if (pageIndex + 1 >= maxPages) {
        developer.log(
          'MCP server exceeded $maxPages $method pages; stopping after '
          '${collected.length} items.',
          name: 'adk_mcp.remote_client',
        );
      }
    }

    return collected;
  }

  /// Sends a JSON-RPC notification to the server.
  Future<void> notify({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
  }) async {
    await ensureInitialized(connectionParams, headers: headers);
    await _jsonRpcNotifyWithRecovery(
      connectionParams: connectionParams,
      method: method,
      params: params,
      headers: headers,
      allowSessionRecovery: true,
    );
  }

  /// Attempts to terminate the current MCP session on the server.
  ///
  /// When [allowMethodNotAllowed] is `true`, a `405` response is treated as a
  /// successful local teardown.
  Future<void> terminateSession({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, String>? headers,
    bool allowMethodNotAllowed = true,
  }) async {
    final String url = connectionParams.url;
    final String? sessionId = _sessionIdByUrl[url];
    if (sessionId == null || sessionId.isEmpty) {
      return;
    }

    final Uri uri = Uri.parse(connectionParams.url);
    final String protocolVersion =
        _negotiatedProtocolVersionByUrl[url] ?? latestProtocolVersion;
    final Map<String, String> mergedHeaders = <String, String>{
      ...connectionParams.headers,
      ...?headers,
      'MCP-Session-Id': sessionId,
      'MCP-Protocol-Version': protocolVersion,
      _httpHeaderAccept: 'application/json, text/event-stream',
    };

    final http.Client client = _httpClientFactory();
    try {
      final http.Response response = await client
          .delete(uri, headers: mergedHeaders)
          .timeout(requestTimeout);
      if (response.statusCode == _httpStatusMethodNotAllowed &&
          allowMethodNotAllowed) {
        _resetRemoteSession(url);
        return;
      }
      if (response.statusCode >= 400) {
        throw McpHttpStatusException(
          uri: uri,
          statusCode: response.statusCode,
          body: response.body,
        );
      }
      _resetRemoteSession(url);
    } finally {
      client.close();
    }
  }

  /// Opens a single Server-Sent Events stream and yields server messages.
  ///
  /// Incoming server requests are handled through [onServerRequest]. Response
  /// objects are consumed internally and are not yielded.
  Stream<McpServerMessage> readServerMessagesOnce({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, String>? headers,
    String? lastEventId,
  }) async* {
    await ensureInitialized(connectionParams, headers: headers);

    final String url = connectionParams.url;
    final String protocolVersion =
        _negotiatedProtocolVersionByUrl[url] ?? latestProtocolVersion;

    final http.Client client = _httpClientFactory();
    final Uri uri = Uri.parse(connectionParams.url);
    final http.Request request = http.Request('GET', uri);
    request.headers[_httpHeaderAccept] = 'text/event-stream';
    request.headers['MCP-Protocol-Version'] = protocolVersion;
    final String? sessionId = _sessionIdByUrl[url];
    if (sessionId != null && sessionId.isNotEmpty) {
      request.headers['MCP-Session-Id'] = sessionId;
    }
    request.headers.addAll(connectionParams.headers);
    if (headers != null) {
      request.headers.addAll(headers);
    }
    if (lastEventId != null && lastEventId.trim().isNotEmpty) {
      request.headers['Last-Event-ID'] = lastEventId.trim();
    }

    final http.StreamedResponse response = await client
        .send(request)
        .timeout(requestTimeout);
    if (response.statusCode >= 400) {
      final String body = await response.stream.bytesToString();
      throw McpHttpStatusException(
        uri: uri,
        statusCode: response.statusCode,
        body: body,
      );
    }

    final String contentType =
        response.headers[_httpHeaderContentType]?.toLowerCase() ?? '';
    if (!contentType.contains('text/event-stream')) {
      final String body = await response.stream.bytesToString();
      throw FormatException(
        'Expected text/event-stream for GET server messages, got `$contentType` '
        'with body: $body',
      );
    }

    final List<String> dataLines = <String>[];
    Future<McpServerMessage?> flush() async {
      if (dataLines.isEmpty) {
        return null;
      }
      final String payload = dataLines.join('\n').trim();
      dataLines.clear();
      if (payload.isEmpty) {
        return null;
      }
      Object? decoded;
      try {
        decoded = jsonDecode(payload);
      } catch (_) {
        return null;
      }
      if (decoded is! Map) {
        return null;
      }
      final Map<String, Object?> map = decoded.map(
        (Object? key, Object? value) =>
            MapEntry<String, Object?>('$key', value),
      );
      if (_isRequestObject(map)) {
        await _handleIncomingRequest(url, map);
        return null;
      }
      if (_isResponseObject(map)) {
        return null;
      }
      final String method = _asString(map['method']).trim();
      if (method.isEmpty) {
        return null;
      }
      final McpServerMessage message = McpServerMessage(
        url: url,
        method: method,
        params: _asStringObjectMap(map['params']),
        id: map['id'],
      );
      onServerMessage?.call(message);
      return message;
    }

    try {
      await for (final String line
          in response.stream
              .transform(utf8.decoder)
              .transform(const LineSplitter())) {
        if (line.isEmpty) {
          final McpServerMessage? message = await flush();
          if (message != null) {
            yield message;
          }
          continue;
        }
        if (line.startsWith(':')) {
          continue;
        }
        if (line.startsWith('data:')) {
          String data = line.substring(5);
          if (data.startsWith(' ')) {
            data = data.substring(1);
          }
          dataLines.add(data);
        }
      }
      final McpServerMessage? message = await flush();
      if (message != null) {
        yield message;
      }
    } finally {
      client.close();
    }
  }

  /// Sends a `ping` request to the server.
  Future<Map<String, Object?>> ping({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, Object?> params = const <String, Object?>{},
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'ping',
      params: params,
      headers: headers,
    );
  }

  /// Sends a `completion/complete` request.
  ///
  /// [ref] identifies the completion target and [argument] provides the value
  /// to complete.
  Future<Map<String, Object?>> complete({
    required StreamableHTTPConnectionParams connectionParams,
    required Map<String, Object?> ref,
    required Object? argument,
    Map<String, Object?>? context,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'completion/complete',
      params: <String, Object?>{
        'ref': ref,
        'argument': <String, Object?>{'value': argument},
        if (context != null && context.isNotEmpty) 'context': context,
      },
      headers: headers,
    );
  }

  /// Sends a `logging/setLevel` request.
  ///
  /// Throws an [ArgumentError] when [level] is not in [mcpLoggingLevels].
  Future<Map<String, Object?>> setLoggingLevel({
    required StreamableHTTPConnectionParams connectionParams,
    required String level,
    Map<String, String>? headers,
  }) async {
    _validateLoggingLevel(level);
    return _callMap(
      connectionParams: connectionParams,
      method: 'logging/setLevel',
      params: <String, Object?>{'level': level},
      headers: headers,
    );
  }

  /// Fetches one page from `resources/list`.
  Future<Map<String, Object?>> listResourcesPage({
    required StreamableHTTPConnectionParams connectionParams,
    String? cursor,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      headers: headers,
    );
  }

  /// Lists all resources, following pagination automatically.
  Future<List<Map<String, Object?>>> listResources({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, String>? headers,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'resources/list',
      resultArrayField: 'resources',
      headers: headers,
    );
  }

  /// Fetches one page from `resources/templates/list`.
  Future<Map<String, Object?>> listResourceTemplatesPage({
    required StreamableHTTPConnectionParams connectionParams,
    String? cursor,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/templates/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      headers: headers,
    );
  }

  /// Lists all resource templates, following pagination automatically.
  Future<List<Map<String, Object?>>> listResourceTemplates({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, String>? headers,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'resources/templates/list',
      resultArrayField: 'resourceTemplates',
      headers: headers,
    );
  }

  /// Reads a resource by its MCP URI.
  Future<Map<String, Object?>> readResource({
    required StreamableHTTPConnectionParams connectionParams,
    required String uri,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/read',
      params: <String, Object?>{'uri': uri},
      headers: headers,
    );
  }

  /// Subscribes to change notifications for a resource URI.
  Future<Map<String, Object?>> subscribeResource({
    required StreamableHTTPConnectionParams connectionParams,
    required String uri,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/subscribe',
      params: <String, Object?>{'uri': uri},
      headers: headers,
    );
  }

  /// Removes a subscription for a resource URI.
  Future<Map<String, Object?>> unsubscribeResource({
    required StreamableHTTPConnectionParams connectionParams,
    required String uri,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/unsubscribe',
      params: <String, Object?>{'uri': uri},
      headers: headers,
    );
  }

  /// Fetches one page from `prompts/list`.
  Future<Map<String, Object?>> listPromptsPage({
    required StreamableHTTPConnectionParams connectionParams,
    String? cursor,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'prompts/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      headers: headers,
    );
  }

  /// Lists all prompts, following pagination automatically.
  Future<List<Map<String, Object?>>> listPrompts({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, String>? headers,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'prompts/list',
      resultArrayField: 'prompts',
      headers: headers,
    );
  }

  /// Retrieves prompt details by name.
  Future<Map<String, Object?>> getPrompt({
    required StreamableHTTPConnectionParams connectionParams,
    required String name,
    Map<String, String>? arguments,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'prompts/get',
      params: <String, Object?>{
        'name': name,
        if (arguments != null && arguments.isNotEmpty) 'arguments': arguments,
      },
      headers: headers,
    );
  }

  /// Fetches one page from `tools/list`.
  Future<Map<String, Object?>> listToolsPage({
    required StreamableHTTPConnectionParams connectionParams,
    String? cursor,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tools/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      headers: headers,
    );
  }

  /// Lists all tools, following pagination automatically.
  Future<List<Map<String, Object?>>> listTools({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, String>? headers,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'tools/list',
      resultArrayField: 'tools',
      headers: headers,
    );
  }

  /// Calls a server tool by [name].
  Future<Map<String, Object?>> callTool({
    required StreamableHTTPConnectionParams connectionParams,
    required String name,
    Map<String, Object?> arguments = const <String, Object?>{},
    Map<String, Object?>? task,
    Map<String, Object?>? meta,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tools/call',
      params: <String, Object?>{
        'name': name,
        if (arguments.isNotEmpty) 'arguments': arguments,
        if (task != null && task.isNotEmpty) 'task': task,
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
      headers: headers,
    );
  }

  /// Returns task details for [taskId].
  Future<Map<String, Object?>> getTask({
    required StreamableHTTPConnectionParams connectionParams,
    required String taskId,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/get',
      params: <String, Object?>{'taskId': taskId},
      headers: headers,
    );
  }

  /// Returns the result payload for [taskId].
  Future<Map<String, Object?>> getTaskResult({
    required StreamableHTTPConnectionParams connectionParams,
    required String taskId,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/result',
      params: <String, Object?>{'taskId': taskId},
      headers: headers,
    );
  }

  /// Cancels a task by [taskId].
  Future<Map<String, Object?>> cancelTask({
    required StreamableHTTPConnectionParams connectionParams,
    required String taskId,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/cancel',
      params: <String, Object?>{'taskId': taskId},
      headers: headers,
    );
  }

  /// Fetches one page from `tasks/list`.
  Future<Map<String, Object?>> listTasksPage({
    required StreamableHTTPConnectionParams connectionParams,
    String? cursor,
    Map<String, String>? headers,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
      headers: headers,
    );
  }

  /// Lists all tasks, following pagination automatically.
  Future<List<Map<String, Object?>>> listTasks({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, String>? headers,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'tasks/list',
      resultArrayField: 'tasks',
      headers: headers,
    );
  }

  /// Sends a `notifications/cancelled` notification for a request id.
  Future<void> notifyCancelledRequest({
    required StreamableHTTPConnectionParams connectionParams,
    required Object requestId,
    String? reason,
    Map<String, Object?>? meta,
    Map<String, String>? headers,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/cancelled',
      params: <String, Object?>{
        'requestId': requestId,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
      headers: headers,
    );
  }

  /// Sends a `notifications/progress` notification.
  Future<void> notifyProgress({
    required StreamableHTTPConnectionParams connectionParams,
    required Object progressToken,
    required num progress,
    num? total,
    String? message,
    Map<String, Object?>? meta,
    Map<String, String>? headers,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/progress',
      params: <String, Object?>{
        'progressToken': progressToken,
        'progress': progress,
        ...?total == null ? null : <String, Object?>{'total': total},
        if (message != null && message.trim().isNotEmpty) 'message': message,
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
      headers: headers,
    );
  }

  /// Sends a `notifications/roots/list_changed` notification.
  Future<void> notifyRootsListChanged({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, Object?>? meta,
    Map<String, String>? headers,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/roots/list_changed',
      params: <String, Object?>{
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
      headers: headers,
    );
  }

  /// Sends a `notifications/tasks/status` notification.
  Future<void> notifyTaskStatus({
    required StreamableHTTPConnectionParams connectionParams,
    required Map<String, Object?> status,
    Map<String, String>? headers,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/tasks/status',
      params: status,
      headers: headers,
    );
  }

  /// Sends a `notifications/initialized` notification.
  Future<void> sendInitializedNotification({
    required StreamableHTTPConnectionParams connectionParams,
    Map<String, Object?>? meta,
    Map<String, String>? headers,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/initialized',
      params: <String, Object?>{
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
      headers: headers,
    );
  }

  /// Clears cached session state for all known remote endpoints.
  void clear() {
    for (final String url in _initializationTasksByUrl.keys) {
      _sessionEpochByUrl[url] = (_sessionEpochByUrl[url] ?? 0) + 1;
    }
    for (final String url in _initializedUrls) {
      _sessionEpochByUrl[url] = (_sessionEpochByUrl[url] ?? 0) + 1;
    }
    _initializedUrls.clear();
    _initializationTasksByUrl.clear();
    _negotiatedProtocolVersionByUrl.clear();
    _sessionIdByUrl.clear();
    _capabilitiesByUrl.clear();
    _connectionParamsByUrl.clear();
    _lastRequestHeadersByUrl.clear();
    _requestSequence = 1;
  }

  /// Clears cached session state for a single endpoint.
  void clearConnection(StreamableHTTPConnectionParams connectionParams) {
    _resetRemoteSession(connectionParams.url);
  }

  Future<Map<String, Object?>> _callMap({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
  }) async {
    return _asStringObjectMap(
      await call(
        connectionParams: connectionParams,
        method: method,
        params: params,
        headers: headers,
      ),
    );
  }

  Future<void> _jsonRpcNotifyWithRecovery({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
    required bool allowSessionRecovery,
  }) async {
    final Map<String, Object?> requestBody = <String, Object?>{
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    };

    try {
      await _postJsonRpc(
        connectionParams: connectionParams,
        requestBody: requestBody,
        headers: headers,
        includeSessionHeaders: true,
        includeProtocolHeader: method != 'initialize',
      );
    } on McpHttpStatusException catch (error) {
      final String url = connectionParams.url;
      final bool hasServerSession = _sessionIdByUrl.containsKey(url);
      if (!allowSessionRecovery ||
          error.statusCode != _httpStatusNotFound ||
          !hasServerSession ||
          method == 'initialize') {
        rethrow;
      }
      _resetRemoteSession(url);
      await ensureInitialized(connectionParams, headers: headers);
      await _jsonRpcNotifyWithRecovery(
        connectionParams: connectionParams,
        method: method,
        params: params,
        headers: headers,
        allowSessionRecovery: false,
      );
    }
  }

  Future<_McpJsonRpcCallResponse> _jsonRpcCallWithRecovery({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
    required bool allowSessionRecovery,
  }) async {
    try {
      return await _jsonRpcCallInternal(
        connectionParams: connectionParams,
        method: method,
        params: params,
        headers: headers,
        includeSessionHeaders: method != 'initialize',
        includeProtocolHeader: method != 'initialize',
      );
    } on McpHttpStatusException catch (error) {
      final String url = connectionParams.url;
      final bool hasServerSession = _sessionIdByUrl.containsKey(url);
      if (!allowSessionRecovery ||
          error.statusCode != _httpStatusNotFound ||
          !hasServerSession ||
          method == 'initialize') {
        rethrow;
      }
      _resetRemoteSession(url);
      await ensureInitialized(connectionParams, headers: headers);
      return _jsonRpcCallWithRecovery(
        connectionParams: connectionParams,
        method: method,
        params: params,
        headers: headers,
        allowSessionRecovery: false,
      );
    }
  }

  Future<_McpJsonRpcCallResponse> _jsonRpcCallInternal({
    required StreamableHTTPConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
    required bool includeSessionHeaders,
    required bool includeProtocolHeader,
  }) async {
    final int requestId = _requestSequence++;
    final Map<String, Object?> requestBody = <String, Object?>{
      'jsonrpc': '2.0',
      'id': requestId,
      'method': method,
      'params': params,
    };

    final _McpHttpResponse httpResponse = await _postJsonRpc(
      connectionParams: connectionParams,
      requestBody: requestBody,
      headers: headers,
      includeSessionHeaders: includeSessionHeaders,
      includeProtocolHeader: includeProtocolHeader,
      requestId: requestId,
      requestMethod: method,
    );
    final Map<String, Object?> response = _decodeRpcCallResponse(
      httpResponse: httpResponse,
      requestId: requestId,
      requestMethod: method,
      connectionUrl: connectionParams.url,
    );

    final Object? error = response['error'];
    if (error != null) {
      final Map<String, Object?> map = _asStringObjectMap(error);
      final String message = _asString(map['message']);
      final int? code = _asInt(map['code']);
      throw McpJsonRpcException(
        method: method,
        code: code,
        message: message.isEmpty ? '$error' : message,
      );
    }

    if (!response.containsKey('result')) {
      throw FormatException(
        'MCP response for `$method` is missing both `result` and `error`.',
      );
    }

    return _McpJsonRpcCallResponse(
      result: response['result'],
      headers: httpResponse.headers,
      sessionId: _headerValue(httpResponse.headers, 'MCP-Session-Id'),
    );
  }

  Future<_McpHttpResponse> _postJsonRpc({
    required StreamableHTTPConnectionParams connectionParams,
    required Map<String, Object?> requestBody,
    Map<String, String>? headers,
    required bool includeSessionHeaders,
    required bool includeProtocolHeader,
    int? requestId,
    String? requestMethod,
  }) async {
    final Uri uri = Uri.parse(connectionParams.url);
    final String url = connectionParams.url;
    _connectionParamsByUrl[url] = connectionParams;
    if (headers != null) {
      _lastRequestHeadersByUrl[url] = Map<String, String>.from(headers);
    }
    final String protocolVersion =
        _negotiatedProtocolVersionByUrl[url] ?? latestProtocolVersion;

    final Map<String, String> mergedHeaders = <String, String>{
      ...connectionParams.headers,
      ...?headers,
      if (includeProtocolHeader) 'MCP-Protocol-Version': protocolVersion,
      if (includeSessionHeaders && _sessionIdByUrl[url] != null)
        'MCP-Session-Id': _sessionIdByUrl[url]!,
      _httpHeaderContentType: 'application/json',
      _httpHeaderAccept: 'application/json, text/event-stream',
    };

    final http.Client client = _httpClientFactory();
    try {
      final http.Response response;
      try {
        response = await client
            .post(uri, headers: mergedHeaders, body: jsonEncode(requestBody))
            .timeout(requestTimeout);
      } on TimeoutException catch (_) {
        if (requestId != null && requestMethod != null) {
          await _sendCancellation(
            connectionParams: connectionParams,
            requestId: requestId,
            reason: 'request_timeout',
            headers: headers,
            includeSessionHeaders: includeSessionHeaders,
            includeProtocolHeader: includeProtocolHeader,
          );
        }
        rethrow;
      }

      if (response.statusCode >= 400) {
        throw McpHttpStatusException(
          uri: uri,
          statusCode: response.statusCode,
          body: response.body,
        );
      }

      final Map<String, String> responseHeaders = response.headers.map(
        (String key, String value) => MapEntry(key.toLowerCase(), value),
      );
      return _McpHttpResponse(
        statusCode: response.statusCode,
        body: response.body,
        headers: responseHeaders,
      );
    } finally {
      client.close();
    }
  }

  Future<void> _sendCancellation({
    required StreamableHTTPConnectionParams connectionParams,
    required int requestId,
    required String reason,
    Map<String, String>? headers,
    required bool includeSessionHeaders,
    required bool includeProtocolHeader,
  }) async {
    try {
      await _postJsonRpc(
        connectionParams: connectionParams,
        requestBody: <String, Object?>{
          'jsonrpc': '2.0',
          'method': 'notifications/cancelled',
          'params': <String, Object?>{'requestId': requestId, 'reason': reason},
        },
        headers: headers,
        includeSessionHeaders: includeSessionHeaders,
        includeProtocolHeader: includeProtocolHeader,
      );
    } catch (_) {
      // Best effort cancellation notification.
    }
  }

  Map<String, Object?> _decodeRpcCallResponse({
    required _McpHttpResponse httpResponse,
    required int requestId,
    required String requestMethod,
    required String connectionUrl,
  }) {
    final String body = httpResponse.body.trim();
    if (body.isEmpty) {
      throw FormatException(
        'MCP response for `$requestMethod` is empty; expected JSON-RPC response.',
      );
    }

    final String contentType =
        httpResponse.headers[_httpHeaderContentType]?.toLowerCase() ?? '';
    if (contentType.contains('text/event-stream')) {
      final List<Map<String, Object?>> messages = _decodeSseMessages(body);
      if (messages.isEmpty) {
        throw FormatException(
          'MCP SSE response for `$requestMethod` did not contain JSON-RPC data.',
        );
      }

      Map<String, Object?>? response;
      for (final Map<String, Object?> message in messages) {
        if (_isResponseObject(message)) {
          if (_idMatches(message['id'], requestId) && response == null) {
            response = message;
          }
          continue;
        }
        if (_isRequestObject(message)) {
          unawaited(_handleIncomingRequest(connectionUrl, message));
          continue;
        }
        _emitServerMessage(connectionUrl, message);
      }

      if (response == null) {
        throw FormatException(
          'MCP SSE response for `$requestMethod` did not include a JSON-RPC '
          'response with id=$requestId.',
        );
      }
      return response;
    }

    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw FormatException('MCP response is not a JSON object.');
    }
    final Map<String, Object?> map = decoded.map(
      (Object? key, Object? value) => MapEntry<String, Object?>('$key', value),
    );
    if (_isRequestObject(map)) {
      unawaited(_handleIncomingRequest(connectionUrl, map));
      throw FormatException(
        'MCP response for `$requestMethod` contained a server request instead of '
        'a JSON-RPC response object.',
      );
    }
    if (!_isResponseObject(map)) {
      _emitServerMessage(connectionUrl, map);
      throw FormatException(
        'MCP response for `$requestMethod` is not a JSON-RPC response object.',
      );
    }
    if (!_idMatches(map['id'], requestId)) {
      throw FormatException(
        'MCP response id mismatch for `$requestMethod`: '
        'expected $requestId, got ${map['id']}.',
      );
    }
    return map;
  }

  List<Map<String, Object?>> _decodeSseMessages(String payload) {
    final List<Map<String, Object?>> messages = <Map<String, Object?>>[];
    final List<String> lines = payload.split(RegExp(r'\r?\n'));
    final List<String> dataLines = <String>[];

    void flushEvent() {
      if (dataLines.isEmpty) {
        return;
      }
      final String combined = dataLines.join('\n').trim();
      dataLines.clear();
      if (combined.isEmpty) {
        return;
      }
      try {
        final Object? decoded = jsonDecode(combined);
        if (decoded is Map) {
          messages.add(
            decoded.map(
              (Object? key, Object? value) =>
                  MapEntry<String, Object?>('$key', value),
            ),
          );
        }
      } catch (_) {
        // Ignore non-JSON SSE events.
      }
    }

    for (final String line in lines) {
      if (line.isEmpty) {
        flushEvent();
        continue;
      }
      if (line.startsWith(':')) {
        continue;
      }
      if (line.startsWith('data:')) {
        String data = line.substring(5);
        if (data.startsWith(' ')) {
          data = data.substring(1);
        }
        dataLines.add(data);
      }
    }
    flushEvent();
    return messages;
  }

  bool _isResponseObject(Map<String, Object?> message) {
    return message.containsKey('id') &&
        (message.containsKey('result') || message.containsKey('error'));
  }

  bool _isRequestObject(Map<String, Object?> message) {
    if (!message.containsKey('method')) {
      return false;
    }
    if (!message.containsKey('id')) {
      return false;
    }
    if (message['id'] == null) {
      return false;
    }
    return !message.containsKey('result') && !message.containsKey('error');
  }

  bool _idMatches(Object? id, int expectedRequestId) {
    if (id is int) {
      return id == expectedRequestId;
    }
    if (id is num) {
      return id.toInt() == expectedRequestId;
    }
    if (id is String) {
      return id.trim() == '$expectedRequestId';
    }
    return false;
  }

  void _emitServerMessage(String url, Map<String, Object?> payload) {
    final String method = _asString(payload['method']).trim();
    if (method.isEmpty) {
      return;
    }
    onServerMessage?.call(
      McpServerMessage(
        url: url,
        method: method,
        params: _asStringObjectMap(payload['params']),
        id: payload['id'],
      ),
    );
  }

  Future<void> _handleIncomingRequest(
    String url,
    Map<String, Object?> payload,
  ) async {
    _emitServerMessage(url, payload);

    final Object? id = payload['id'];
    if (id == null) {
      return;
    }

    final String method = _asString(payload['method']).trim();
    final McpServerMessage message = McpServerMessage(
      url: url,
      method: method,
      params: _asStringObjectMap(payload['params']),
      id: id,
    );

    Object? result = const <String, Object?>{};
    Map<String, Object?>? error;
    try {
      if (onServerRequest != null) {
        final Object? handled = await onServerRequest!(message);
        if (handled != null) {
          result = handled;
        }
      } else if (method != 'ping') {
        throw McpServerRequestException(
          code: mcpMethodNotFoundCode,
          message: 'Unsupported server request method: $method',
          method: method,
        );
      }
    } on McpServerRequestException catch (exception) {
      error = <String, Object?>{
        'code': exception.code,
        'message': exception.message,
        if (exception.data != null) 'data': exception.data,
      };
    } catch (exception) {
      error = <String, Object?>{
        'code': mcpServerErrorCode,
        'message': 'Unhandled error while handling server request `$method`.',
        'data': '$exception',
      };
    }

    await _respondToIncomingRequest(
      url: url,
      id: id,
      result: result,
      error: error,
    );
  }

  Future<void> _respondToIncomingRequest({
    required String url,
    required Object id,
    required Object? result,
    Map<String, Object?>? error,
  }) async {
    final StreamableHTTPConnectionParams? connectionParams =
        _connectionParamsByUrl[url];
    if (connectionParams == null) {
      return;
    }
    try {
      await _postJsonRpc(
        connectionParams: connectionParams,
        requestBody: <String, Object?>{
          'jsonrpc': '2.0',
          'id': id,
          if (error != null) 'error': error else 'result': result,
        },
        headers: _lastRequestHeadersByUrl[url],
        includeSessionHeaders: true,
        includeProtocolHeader: true,
      );
    } catch (_) {
      // Best effort response for server-initiated requests.
    }
  }

  void _resetRemoteSession(String url) {
    _sessionEpochByUrl[url] = (_sessionEpochByUrl[url] ?? 0) + 1;
    _initializedUrls.remove(url);
    _initializationTasksByUrl.remove(url);
    _sessionIdByUrl.remove(url);
    _negotiatedProtocolVersionByUrl.remove(url);
    _capabilitiesByUrl.remove(url);
    _connectionParamsByUrl.remove(url);
    _lastRequestHeadersByUrl.remove(url);
  }
}

Map<String, Object?> _asStringObjectMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  // coverage:ignore-start
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
    );
  }
  return <String, Object?>{};
  // coverage:ignore-end
}

List<Object?> _asObjectList(Object? value) {
  if (value is List) {
    return List<Object?>.from(value);
  }
  return const <Object?>[];
}

String _asString(Object? value) {
  if (value == null) {
    return '';
  }
  return '$value';
}

int? _asInt(Object? value) {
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

String? _headerValue(Map<String, String> headers, String name) {
  final String lowerName = name.toLowerCase();
  return headers[lowerName]?.trim();
}

void _validateLoggingLevel(String level) {
  if (!mcpLoggingLevels.contains(level)) {
    throw ArgumentError(
      'Invalid MCP logging level: $level. '
          'Expected one of: ${mcpLoggingLevels.join(', ')}',
      'level',
    );
  }
}

/// Thrown when a JSON-RPC response contains an `error` object.
class McpJsonRpcException extends StateError {
  /// Creates a JSON-RPC exception for [method].
  McpJsonRpcException({
    required this.method,
    required this.code,
    required String message,
  }) : super(
         'MCP RPC `$method` failed${code == null ? '' : ' ($code)'}: $message',
       );

  /// The JSON-RPC method that failed.
  final String method;

  /// The JSON-RPC error code, when provided by the server.
  final int? code;
}

/// Thrown when an HTTP request returns a non-success status code.
class McpHttpStatusException implements Exception {
  /// Creates an HTTP status exception.
  McpHttpStatusException({
    required this.uri,
    required this.statusCode,
    required this.body,
  });

  /// The request URI that failed.
  final Uri uri;

  /// The HTTP status code.
  final int statusCode;

  /// The raw response body.
  final String body;

  @override
  String toString() {
    return 'MCP HTTP request failed ($statusCode) for $uri: $body';
  }
}

/// Signals an error while handling a server-initiated request.
class McpServerRequestException implements Exception {
  /// Creates an exception for an incoming server request.
  McpServerRequestException({
    required this.code,
    required this.message,
    this.method,
    this.data,
  });

  /// The JSON-RPC error code to return.
  final int code;

  /// The error message to return.
  final String message;

  /// The method name associated with the failure, when known.
  final String? method;

  /// Optional JSON-serializable error data.
  final Object? data;

  @override
  String toString() {
    final String label = method == null ? '' : ' `$method`';
    return 'MCP server request$label failed ($code): $message';
  }
}

class _McpJsonRpcCallResponse {
  _McpJsonRpcCallResponse({
    required this.result,
    required this.headers,
    this.sessionId,
  });

  final Object? result;
  final Map<String, String> headers;
  final String? sessionId;
}

class _McpHttpResponse {
  _McpHttpResponse({
    required this.statusCode,
    required this.body,
    required this.headers,
  });

  final int statusCode;
  final String body;
  final Map<String, String> headers;
}

/// JSON-RPC error code used when a requested method is unavailable.
const int mcpMethodNotFoundCode = -32601;

/// JSON-RPC server error code used for unhandled request failures.
const int mcpServerErrorCode = -32000;

/// The most recent MCP protocol version this client advertises by default.
const String mcpLatestProtocolVersion = '2026-07-28';

/// Protocol versions supported by this client.
const Set<String> mcpSupportedProtocolVersions = <String>{
  '2025-03-26',
  '2025-06-18',
  '2025-11-25',
  '2026-07-28',
};

/// Valid values for `logging/setLevel`.
const Set<String> mcpLoggingLevels = <String>{
  'debug',
  'info',
  'notice',
  'warning',
  'error',
  'critical',
  'alert',
  'emergency',
};

/// The `initialize` request method.
const String mcpMethodInitialize = 'initialize';

/// The `notifications/initialized` notification method.
const String mcpMethodInitializedNotification = 'notifications/initialized';

/// The `ping` request method.
const String mcpMethodPing = 'ping';

/// The `notifications/progress` notification method.
const String mcpMethodProgressNotification = 'notifications/progress';

/// The `resources/list` request method.
const String mcpMethodResourcesList = 'resources/list';

/// The `resources/templates/list` request method.
const String mcpMethodResourcesTemplatesList = 'resources/templates/list';

/// The `resources/read` request method.
const String mcpMethodResourcesRead = 'resources/read';

/// The `resources/subscribe` request method.
const String mcpMethodResourcesSubscribe = 'resources/subscribe';

/// The `resources/unsubscribe` request method.
const String mcpMethodResourcesUnsubscribe = 'resources/unsubscribe';

/// The `notifications/resources/list_changed` notification method.
const String mcpMethodResourcesListChangedNotification =
    'notifications/resources/list_changed';

/// The `notifications/resources/updated` notification method.
const String mcpMethodResourcesUpdatedNotification =
    'notifications/resources/updated';

/// The `prompts/list` request method.
const String mcpMethodPromptsList = 'prompts/list';

/// The `prompts/get` request method.
const String mcpMethodPromptsGet = 'prompts/get';

/// The `notifications/prompts/list_changed` notification method.
const String mcpMethodPromptsListChangedNotification =
    'notifications/prompts/list_changed';

/// The `tools/list` request method.
const String mcpMethodToolsList = 'tools/list';

/// The `tools/call` request method.
const String mcpMethodToolsCall = 'tools/call';

/// The `notifications/tools/list_changed` notification method.
const String mcpMethodToolsListChangedNotification =
    'notifications/tools/list_changed';

/// The `tasks/get` request method.
const String mcpMethodTasksGet = 'tasks/get';

/// The `tasks/result` request method.
const String mcpMethodTasksResult = 'tasks/result';

/// The `tasks/cancel` request method.
const String mcpMethodTasksCancel = 'tasks/cancel';

/// The `tasks/list` request method.
const String mcpMethodTasksList = 'tasks/list';

/// The `notifications/tasks/status` notification method.
const String mcpMethodTasksStatusNotification = 'notifications/tasks/status';

/// The `logging/setLevel` request method.
const String mcpMethodLoggingSetLevel = 'logging/setLevel';

/// The `notifications/message` notification method.
const String mcpMethodLoggingMessageNotification = 'notifications/message';

/// The `sampling/createMessage` request method.
const String mcpMethodSamplingCreateMessage = 'sampling/createMessage';

/// The `completion/complete` request method.
const String mcpMethodCompletionComplete = 'completion/complete';

/// The `roots/list` request method.
const String mcpMethodRootsList = 'roots/list';

/// The `notifications/roots/list_changed` notification method.
const String mcpMethodRootsListChangedNotification =
    'notifications/roots/list_changed';

/// The `elicitation/create` request method.
const String mcpMethodElicitationCreate = 'elicitation/create';

/// The `notifications/elicitation/complete` notification method.
const String mcpMethodElicitationCompleteNotification =
    'notifications/elicitation/complete';

/// The `server/discover` request method (MCP 2026-07-28).
const String mcpMethodServerDiscover = 'server/discover';

/// The `subscriptions/listen` request method (MCP 2026-07-28).
const String mcpMethodSubscriptionsListen = 'subscriptions/listen';

/// The `notifications/cancelled` notification method.
const String mcpMethodCancelledNotification = 'notifications/cancelled';
