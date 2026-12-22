/// Agent Registry-backed MCP and Remote A2A integration helpers.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../a2a/protocol.dart';
import '../../agents/readonly_context.dart';
import '../../agents/remote_a2a_agent.dart';
import '../../auth/auth_credential.dart';
import '../../auth/auth_schemes.dart';
import '../../auth/auth_tool.dart';
import '../agent_identity/agent_identity.dart' show GcpAuthProviderScheme;
import '../../tools/base_tool.dart';
import '../../tools/_google_access_token.dart';
import '../../tools/mcp_tool/mcp_session_manager.dart';
import '../../tools/mcp_tool/mcp_toolset.dart';
import '../../utils/google_client_headers.dart';

export '../agent_identity/agent_identity.dart' show GcpAuthProviderScheme;

const String _agentRegistryBaseUrl =
    'https://agentregistry.googleapis.com/v1';
const String _gcpMcpServerDestinationIdKey = 'gcp.mcp.server.destination.id';
const String _runtimeReferenceAttribute =
    'agentregistry.googleapis.com/system/RuntimeReference';
// WIF (external_account), impersonated, and service-account credentials
// require explicit scopes, otherwise token refresh fails with invalid_scope.
const String _agentRegistryCloudPlatformScope =
    'https://www.googleapis.com/auth/cloud-platform';

/// Optional test override for default Google access token resolution used by
/// [AgentRegistry].
Future<String> Function({List<String> scopes})?
agentRegistryDefaultGoogleAccessTokenResolverForTest;

/// Details for a single connection interface on an Agent Registry [Endpoint].
class Interface {
  /// Creates an [Interface].
  const Interface({this.url, this.protocolBinding});

  /// Creates an [Interface] from a JSON map.
  factory Interface.fromJson(Map<String, Object?> json) {
    return Interface(
      url: json['url'] as String?,
      protocolBinding: json['protocolBinding'] as String?,
    );
  }

  /// Connection URI for this interface.
  final String? url;

  /// Protocol binding identifier (e.g. `'JSONRPC'`, `'HTTP_JSON'`).
  final String? protocolBinding;

  /// Serializes this interface to a JSON map.
  Map<String, Object?> toJson() => <String, Object?>{
    'url': ?url,
    'protocolBinding': ?protocolBinding,
  };
}

/// Full metadata for a registered Agent Registry endpoint.
class Endpoint {
  /// Creates an [Endpoint].
  const Endpoint({
    this.name,
    this.endpointId,
    this.displayName,
    this.description,
    this.interfaces = const <Interface>[],
    this.createTime,
    this.updateTime,
    this.attributes = const <String, Object?>{},
  });

  /// Creates an [Endpoint] from a JSON map.
  factory Endpoint.fromJson(Map<String, Object?> json) {
    final Object? rawInterfaces = json['interfaces'];
    final List<Interface> interfaces = rawInterfaces is List
        ? rawInterfaces
              .whereType<Map>()
              .map(
                (Map item) => Interface.fromJson(
                  item.map((Object? k, Object? v) => MapEntry('$k', v)),
                ),
              )
              .toList(growable: false)
        : const <Interface>[];
    final Object? rawAttrs = json['attributes'];
    final Map<String, Object?> attributes = rawAttrs is Map
        ? rawAttrs.map((Object? k, Object? v) => MapEntry('$k', v))
        : const <String, Object?>{};
    return Endpoint(
      name: json['name'] as String?,
      endpointId: json['endpointId'] as String?,
      displayName: json['displayName'] as String?,
      description: json['description'] as String?,
      interfaces: interfaces,
      createTime: json['createTime'] as String?,
      updateTime: json['updateTime'] as String?,
      attributes: attributes,
    );
  }

  /// Resource name of the endpoint.
  final String? name;

  /// Stable endpoint identifier.
  final String? endpointId;

  /// Human-readable display name.
  final String? displayName;

  /// Optional endpoint description.
  final String? description;

  /// Connection interfaces exposed by this endpoint.
  final List<Interface> interfaces;

  /// Creation timestamp (RFC 3339).
  final String? createTime;

  /// Last update timestamp (RFC 3339).
  final String? updateTime;

  /// Additional endpoint attributes.
  final Map<String, Object?> attributes;

  /// Serializes this endpoint to a JSON map.
  Map<String, Object?> toJson() => <String, Object?>{
    'name': ?name,
    'endpointId': ?endpointId,
    'displayName': ?displayName,
    'description': ?description,
    if (interfaces.isNotEmpty)
      'interfaces': interfaces.map((Interface i) => i.toJson()).toList(),
    'createTime': ?createTime,
    'updateTime': ?updateTime,
    if (attributes.isNotEmpty) 'attributes': attributes,
  };
}

/// Selects the `authProviderBinding` from the most recently updated binding.
Map<String, Object?>? selectAuthProviderBinding(
  List<Map<String, Object?>> bindings, [
  String resourceName = '',
]) {
  if (bindings.isEmpty) {
    return null;
  }
  Map<String, Object?>? newest;
  (String, String)? newestKey;
  for (final Map<String, Object?> binding in bindings) {
    final Map<String, Object?>? candidate = _extractAuthProviderBindingMap(
      binding,
    );
    if (candidate == null) {
      continue;
    }
    final (String, String) key = _updateTimeKey(binding);
    if (newest == null ||
        newestKey == null ||
        _compareUpdateTimeKey(key, newestKey) > 0) {
      newest = candidate;
      newestKey = key;
    }
  }
  return newest;
}

