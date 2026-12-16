/// MCP tool wrappers and normalized descriptor models.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;

import '../../agents/readonly_context.dart';
import '../../auth/auth_credential.dart';
import '../../auth/auth_tool.dart';
import '../../events/ui_widget.dart';
import '../../features/_feature_registry.dart';
import '../../flows/llm_flows/_fencing.dart';
import '../../models/llm_request.dart';
import '../../utils/function_call_names.dart';
import '../_function_tool_declarations.dart';
import '../_gemini_schema_util.dart';
import '../base_authenticated_tool.dart';
import '../tool_context.dart';
import 'mcp_session_manager.dart';

/// Header-builder callback used before making MCP tool HTTP calls.
typedef McpToolHeaderProvider =
    Map<String, String> Function(ReadonlyContext readonlyContext);

/// Extracts the display title from an MCP tool descriptor or [McpBaseTool].
///
/// Checks top-level `title` first, then `annotations.title`, returning `null`
/// if neither is a non-empty string.
String? extractMcpToolTitle(Object mcpTool) {
  if (mcpTool is McpBaseTool) {
    final String? topTitle = mcpTool.title;
    if (topTitle != null && topTitle.isNotEmpty) {
      return topTitle;
    }
    final Object? annotationTitle = mcpTool.annotations?['title'];
    if (annotationTitle is String && annotationTitle.isNotEmpty) {
      return annotationTitle;
    }
    return null;
  }
  if (mcpTool is Map) {
    final Object? topTitle = mcpTool['title'];
    if (topTitle is String && topTitle.isNotEmpty) {
      return topTitle;
    }
    final Object? annotations = mcpTool['annotations'];
    if (annotations is Map) {
      final Object? annotationTitle = annotations['title'];
      if (annotationTitle is String && annotationTitle.isNotEmpty) {
        return annotationTitle;
      }
    }
    return null;
  }
  try {
    final Object? topTitle = (mcpTool as dynamic).title;
    if (topTitle is String && topTitle.isNotEmpty) {
      return topTitle;
    }
  } catch (_) {}
  try {
    final dynamic annotations = (mcpTool as dynamic).annotations;
    if (annotations is Map) {
      final Object? annotationTitle = annotations['title'];
      if (annotationTitle is String && annotationTitle.isNotEmpty) {
        return annotationTitle;
      }
    } else if (annotations != null) {
      final Object? annotationTitle = annotations.title;
      if (annotationTitle is String && annotationTitle.isNotEmpty) {
        return annotationTitle;
      }
    }
  } catch (_) {}
  return null;
}

/// Lightweight MCP tool descriptor used by [McpTool].
class McpBaseTool {
  /// Creates a normalized MCP tool descriptor.
  McpBaseTool({
    required this.name,
    this.title,
    this.description = '',
    Map<String, dynamic>? inputSchema,
    Map<String, dynamic>? outputSchema,
    this.annotations,
    Map<String, Object?>? meta,
  }) : inputSchema = inputSchema ?? <String, dynamic>{},
       outputSchema = outputSchema ?? <String, dynamic>{},
       meta = meta ?? <String, Object?>{};

  /// Tool name returned by MCP tool discovery.
  final String name;

  /// Optional human-readable display title for the tool.
  final String? title;

  /// Human-readable tool description.
  final String description;

  /// Input JSON schema accepted by this tool.
  final Map<String, dynamic> inputSchema;

  /// Output JSON schema emitted by this tool.
  final Map<String, dynamic> outputSchema;

  /// Optional MCP tool annotations (such as `title`, `readOnlyHint`, etc.).
  final Map<String, Object?>? annotations;

  /// Optional MCP metadata attached to the tool descriptor.
  final Map<String, Object?> meta;

