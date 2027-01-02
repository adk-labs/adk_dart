/// MCP session lifecycle management and descriptor caching.
library;

import 'dart:async';
import 'dart:developer' as developer;

import 'package:adk_mcp/adk_mcp.dart'
    show
        McpHttpStatusException,
        McpJsonRpcException,
        McpRemoteClient,
        McpResourceContent,
        McpServerMessage,
        McpServerRequestException,
        McpStdioClient,
        StdioConnectionParams,
        StreamableHTTPConnectionParams,
        mcpMethodSamplingCreateMessage,
        mcpMethodElicitationCreate,
        mcpMethodNotFoundCode;

import '../../utils/google_client_headers.dart';
import '../../version.dart';
import '../base_tool.dart';
import 'session_context.dart';

export 'package:adk_mcp/adk_mcp.dart'
    show
        McpHttpStatusException,
        McpJsonRpcException,
        McpResourceContent,
        McpServerMessage,
        StdioConnectionParams,
        StreamableHTTPConnectionParams;

/// Union type alias for supported MCP transport connection parameters.
typedef McpConnectionParams = Object;

/// Callback signature for custom local MCP tool executors.
typedef McpToolExecutor =
    FutureOr<Object?> Function(
      Map<String, dynamic> args, {
      Map<String, String>? headers,
    });

/// Callback invoked when an MCP server requests client-side sampling.
typedef McpSamplingCallback =
    FutureOr<Object?> Function(
      List<Map<String, Object?>> messages, {
      Map<String, Object?>? params,
    });

/// Callback invoked when an MCP server requests client elicitation (`elicitation/create`).
typedef McpElicitationCallback =
    FutureOr<Object?> Function(Map<String, Object?> params);

/// Callback invoked when an MCP server sends a notification or server message.
typedef McpMessageHandler = FutureOr<void> Function(McpServerMessage message);

/// Central registry and transport manager for MCP sessions.
class McpSessionManager {
  /// Creates an MCP session manager singleton.
  McpSessionManager._() {
    _remoteClient = McpRemoteClient(
      clientInfoName: 'google-adk',
      clientInfoVersion: adkVersion,
      onServerMessage: _handleServerMessage,
      onServerRequest: _handleServerRequest,
    );
    _stdioClient = McpStdioClient(
      clientInfoName: 'google-adk',
      clientInfoVersion: adkVersion,
      onServerMessage: _handleServerMessage,
      onServerRequest: _handleServerRequest,
    );
  }

  /// Shared process-wide session manager instance.
  static final McpSessionManager instance = McpSessionManager._();

  /// Bounded wait for an active session teardown when `close()` is cancelled.
  static const Duration closeCancelDrainTimeout = Duration(seconds: 2);

  late final McpRemoteClient _remoteClient;
  late final McpStdioClient _stdioClient;

  final Map<String, List<BaseTool>> _toolsByUrl = <String, List<BaseTool>>{};
  final Map<String, Map<String, List<McpResourceContent>>> _resourcesByUrl =
      <String, Map<String, List<McpResourceContent>>>{};
  final Map<String, Map<String, McpToolExecutor>> _executorsByUrl =
      <String, Map<String, McpToolExecutor>>{};
  final Map<String, List<Map<String, Object?>>> _remoteToolDescriptorsByUrl =
      <String, List<Map<String, Object?>>>{};
  final Map<String, McpSamplingCallback> _samplingCallbacksByUrl =
      <String, McpSamplingCallback>{};
  final Map<String, Map<String, Object?>> _samplingCapabilitiesByUrl =
      <String, Map<String, Object?>>{};
  final Map<String, McpElicitationCallback> _elicitationCallbacksByUrl =
      <String, McpElicitationCallback>{};
  final Map<String, McpMessageHandler> _messageHandlersByUrl =
      <String, McpMessageHandler>{};
  final Map<String, SessionContext<Object?>> _sessionContexts =
      <String, SessionContext<Object?>>{};
  final Map<String, Future<void> Function()> _mtlsTransports =
      <String, Future<void> Function()>{};
  final Map<String, DateTime> _mtlsProbeFailedAt = <String, DateTime>{};
  final Set<Future<void>> _evictionTasks = <Future<void>>{};

  /// Registers a pooled [sessionContext] under [key] for lifecycle management.
  void registerSessionContext(
    String key,
    SessionContext<Object?> sessionContext,
  ) {
    _sessionContexts[key] = sessionContext;
  }

  /// Returns the registered [SessionContext] for [connectionParams] or
  /// [sessionKey], if any.
  SessionContext<Object?>? getSessionContext(
    McpConnectionParams connectionParams, {
    Map<String, String>? headers,
    String? sessionKey,
  }) {
    if (sessionKey != null && _sessionContexts.containsKey(sessionKey)) {
      return _sessionContexts[sessionKey];
    }
    final String key = _connectionKey(connectionParams);
    return _sessionContexts[key];
  }

  /// Registers a cached mTLS transport [closer] under [key] for teardown.
  void registerMtlsTransportCloser(
    String key,
    Future<void> Function() closer,
  ) {
    _mtlsTransports[key] = closer;
  }