/// Builds a [GcpAuthProviderScheme] from an `authProviderBinding` payload.
GcpAuthProviderScheme? schemeFromBinding(
  Map<String, Object?>? authProviderBinding, {
  String? continueUri,
}) {
  if (authProviderBinding == null || authProviderBinding.isEmpty) {
    return null;
  }
  final String authProvider = _readString(
    authProviderBinding['authProvider'] ?? authProviderBinding['auth_provider'],
  ).trim();
  if (authProvider.isEmpty) {
    return null;
  }
  final Object? rawScopes = authProviderBinding['scopes'];
  final List<String>? scopes = rawScopes is List
      ? rawScopes
            .map((Object? item) => _readString(item).trim())
            .where((String item) => item.isNotEmpty)
            .toList(growable: false)
      : null;
  final String bindingContinueUri = _readString(
    authProviderBinding['continueUri'] ?? authProviderBinding['continue_uri'],
  ).trim();
  final String? resolvedContinueUri =
      (continueUri != null && continueUri.trim().isNotEmpty)
      ? continueUri.trim()
      : (bindingContinueUri.isNotEmpty ? bindingContinueUri : null);
  return GcpAuthProviderScheme(
    name: authProvider,
    scopes: scopes != null && scopes.isNotEmpty ? scopes : null,
    continueUri: resolvedContinueUri,
  );
}

/// Supported Agent Registry protocol types.
enum AgentRegistryProtocolType {
  /// Unspecified protocol type.
  typeUnspecified('TYPE_UNSPECIFIED'),

  /// Agent-to-Agent (A2A) protocol.
  a2aAgent('A2A_AGENT'),

  /// Custom protocol type.
  custom('CUSTOM');

  /// Creates an Agent Registry protocol type with its wire [value].
  const AgentRegistryProtocolType(this.value);

  /// Wire value used by Agent Registry APIs.
  final String value;
}

/// HTTP GET response payload used by [AgentRegistry].
class AgentRegistryHttpResponse {
  /// Creates an HTTP response wrapper.
  AgentRegistryHttpResponse({
    required this.statusCode,
    required this.body,
    Map<String, String>? headers,
  }) : headers = headers ?? <String, String>{};

  /// HTTP status code.
  final int statusCode;

  /// Decoded response body.
  final Map<String, Object?> body;

  /// Response headers.
  final Map<String, String> headers;
}

/// Function that executes one Agent Registry GET request.
typedef AgentRegistryHttpGetProvider =
    Future<AgentRegistryHttpResponse> Function(
      Uri uri, {
      required Map<String, String> headers,
    });

/// Function that executes one Agent Registry POST request with a JSON body.
typedef AgentRegistryHttpPostProvider =
    Future<AgentRegistryHttpResponse> Function(
      Uri uri, {
      required Map<String, String> headers,
      Object? body,
    });

/// Function that resolves auth headers for Agent Registry and downstream calls.
typedef AgentRegistryAuthHeadersProvider =
    Future<Map<String, String>> Function();

/// Synchronous or asynchronous header provider for Agent Registry MCP toolsets.
typedef AgentRegistryMcpHeaderProvider =
    FutureOr<Map<String, String>> Function(ReadonlyContext readonlyContext);

/// Refreshable Google Cloud credentials used by [AgentRegistry].
abstract class AgentRegistryCredentials {
  /// Whether the current [token] is valid and does not require a refresh.
  bool get valid;

  /// Current bearer token value.
  String? get token;

  /// Refreshes the credentials when [valid] is `false`.
  FutureOr<void> refresh();
}

/// MCP toolset backed by a single registered Agent Registry MCP server.
class AgentRegistrySingleMcpToolset extends McpToolset {
  /// Creates an Agent Registry MCP toolset.
  AgentRegistrySingleMcpToolset({
    required this.destinationResourceId,
    this.mcpServerId,
    required super.connectionParams,
    super.toolNamePrefix,
    super.headerProvider,
    this.asyncHeaderProvider,
    this.authScheme,
    this.authCredential,
    this.continueUri,
    AgentRegistry? bindingRegistry,
    AuthConfig? authConfig,
  }) : _bindingRegistry = bindingRegistry,
       super(
         authConfig:
             authConfig ??
             _buildAuthConfig(
               authScheme: authScheme,
               authCredential: authCredential,
             ),
       );

  /// Destination resource identifier recorded on tool spans.
  final String? destinationResourceId;

  /// Stable MCP server identifier from Agent Registry.
  final String? mcpServerId;

  /// Optional synchronous or asynchronous header provider.
  final AgentRegistryMcpHeaderProvider? asyncHeaderProvider;

  /// Resolved or caller-provided auth scheme.
  final Object? authScheme;

  /// Optional auth credential paired with [authScheme].
  final AuthCredential? authCredential;

  /// Optional caller-supplied continue URI preserved across rebinds.
  final String? continueUri;

  AgentRegistry? _bindingRegistry;
  AuthConfig? _reboundAuthConfig;
  bool _authRevoked = false;
  Future<void>? _rebindInFlight;

  @override
  AuthConfig? getAuthConfig() {
    if (_bindingRegistry != null &&
        (Platform.environment['GOOGLE_CLOUD_AGENT_ENGINE_ID'] ?? '').isNotEmpty) {
      unawaited(rebindForDeployment());
    }
    if (_authRevoked) {
      return null;
    }
    return (_reboundAuthConfig ?? super.getAuthConfig())?.copyWith();
  }

  /// Re-resolves the auth binding for an Agent Engine deployment.
  Future<void> rebindForDeployment([AgentRegistry? registry]) async {
    final AgentRegistry? targetRegistry = registry ?? _bindingRegistry;
    if (targetRegistry == null) {
      return;
    }
    if (_rebindInFlight != null) {
      await _rebindInFlight;
      return;
    }
    final Future<void> task = _performRebind(targetRegistry);
    _rebindInFlight = task;
    try {
      await task;
    } finally {
      if (identical(_rebindInFlight, task)) {
        _rebindInFlight = null;
      }
      _bindingRegistry = null;
    }
  }

