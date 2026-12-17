import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'mcp_remote_client.dart'
    show
        McpJsonRpcException,
        mcpLoggingLevels,
        McpServerMessage,
        McpServerMessageHandler,
        McpServerRequestException,
        McpServerRequestHandler,
        mcpLatestProtocolVersion,
        mcpMethodNotFoundCode,
        mcpServerErrorCode,
        mcpSupportedProtocolVersions;

/// Process launch options for an MCP stdio server.
///
/// ```dart
/// final params = StdioConnectionParams(
///   command: 'npx',
///   arguments: ['-y', '@modelcontextprotocol/server-everything'],
/// );
/// ```
class StdioConnectionParams {
  /// Creates options used to start an MCP stdio process.
  StdioConnectionParams({
    required this.command,
    List<String>? arguments,
    this.workingDirectory,
    this.environment,
    this.includeParentEnvironment = true,
    this.runInShell = false,
    this.connectionId,
  }) : arguments = arguments ?? const <String>[];

  /// The executable to start.
  final String command;

  /// Arguments passed to [command].
  final List<String> arguments;

  /// The working directory for the process, when provided.
  final String? workingDirectory;

  /// Extra environment variables for the process.
  final Map<String, String>? environment;

  /// Whether to inherit the parent process environment.
  final bool includeParentEnvironment;

  /// Whether to spawn the process through a shell.
  final bool runInShell;

  /// Optional stable identifier used in callbacks and logs.
  final String? connectionId;

  /// A stable connection id derived from [connectionId], [command], and args.
  String get resolvedConnectionId {
    if (connectionId != null && connectionId!.trim().isNotEmpty) {
      return connectionId!.trim();
    }
    if (arguments.isEmpty) {
      return 'stdio:$command';
    }
    return 'stdio:$command ${arguments.join(' ')}';
  }
}

/// JSON-RPC client for MCP servers that communicate over stdio.
///
/// ```dart
/// final client = McpStdioClient(
///   clientInfoName: 'adk-stdio-client',
///   clientInfoVersion: '1.0.0',
/// );
/// final params = StdioConnectionParams(
///   command: 'npx',
///   arguments: ['-y', '@modelcontextprotocol/server-everything'],
/// );
/// final tools = await client.listTools(connectionParams: params);
/// await client.close();
/// ```
class McpStdioClient {
  /// Creates an MCP stdio client.
  McpStdioClient({
    required this.clientInfoName,
    required this.clientInfoVersion,
    this.onServerMessage,
    this.onServerRequest,
    this.onStderrLine,
    this.latestProtocolVersion = mcpLatestProtocolVersion,
    Set<String>? supportedProtocolVersions,
    Map<String, Object?>? clientCapabilities,
    this.requestTimeout = const Duration(seconds: 30),
  }) : supportedProtocolVersions =
           supportedProtocolVersions ?? mcpSupportedProtocolVersions,
       clientCapabilities = clientCapabilities ?? const <String, Object?>{};

  /// Name sent in the MCP `initialize.clientInfo.name` field.
  final String clientInfoName;

  /// Version sent in the MCP `initialize.clientInfo.version` field.
  final String clientInfoVersion;

  /// Callback invoked for server notifications and request-shaped messages.
  final McpServerMessageHandler? onServerMessage;

  /// Callback used to handle server-initiated requests.
  final McpServerRequestHandler? onServerRequest;

  /// Callback invoked for each stderr line from the stdio process.
  final void Function(String connectionId, String line)? onStderrLine;

  /// Protocol version advertised during initialization.
  final String latestProtocolVersion;

  /// Protocol versions accepted from the server.
  final Set<String> supportedProtocolVersions;

  /// Capabilities advertised by the client during initialization.
  final Map<String, Object?> clientCapabilities;

  /// Timeout for requests awaiting a JSON-RPC response.
  final Duration requestTimeout;