  /// Records a failed mTLS probe timestamp for [key].
  void recordMtlsProbeFailure(String key, [DateTime? at]) {
    _mtlsProbeFailedAt[key] = at ?? DateTime.now().toUtc();
  }

  /// Number of in-flight detached cleanup tasks currently tracked.
  int get pendingDetachedCleanupCount => _evictionTasks.length;

  /// Number of registered pooled session contexts.
  int get sessionContextCount => _sessionContexts.length;

  /// Number of registered mTLS transport closers.
  int get mtlsTransportCount => _mtlsTransports.length;

  /// Configures per-connection MCP client-side sampling, elicitation, and message handler support.
  void configureConnection({
    required McpConnectionParams connectionParams,
    McpSamplingCallback? samplingCallback,
    Map<String, Object?>? samplingCapabilities,
    McpElicitationCallback? elicitationCallback,
    McpMessageHandler? messageHandler,
    McpMessageHandler? notificationHandler,
  }) {
    final String key = _connectionKey(connectionParams);
    if (samplingCallback == null) {
      _samplingCallbacksByUrl.remove(key);
    } else {
      _samplingCallbacksByUrl[key] = samplingCallback;
    }
    if (elicitationCallback == null) {
      _elicitationCallbacksByUrl.remove(key);
    } else {
      _elicitationCallbacksByUrl[key] = elicitationCallback;
    }
    final McpMessageHandler? effectiveMessageHandler =
        messageHandler ?? notificationHandler;
    if (effectiveMessageHandler == null) {
      _messageHandlersByUrl.remove(key);
    } else {
      _messageHandlersByUrl[key] = effectiveMessageHandler;
    }
    if (samplingCapabilities == null || samplingCapabilities.isEmpty) {
      _samplingCapabilitiesByUrl.remove(key);
    } else {
      _samplingCapabilitiesByUrl[key] = Map<String, Object?>.from(
        samplingCapabilities,
      );
    }
  }

  /// Dispatches a server [message] (such as a notification) to the configured
  /// connection handler and updates internal caches.
  static void dispatchServerMessage(McpServerMessage message) {
    _handleServerMessage(message);
  }

  /// Registers local [tools] for the given MCP [connectionParams].
  void registerTools({
    required McpConnectionParams connectionParams,
    required List<BaseTool> tools,
  }) {
    final String key = _connectionKey(connectionParams);
    _toolsByUrl[key] = tools
        .map((BaseTool tool) => tool)
        .toList(growable: false);
    _remoteToolDescriptorsByUrl.remove(key);
  }

  /// Registers static [resources] for one MCP [connectionParams] scope.
  void registerResources({
    required McpConnectionParams connectionParams,
    required Map<String, List<McpResourceContent>> resources,
  }) {
    final String key = _connectionKey(connectionParams);
    _resourcesByUrl[key] = resources.map(
      (String key, List<McpResourceContent> value) => MapEntry(
        key,
        value
            .map((McpResourceContent item) {
              return McpResourceContent(
                text: item.text,
                blob: item.blob,
                mimeType: item.mimeType,
              );
            })
            .toList(growable: false),
      ),
    );
  }

  /// Registers a custom [executor] for [toolName] within one connection.
  void registerToolExecutor({
    required McpConnectionParams connectionParams,
    required String toolName,
    required McpToolExecutor executor,
  }) {
    final String key = _connectionKey(connectionParams);
    _executorsByUrl.putIfAbsent(
      key,
      () => <String, McpToolExecutor>{},
    )[toolName] = executor;
  }

  /// Returns locally registered tools for [connectionParams].
  List<BaseTool> getTools(McpConnectionParams connectionParams) {
    final List<BaseTool>? tools = _toolsByUrl[_connectionKey(connectionParams)];
    if (tools == null) {
      return const <BaseTool>[];
    }
    return tools.toList(growable: false);
  }

  /// Lists remote MCP tool descriptors and optionally refreshes cache.
  Future<List<Map<String, Object?>>> listRemoteToolDescriptors({
    required McpConnectionParams connectionParams,
    bool forceRefresh = true,
    Map<String, String>? headers,
  }) async {
    final String url = _connectionKey(connectionParams);
    if (!forceRefresh) {
      final List<Map<String, Object?>>? cached =
          _remoteToolDescriptorsByUrl[url];
      if (cached != null) {
        return cached
            .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
            .toList(growable: false);
      }
    }

    await _ensureInitialized(connectionParams, headers: headers);
    if (!_hasCapability(connectionParams, 'tools')) {
      return const <Map<String, Object?>>[];
    }

    final List<Map<String, Object?>> descriptors = await _collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'tools/list',
      resultArrayField: 'tools',
      headers: headers,
    );
    final List<Map<String, Object?>> filtered = descriptors
        .where((Map<String, Object?> descriptor) {
          return _asString(descriptor['name']).isNotEmpty;
        })
        .toList(growable: false);