  Future<void> _performRebind(AgentRegistry registry) async {
    final String? resourceId = (mcpServerId != null && mcpServerId!.isNotEmpty)
        ? mcpServerId
        : destinationResourceId;
    if (resourceId == null || resourceId.isEmpty) {
      return;
    }
    try {
      final String? deployedAgentId = await registry.getDeployedAgentId();
      if (deployedAgentId == null || deployedAgentId.isEmpty) {
        return;
      }
      final GcpAuthProviderScheme? reboundScheme = await registry
          .fetchAvailableAuthScheme(
            resourceId,
            deployedAgentId,
            continueUri: continueUri,
          );
      if (reboundScheme != null) {
        _reboundAuthConfig = _buildAuthConfig(
          authScheme: reboundScheme,
          authCredential: authCredential,
        );
        _authRevoked = false;
      } else {
        _reboundAuthConfig = null;
        _authRevoked = true;
      }
    } catch (_) {
      // Keep the auth provider chosen at deploy time if lookup fails.
    }
  }

  /// Resolves dynamic headers for [readonlyContext], awaiting [asyncHeaderProvider]
  /// when present.
  Future<Map<String, String>> resolveHeaders(
    ReadonlyContext readonlyContext,
  ) async {
    if (asyncHeaderProvider != null) {
      return Map<String, String>.from(
        await asyncHeaderProvider!(readonlyContext),
      );
    }
    if (headerProvider != null) {
      return Map<String, String>.from(headerProvider!(readonlyContext));
    }
    return <String, String>{};
  }

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    if (_bindingRegistry != null &&
        (Platform.environment['GOOGLE_CLOUD_AGENT_ENGINE_ID'] ?? '')
            .isNotEmpty) {
      await rebindForDeployment();
    }
    final List<BaseTool> tools = await super.getTools(
      readonlyContext: readonlyContext,
    );
    if (destinationResourceId == null || destinationResourceId!.isEmpty) {
      return tools;
    }

    for (final BaseTool tool in tools) {
      tool.customMetadata ??= <String, dynamic>{};
      tool.customMetadata![_gcpMcpServerDestinationIdKey] =
          destinationResourceId;
    }
    return tools;
  }
}

/// Remote A2A agent constructed from an Agent Registry entry.
class AgentRegistryRemoteA2aAgent extends RemoteA2aAgent {
  /// Creates an Agent Registry remote A2A agent.
  AgentRegistryRemoteA2aAgent({
    required super.name,
    required super.agentCard,
    super.description,
    this.authScheme,
    this.authCredential,
    AuthConfig? authConfig,
  }) : authConfig =
           authConfig ??
           _buildAuthConfig(
             authScheme: authScheme,
             authCredential: authCredential,
           );

  /// Resolved or caller-provided auth scheme.
  final Object? authScheme;

  /// Optional auth credential paired with [authScheme].
  final AuthCredential? authCredential;

  /// Optional constructed [AuthConfig] for this agent.
  final AuthConfig? authConfig;
}

/// Client for interacting with Google Cloud Agent Registry.
class AgentRegistry {
  /// Creates an Agent Registry client.
  AgentRegistry({
    required this.projectId,
    required this.location,
    this.headerProvider,
    this.credentials,
    AgentRegistryHttpGetProvider? httpGetProvider,
    AgentRegistryHttpPostProvider? httpPostProvider,
    AgentRegistryAuthHeadersProvider? authHeadersProvider,
  }) : _httpGetProvider =
           httpGetProvider ?? _defaultAgentRegistryHttpGetProvider,
       _httpPostProvider =
           httpPostProvider ?? _defaultAgentRegistryHttpPostProvider,
       _authHeadersProvider = authHeadersProvider {
    if (projectId.trim().isEmpty || location.trim().isEmpty) {
      throw ArgumentError('projectId and location must be provided');
    }
  }

  /// Google Cloud project id.
  String projectId;

  /// Google Cloud location.
  String location;

  /// Optional header provider forwarded to constructed MCP toolsets.
  Map<String, String> Function(ReadonlyContext)? headerProvider;

  /// Optional refreshable Google Cloud credentials.
  AgentRegistryCredentials? credentials;

  final AgentRegistryHttpGetProvider _httpGetProvider;
  final AgentRegistryHttpPostProvider _httpPostProvider;
  final AgentRegistryAuthHeadersProvider? _authHeadersProvider;
  Future<void> _connectLock = Future<void>.value();
  Future<void> _authRefreshLock = Future<void>.value();

  String get _basePath => 'projects/$projectId/locations/$location';

  Future<T> _withAuthRefreshLock<T>(Future<T> Function() action) async {
    final Completer<void> completer = Completer<void>();
    final Future<void> previous = _authRefreshLock;
    _authRefreshLock = previous.whenComplete(() => completer.future);
    try {
      await previous;
      return await action();
    } finally {
      completer.complete();
    }
  }

  /// Refreshes [credentials] under a lock only when invalid and returns auth headers.
  Future<Map<String, String>> getAuthHeaders() async {
    if (credentials != null) {
      final String? token = await _withAuthRefreshLock<String?>(() async {
        final AgentRegistryCredentials creds = credentials!;
        if (!creds.valid) {
          try {
            await creds.refresh();
          } catch (error) {
            throw StateError(
              'Failed to refresh Google Cloud credentials: $error',
            );
          }
        }
        return creds.token;
      });
      return <String, String>{
        'Authorization': 'Bearer ${token ?? ''}',
        'Content-Type': 'application/json',
      };
    }
    final AgentRegistryAuthHeadersProvider provider =
        _authHeadersProvider ?? _defaultAgentRegistryAuthHeadersProvider;
    return provider();
  }