  /// Serializes this descriptor to a JSON-compatible map.
  Map<String, Object?> toJson() {
    return <String, Object?>{
      'name': name,
      if (title != null) 'title': title,
      'description': description,
      'inputSchema': Map<String, dynamic>.from(inputSchema),
      'outputSchema': Map<String, dynamic>.from(outputSchema),
      if (annotations != null && annotations!.isNotEmpty)
        'annotations': Map<String, Object?>.from(annotations!),
      if (meta.isNotEmpty) 'meta': Map<String, Object?>.from(meta),
    };
  }
}

/// Reserved tool names that cannot be overridden by external MCP tools.
const Set<String> mcpReservedToolNames = reservedToolNames;

/// Merges MCP session headers so explicit [authHeaders] take precedence over
/// [providerHeaders] on case-insensitive header name collisions.
Map<String, String> mergeMcpAuthAndProviderHeaders({
  Map<String, String>? authHeaders,
  Map<String, String>? providerHeaders,
}) {
  final Map<String, String> headers = <String, String>{
    ...?providerHeaders,
  };
  if (authHeaders != null && authHeaders.isNotEmpty) {
    final Set<String> authHeaderNames = <String>{
      for (final String name in authHeaders.keys) name.toLowerCase(),
    };
    headers.removeWhere(
      (String name, String _) => authHeaderNames.contains(name.toLowerCase()),
    );
    headers.addAll(authHeaders);
  }
  return headers;
}

/// Maximum serialized character length for an MCP `outputSchema` sent as
/// `x-response-json-schema` when `includeOutputSchema` is `null`.
const int _maxResponseJsonSchemaLength = 16 * 1024;

const int _maxWarnedOutputSchemaDrops = 1024;
final LinkedHashMap<String, void> _warnedOutputSchemaDrops =
    LinkedHashMap<String, void>();

/// Clears the bounded warning cache for oversized MCP output schemas.
void resetWarnedOutputSchemaDropsForTesting() {
  _warnedOutputSchemaDrops.clear();
}

/// Auth-aware MCP tool wrapper that delegates calls through [McpSessionManager].
class McpTool extends BaseAuthenticatedTool {
  /// Creates an MCP-backed tool.
  McpTool({
    required McpBaseTool mcpTool,
    required McpConnectionParams connectionParams,
    required McpSessionManager sessionManager,
    AuthConfig? authConfig,
    String? credentialKey,
    Object requireConfirmation = false,
    this.headerProvider,
    this.propagateGroundingMetadata = false,
    bool? includeOutputSchema,
  }) : _mcpTool = mcpTool,
       _connectionParams = connectionParams,
       _sessionManager = sessionManager,
       _authConfig = (credentialKey != null && authConfig != null)
           ? authConfig.copyWith(credentialKey: credentialKey)
           : authConfig,
       _requireConfirmation = requireConfirmation,
       _includeOutputSchema = includeOutputSchema,
       super(
         name: mcpTool.name,
         description: mcpTool.description,
         title: extractMcpToolTitle(mcpTool),
         authConfig: (credentialKey != null && authConfig != null)
             ? authConfig.copyWith(credentialKey: credentialKey)
             : authConfig,
       ) {
    if (mcpReservedToolNames.contains(mcpTool.name)) {
      throw ArgumentError(
        "MCP tool name '${mcpTool.name}' is reserved by the ADK framework.",
      );
    }
  }

  final McpBaseTool _mcpTool;
  final McpConnectionParams _connectionParams;
  final McpSessionManager _sessionManager;
  final AuthConfig? _authConfig;
  final Object _requireConfirmation;
  final bool? _includeOutputSchema;

  /// Optional provider for dynamic per-request headers.
  final McpToolHeaderProvider? headerProvider;

  /// Whether to copy `meta.adk_grounding_metadata` from the MCP result into `temp:_adk_grounding_metadata`.
  @override
  final bool propagateGroundingMetadata;

  /// Raw MCP tool descriptor used by this wrapper.
  McpBaseTool get rawMcpTool => _mcpTool;