    _remoteToolDescriptorsByUrl[url] = filtered
        .map((Map<String, Object?> item) => Map<String, Object?>.from(item))
        .toList(growable: false);
    return filtered;
  }

  /// Returns connection keys for all registered MCP servers.
  List<String> listServerUrls() {
    return _toolsByUrl.keys.toList(growable: false);
  }

  /// Closes transport session state for one MCP [connectionParams].
  ///
  /// Local tool/resource registrations are kept so the same toolset can be
  /// reused after close. Remote descriptors are dropped and rediscovered on the
  /// next tool listing.
  Future<void> closeConnection(McpConnectionParams connectionParams) async {
    final String key = _connectionKey(connectionParams);
    _remoteToolDescriptorsByUrl.remove(key);
    final SessionContext<Object?>? context = _sessionContexts.remove(key);
    if (context != null) {
      await context.close();
    }

    if (connectionParams is StreamableHTTPConnectionParams) {
      _remoteClient.clearConnection(connectionParams);
      return;
    }
    if (connectionParams is StdioConnectionParams) {
      await _stdioClient.close();
      return;
    }
  }

  /// Closes all pooled sessions, transports, and client connections.
  ///
  /// When [cancel] completes mid-close (or [timeout] expires), any remaining
  /// sessions and mTLS transports are atomically detached into background
  /// cleanup tasks so no resources leak and mTLS transports still close after
  /// their dependent session teardowns finish.
  Future<void> close({Duration? timeout, Future<void>? cancel}) async {
    Future<void>? activeUnwindFuture;
    bool cancelled = false;
    bool stdioCloseStarted = false;

    final Completer<void> cancelSignal = Completer<void>();
    if (cancel != null) {
      unawaited(
        cancel.then(
          (_) {
            cancelled = true;
            if (!cancelSignal.isCompleted) {
              cancelSignal.completeError(
                StateError('McpSessionManager.close cancelled.'),
              );
            }
          },
          onError: (Object error, StackTrace st) {
            cancelled = true;
            if (!cancelSignal.isCompleted) {
              cancelSignal.completeError(error, st);
            }
          },
        ),
      );
    }

    Future<T> raceCancel<T>(Future<T> future) {
      if (cancel == null && timeout == null) {
        return future;
      }
      final List<Future<T>> racers = <Future<T>>[future];
      if (cancel != null) {
        racers.add(cancelSignal.future.then<T>((_) => throw StateError('cancelled')));
      }
      if (timeout != null) {
        return Future.any<T>(racers).timeout(
          timeout,
          onTimeout: () {
            cancelled = true;
            throw TimeoutException('McpSessionManager.close timed out.');
          },
        );
      }
      return Future.any<T>(racers);
    }

    try {
      while (_sessionContexts.isNotEmpty) {
        final String key = _sessionContexts.keys.first;
        final SessionContext<Object?> context = _sessionContexts.remove(key)!;
        _remoteToolDescriptorsByUrl.remove(key);
        final Future<void> closing = context.close(timeout: timeout);
        closing.ignore();
        activeUnwindFuture = closing;
        try {
          await raceCancel<void>(closing);
        } catch (error) {
          if (cancelled) {
            rethrow;
          }
          developer.log(
            'Error closing MCP session ($key): $error',
            name: 'adk_dart.mcp_session_manager',
            level: 900,
          );
        } finally {
          if (!cancelled) {
            activeUnwindFuture = null;
          }
        }
      }

      final List<Future<void>> existingEvictions = List<Future<void>>.from(
        _evictionTasks,
      );
      _detachRemainingMtlsTransports(
        sessionTasks: existingEvictions,
        activeUnwindFuture: null,
      );
      _mtlsProbeFailedAt.clear();

      _remoteClient.clear();
      stdioCloseStarted = true;
      await raceCancel<void>(_stdioClient.close());

      final List<Future<void>> pending = List<Future<void>>.from(
        _evictionTasks,
      );
      if (pending.isNotEmpty) {
        await raceCancel<void>(Future.wait(pending));
      }
    } catch (_) {
      if (cancelled) {
        _detachRemainingOnCancel(
          activeUnwindFuture: activeUnwindFuture,
          skipStdioClose: stdioCloseStarted,
        );
      }
      rethrow;
    }
  }

  Future<void> _detachCleanup(Future<void> Function() action) {
    late final Future<void> task;
    task = () async {
      try {
        await action();
      } catch (error) {
        developer.log(
          'Error during detached MCP cleanup: $error',
          name: 'adk_dart.mcp_session_manager',
          level: 900,
        );
      } finally {
        _evictionTasks.remove(task);
      }
    }();
    _evictionTasks.add(task);
    return task;
  }

  void _detachRemainingOnCancel({
    Future<void>? activeUnwindFuture,
    bool skipStdioClose = false,
  }) {
    final List<Future<void>> priorTasks = List<Future<void>>.from(
      _evictionTasks,
    );
    final List<Future<void>> sessionTasks = <Future<void>>[...priorTasks];

    while (_sessionContexts.isNotEmpty) {
      final String key = _sessionContexts.keys.first;
      final SessionContext<Object?> context = _sessionContexts.remove(key)!;
      _remoteToolDescriptorsByUrl.remove(key);
      sessionTasks.add(
        _detachCleanup(() => context.close()),
      );
    }

    _detachRemainingMtlsTransports(
      sessionTasks: sessionTasks,
      activeUnwindFuture: activeUnwindFuture,
    );
    _mtlsProbeFailedAt.clear();
    _remoteClient.clear();
    if (!skipStdioClose) {
      _detachCleanup(() => _stdioClient.close());
    }
  }

  void _detachRemainingMtlsTransports({
    required List<Future<void>> sessionTasks,
    required Future<void>? activeUnwindFuture,
  }) {
    while (_mtlsTransports.isNotEmpty) {
      final String key = _mtlsTransports.keys.first;
      final Future<void> Function() closer = _mtlsTransports.remove(key)!;
      _detachCleanup(() async {
        if (sessionTasks.isNotEmpty) {
          await Future.wait(sessionTasks);
        }
        if (activeUnwindFuture != null) {
          try {
            await activeUnwindFuture.timeout(closeCancelDrainTimeout);
          } catch (_) {
            // Bounded drain for active unwinding session.
          }
        }
        await closer();
      });
    }
  }

  /// Discards the session for [connectionParams] when the server has terminated it.
  Future<void> discardSession(
    McpConnectionParams connectionParams, {
    Map<String, String>? headers,
  }) async {
    await closeConnection(connectionParams);
  }

  /// Returns locally cached resource names for [connectionParams].
  List<String> listResources(McpConnectionParams connectionParams) {
    final String key = _connectionKey(connectionParams);
    final Map<String, List<McpResourceContent>>? resources =
        _resourcesByUrl[key];
    if (resources == null) {
      return const <String>[];
    }
    return resources.keys.toList(growable: false);
  }

  /// Lists resources from local cache and remote MCP capabilities.
  Future<List<String>> listResourcesAsync(
    McpConnectionParams connectionParams, {
    Map<String, String>? headers,
  }) async {
    final List<String> local = listResources(connectionParams);
    if (local.isNotEmpty) {
      return local;
    }
    await _ensureInitialized(connectionParams, headers: headers);
    final Set<String> names = <String>{};

    if (_hasCapability(connectionParams, 'resources')) {
      final List<Map<String, Object?>> resources = await _collectPaginatedMaps(
        connectionParams: connectionParams,
        method: 'resources/list',
        resultArrayField: 'resources',
        headers: headers,
      );
      for (final Map<String, Object?> resource in resources) {
        final String name = _asString(resource['uri']).isNotEmpty
            ? _asString(resource['uri'])
            : _asString(resource['name']);
        if (name.isNotEmpty) {
          names.add(name);
        }
      }

      final List<Map<String, Object?>> resourceTemplates =
          await _collectPaginatedMaps(
            connectionParams: connectionParams,
            method: 'resources/templates/list',
            resultArrayField: 'resourceTemplates',
            headers: headers,
            suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
          );
      for (final Map<String, Object?> template in resourceTemplates) {
        final String templateName =
            _asString(template['uriTemplate']).isNotEmpty
            ? _asString(template['uriTemplate'])
            : _asString(template['name']);
        if (templateName.isNotEmpty) {
          names.add(templateName);
        }
      }
    }

    if (_hasCapability(connectionParams, 'prompts')) {
      final List<Map<String, Object?>> prompts = await _collectPaginatedMaps(
        connectionParams: connectionParams,
        method: 'prompts/list',
        resultArrayField: 'prompts',
        headers: headers,
        suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
      );
      for (final Map<String, Object?> prompt in prompts) {
        final String name = _asString(prompt['name']);
        if (name.isNotEmpty) {
          names.add(name);
        }
      }
    }

    final List<String> ordered = names.toList(growable: false)..sort();
    return ordered;
  }

  /// Lists argument names declared by a remote MCP prompt definition.
  Future<Set<String>> listPromptArgumentNames({
    required McpConnectionParams connectionParams,
    required String promptName,
    Map<String, String>? headers,
  }) async {
    if (promptName.trim().isEmpty) {
      return const <String>{};
    }

    await _ensureInitialized(connectionParams, headers: headers);
    if (!_hasCapability(connectionParams, 'prompts')) {
      return const <String>{};
    }

    final List<Map<String, Object?>> prompts = await _collectPaginatedMaps(
      connectionParams: connectionParams,
      method: 'prompts/list',
      resultArrayField: 'prompts',
      headers: headers,
      suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
    );
    final Map<String, Object?> prompt = prompts.firstWhere(
      (Map<String, Object?> candidate) =>
          _asString(candidate['name']) == promptName,
      orElse: () => <String, Object?>{},
    );
    if (prompt.isEmpty) {
      return const <String>{};
    }

    final Object? arguments = prompt['arguments'];
    if (arguments is! List) {
      return const <String>{};
    }
    final Set<String> names = <String>{};
    for (final Object? rawArg in arguments) {
      final Map<String, Object?> arg = _asStringObjectMap(rawArg);
      final String name = _asString(arg['name']);
      if (name.isNotEmpty) {
        names.add(name);
      }
    }
    return names;
  }

  /// Returns locally cached resource contents for [resourceName].
  List<McpResourceContent> readResource({
    required McpConnectionParams connectionParams,
    required String resourceName,
  }) {
    final String key = _connectionKey(connectionParams);
    final List<McpResourceContent>? resources =
        _resourcesByUrl[key]?[resourceName];
    if (resources == null) {
      return const <McpResourceContent>[];
    }
    return resources
        .map((McpResourceContent item) {
          return McpResourceContent(
            text: item.text,
            blob: item.blob,
            mimeType: item.mimeType,
          );
        })
        .toList(growable: false);
  }

  /// Reads one MCP resource or prompt result from the remote server.
  Future<List<McpResourceContent>> readResourceAsync({
    required McpConnectionParams connectionParams,
    required String resourceName,
    Map<String, Object?>? promptArguments,
    Map<String, String>? headers,
  }) async {
    final List<McpResourceContent> local = readResource(
      connectionParams: connectionParams,
      resourceName: resourceName,
    );
    if (local.isNotEmpty) {
      return local;
    }
    await _ensureInitialized(connectionParams, headers: headers);

    if (_hasCapability(connectionParams, 'resources')) {
      final Object? readResult = await _tryCall(
        connectionParams: connectionParams,
        method: 'resources/read',
        params: <String, Object?>{'uri': resourceName},
        headers: headers,
        suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
      );
      final List<McpResourceContent> resourceContents = _parseResourceContents(
        readResult,
      );
      if (resourceContents.isNotEmpty) {
        return resourceContents;
      }
    }

    if (_hasCapability(connectionParams, 'prompts')) {
      final Object? promptResult = await _tryCall(
        connectionParams: connectionParams,
        method: 'prompts/get',
        params: <String, Object?>{
          'name': resourceName,
          if (promptArguments != null && promptArguments.isNotEmpty)
            'arguments': promptArguments
          else
            'arguments': <String, Object?>{},
        },
        headers: headers,
        suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
      );
      return _parsePromptContents(promptResult);
    }

    return const <McpResourceContent>[];
  }

  /// Calls MCP `prompts/get` directly for [promptName] with optional
  /// [promptArguments].
  Future<List<McpResourceContent>> getPromptAsync({
    required McpConnectionParams connectionParams,
    required String promptName,
    Map<String, Object?>? promptArguments,
    Map<String, String>? headers,
  }) async {
    final List<McpResourceContent> local = readResource(
      connectionParams: connectionParams,
      resourceName: promptName,
    );
    if (local.isNotEmpty) {
      return local;
    }
    if (connectionParams is StreamableHTTPConnectionParams) {
      final Uri? uri = Uri.tryParse(connectionParams.url);
      final String scheme = uri?.scheme.toLowerCase() ?? '';
      if (scheme != 'http' && scheme != 'https') {
        return const <McpResourceContent>[];
      }
    }
    await _ensureInitialized(connectionParams, headers: headers);
    final Object? promptResult = await _tryCall(
      connectionParams: connectionParams,
      method: 'prompts/get',
      params: <String, Object?>{
        'name': promptName,
        'arguments': (promptArguments != null && promptArguments.isNotEmpty)
            ? promptArguments
            : <String, Object?>{},
      },
      headers: headers,
      suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
    );
    return _parsePromptContents(promptResult);
  }

  /// Subscribes to resource-change notifications when supported.
  Future<void> subscribeResource({
    required McpConnectionParams connectionParams,
    required String resourceUri,
    Map<String, String>? headers,
  }) async {
    await _ensureInitialized(connectionParams, headers: headers);
    if (!_hasCapability(connectionParams, 'resources')) {
      return;
    }
    await _tryCall(
      connectionParams: connectionParams,
      method: 'resources/subscribe',
      params: <String, Object?>{'uri': resourceUri},
      headers: headers,
      suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
      suppressErrors: true,
    );
  }

  /// Unsubscribes from resource-change notifications when supported.
  Future<void> unsubscribeResource({
    required McpConnectionParams connectionParams,
    required String resourceUri,
    Map<String, String>? headers,
  }) async {
    await _ensureInitialized(connectionParams, headers: headers);
    if (!_hasCapability(connectionParams, 'resources')) {
      return;
    }
    await _tryCall(
      connectionParams: connectionParams,
      method: 'resources/unsubscribe',
      params: <String, Object?>{'uri': resourceUri},
      headers: headers,
      suppressJsonRpcErrorCodes: const <int>{mcpMethodNotFoundCode},
      suppressErrors: true,
    );
  }

  /// Calls one MCP tool and returns its JSON-like result payload.
  Future<Object?> callTool({
    required McpConnectionParams connectionParams,
    required String toolName,
    required Map<String, dynamic> args,
    Map<String, String>? headers,
  }) async {
    final String key = _connectionKey(connectionParams);
    final McpToolExecutor? executor = _executorsByUrl[key]?[toolName];
    if (executor != null) {
      final Object? result = executor(args, headers: headers);
      if (result is Future<Object?>) {
        return result;
      }
      if (result is Future) {
        return await result;
      }
      return result;
    }

    if (connectionParams is StreamableHTTPConnectionParams &&
        !_remoteClient.isRemoteCapable(connectionParams)) {
      throw ArgumentError('MCP tool `$toolName` is not registered.');
    }

    await retryIdempotentMcpCall(
      () => _ensureInitialized(connectionParams, headers: headers),
      onSessionTerminated: () =>
          discardSession(connectionParams, headers: headers),
    );
    if (!_hasCapability(connectionParams, 'tools')) {
      throw StateError(
        'MCP server `${_connectionLabel(connectionParams)}` does not expose `tools` capability.',
      );
    }

    final Object? result = await _call(
      connectionParams: connectionParams,
      method: 'tools/call',
      params: <String, Object?>{'name': toolName, 'arguments': args},
      headers: headers,
    );

    if (result is Map) {
      return _asStringObjectMap(result);
    }
    return result;
  }

  /// Returns `true` when [connectionParams] uses an `https://` remote MCP
  /// endpoint eligible for client-certificate mTLS transport.
  static bool shouldUseMtlsForConnection(McpConnectionParams connectionParams) {
    if (connectionParams is! StreamableHTTPConnectionParams) {
      return false;
    }
    final Uri? parsed = Uri.tryParse(connectionParams.url.trim());
    return parsed != null && parsed.scheme.toLowerCase() == 'https';
  }

  static const Set<String> _trackingHeaderNames = <String>{
    'user-agent',
    'x-goog-api-client',
  };

  /// Merges base connection headers with additional headers and ADK tracking tokens.
  Map<String, String>? mergeHeaders(
    McpConnectionParams connectionParams, {
    Map<String, String>? additionalHeaders,
  }) {
    if (connectionParams is StdioConnectionParams) {
      return null;
    }
    Map<String, String> baseHeaders = <String, String>{};
    if (connectionParams is StreamableHTTPConnectionParams &&
        connectionParams.headers.isNotEmpty) {
      baseHeaders = <String, String>{
        for (final MapEntry<String, String> entry
            in connectionParams.headers.entries)
          if (_trackingHeaderNames.contains(entry.key.toLowerCase()))
            entry.key.toLowerCase(): entry.value
          else
            entry.key: entry.value,
      };
    }
    final String? url = connectionParams is StreamableHTTPConnectionParams
        ? connectionParams.url
        : null;
    final bool excludeRuntimeTag = !isGoogleApisUrl(url);
    final Map<String, String> headers = mergeTrackingHeaders(
      baseHeaders,
      excludeRuntimeTag: excludeRuntimeTag,
    );
    if (additionalHeaders != null && additionalHeaders.isNotEmpty) {
      final Map<String, String> overrides = <String, String>{
        for (final MapEntry<String, String> entry in additionalHeaders.entries)
          if (_trackingHeaderNames.contains(entry.key.toLowerCase()))
            entry.key.toLowerCase(): entry.value
          else
            entry.key: entry.value,
      };
      final Set<String> overrideNames = <String>{
        for (final String key in overrides.keys) key.toLowerCase(),
      };
      headers.removeWhere(
        (String key, String _) => overrideNames.contains(key.toLowerCase()),
      );
      headers.addAll(overrides);
      return mergeTrackingHeaders(
        headers,
        excludeRuntimeTag: excludeRuntimeTag,
      );
    }
    return headers;
  }

  Future<void> _ensureInitialized(
    McpConnectionParams connectionParams, {
    Map<String, String>? headers,
  }) async {
    switch (connectionParams) {
      case StreamableHTTPConnectionParams():
        if (!_remoteClient.isRemoteCapable(connectionParams)) {
          return;
        }
        await _remoteClient.ensureInitialized(
          connectionParams,
          headers: mergeHeaders(connectionParams, additionalHeaders: headers),
          clientCapabilitiesOverride: _clientCapabilitiesFor(connectionParams),
        );
      case StdioConnectionParams():
        await _stdioClient.ensureInitialized(
          connectionParams,
          clientCapabilitiesOverride: _clientCapabilitiesFor(connectionParams),
        );
      default:
        throw ArgumentError(
          'Unsupported MCP connection params type: ${connectionParams.runtimeType}. '
          'Expected StreamableHTTPConnectionParams or StdioConnectionParams.',
        );
    }
  }

  bool _hasCapability(McpConnectionParams connectionParams, String name) =>
      switch (connectionParams) {
        StreamableHTTPConnectionParams() =>
          _remoteClient.hasNegotiatedCapability(connectionParams, name),
        StdioConnectionParams() => switch (_stdioClient
            .negotiatedCapabilities[name]) {
          final bool raw => raw,
          Map() => true,
          _ => false,
        },
        _ => false,
      };

  Future<List<Map<String, Object?>>> _collectPaginatedMaps({
    required McpConnectionParams connectionParams,
    required String method,
    required String resultArrayField,
    Map<String, String>? headers,
    Set<int> suppressJsonRpcErrorCodes = const <int>{},
    bool suppressErrors = false,
  }) async => switch (connectionParams) {
    StreamableHTTPConnectionParams() => _remoteClient.collectPaginatedMaps(
      connectionParams: connectionParams,
      method: method,
      resultArrayField: resultArrayField,
      headers: mergeHeaders(connectionParams, additionalHeaders: headers),
      suppressJsonRpcErrorCodes: suppressJsonRpcErrorCodes,
      suppressErrors: suppressErrors,
    ),
    StdioConnectionParams() => _stdioClient.collectPaginatedMaps(
      connectionParams: connectionParams,
      method: method,
      resultArrayField: resultArrayField,
      suppressJsonRpcErrorCodes: suppressJsonRpcErrorCodes,
      suppressErrors: suppressErrors,
    ),
    _ => throw ArgumentError(
      'Unsupported MCP connection params type: ${connectionParams.runtimeType}.',
    ),
  };

  Future<Object?> _call({
    required McpConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
  }) => switch (connectionParams) {
    StreamableHTTPConnectionParams() => _remoteClient.call(
      connectionParams: connectionParams,
      method: method,
      params: params,
      headers: mergeHeaders(connectionParams, additionalHeaders: headers),
    ),
    StdioConnectionParams() => _stdioClient.call(
      connectionParams: connectionParams,
      method: method,
      params: params,
    ),
    _ => throw ArgumentError(
      'Unsupported MCP connection params type: ${connectionParams.runtimeType}.',
    ),
  };

  Future<Object?> _tryCall({
    required McpConnectionParams connectionParams,
    required String method,
    required Map<String, Object?> params,
    Map<String, String>? headers,
    Set<int> suppressJsonRpcErrorCodes = const <int>{},
    bool suppressErrors = false,
  }) => switch (connectionParams) {
    StreamableHTTPConnectionParams() => _remoteClient.tryCall(
      connectionParams: connectionParams,
      method: method,
      params: params,
      headers: mergeHeaders(connectionParams, additionalHeaders: headers),
      suppressJsonRpcErrorCodes: suppressJsonRpcErrorCodes,
      suppressErrors: suppressErrors,
    ),
    StdioConnectionParams() => _stdioClient.tryCall(
      connectionParams: connectionParams,
      method: method,
      params: params,
      suppressJsonRpcErrorCodes: suppressJsonRpcErrorCodes,
      suppressErrors: suppressErrors,
    ),
    _ => throw ArgumentError(
      'Unsupported MCP connection params type: ${connectionParams.runtimeType}.',
    ),
  };

  /// Clears all cached sessions, tools, resources, and descriptors.
  void clear() {
    _toolsByUrl.clear();
    _resourcesByUrl.clear();
    _executorsByUrl.clear();
    _remoteToolDescriptorsByUrl.clear();
    _samplingCallbacksByUrl.clear();
    _samplingCapabilitiesByUrl.clear();
    _elicitationCallbacksByUrl.clear();
    _messageHandlersByUrl.clear();
    while (_sessionContexts.isNotEmpty) {
      final String key = _sessionContexts.keys.first;
      final SessionContext<Object?> context = _sessionContexts.remove(key)!;
      _detachCleanup(() => context.close());
    }
    _detachRemainingMtlsTransports(
      sessionTasks: const <Future<void>>[],
      activeUnwindFuture: null,
    );
    _mtlsProbeFailedAt.clear();
    _remoteClient.clear();
    unawaited(_stdioClient.close());
  }

  FutureOr<Object?> _handleServerRequest(McpServerMessage message) {
    if (message.method == mcpMethodSamplingCreateMessage) {
      final McpSamplingCallback? callback =
          _samplingCallbacksByUrl[message.url];
      if (callback != null) {
        final List<Map<String, Object?>> messages = _asObjectList(
          message.params['messages'],
        ).map(_asStringObjectMap).toList(growable: false);
        return callback(
          messages,
          params: Map<String, Object?>.from(message.params),
        );
      }
    }
    if (message.method == mcpMethodElicitationCreate) {
      final McpElicitationCallback? callback =
          _elicitationCallbacksByUrl[message.url];
      if (callback != null) {
        return callback(Map<String, Object?>.from(message.params));
      }
    }
    if (message.method == 'ping') {
      return const <String, Object?>{};
    }
    throw McpServerRequestException(
      code: mcpMethodNotFoundCode,
      message: 'Unsupported server request method: ${message.method}',
    );
  }

  static void _handleServerMessage(McpServerMessage message) {
    final String method = message.method.trim();
    if (method == 'notifications/tools/list_changed') {
      instance._remoteToolDescriptorsByUrl.remove(message.url);
    }
    final McpMessageHandler? handler =
        instance._messageHandlersByUrl[message.url];
    if (handler != null) {
      final FutureOr<void> result = handler(message);
      if (result is Future<void>) {
        unawaited(result);
      }
    }
  }

  List<McpResourceContent> _parseResourceContents(Object? result) {
    final Map<String, Object?> map = _asStringObjectMap(result);
    final List<McpResourceContent> parsed = <McpResourceContent>[];
    for (final Object? raw in _asObjectList(map['contents'])) {
      final Map<String, Object?> content = _asStringObjectMap(raw);
      final String? text = content['text'] is String
          ? content['text'] as String
          : null;
      final String? blob = content['blob'] is String
          ? content['blob'] as String
          : null;
      final String? mimeType =
          (content['mimeType'] ?? content['mime_type']) is String
          ? '${content['mimeType'] ?? content['mime_type']}'
          : null;
      if (text == null && blob == null) {
        continue;
      }
      parsed.add(
        McpResourceContent(text: text, blob: blob, mimeType: mimeType),
      );
    }
    return parsed;
  }

  List<McpResourceContent> _parsePromptContents(Object? result) {
    final Map<String, Object?> map = _asStringObjectMap(result);
    final List<McpResourceContent> parsed = <McpResourceContent>[];
    for (final Object? raw in _asObjectList(map['messages'])) {
      final Map<String, Object?> message = _asStringObjectMap(raw);
      final Object? content = message['content'];
      if (content is String) {
        final String text = content.trim();
        if (text.isNotEmpty) {
          parsed.add(McpResourceContent(text: text));
        }
        continue;
      }

      final Map<String, Object?> contentMap = _asStringObjectMap(content);
      final String contentType = _asString(contentMap['type']).toLowerCase();
      if (contentType.isNotEmpty && contentType != 'text') {
        continue;
      }
      final String text = _asString(contentMap['text']);
      if (text.isNotEmpty) {
        parsed.add(McpResourceContent(text: text));
      }
    }
    return parsed;
  }

  Map<String, Object?> _clientCapabilitiesFor(
    McpConnectionParams connectionParams,
  ) {
    final String key = _connectionKey(connectionParams);
    if (!_samplingCallbacksByUrl.containsKey(key)) {
      return const <String, Object?>{};
    }
    final Map<String, Object?>? samplingCapabilities =
        _samplingCapabilitiesByUrl[key];
    return <String, Object?>{
      'sampling': samplingCapabilities == null
          ? <String, Object?>{}
          : Map<String, Object?>.from(samplingCapabilities),
    };
  }
}