  /// Serializes this client's state while omitting active locks and credentials.
  Map<String, Object?> getState() {
    return <String, Object?>{
      'projectId': projectId,
      'location': location,
      'headerProvider': headerProvider,
      '_credentials': null,
      '_session': null,
    };
  }

  /// Restores this client's state and reinitializes internal locks.
  void setState(Map<String, Object?> state) {
    if (state['projectId'] is String) {
      projectId = state['projectId'] as String;
    }
    if (state['location'] is String) {
      location = state['location'] as String;
    }
    if (state['headerProvider']
        is Map<String, String> Function(ReadonlyContext)?) {
      headerProvider =
          state['headerProvider']
              as Map<String, String> Function(ReadonlyContext)?;
    }
    credentials = state['_credentials'] as AgentRegistryCredentials?;
    _connectLock = Future<void>.value();
    _authRefreshLock = Future<void>.value();
  }

  /// Expose lock state for testing.
  Object get connectLock => _connectLock;

  /// Expose auth refresh lock state for testing.
  Object get authRefreshLock => _authRefreshLock;

  /// Lists registered MCP servers.
  Future<Map<String, Object?>> listMcpServers({
    String? filter,
    int? pageSize,
    String? pageToken,
  }) {
    return _makeRequest(
      'mcpServers',
      params: <String, String>{
        if (filter != null && filter.isNotEmpty) 'filter': filter,
        if (pageSize != null) 'pageSize': '$pageSize',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      },
    );
  }

  /// Retrieves one MCP server resource.
  Future<Map<String, Object?>> getMcpServer(String name) {
    return _makeRequest(name);
  }

  /// Searches registered MCP servers.
  ///
  /// [searchType] accepts `KEYWORD` or `SEMANTIC`.
  Future<Map<String, Object?>> searchMcpServers({
    String? searchString,
    String? searchType,
    String? filter,
    String? orderBy,
    int? pageSize,
    String? pageToken,
  }) {
    return _search(
      'mcpServers',
      searchString: searchString,
      searchType: searchType,
      filter: filter,
      orderBy: orderBy,
      pageSize: pageSize,
      pageToken: pageToken,
    );
  }

  /// Builds an [McpToolset] from one registered MCP server.
  Future<McpToolset> getMcpToolset(
    String mcpServerName, {
    Object? authScheme,
    AuthCredential? authCredential,
    String? continueUri,
    bool resolveBindings = true,
  }) async {
    final Map<String, Object?> serverDetails = await getMcpServer(
      mcpServerName,
    );
    final String? mcpServerId = switch (serverDetails['mcpServerId']) {
      final String value when value.trim().isNotEmpty => value,
      _ => null,
    };
    final Object? attributes = serverDetails['attributes'];
    final Object? runtimeReference = attributes is Map
        ? attributes[_runtimeReferenceAttribute]
        : null;
    final Object? runtimeReferenceUri = runtimeReference is Map
        ? runtimeReference['uri']
        : null;
    final String? destinationResourceId = switch (runtimeReferenceUri) {
      final String value when value.trim().isNotEmpty => value,
      _ => mcpServerId,
    };
    final String prefix = _cleanName(
      _readString(serverDetails['displayName']).isEmpty
          ? mcpServerName
          : _readString(serverDetails['displayName']),
    );
    final String? endpointUri =
        getConnectionUri(serverDetails, protocolBinding: 'JSONRPC') ??
        getConnectionUri(serverDetails, protocolBinding: 'HTTP_JSON') ??
        getConnectionUri(serverDetails, protocolBinding: 'http_json');
    if (endpointUri == null || endpointUri.isEmpty) {
      throw ArgumentError(
        'MCP server endpoint URI not found for `$mcpServerName`.',
      );
    }

    Object? resolvedAuthScheme = authScheme;
    if (resolvedAuthScheme == null) {
      resolvedAuthScheme = _resolveInlineAuthScheme(
        serverDetails,
        mcpServerName,
        continueUri: continueUri,
      );
      if (resolvedAuthScheme == null &&
          (resolveBindings || continueUri != null)) {
        resolvedAuthScheme = await resolveAuthProviderScheme(
          mcpServerId,
          mcpServerName,
          continueUri: continueUri,
        );
      }
    }

    final bool shouldAttachGoogleAuth =
        resolvedAuthScheme == null &&
        authCredential == null &&
        isGoogleApisUrl(endpointUri);

    Future<Map<String, String>> combinedHeaderProvider(
      ReadonlyContext context,
    ) async {
      final Map<String, String> resolvedHeaders = <String, String>{};
      if (shouldAttachGoogleAuth) {
        resolvedHeaders.addAll(await getAuthHeaders());
      }
      if (headerProvider != null) {
        resolvedHeaders.addAll(headerProvider!(context));
      }
      return resolvedHeaders;
    }

    return AgentRegistrySingleMcpToolset(
      destinationResourceId: destinationResourceId,
      mcpServerId: mcpServerId,
      connectionParams: StreamableHTTPConnectionParams(
        url: endpointUri,
        headers: const <String, String>{},
      ),
      toolNamePrefix: prefix,
      headerProvider: headerProvider,
      asyncHeaderProvider: combinedHeaderProvider,
      authScheme: resolvedAuthScheme,
      authCredential: authCredential,
      continueUri: continueUri,
      bindingRegistry:
          resolveBindings && authScheme == null && resolvedAuthScheme != null
          ? this
          : null,
    );
  }