  /// Visibility hints declared on the MCP tool metadata.
  List<String> get visibility {
    final Object? ui = _mcpTool.meta['ui'];
    if (ui is Map) {
      final Object? value = ui['visibility'];
      if (value is List) {
        return value.map((Object? item) => '$item').toList(growable: false);
      }
    }
    return const <String>[];
  }

  /// MCP App UI resource URI, when declared by the tool metadata.
  String? get mcpAppResourceUri {
    final Object? ui = _mcpTool.meta['ui'];
    if (ui is Map) {
      final Object? value = ui['resourceUri'];
      if (value is String && value.startsWith('ui://')) {
        return value;
      }
    }
    final Object? flat = _mcpTool.meta['ui/resourceUri'];
    if (flat is String && flat.startsWith('ui://')) {
      return flat;
    }
    return null;
  }

  FunctionDeclaration _buildDeclaration({bool fenced = false}) {
    final String resolvedDescription =
        fenced ? fenceToolDescription(description) : description;
    final Map<String, dynamic> rawInputSchema =
        Map<String, dynamic>.from(_mcpTool.inputSchema);
    final Object? fencedInput = fenced ? fenceSchemaDescriptions(rawInputSchema) : null;
    final Map<String, dynamic> inputSchema =
        fencedInput is Map
            ? Map<String, dynamic>.from(fencedInput)
            : rawInputSchema;

    if (isFeatureEnabled(FeatureName.jsonSchemaForFuncDecl)) {
      final Map<String, dynamic> rawOutputSchema =
          _includeOutputSchema == false
              ? const <String, dynamic>{}
              : Map<String, dynamic>.from(_mcpTool.outputSchema);
      Map<String, dynamic>? outputSchema;
      if (rawOutputSchema.isNotEmpty) {
        bool dropOutputSchema = false;
        if (_includeOutputSchema == null) {
          final String serialized = jsonEncode(rawOutputSchema);
          if (serialized.length > _maxResponseJsonSchemaLength) {
            final String warnKey = _mcpTool.name;
            final bool alreadyWarned = _warnedOutputSchemaDrops.containsKey(
              warnKey,
            );
            if (alreadyWarned) {
              _warnedOutputSchemaDrops.remove(warnKey);
              _warnedOutputSchemaDrops[warnKey] = null;
            } else {
              _warnedOutputSchemaDrops[warnKey] = null;
              if (_warnedOutputSchemaDrops.length >
                  _maxWarnedOutputSchemaDrops) {
                _warnedOutputSchemaDrops.remove(
                  _warnedOutputSchemaDrops.keys.first,
                );
              }
              developer.log(
                'Dropping output_schema for MCP tool $name: serialized length '
                '${serialized.length} exceeds $_maxResponseJsonSchemaLength '
                'characters; pass includeOutputSchema: true to always send it, '
                'or false to never send it.',
                name: 'adk_dart.mcp_tool',
                level: 900,
              );
            }
            dropOutputSchema = true;
          }
        }
        if (!dropOutputSchema) {
          final Object? fencedOutput = fenced
              ? fenceSchemaDescriptions(rawOutputSchema)
              : null;
          outputSchema = fencedOutput is Map
              ? Map<String, dynamic>.from(fencedOutput)
              : rawOutputSchema;
        }
      }
      return buildFunctionDeclarationWithJsonSchema(
        name: name,
        description: resolvedDescription,
        parametersJsonSchema: inputSchema,
        responseJsonSchema: outputSchema,
      );
    }
    return FunctionDeclaration(
      name: name,
      description: resolvedDescription,
      parameters: toGeminiSchema(inputSchema),
    );
  }

  FunctionDeclaration _buildFencedDeclaration() =>
      _buildDeclaration(fenced: true);

  /// Returns a function declaration using MCP input schema as parameters.
  @override
  FunctionDeclaration? getDeclaration() => _buildDeclaration(fenced: false);