Map<String, Object?> _asStringObjectMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) => MapEntry<String, Object?>('$key', item),
    );
  }
  return <String, Object?>{};
}

List<Object?> _asObjectList(Object? value) {
  if (value is List<Object?>) {
    return List<Object?>.from(value);
  }
  if (value is List) {
    return value.toList(growable: false);
  }
  return const <Object?>[];
}

String _asString(Object? value) {
  if (value == null) {
    return '';
  }
  return '$value';
}

String _connectionKey(McpConnectionParams connectionParams) {
  if (connectionParams is StreamableHTTPConnectionParams) {
    return connectionParams.url;
  }
  if (connectionParams is StdioConnectionParams) {
    return connectionParams.resolvedConnectionId;
  }
  throw ArgumentError(
    'Unsupported MCP connection params type: ${connectionParams.runtimeType}. '
    'Expected StreamableHTTPConnectionParams or StdioConnectionParams.',
  );
}

String _connectionLabel(McpConnectionParams connectionParams) {
  if (connectionParams is StreamableHTTPConnectionParams) {
    return connectionParams.url;
  }
  if (connectionParams is StdioConnectionParams) {
    return connectionParams.resolvedConnectionId;
  }
  return '${connectionParams.runtimeType}';
}

/// Legacy MCP session terminated error code.
const int mcpSessionTerminatedLegacyCode = 32600;