  /// Resolves the [GcpAuthProviderScheme] bound to [resourceId] via `bindings`.
  Future<GcpAuthProviderScheme?> resolveAuthProviderScheme(
    String? resourceId,
    String resourceName, {
    String? continueUri,
  }) async {
    if (resourceId == null || resourceId.trim().isEmpty) {
      return null;
    }
    try {
      final List<Map<String, Object?>> bindings =
          await _listAuthProviderBindings('bindings', resourceId.trim());
      final Map<String, Object?>? selected = selectAuthProviderBinding(
        bindings,
        resourceName,
      );
      return schemeFromBinding(selected, continueUri: continueUri);
    } catch (_) {
      return null;
    }
  }

  /// Resolves the [GcpAuthProviderScheme] available to [sourceIdentifier] for
  /// [resourceId] via `bindings:fetchAvailable`.
  Future<GcpAuthProviderScheme?> fetchAvailableAuthScheme(
    String resourceId,
    String sourceIdentifier, {
    String? continueUri,
  }) async {
    final List<Map<String, Object?>> bindings = await _listAuthProviderBindings(
      'bindings:fetchAvailable',
      resourceId,
      params: <String, String>{
        'sourceIdentifier': sourceIdentifier,
        'targetIdentifier': resourceId,
      },
    );
    final List<Map<String, Object?>> ownBindings = bindings
        .where((Map<String, Object?> binding) {
          final Object? source = binding['source'];
          if (source is! Map) {
            return false;
          }
          return _readString(source['identifier']) == sourceIdentifier;
        })
        .toList(growable: false);
    final Map<String, Object?>? selected = selectAuthProviderBinding(
      ownBindings.isNotEmpty ? ownBindings : bindings,
      resourceId,
    );
    return schemeFromBinding(selected, continueUri: continueUri);
  }

  Future<List<Map<String, Object?>>> _listAuthProviderBindings(
    String path,
    String resourceId, {
    Map<String, String>? params,
  }) async {
    final Map<String, String> queryParams = <String, String>{...?params};
    final List<Map<String, Object?>> bindings = <Map<String, Object?>>[];
    while (true) {
      final Map<String, Object?> data = await _makeRequest(
        path,
        params: queryParams,
      );
      final Object? rawBindings = data['bindings'];
      if (rawBindings is List) {
        for (final Object? entry in rawBindings) {
          if (entry is! Map) {
            continue;
          }
          final Map<String, Object?> binding = _toStringObjectMap(entry);
          final Object? target = binding['target'];
          final String targetId = target is Map
              ? _readString(target['identifier'])
              : '';
          final Map<String, Object?>? authProviderBinding =
              _extractAuthProviderBindingMap(binding);
          final String authProvider = authProviderBinding == null
              ? ''
              : _readString(
                  authProviderBinding['authProvider'] ??
                      authProviderBinding['auth_provider'],
                );
          if (targetId.endsWith(resourceId) && authProvider.isNotEmpty) {
            bindings.add(binding);
          }
        }
      }
      final String pageToken = _readString(data['nextPageToken']);
      if (pageToken.isEmpty) {
        return bindings;
      }
      queryParams['pageToken'] = pageToken;
    }
  }

  String? _deployedAgentId;

  /// Returns the Agent Registry ID of the Agent Engine deployment, if found.
  Future<String?> getDeployedAgentId() async {
    if (_deployedAgentId != null && _deployedAgentId!.isNotEmpty) {
      return _deployedAgentId;
    }
    final String? engineId =
        Platform.environment['GOOGLE_CLOUD_AGENT_ENGINE_ID'];
    final String? engineLocation =
        Platform.environment['GOOGLE_CLOUD_AGENT_ENGINE_LOCATION'];
    if (engineId == null ||
        engineId.isEmpty ||
        engineLocation == null ||
        engineLocation.isEmpty) {
      return null;
    }
    final String runtimePath =
        '/locations/$engineLocation/reasoningEngines/$engineId';
    final Map<String, Object?> data = await _makeRequest(
      'agents',
      params: <String, String>{
        'filter':
            'attributes."$_runtimeReferenceAttribute".uri:"$runtimePath"',
      },
    );
    final Object? agents = data['agents'];
    if (agents is List) {
      for (final Object? agent in agents) {
        if (agent is! Map) {
          continue;
        }
        final Object? attrs = agent['attributes'];
        final Object? runtimeRef = attrs is Map
            ? attrs[_runtimeReferenceAttribute]
            : null;
        final String uri = runtimeRef is Map
            ? _readString(runtimeRef['uri'])
            : '';
        if (uri.endsWith(runtimePath)) {
          final String id = _readString(agent['agentId']);
          if (id.isNotEmpty) {
            _deployedAgentId = id;
            return id;
          }
        }
      }
    }
    return null;
  }

  /// Lists registered endpoints.
  Future<Map<String, Object?>> listEndpoints({
    String? filter,
    int? pageSize,
    String? pageToken,
  }) {
    return _makeRequest(
      'endpoints',
      params: <String, String>{
        if (filter != null && filter.isNotEmpty) 'filter': filter,
        if (pageSize != null) 'pageSize': '$pageSize',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      },
    );
  }

  /// Retrieves details of a specific endpoint by resource [name].
  Future<Map<String, Object?>> getEndpoint(String name) {
    return _makeRequest(name);
  }

