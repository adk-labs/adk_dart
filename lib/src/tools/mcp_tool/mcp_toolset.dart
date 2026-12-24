/// Toolset that materializes tools from MCP server connections.
library;

import 'dart:async';
import 'dart:convert';
import '../../utils/system_environment/system_environment.dart';

import '../../agents/readonly_context.dart';
import '../../auth/auth_credential.dart';
import '../../auth/auth_tool.dart';
import '../../features/_feature_registry.dart';
import '../base_tool.dart';
import '../base_toolset.dart';
import '../load_mcp_resource_tool.dart';
import 'mcp_session_manager.dart';
import 'mcp_tool.dart';
import 'session_context.dart';

/// Header-builder callback applied to MCP tool calls in this toolset.
typedef McpHeaderProvider =
    Map<String, String> Function(ReadonlyContext readonlyContext);

/// Synchronous or asynchronous header-builder callback applied to MCP tool calls.
typedef McpAsyncHeaderProvider =
    FutureOr<Map<String, String>> Function(ReadonlyContext readonlyContext);

/// Toolset that exposes tools and resources from one MCP connection.
///
/// Note: [toolFilter] selects among the MCP server's tools. It does not apply
/// to the built-in `load_mcp_resource` tool added when [useMcpResources] is
/// `true`.
///
/// ```dart
/// final mcpToolset = McpToolset(
///   connectionParams: StreamableHTTPConnectionParams(
///     url: 'http://localhost:3000/mcp',
///   ),
///   toolNamePrefix: 'remote',
/// );
///
/// final agent = LlmAgent(
///   name: 'mcp_agent',
///   model: 'gemini-2.5-flash',
///   tools: [mcpToolset],
/// );
/// ```
class McpToolset extends BaseToolset {
  /// Creates an MCP toolset bound to [connectionParams].
  ///
  /// Note: [toolFilter] selects among the server's tools and does not apply to
  /// `load_mcp_resource` when [useMcpResources] is `true`.
  McpToolset({
    required this.connectionParams,
    super.toolFilter,
    super.toolNamePrefix,
    super.disableInvocationCache,
    AuthConfig? authConfig,
    String? credentialKey,
    this.headerProvider,
    this.asyncHeaderProvider,
    this.samplingCallback,
    this.elicitationCallback,
    McpMessageHandler? messageHandler,
    McpMessageHandler? notificationHandler,
    Map<String, Object?>? samplingCapabilities,
    this.propagateGroundingMetadata = false,
    this.useMcpResources = false,
    this.requireConfirmation = false,
    this.includeOutputSchema,
  }) : authConfig = (credentialKey != null && authConfig != null)
           ? authConfig.copyWith(credentialKey: credentialKey)
           : authConfig,
       messageHandler = messageHandler ?? notificationHandler,
       samplingCapabilities = samplingCapabilities ?? <String, Object?>{} {
    McpSessionManager.instance.configureConnection(
      connectionParams: connectionParams,
      samplingCallback: samplingCallback,
      samplingCapabilities: this.samplingCapabilities,
      elicitationCallback: elicitationCallback,
      messageHandler: this.messageHandler,
    );
  }

  /// MCP transport parameters for this toolset.
  final McpConnectionParams connectionParams;

  /// Optional auth configuration used for MCP tool discovery and calls.
  final AuthConfig? authConfig;

  /// Optional callback for injecting request headers dynamically.
  final McpHeaderProvider? headerProvider;

  /// Optional synchronous or asynchronous callback for injecting request headers.
  ///
  /// When provided, takes precedence over [headerProvider].
  final McpAsyncHeaderProvider? asyncHeaderProvider;

  /// Optional callback used to answer MCP `sampling/createMessage` requests.
  final McpSamplingCallback? samplingCallback;

  /// Optional callback used to answer MCP `elicitation/create` requests.
  final McpElicitationCallback? elicitationCallback;

  /// Optional callback invoked when the MCP server sends notifications or messages.
  final McpMessageHandler? messageHandler;

  /// Alias for [messageHandler] for notification handler compatibility.
  McpMessageHandler? get notificationHandler => messageHandler;