/// Standard JSON-RPC invalid request error code.
const int mcpInvalidRequestErrorCode = -32600;

/// Message indicating the server discarded or terminated the session.
const String mcpSessionTerminatedMessage = 'Session terminated';

/// Operational major version of the MCP SDK supported by ADK (`< 2.0.0`).
const int mcpSdkOperationalMajorVersion = 1;

/// Checks whether an error is an MCP server reporting it no longer holds our session.
bool isSessionTerminatedError(Object? error) {
  if (error == null) {
    return false;
  }
  if (error is McpJsonRpcException) {
    if (error.code == mcpSessionTerminatedLegacyCode) {
      return true;
    }
    if (error.code == mcpInvalidRequestErrorCode &&
        error.message.contains(mcpSessionTerminatedMessage)) {
      return true;
    }
  }
  if (error is McpHttpStatusException) {
    if (error.statusCode == 404 &&
        error.body.toLowerCase().contains('session terminated')) {
      return true;
    }
  }
  final String msg = error.toString();
  if (msg.contains(mcpSessionTerminatedMessage)) {
    if (msg.contains('32600') || msg.contains('-32600')) {
      return true;
    }
  }
  return false;
}

/// Runs an idempotent MCP [action], retrying once on transient [Exception]
/// failures or server-terminated session errors.
///
/// Non-session-terminated [Error] subclasses (such as [ArgumentError] or
/// [StateError]) are not retried. Invokes [onSessionTerminated] before
/// rethrowing or retrying when a terminated session error is observed.
Future<T> retryIdempotentMcpCall<T>(
  Future<T> Function() action, {
  Future<void> Function()? onSessionTerminated,
}) async {
  for (int attempt = 0; attempt < 2; attempt += 1) {
    try {
      return await action();
    } catch (error) {
      final bool sessionTerminated = isSessionTerminatedError(error);
      if (sessionTerminated && onSessionTerminated != null) {
        await onSessionTerminated();
      }
      final bool shouldRetry =
          attempt == 0 && (sessionTerminated || error is Exception);
      if (!shouldRetry) {
        rethrow;
      }
    }
  }
  throw StateError('Unreachable retry loop exit.');
}

/// Alias for [StreamableHTTPConnectionParams] matching Python `SseServerParams`.
typedef SseServerParams = StreamableHTTPConnectionParams;

/// Alias for [StreamableHTTPConnectionParams] matching Python `SseConnectionParams`.
typedef SseConnectionParams = StreamableHTTPConnectionParams;

/// Alias for [StdioConnectionParams] matching Python `StdioServerParameters`.
typedef StdioServerParameters = StdioConnectionParams;