  /// Retrieves and parses an endpoint into a model resource name.
  Future<String> getModelName(String endpointName) async {
    final Map<String, Object?> endpointDetails = await getEndpoint(endpointName);
    String? uri = getConnectionUri(endpointDetails);
    if (uri == null || uri.isEmpty) {
      throw StateError(
        'Connection URI not found for endpoint: $endpointName',
      );
    }
    uri = uri.replaceFirst(RegExp(r':\w+$'), '');
    if (uri.startsWith('projects/')) {
      return uri;
    }
    final Match? match = RegExp(r'(projects/.+)').firstMatch(uri);
    if (match != null) {
      return match.group(1)!;
    }
    return uri;
  }

  /// Lists registered A2A agents.
  Future<Map<String, Object?>> listAgents({
    String? filter,
    int? pageSize,
    String? pageToken,
  }) {
    return _makeRequest(
      'agents',
      params: <String, String>{
        if (filter != null && filter.isNotEmpty) 'filter': filter,
        if (pageSize != null) 'pageSize': '$pageSize',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      },
    );
  }

  /// Searches registered A2A agents.
  ///
  /// [searchType] accepts `KEYWORD` or `SEMANTIC`.
  Future<Map<String, Object?>> searchAgents({
    String? searchString,
    String? searchType,
    String? filter,
    String? orderBy,
    int? pageSize,
    String? pageToken,
  }) {
    return _search(
      'agents',
      searchString: searchString,
      searchType: searchType,
      filter: filter,
      orderBy: orderBy,
      pageSize: pageSize,
      pageToken: pageToken,
    );
  }

  /// Retrieves detailed metadata for one Agent Registry agent.
  Future<Map<String, Object?>> getAgentInfo(String name) {
    return _makeRequest(name);
  }

  /// Executes a `POST {resourceType}:search` request against the registry.
  Future<Map<String, Object?>> _search(
    String resourceType, {
    String? searchString,
    String? searchType,
    String? filter,
    String? orderBy,
    int? pageSize,
    String? pageToken,
  }) {
    final Map<String, Object?> jsonData = <String, Object?>{
      'searchString': ?searchString,
      'searchType': ?searchType,
      'filter': ?filter,
      'orderBy': ?orderBy,
      'pageSize': ?pageSize,
      'pageToken': ?pageToken,
    };
    return _makeRequest('$resourceType:search', method: 'POST', body: jsonData);
  }

  /// Builds a ready-to-use [RemoteA2aAgent] from Agent Registry metadata.
  Future<RemoteA2aAgent> getRemoteA2aAgent(
    String agentName, {
    Object? authScheme,
    AuthCredential? authCredential,
    String? continueUri,
    bool resolveBindings = true,
  }) async {
    final Map<String, Object?> agentInfo = await getAgentInfo(agentName);
    final String? agentId = switch (agentInfo['agentId']) {
      final String value when value.trim().isNotEmpty => value,
      _ => null,
    };
    Object? resolvedAuthScheme = authScheme;
    if (resolvedAuthScheme == null) {
      resolvedAuthScheme = _resolveInlineAuthScheme(
        agentInfo,
        agentName,
        continueUri: continueUri,
      );
      if (resolvedAuthScheme == null &&
          (resolveBindings || continueUri != null)) {
        resolvedAuthScheme = await resolveAuthProviderScheme(
          agentId,
          agentName,
          continueUri: continueUri,
        );
      }
    }

    final AgentCard? storedCard = _tryStoredAgentCard(agentInfo);
    if (storedCard != null) {
      return AgentRegistryRemoteA2aAgent(
        name: _cleanName(storedCard.name),
        agentCard: storedCard,
        description: storedCard.description,
        authScheme: resolvedAuthScheme,
        authCredential: authCredential,
      );
    }

    final String name = _cleanName(
      _readString(agentInfo['displayName']).isEmpty
          ? agentName
          : _readString(agentInfo['displayName']),
    );
    final String description = _readString(agentInfo['description']);
    final String version = _readString(agentInfo['version']);
    final String? url = getConnectionUri(
      agentInfo,
      protocolType: AgentRegistryProtocolType.a2aAgent,
    );
    if (url == null || url.isEmpty) {
      throw ArgumentError(
        'A2A connection URI not found for agent `$agentName`.',
      );
    }

    final List<AgentSkill> skills = _readAgentSkills(agentInfo['skills']);
    final AgentCard agentCard = AgentCard(
      name: name,
      description: description,
      url: url,
      version: version,
      skills: skills,
      capabilities: AgentCapabilities(
        values: <String, Object?>{'streaming': false, 'polling': false},
      ),
      defaultInputModes: <String>['text'],
      defaultOutputModes: <String>['text'],
    );
    return AgentRegistryRemoteA2aAgent(
      name: name,
      agentCard: agentCard,
      description: description,
      authScheme: resolvedAuthScheme,
      authCredential: authCredential,
    );
  }

  /// Extracts the first matching endpoint URI from Agent Registry details.
  String? getConnectionUri(
    Map<String, Object?> resourceDetails, {
    AgentRegistryProtocolType? protocolType,
    String? protocolBinding,
  }) {
    final List<Map<String, Object?>> protocols = <Map<String, Object?>>[];
    final Object? nestedProtocols = resourceDetails['protocols'];
    if (nestedProtocols is List) {
      protocols.addAll(
        nestedProtocols.whereType<Map>().map(_toStringObjectMap),
      );
    }
    if (resourceDetails['interfaces'] is List) {
      protocols.add(<String, Object?>{
        'interfaces': resourceDetails['interfaces'],
      });
    }

    for (final Map<String, Object?> protocol in protocols) {
      if (protocolType != null &&
          _readString(protocol['type']) != protocolType.value) {
        continue;
      }
      final Object? interfaces = protocol['interfaces'];
      if (interfaces is! List) {
        continue;
      }
      for (final Object? interfaceValue in interfaces) {
        if (interfaceValue is! Map) {
          continue;
        }
        final Map<String, Object?> interfaceMap = _toStringObjectMap(
          interfaceValue,
        );
        if (protocolBinding != null &&
            _readString(interfaceMap['protocolBinding']) != protocolBinding) {
          continue;
        }
        final String url = _readString(interfaceMap['url']);
        if (url.isNotEmpty) {
          return url;
        }
      }
    }
    return null;
  }