  /// Optional MCP client capabilities advertised for sampling support.
  final Map<String, Object?> samplingCapabilities;

  /// Whether each listed tool copies `meta.adk_grounding_metadata` into `temp:_adk_grounding_metadata`.
  final bool propagateGroundingMetadata;

  /// Whether to expose the built-in `load_mcp_resource` tool alongside server tools.
  ///
  /// Note: [toolFilter] selects among the server's tools and does not apply to
  /// `load_mcp_resource`.
  final bool useMcpResources;

  /// Confirmation policy applied to generated [McpTool] instances.
  final Object requireConfirmation;

  /// Whether generated [McpTool] instances include `outputSchema` in declarations.
  final bool? includeOutputSchema;

  /// Builds an [McpToolset] from [config], guarding stdio servers behind
  /// `ADK_ALLOW_CONFIG_STDIO_MCP_SERVERS=true`.
  static McpToolset fromConfig(McpToolsetConfig config) {
    final McpConnectionParams? stdioParams =
        config.stdioConnectionParams ?? config.stdioServerParams;
    if (stdioParams != null) {
      final String allow =
          (readSystemEnvironment()['ADK_ALLOW_CONFIG_STDIO_MCP_SERVERS'] ?? '')
              .trim()
              .toLowerCase();
      if (allow != 'true' && allow != '1') {
        throw ArgumentError(
          'Stdio MCP servers in config are disabled by default for security. '
          'Set ADK_ALLOW_CONFIG_STDIO_MCP_SERVERS=true to enable them.',
        );
      }
    }
    final McpConnectionParams? connectionParams =
        stdioParams ??
        config.sseConnectionParams ??
        config.streamableHttpConnectionParams;
    if (connectionParams == null) {
      throw ArgumentError(
        'McpToolsetConfig must specify at least one connection parameter.',
      );
    }
    return McpToolset(
      connectionParams: connectionParams,
      toolFilter: config.toolFilter,
      toolNamePrefix: config.toolNamePrefix,
      disableInvocationCache: config.disableInvocationCache,
      credentialKey: config.credentialKey,
      useMcpResources: config.useMcpResources,
      includeOutputSchema: config.includeOutputSchema,
    );
  }

  Future<T> _executeWithSession<T>(
    Future<T> Function() action, {
    Map<String, String>? headers,
    Duration? timeout,
  }) async {
    final McpSessionManager manager = McpSessionManager.instance;
    if (isFeatureEnabled(FeatureName.mcpGracefulErrorHandling)) {
      final SessionContext<Object?>? ctx = manager.getSessionContext(
        connectionParams,
        headers: headers,
      );
      if (ctx != null) {
        final Future<T> guarded = ctx.runGuarded(action);
        return timeout != null ? guarded.timeout(timeout) : guarded;
      }
    }
    final Future<T> future = action();
    return timeout != null ? future.timeout(timeout) : future;
  }

  /// Returns filtered MCP tools discovered from cache or remote server.
  ///
  /// Retries idempotent remote tool listing once when a `TimeoutException` or
  /// server-terminated session error occurs (discarding dead sessions first).
  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    final McpSessionManager manager = McpSessionManager.instance;
    final Map<String, String>? headers = await _buildHeadersAsync(
      readonlyContext,
    );