  Process? _process;
  StreamSubscription<String>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  Future<void>? _connectionTask;
  Future<void>? _initializationTask;
  final Map<Object, Completer<Map<String, Object?>>> _pendingById =
      <Object, Completer<Map<String, Object?>>>{};
  Future<void> _writeQueue = Future<void>.value();
  int _requestSequence = 1;
  int _lifecycleEpoch = 0;
  bool _initialized = false;
  bool _closing = false;
  String? _connectionId;
  String? _negotiatedProtocolVersion;
  Map<String, Object?> _negotiatedCapabilities = <String, Object?>{};

  /// Whether a stdio process is currently connected.
  bool get isConnected => _process != null;

  /// Whether the MCP `initialize` handshake has completed.
  bool get isInitialized => _initialized;

  /// The negotiated protocol version, if initialization succeeded.
  String? get negotiatedProtocolVersion => _negotiatedProtocolVersion;

  /// A copy of server capabilities negotiated during initialization.
  Map<String, Object?> get negotiatedCapabilities =>
      Map<String, Object?>.from(_negotiatedCapabilities);

  /// Starts the configured stdio process if it is not already running.
  Future<void> ensureConnected(StdioConnectionParams connectionParams) async {
    if (_process != null) {
      return;
    }
    final Future<void>? pending = _connectionTask;
    if (pending != null) {
      await pending;
      return;
    }

    final int epoch = _lifecycleEpoch;
    late final Future<void> task;
    task = () async {
      final Process process = await Process.start(
        connectionParams.command,
        connectionParams.arguments,
        workingDirectory: connectionParams.workingDirectory,
        environment: connectionParams.environment,
        includeParentEnvironment: connectionParams.includeParentEnvironment,
        runInShell: connectionParams.runInShell,
      );
      if (_closing || _lifecycleEpoch != epoch) {
        process.kill(ProcessSignal.sigterm);
        throw StateError('MCP stdio client is closed.');
      }
      _process = process;
      _connectionId = connectionParams.resolvedConnectionId;

      _stdoutSubscription = process.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (String line) {
              unawaited(_handleStdoutLine(line));
            },
            // coverage:ignore-start
            onError: (Object error, StackTrace stackTrace) {
              _failPending(StateError('MCP stdio stdout stream error: $error'));
            },
            // coverage:ignore-end
            onDone: _handleProcessClosed,
            cancelOnError: false,
          );
      _stderrSubscription = process.stderr
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((String line) {
            onStderrLine?.call(connectionParams.resolvedConnectionId, line);
          }, cancelOnError: false);
      unawaited(
        process.exitCode.then((int code) {
          if (_closing) {
            return;
          }
          _handleProcessClosed(
            StateError(
              'MCP stdio process exited unexpectedly with code $code.',
            ),
          );
        }),
      );
    }();