  Future<Map<String, Object?>> _makeRequest(
    String path, {
    String method = 'GET',
    Map<String, String>? params,
    Object? body,
  }) async {
    // POST requests (search) carry a JSON body, not query params.
    final Uri uri = _buildRequestUri(
      path,
      params: method == 'POST' ? null : params,
    );
    try {
      final Map<String, String> headers = mergeTrackingHeaders(
        <String, String>{
          ...await getAuthHeaders(),
          'Content-Type': 'application/json',
          'x-goog-user-project': projectId,
        },
      );
      final AgentRegistryHttpResponse response = method == 'POST'
          ? await _httpPostProvider(uri, headers: headers, body: body)
          : await _httpGetProvider(uri, headers: headers);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError(
          'API request failed with status ${response.statusCode}: '
          '${_responseBodySummary(response.body)}',
        );
      }
      return response.body;
    } on SocketException catch (error) {
      throw StateError('API request failed (network error): $error');
    } on HandshakeException catch (error) {
      throw StateError('API request failed (network error): $error');
    } catch (error) {
      if (error is StateError) {
        rethrow;
      }
      throw StateError('API request failed: $error');
    }
  }

  Uri _buildRequestUri(String path, {Map<String, String>? params}) {
    final String resolvedPath = path.startsWith('projects/')
        ? '/v1/$path'
        : '/v1/$_basePath/$path';
    return Uri.parse(_agentRegistryBaseUrl).replace(
      path: resolvedPath,
      queryParameters: params == null || params.isEmpty ? null : params,
    );
  }

  AgentCard? _tryStoredAgentCard(Map<String, Object?> agentInfo) {
    final Object? cardValue = agentInfo['card'];
    if (cardValue is! Map) {
      return null;
    }
    final Map<String, Object?> card = _toStringObjectMap(cardValue);
    if (_readString(card['type']) != 'A2A_AGENT_CARD') {
      return null;
    }
    final Object? contentValue = card['content'];
    if (contentValue is! Map) {
      return null;
    }
    return AgentCard.fromJson(
      _normalizeAgentCardJson(_toStringObjectMap(contentValue)),
    );
  }

  List<AgentSkill> _readAgentSkills(Object? rawSkills) {
    if (rawSkills is! List) {
      return const <AgentSkill>[];
    }
    return rawSkills
        .whereType<Map>()
        .map(
          (Map skill) => AgentSkill.fromJson(
            _normalizeAgentSkillJson(_toStringObjectMap(skill)),
          ),
        )
        .toList(growable: false);
  }
}

Map<String, Object?> _normalizeAgentCardJson(Map<String, Object?> raw) {
  return <String, Object?>{
    ...raw,
    if (!raw.containsKey('default_input_modes') &&
        raw['defaultInputModes'] != null)
      'default_input_modes': raw['defaultInputModes'],
    if (!raw.containsKey('default_output_modes') &&
        raw['defaultOutputModes'] != null)
      'default_output_modes': raw['defaultOutputModes'],
    if (!raw.containsKey('supports_authenticated_extended_card') &&
        raw['supportsAuthenticatedExtendedCard'] != null)
      'supports_authenticated_extended_card':
          raw['supportsAuthenticatedExtendedCard'],
    if (!raw.containsKey('doc_url') && raw['docUrl'] != null)
      'doc_url': raw['docUrl'],
    if (!raw.containsKey('security_schemes') && raw['securitySchemes'] != null)
      'security_schemes': raw['securitySchemes'],
    if (raw['skills'] is List)
      'skills': (raw['skills'] as List)
          .whereType<Map>()
          .map(
            (Map skill) => _normalizeAgentSkillJson(_toStringObjectMap(skill)),
          )
          .toList(growable: false),
  };
}

Map<String, Object?> _normalizeAgentSkillJson(Map<String, Object?> raw) {
  return <String, Object?>{
    ...raw,
    if (!raw.containsKey('input_modes') && raw['inputModes'] != null)
      'input_modes': raw['inputModes'],
    if (!raw.containsKey('output_modes') && raw['outputModes'] != null)
      'output_modes': raw['outputModes'],
  };
}

String _cleanName(String name) {
  String clean = name.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
  clean = clean.replaceAll(RegExp(r'_+'), '_');
  clean = clean.replaceAll(RegExp(r'^_+|_+$'), '');
  if (clean.isEmpty) {
    return 'agent';
  }
  final String first = clean[0];
  final bool startsValid = RegExp(r'[A-Za-z_]').hasMatch(first);
  return startsValid ? clean : '_$clean';
}

String _readString(Object? value) => value is String ? value : '${value ?? ''}';

(String, String) _updateTimeKey(Map<String, Object?> binding) {
  final String raw = _readString(
    binding['updateTime'] ?? binding['update_time'],
  ).replaceFirst(RegExp(r'Z$'), '');
  final int dotIndex = raw.indexOf('.');
  if (dotIndex < 0) {
    return (raw, ''.padRight(9, '0'));
  }
  final String seconds = raw.substring(0, dotIndex);
  final String fraction = raw.substring(dotIndex + 1).padRight(9, '0');
  return (seconds, fraction);
}