    List<BaseTool> tools = manager.getTools(connectionParams);
    if (tools.isEmpty) {
      final List<Map<String, Object?>> descriptors = await _listDescriptorsWithRetry(
        manager: manager,
        headers: headers,
      );

      tools = descriptors
          .map((Map<String, Object?> descriptor) {
            final String name = _readString(descriptor['name']);
            if (name.isEmpty || mcpReservedToolNames.contains(name)) {
              return null;
            }
            final String description = _readString(descriptor['description']);
            final String? title = descriptor['title'] is String
                ? descriptor['title'] as String
                : null;
            final Map<String, Object?> annotations = _readObjectMap(
              descriptor['annotations'],
            );
            return McpTool(
              mcpTool: McpBaseTool(
                name: name,
                title: title,
                description: description,
                inputSchema: _readSchema(descriptor, const <String>[
                  'inputSchema',
                  'input_schema',
                  'parameters',
                ]),
                outputSchema: _readSchema(descriptor, const <String>[
                  'outputSchema',
                  'output_schema',
                ]),
                annotations: annotations.isEmpty ? null : annotations,
                meta: _readObjectMap(descriptor['meta']),
              ),
              connectionParams: connectionParams,
              sessionManager: manager,
              authConfig: authConfig?.copyWith(),
              credentialKey: authConfig?.credentialKey,
              requireConfirmation: requireConfirmation,
              headerProvider: headerProvider,
              asyncHeaderProvider: asyncHeaderProvider,
              propagateGroundingMetadata: propagateGroundingMetadata,
              includeOutputSchema: includeOutputSchema,
            );
          })
          .whereType<BaseTool>()
          .toList(growable: false);
    }

    final List<BaseTool> selectedTools = tools
        .where(
          (BaseTool tool) =>
              !mcpReservedToolNames.contains(tool.name) &&
              isToolSelected(tool, readonlyContext),
        )
        .toList()
      ..sort((BaseTool a, BaseTool b) => a.name.compareTo(b.name));
    if (useMcpResources) {
      selectedTools.add(LoadMcpResourceTool(this));
    }
    return List<BaseTool>.unmodifiable(selectedTools);
  }

  /// Lists available MCP resource names.
  Future<List<String>> listResources({ReadonlyContext? readonlyContext}) async {
    final Map<String, String>? headers = await _buildHeadersAsync(
      readonlyContext,
    );
    return _executeWithSession(
      () => McpSessionManager.instance.listResourcesAsync(
        connectionParams,
        headers: headers,
      ),
      headers: headers,
    );
  }

  /// Reads one named MCP resource into content parts.
  Future<List<McpResourceContent>> readResource(
    String resourceName, {
    ReadonlyContext? readonlyContext,
  }) async {
    final Map<String, String>? headers = await _buildHeadersAsync(
      readonlyContext,
    );
    return _executeWithSession(
      () => McpSessionManager.instance.readResourceAsync(
        connectionParams: connectionParams,
        resourceName: resourceName,
        headers: headers,
      ),
      headers: headers,
    );
  }

  @override
  AuthConfig? getAuthConfig() => authConfig?.copyWith();

  @override
  Future<void> close() {
    return McpSessionManager.instance.closeConnection(connectionParams);
  }

  Future<List<Map<String, Object?>>> _listDescriptorsWithRetry({
    required McpSessionManager manager,
    required Map<String, String>? headers,
  }) {
    return retryIdempotentMcpCall(
      () => _executeWithSession(
        () => manager.listRemoteToolDescriptors(
          connectionParams: connectionParams,
          forceRefresh: true,
          headers: headers,
        ),
        headers: headers,
      ),
      onSessionTerminated: () =>
          manager.discardSession(connectionParams, headers: headers),
    );
  }

  Future<Map<String, String>?> _buildHeadersAsync(
    ReadonlyContext? readonlyContext,
  ) async {
    final AuthCredential? credential = authConfig == null
        ? null
        : readonlyContext?.getCredential(authConfig!.credentialKey) ??
              authConfig!.exchangedAuthCredential;
    final Map<String, String> authHeaders = _headersFromCredential(credential);
    final Map<String, String>? providerHeaders = readonlyContext == null
        ? null
        : (asyncHeaderProvider != null
              ? await asyncHeaderProvider!(readonlyContext)
              : headerProvider?.call(readonlyContext));
    final Map<String, String> headers = mergeMcpAuthAndProviderHeaders(
      authHeaders: authHeaders,
      providerHeaders: providerHeaders,
    );
    return headers.isEmpty ? null : headers;
  }
}

/// Runs an idempotent MCP [action], retrying once on [TimeoutException] or
/// server-terminated session errors.
///
/// Invokes [onSessionTerminated] before rethrowing or retrying when a
/// terminated session error is observed.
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
          attempt == 0 && (sessionTerminated || error is TimeoutException);
      if (!shouldRetry) {
        rethrow;
      }
    }
  }
  throw StateError('Unreachable retry loop exit.');
}