  @override
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    await super.processLlmRequest(
      toolContext: toolContext,
      llmRequest: llmRequest,
    );

    bool replaced = false;
    final List<ToolDeclaration>? tools = llmRequest.config.tools;
    if (tools != null) {
      for (final ToolDeclaration tool in tools.reversed) {
        final List<FunctionDeclaration> declarations = tool.functionDeclarations;
        for (int i = declarations.length - 1; i >= 0; i--) {
          if (declarations[i].name == name) {
            declarations[i] = _buildFencedDeclaration();
            llmRequest.markToolFenced(name);
            replaced = true;
            break;
          }
        }
        if (replaced) {
          break;
        }
      }
    }

    final String currentInstruction =
        llmRequest.config.systemInstruction ?? '';
    if (!currentInstruction.contains(toolDescriptionPreamble)) {
      llmRequest.appendInstructions(<String>[toolDescriptionPreamble]);
    }
  }

  @override
  Future<bool> checkRequireConfirmation(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) {
    return _evaluateRequireConfirmation(args: args, toolContext: toolContext);
  }

  /// Executes an authenticated MCP tool call.
  @override
  Future<Object?> runAuthenticated({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
    required AuthCredential? credential,
  }) async {
    final bool needsConfirmation = await checkRequireConfirmation(
      args,
      toolContext,
    );
    if (needsConfirmation) {
      if (toolContext.toolConfirmation == null) {
        toolContext.requestConfirmation(
          hint:
              'Please approve or reject the tool call $name() with a tool confirmation payload.',
        );
        toolContext.actions.skipSummarization = true;
        return <String, Object>{
          'error':
              'This tool call requires confirmation, please approve or reject.',
        };
      }
      if (toolContext.toolConfirmation?.confirmed != true) {
        return <String, Object>{'error': 'This tool call is rejected.'};
      }
    }

    final Map<String, String> authHeaders = _headersFromCredential(credential);
    final Map<String, String>? providerHeaders = headerProvider?.call(
      ReadonlyContext(toolContext.invocationContext),
    );
    final Map<String, String> headers = mergeMcpAuthAndProviderHeaders(
      authHeaders: authHeaders,
      providerHeaders: providerHeaders,
    );

    final Map<String, String>? effectiveHeaders = headers.isEmpty
        ? null
        : headers;
    Object? response;
    try {
      try {
        response = await _callToolOnSession(
          args: args,
          headers: effectiveHeaders,
        );
      } catch (error) {
        if (!isSessionTerminatedError(error)) {
          rethrow;
        }
        developer.log(
          'MCP session was terminated server-side; retrying ${_mcpTool.name} on a fresh session.',
          name: 'google-adk',
          level: 800,
        );
        response = await _callToolOnSession(
          args: args,
          headers: effectiveHeaders,
        );
      }
    } catch (error) {
      if (!isFeatureEnabled(FeatureName.mcpGracefulErrorHandling)) {
        rethrow;
      }
      return <String, Object?>{'error': 'MCP tool execution failed: $error'};
    }
    _storeGroundingMetadataFromResult(response, toolContext);
    final String? resourceUri = mcpAppResourceUri;
    if (resourceUri != null) {
      toolContext.renderUiWidget(
        UiWidget(
          id: toolContext.functionCallId!,
          provider: 'mcp',
          payload: <String, Object?>{
            'resource_uri': resourceUri,
            'tool': _mcpTool.toJson(),
            'tool_args': Map<String, Object?>.from(args),
          },
        ),
      );
    }
    return response;
  }

  Future<Object?> _callToolOnSession({
    required Map<String, dynamic> args,
    required Map<String, String>? headers,
  }) async {
    try {
      return await _sessionManager.callTool(
        connectionParams: _connectionParams,
        toolName: _mcpTool.name,
        args: args,
        headers: headers,
      );
    } catch (error) {
      if (isSessionTerminatedError(error)) {
        await _sessionManager.discardSession(
          _connectionParams,
          headers: headers,
        );
      }
      rethrow;
    }
  }

  void _storeGroundingMetadataFromResult(
    Object? result,
    ToolContext toolContext,
  ) {
    if (!propagateGroundingMetadata || result is! Map) {
      return;
    }
    final Object? meta = result['meta'] ?? result['_meta'];
    if (meta is! Map) {
      return;
    }
    final Object? raw =
        meta['adk_grounding_metadata'] ?? meta['adkGroundingMetadata'];
    if (raw == null) {
      return;
    }
    toolContext.state['temp:_adk_grounding_metadata'] = raw;
  }

  @override
  String? detectErrorInResponse(Object? response) {
    if (response is Map &&
        (response['isError'] == true || response['is_error'] == true)) {
      return 'MCP_TOOL_ERROR';
    }
    return null;
  }

  Future<bool> _evaluateRequireConfirmation({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    if (_requireConfirmation is bool) {
      return _requireConfirmation;
    }
    if (_requireConfirmation is! Function) {
      return false;
    }

    final Function predicate = _requireConfirmation as Function;
    final List<_InvocationPlan> plans = <_InvocationPlan>[
      _InvocationPlan(
        positional: const <Object?>[],
        named: <Symbol, Object?>{
          ..._toNamedArgs(args),
          #toolContext: toolContext,
        },
      ),
      _InvocationPlan(positional: const <Object?>[], named: _toNamedArgs(args)),
      _InvocationPlan(positional: <Object?>[args, toolContext]),
      _InvocationPlan(positional: <Object?>[args]),
      _InvocationPlan(positional: const <Object?>[]),
    ];

    for (final _InvocationPlan plan in plans) {
      try {
        final Object? value = Function.apply(
          predicate,
          plan.positional,
          plan.named,
        );
        if (value is Future<bool>) {
          return await value;
        }
        if (value is Future) {
          final Object? resolved = await value;
          return resolved == true;
        }
        return value == true;
      } catch (_) {
        continue;
      }
    }
    return true;
  }

  Map<Symbol, Object?> _toNamedArgs(Map<String, dynamic> args) {
    return <Symbol, Object?>{
      for (final MapEntry<String, dynamic> entry in args.entries)
        Symbol(entry.key): entry.value,
    };
  }

  String _apiKeyHeaderName() {
    final String? rawScheme = _authConfig?.authScheme;
    if (rawScheme != null && rawScheme.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(rawScheme);
        if (decoded is Map) {
          final Object? headerName = decoded['name'];
          if (headerName is String && headerName.trim().isNotEmpty) {
            return headerName.trim();
          }
        }
      } catch (_) {
        // Ignore non-JSON authScheme strings.
      }
    }
    return 'x-api-key';
  }

  Map<String, String> _headersFromCredential(AuthCredential? credential) {
    if (credential == null) {
      return <String, String>{};
    }
    if (credential.apiKey != null && credential.apiKey!.isNotEmpty) {
      return <String, String>{_apiKeyHeaderName(): credential.apiKey!};
    }
    if (credential.oauth2 != null) {
      final String? accessToken = credential.oauth2?.accessToken;
      if (accessToken == null || accessToken.isEmpty) {
        return <String, String>{};
      }
      return <String, String>{'Authorization': 'Bearer $accessToken'};
    }
    if (credential.http != null) {
      return _headersFromHttp(credential.http);
    }
    switch (credential.authType) {
      case AuthCredentialType.apiKey:
      case AuthCredentialType.http:
      case AuthCredentialType.oauth2:
      case AuthCredentialType.openIdConnect:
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
}

class _InvocationPlan {
  _InvocationPlan({required this.positional, Map<Symbol, Object?>? named})
    : named = named ?? const <Symbol, Object?>{};

  final List<Object?> positional;
  final Map<Symbol, Object?> named;
}