int _compareUpdateTimeKey((String, String) a, (String, String) b) {
  final int first = a.$1.compareTo(b.$1);
  if (first != 0) {
    return first;
  }
  return a.$2.compareTo(b.$2);
}

Map<String, Object?>? _extractAuthProviderBindingMap(
  Map<String, Object?> item,
) {
  final Object? nested =
      item['authProviderBinding'] ?? item['auth_provider_binding'];
  if (nested is Map) {
    final Map<String, Object?> map = _toStringObjectMap(nested);
    final String provider = _readString(
      map['authProvider'] ?? map['auth_provider'],
    ).trim();
    if (provider.isNotEmpty) {
      return map;
    }
  }
  final String directProvider = _readString(
    item['authProvider'] ?? item['auth_provider'],
  ).trim();
  if (directProvider.isNotEmpty) {
    return item;
  }
  return null;
}

GcpAuthProviderScheme? _resolveInlineAuthScheme(
  Map<String, Object?> resourceDetails,
  String resourceName, {
  String? continueUri,
}) {
  final Object? rawList =
      resourceDetails['authProviderBindings'] ??
      resourceDetails['auth_provider_bindings'] ??
      resourceDetails['bindings'];
  if (rawList is List) {
    final List<Map<String, Object?>> bindings = rawList
        .whereType<Map>()
        .map(_toStringObjectMap)
        .toList(growable: false);
    final Map<String, Object?>? selected = selectAuthProviderBinding(
      bindings,
      resourceName,
    );
    if (selected != null) {
      return schemeFromBinding(selected, continueUri: continueUri);
    }
  }
  final Object? singleBinding =
      resourceDetails['authProviderBinding'] ??
      resourceDetails['auth_provider_binding'];
  if (singleBinding is Map) {
    return schemeFromBinding(
      _toStringObjectMap(singleBinding),
      continueUri: continueUri,
    );
  }
  return null;
}

AuthConfig? _buildAuthConfig({
  required Object? authScheme,
  required AuthCredential? authCredential,
}) {
  if (authScheme == null && authCredential == null) {
    return null;
  }
  final String serializedScheme;
  if (authScheme is String) {
    serializedScheme = authScheme;
  } else if (authScheme is SecurityScheme) {
    serializedScheme = jsonEncode(authScheme.toJson());
  } else if (authScheme is Map) {
    serializedScheme = jsonEncode(authScheme);
  } else if (authScheme != null) {
    serializedScheme = '$authScheme';
  } else {
    serializedScheme = '';
  }
  return AuthConfig(
    authScheme: serializedScheme,
    rawAuthCredential: authCredential,
  );
}

Map<String, Object?> _toStringObjectMap(Map value) {
  return value.map(
    (Object? key, Object? innerValue) =>
        MapEntry<String, Object?>('$key', innerValue),
  );
}

String _responseBodySummary(Map<String, Object?> body) {
  final Object? error = body['error'];
  if (error != null) {
    return '$error';
  }
  final String encoded = jsonEncode(body);
  return encoded.length <= 200 ? encoded : '${encoded.substring(0, 200)}...';
}

Future<AgentRegistryHttpResponse> _defaultAgentRegistryHttpGetProvider(
  Uri uri, {
  required Map<String, String> headers,
}) async {
  final HttpClient client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 5);
  try {
    final HttpClientRequest request = await client.getUrl(uri);
    headers.forEach(request.headers.set);
    final HttpClientResponse response = await request.close();
    final String bodyText = await utf8.decoder.bind(response).join();
    final Object? decoded = bodyText.trim().isEmpty
        ? <String, Object?>{}
        : jsonDecode(bodyText);
    final Map<String, Object?> body = decoded is Map
        ? _toStringObjectMap(decoded)
        : <String, Object?>{};
    final Map<String, String> responseHeaders = <String, String>{};
    response.headers.forEach((String key, List<String> values) {
      responseHeaders[key] = values.join(',');
    });
    return AgentRegistryHttpResponse(
      statusCode: response.statusCode,
      body: body,
      headers: responseHeaders,
    );
  } finally {
    client.close(force: true);
  }
}

Future<AgentRegistryHttpResponse> _defaultAgentRegistryHttpPostProvider(
  Uri uri, {
  required Map<String, String> headers,
  Object? body,
}) async {
  final HttpClient client = HttpClient();
  client.connectionTimeout = const Duration(seconds: 5);
  try {
    final HttpClientRequest request = await client.postUrl(uri);
    headers.forEach(request.headers.set);
    if (body != null) {
      request.add(utf8.encode(jsonEncode(body)));
    }
    final HttpClientResponse response = await request.close();
    final String bodyText = await utf8.decoder.bind(response).join();
    final Object? decoded = bodyText.trim().isEmpty
        ? <String, Object?>{}
        : jsonDecode(bodyText);
    final Map<String, Object?> responseBody = decoded is Map
        ? _toStringObjectMap(decoded)
        : <String, Object?>{};
    final Map<String, String> responseHeaders = <String, String>{};
    response.headers.forEach((String key, List<String> values) {
      responseHeaders[key] = values.join(',');
    });
    return AgentRegistryHttpResponse(
      statusCode: response.statusCode,
      body: responseBody,
      headers: responseHeaders,
    );
  } finally {
    client.close(force: true);
  }
}

Future<Map<String, String>> _defaultAgentRegistryAuthHeadersProvider() async {
  final Future<String> Function({List<String> scopes}) resolver =
      agentRegistryDefaultGoogleAccessTokenResolverForTest ??
      resolveDefaultGoogleAccessToken;
  final String token = await resolver(
    scopes: const <String>[_agentRegistryCloudPlatformScope],
  );
  return <String, String>{'Authorization': 'Bearer $token'};
}