    _connectionTask = task;
    try {
      await task;
    } finally {
      if (identical(_connectionTask, task)) {
        _connectionTask = null;
      }
    }
  }

  /// Performs the MCP `initialize` handshake once per process lifecycle.
  ///
  /// Throws a [StateError] when the server omits or returns an unsupported
  /// protocol version.
  Future<void> ensureInitialized(
    StdioConnectionParams connectionParams, {
    Map<String, Object?>? clientCapabilitiesOverride,
  }) async {
    if (_initialized) {
      return;
    }

    final Future<void>? pending = _initializationTask;
    if (pending != null) {
      await pending;
      return;
    }

    final int epoch = _lifecycleEpoch;
    late final Future<void> task;
    task = () async {
      await ensureConnected(connectionParams);
      if (_closing || _lifecycleEpoch != epoch) {
        throw StateError('MCP stdio client is closed.');
      }
      final Map<String, Object?> initialized = _asStringObjectMap(
        await _jsonRpcCall(
          method: 'initialize',
          params: <String, Object?>{
            'protocolVersion': latestProtocolVersion,
            'capabilities': clientCapabilitiesOverride ?? clientCapabilities,
            'clientInfo': <String, Object?>{
              'name': clientInfoName,
              'version': clientInfoVersion,
            },
          },
          ensureInitialized: false,
        ),
      );
      if (_closing || _lifecycleEpoch != epoch) {
        throw StateError('MCP stdio client is closed.');
      }
      final String protocolVersion = _asString(
        initialized['protocolVersion'],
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
      _negotiatedProtocolVersion = protocolVersion;
      _negotiatedCapabilities = _asStringObjectMap(initialized['capabilities']);
      _initialized = true;

      await _sendJson(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
        'params': const <String, Object?>{},
      });
    }();

    _initializationTask = task;
    try {
      await task;
    } finally {
      if (identical(_initializationTask, task)) {
        _initializationTask = null;
      }
    }
  }

  /// Sends a JSON-RPC request and returns the decoded `result`.
  ///
  /// This method initializes the session automatically for every method except
  /// `initialize`.
  Future<Object?> call({
    required StdioConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
  }) async {
    if (method != 'initialize') {
      await ensureInitialized(connectionParams);
    } else {
      await ensureConnected(connectionParams);
    }
    return _jsonRpcCall(
      method: method,
      params: params,
      ensureInitialized: method != 'initialize',
    );
  }

  /// Calls [call] and optionally suppresses handled errors by returning `null`.
  Future<Object?> tryCall({
    required StdioConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Set<int> suppressJsonRpcErrorCodes = const <int>{},
    bool suppressErrors = false,
  }) async {
    try {
      return await call(
        connectionParams: connectionParams,
        method: method,
        params: params,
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
  /// Stops when no next cursor is returned, a cursor repeats, or [maxPages]
  /// pages have been read.
  Future<List<Map<String, Object?>>> collectPaginatedMaps({
    required StdioConnectionParams connectionParams,
    required String method,
    required String resultArrayField,
    Set<int> suppressJsonRpcErrorCodes = const <int>{},
    bool suppressErrors = false,
    int maxPages = 100,
  }) async {
    final List<Map<String, Object?>> collected = <Map<String, Object?>>[];
    String? cursor;
    final Set<String> seenCursors = <String>{};

    for (int pageIndex = 0; pageIndex < maxPages; pageIndex += 1) {
      final Object? result = await tryCall(
        connectionParams: connectionParams,
        method: method,
        params: <String, Object?>{
          if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
        },
        suppressJsonRpcErrorCodes: suppressJsonRpcErrorCodes,
        suppressErrors: suppressErrors,
      );
      if (result == null) {
        break;
      }

      final Map<String, Object?> map = _asStringObjectMap(result);
      final String nextCursor = _asString(map['nextCursor']).trim();
      if (nextCursor.isNotEmpty && seenCursors.contains(nextCursor)) {
        stderr.writeln(
          'MCP server repeated pagination cursor "$nextCursor"; stopping after '
          '${collected.length} items.',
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
        stderr.writeln(
          'MCP server exceeded $maxPages $method pages; stopping after '
          '${collected.length} items.',
        );
      }
    }

    return collected;
  }

  /// Sends a JSON-RPC notification to the server.
  Future<void> notify({
    required StdioConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
  }) async {
    await ensureInitialized(connectionParams);
    await _sendJson(<String, Object?>{
      'jsonrpc': '2.0',
      'method': method,
      'params': params,
    });
  }

  /// Sends a `ping` request to the server.
  Future<Map<String, Object?>> ping({
    required StdioConnectionParams connectionParams,
    Map<String, Object?> params = const <String, Object?>{},
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'ping',
      params: params,
    );
  }

  /// Sends a `completion/complete` request.
  ///
  /// [ref] identifies the completion target and [argument] provides the value
  /// to complete.
  Future<Map<String, Object?>> complete({
    required StdioConnectionParams connectionParams,
    required Map<String, Object?> ref,
    required Object? argument,
    Map<String, Object?>? context,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'completion/complete',
      params: <String, Object?>{
        'ref': ref,
        'argument': <String, Object?>{'value': argument},
        if (context != null && context.isNotEmpty) 'context': context,
      },
    );
  }

  /// Sends a `logging/setLevel` request.
  ///
  /// Throws an [ArgumentError] when [level] is not in [mcpLoggingLevels].
  Future<Map<String, Object?>> setLoggingLevel({
    required StdioConnectionParams connectionParams,
    required String level,
  }) async {
    _validateLoggingLevel(level);
    return _callMap(
      connectionParams: connectionParams,
      method: 'logging/setLevel',
      params: <String, Object?>{'level': level},
    );
  }

  /// Fetches one page from `resources/list`.
  Future<Map<String, Object?>> listResourcesPage({
    required StdioConnectionParams connectionParams,
    String? cursor,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
  }

  /// Lists all resources, following pagination automatically.
  Future<List<Map<String, Object?>>> listResources({
    required StdioConnectionParams connectionParams,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'resources/list',
      resultArrayField: 'resources',
    );
  }

  /// Fetches one page from `resources/templates/list`.
  Future<Map<String, Object?>> listResourceTemplatesPage({
    required StdioConnectionParams connectionParams,
    String? cursor,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/templates/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
  }

  /// Lists all resource templates, following pagination automatically.
  Future<List<Map<String, Object?>>> listResourceTemplates({
    required StdioConnectionParams connectionParams,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'resources/templates/list',
      resultArrayField: 'resourceTemplates',
    );
  }

  /// Reads a resource by its MCP URI.
  Future<Map<String, Object?>> readResource({
    required StdioConnectionParams connectionParams,
    required String uri,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/read',
      params: <String, Object?>{'uri': uri},
    );
  }

  /// Subscribes to change notifications for a resource URI.
  Future<Map<String, Object?>> subscribeResource({
    required StdioConnectionParams connectionParams,
    required String uri,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/subscribe',
      params: <String, Object?>{'uri': uri},
    );
  }

  /// Removes a subscription for a resource URI.
  Future<Map<String, Object?>> unsubscribeResource({
    required StdioConnectionParams connectionParams,
    required String uri,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'resources/unsubscribe',
      params: <String, Object?>{'uri': uri},
    );
  }

  /// Fetches one page from `prompts/list`.
  Future<Map<String, Object?>> listPromptsPage({
    required StdioConnectionParams connectionParams,
    String? cursor,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'prompts/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
  }

  /// Lists all prompts, following pagination automatically.
  Future<List<Map<String, Object?>>> listPrompts({
    required StdioConnectionParams connectionParams,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'prompts/list',
      resultArrayField: 'prompts',
    );
  }

  /// Retrieves prompt details by name.
  Future<Map<String, Object?>> getPrompt({
    required StdioConnectionParams connectionParams,
    required String name,
    Map<String, String>? arguments,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'prompts/get',
      params: <String, Object?>{
        'name': name,
        if (arguments != null && arguments.isNotEmpty) 'arguments': arguments,
      },
    );
  }

  /// Fetches one page from `tools/list`.
  Future<Map<String, Object?>> listToolsPage({
    required StdioConnectionParams connectionParams,
    String? cursor,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tools/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
  }

  /// Lists all tools, following pagination automatically.
  Future<List<Map<String, Object?>>> listTools({
    required StdioConnectionParams connectionParams,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'tools/list',
      resultArrayField: 'tools',
    );
  }

  /// Calls a server tool by [name].
  Future<Map<String, Object?>> callTool({
    required StdioConnectionParams connectionParams,
    required String name,
    Map<String, Object?> arguments = const <String, Object?>{},
    Map<String, Object?>? task,
    Map<String, Object?>? meta,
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
    );
  }

  /// Returns task details for [taskId].
  Future<Map<String, Object?>> getTask({
    required StdioConnectionParams connectionParams,
    required String taskId,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/get',
      params: <String, Object?>{'taskId': taskId},
    );
  }

  /// Returns the result payload for [taskId].
  Future<Map<String, Object?>> getTaskResult({
    required StdioConnectionParams connectionParams,
    required String taskId,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/result',
      params: <String, Object?>{'taskId': taskId},
    );
  }

  /// Cancels a task by [taskId].
  Future<Map<String, Object?>> cancelTask({
    required StdioConnectionParams connectionParams,
    required String taskId,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/cancel',
      params: <String, Object?>{'taskId': taskId},
    );
  }

  /// Fetches one page from `tasks/list`.
  Future<Map<String, Object?>> listTasksPage({
    required StdioConnectionParams connectionParams,
    String? cursor,
  }) async {
    return _callMap(
      connectionParams: connectionParams,
      method: 'tasks/list',
      params: <String, Object?>{
        if (cursor != null && cursor.isNotEmpty) 'cursor': cursor,
      },
    );
  }

  /// Lists all tasks, following pagination automatically.
  Future<List<Map<String, Object?>>> listTasks({
    required StdioConnectionParams connectionParams,
  }) {
    return collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'tasks/list',
      resultArrayField: 'tasks',
    );
  }

  /// Sends a `notifications/cancelled` notification for a request id.
  Future<void> notifyCancelledRequest({
    required StdioConnectionParams connectionParams,
    required Object requestId,
    String? reason,
    Map<String, Object?>? meta,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/cancelled',
      params: <String, Object?>{
        'requestId': requestId,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
    );
  }

  /// Sends a `notifications/progress` notification.
  Future<void> notifyProgress({
    required StdioConnectionParams connectionParams,
    required Object progressToken,
    required num progress,
    num? total,
    String? message,
    Map<String, Object?>? meta,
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
    );
  }

  /// Sends a `notifications/roots/list_changed` notification.
  Future<void> notifyRootsListChanged({
    required StdioConnectionParams connectionParams,
    Map<String, Object?>? meta,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/roots/list_changed',
      params: <String, Object?>{
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
    );
  }

  /// Sends a `notifications/tasks/status` notification.
  Future<void> notifyTaskStatus({
    required StdioConnectionParams connectionParams,
    required Map<String, Object?> status,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/tasks/status',
      params: status,
    );
  }

  /// Sends a `notifications/initialized` notification.
  Future<void> sendInitializedNotification({
    required StdioConnectionParams connectionParams,
    Map<String, Object?>? meta,
  }) {
    return notify(
      connectionParams: connectionParams,
      method: 'notifications/initialized',
      params: <String, Object?>{
        if (meta != null && meta.isNotEmpty) '_meta': meta,
      },
    );
  }

  Future<Map<String, Object?>> _callMap({
    required StdioConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
  }) async {
    return _asStringObjectMap(
      await call(
        connectionParams: connectionParams,
        method: method,
        params: params,
      ),
    );
  }

  /// Closes the client and optionally terminates the underlying process.
  Future<void> close({bool killProcess = true}) async {
    _closing = true;
    _lifecycleEpoch += 1;
    _initialized = false;
    _negotiatedProtocolVersion = null;
    _negotiatedCapabilities = <String, Object?>{};
    _requestSequence = 1;

    final Process? process = _process;
    _process = null;
    if (killProcess && process != null) {
      process.kill(ProcessSignal.sigterm);
      await process.exitCode.timeout(
        const Duration(seconds: 1),
        // coverage:ignore-start
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return 1;
        },
        // coverage:ignore-end
      );
    }
    await _stdoutSubscription?.cancel();
    await _stderrSubscription?.cancel();
    _stdoutSubscription = null;
    _stderrSubscription = null;
    _failPending(StateError('MCP stdio client is closed.'));
    _closing = false;
  }

  Future<void> _handleStdoutLine(String line) async {
    if (line.trim().isEmpty) {
      return;
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(line);
    } catch (_) {
      return;
    }
    if (decoded is! Map) {
      return;
    }
    final Map<String, Object?> message = decoded.map(
      (Object? key, Object? value) => MapEntry<String, Object?>('$key', value),
    );

    if (_isResponseObject(message)) {
      final Object key = _normalizeId(message['id']);
      final Completer<Map<String, Object?>>? completer = _pendingById.remove(
        key,
      );
      if (completer != null && !completer.isCompleted) {
        completer.complete(message);
        return;
      }
    }

    if (_isRequestObject(message)) {
      await _handleIncomingRequest(message);
      return;
    }
    _emitServerMessage(message);
  }

  Future<void> _handleIncomingRequest(Map<String, Object?> payload) async {
    _emitServerMessage(payload);

    final Object? id = payload['id'];
    if (id == null) {
      return;
    }
    final String method = _asString(payload['method']).trim();
    final McpServerMessage request = McpServerMessage(
      url: _connectionId ?? 'stdio',
      method: method,
      params: _asStringObjectMap(payload['params']),
      id: id,
    );

    Object? result = const <String, Object?>{};
    Map<String, Object?>? error;
    try {
      if (onServerRequest != null) {
        final Object? handled = await onServerRequest!(request);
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

    await _sendJson(<String, Object?>{
      'jsonrpc': '2.0',
      'id': id,
      if (error != null) 'error': error else 'result': result,
    });
  }

  void _emitServerMessage(Map<String, Object?> payload) {
    final String method = _asString(payload['method']).trim();
    if (method.isEmpty) {
      return;
    }
    onServerMessage?.call(
      McpServerMessage(
        url: _connectionId ?? 'stdio',
        method: method,
        params: _asStringObjectMap(payload['params']),
        id: payload['id'],
      ),
    );
  }

  Future<Object?> _jsonRpcCall({
    required String method,
    required Map<String, Object?> params,
    required bool ensureInitialized,
  }) async {
    // coverage:ignore-start
    if (ensureInitialized && !_initialized) {
      throw StateError(
        'MCP stdio client is not initialized yet. Call ensureInitialized first.',
      );
    }
    // coverage:ignore-end
    final int requestId = _requestSequence++;
    final Completer<Map<String, Object?>> completer =
        Completer<Map<String, Object?>>();
    _pendingById[requestId] = completer;

    try {
      await _sendJson(<String, Object?>{
        'jsonrpc': '2.0',
        'id': requestId,
        'method': method,
        'params': params,
      });
    // coverage:ignore-start
    } catch (error, stackTrace) {
      _pendingById.remove(requestId);
      completer.completeError(error, stackTrace);
    }
    // coverage:ignore-end

    final Map<String, Object?> response;
    try {
      response = await completer.future.timeout(requestTimeout);
    } on TimeoutException catch (_) {
      _pendingById.remove(requestId);
      await _sendJson(<String, Object?>{
        'jsonrpc': '2.0',
        'method': 'notifications/cancelled',
        'params': <String, Object?>{
          'requestId': requestId,
          'reason': 'request_timeout',
        },
      });
      rethrow;
    }

    final Object? error = response['error'];
    if (error != null) {
      final Map<String, Object?> map = _asStringObjectMap(error);
      throw McpJsonRpcException(
        method: method,
        code: _asInt(map['code']),
        message: _asString(map['message']).trim().isEmpty
            ? '$error'
            : _asString(map['message']).trim(),
      );
    }

    if (!response.containsKey('result')) {
      throw FormatException(
        'MCP response for `$method` is missing both `result` and `error`.',
      );
    }
    return response['result'];
  }

  Future<void> _sendJson(Map<String, Object?> payload) async {
    final Process? process = _process;
    // coverage:ignore-start
    if (process == null) {
      throw StateError('MCP stdio process is not connected.');
    }
    // coverage:ignore-end
    final String encoded = jsonEncode(payload);
    _writeQueue = _writeQueue.then((_) async {
      process.stdin.writeln(encoded);
      await process.stdin.flush();
    });
    await _writeQueue;
  }

  void _handleProcessClosed([Object? reason]) {
    _initialized = false;
    _process = null;
    final Object failure =
        reason ?? StateError('MCP stdio process stdout stream closed.');
    _failPending(failure);
  }

  void _failPending(Object error) {
    if (_pendingById.isEmpty) {
      return;
    }
    final List<Completer<Map<String, Object?>>> completers = _pendingById.values
        .toList(growable: false);
    _pendingById.clear();
    for (final Completer<Map<String, Object?>> completer in completers) {
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }
  }
}

Object _normalizeId(Object? id) {
  if (id is int) {
    return id;
  }
  if (id is num) {
    return id.toInt();
  }
  if (id is String) {
    final String trimmed = id.trim();
    final int? parsed = int.tryParse(trimmed);
    return parsed ?? trimmed;
  }
  return id ?? '';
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

void _validateLoggingLevel(String level) {
  if (!mcpLoggingLevels.contains(level)) {
    throw ArgumentError(
      'Invalid MCP logging level: $level. '
          'Expected one of: ${mcpLoggingLevels.join(', ')}',
      'level',
    );
  }
}