Map<String, String> _headersFromCredential(AuthCredential? credential) {
  if (credential == null) {
    return <String, String>{};
  }
  switch (credential.authType) {
    case AuthCredentialType.apiKey:
      if (credential.apiKey == null || credential.apiKey!.isEmpty) {
        return <String, String>{};
      }
      return <String, String>{'x-api-key': credential.apiKey!};
    case AuthCredentialType.http:
      return _headersFromHttp(credential.http);
    case AuthCredentialType.oauth2:
    case AuthCredentialType.openIdConnect:
      final String? accessToken = credential.oauth2?.accessToken;
      if (accessToken == null || accessToken.isEmpty) {
        return <String, String>{};
      }
      return <String, String>{'Authorization': 'Bearer $accessToken'};
    case AuthCredentialType.serviceAccount:
      return <String, String>{};
  }
}

Map<String, String> _headersFromHttp(HttpAuth? http) {
  if (http == null) {
    return <String, String>{};
  }
  final Map<String, String> headers = <String, String>{
    ...http.additionalHeaders,
  };
  final String scheme = http.scheme.trim().toLowerCase();
  final HttpCredentials credentials = http.credentials;
  if (scheme == 'bearer' && credentials.token != null) {
    headers['Authorization'] = 'Bearer ${credentials.token}';
  } else if (scheme == 'basic' &&
      credentials.username != null &&
      credentials.password != null) {
    final String encoded = base64Encode(
      utf8.encode('${credentials.username}:${credentials.password}'),
    );
    headers['Authorization'] = 'Basic $encoded';
  } else if (credentials.token != null && credentials.token!.isNotEmpty) {
    headers['Authorization'] = '${http.scheme} ${credentials.token}';
  }
  return headers;
}

Map<String, dynamic> _readSchema(
  Map<String, Object?> descriptor,
  List<String> keys,
) {
  for (final String key in keys) {
    final Object? value = descriptor[key];
    if (value is Map<String, dynamic>) {
      return Map<String, dynamic>.from(value);
    }
    if (value is Map) {
      return value.map(
        (Object? mapKey, Object? mapValue) => MapEntry('$mapKey', mapValue),
      );
    }
  }
  return <String, dynamic>{};
}

Map<String, Object?> _readObjectMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map(
      (Object? mapKey, Object? mapValue) => MapEntry('$mapKey', mapValue),
    );
  }
  return <String, Object?>{};
}

String _readString(Object? value) {
  if (value is String) {
    return value;
  }
  if (value == null) {
    return '';
  }
  return '$value';
}

/// Declarative configuration model for constructing an [McpToolset].
class McpToolsetConfig {
  /// Creates an [McpToolsetConfig].
  const McpToolsetConfig({
    this.stdioServerParams,
    this.stdioConnectionParams,
    this.sseConnectionParams,
    this.streamableHttpConnectionParams,
    this.toolFilter,
    this.toolNamePrefix,
    this.disableInvocationCache = false,
    this.credentialKey,
    this.useMcpResources = false,
    this.includeOutputSchema,
  });

  /// Legacy stdio server parameters.
  final StdioServerParameters? stdioServerParams;

  /// Stdio connection parameters.
  final StdioConnectionParams? stdioConnectionParams;

  /// SSE connection parameters.
  final SseServerParams? sseConnectionParams;

  /// Streamable HTTP connection parameters.
  final StreamableHTTPConnectionParams? streamableHttpConnectionParams;

  /// Optional tool filter list or predicate.
  final Object? toolFilter;

  /// Optional prefix prepended to exposed tool names.
  final String? toolNamePrefix;

  /// Whether to opt out of caching tools per invocation.
  final bool disableInvocationCache;

  /// Optional credential key forwarded to [McpToolset].
  final String? credentialKey;

  /// Whether to expose the built-in `load_mcp_resource` tool.
  final bool useMcpResources;

  /// Whether generated tools include `outputSchema` in declarations.
  final bool? includeOutputSchema;
}
