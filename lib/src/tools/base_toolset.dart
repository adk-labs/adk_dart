/// Base abstractions for grouped tool providers.
library;

import 'dart:developer' as developer;

import '../agents/readonly_context.dart';
import '../utils/function_call_names.dart';
import '../auth/auth_tool.dart';
import '../models/llm_request.dart';
import 'base_tool.dart';
import 'tool_context.dart';

/// Predicate signature used to decide whether a tool is selectable.
typedef ToolPredicate =
    bool Function(BaseTool tool, ReadonlyContext? readonlyContext);

/// Base contract for grouped tool providers.
abstract class BaseToolset {
  /// Creates a toolset with optional filtering, name-prefix, and invocation-caching behavior.
  ///
  /// Set [disableInvocationCache] to `true` when the tools returned by this
  /// toolset can change within a single invocation.
  BaseToolset({
    this.toolFilter,
    this.toolNamePrefix,
    bool disableInvocationCache = false,
  }) : _useInvocationCache = !disableInvocationCache;

  /// Tool filter expressed as a [ToolPredicate] or a list of tool names.
  Object? toolFilter;

  /// Optional prefix added by [getToolsWithPrefix].
  String? toolNamePrefix;

  final bool _useInvocationCache;
  bool _hasCachedInvocationTools = false;
  String? _cachedInvocationId;
  List<BaseTool>? _cachedPrefixedTools;

  /// Whether tools are listed once per invocation and reused for the rest of it.
  ///
  /// Configured by the `disableInvocationCache` constructor argument.
  bool get useInvocationCache => _useInvocationCache;

  /// Returns tools available for the current [readonlyContext].
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext});

  /// Returns [getTools] with an optional [toolNamePrefix] applied.
  Future<List<BaseTool>> getToolsWithPrefix({
    ReadonlyContext? readonlyContext,
  }) async {
    final String? invocationId = readonlyContext?.invocationId;

    if (_useInvocationCache &&
        _hasCachedInvocationTools &&
        _cachedPrefixedTools != null &&
        _cachedInvocationId == invocationId) {
      return _cachedPrefixedTools!;
    }

    final List<BaseTool> tools = await getTools(
      readonlyContext: readonlyContext,
    );

    if (toolNamePrefix == null || toolNamePrefix!.isEmpty) {
      _hasCachedInvocationTools = true;
      _cachedInvocationId = invocationId;
      _cachedPrefixedTools = tools;
      return tools;
    }

    final String prefix = toolNamePrefix!;
    final List<BaseTool> prefixedTools = <BaseTool>[];
    for (final BaseTool tool in tools) {
      final String prefixedName = '${prefix}_${tool.name}';
      if (reservedToolNames.contains(prefixedName)) {
        developer.log(
          "Skipping tool '${tool.name}': prefix '$prefix' makes its name "
          "'$prefixedName' collide with a reserved ADK framework tool name.",
          name: 'google_adk.tools.base_toolset',
          level: 900,
        );
        continue;
      }
      prefixedTools.add(_PrefixedTool(delegate: tool, prefix: prefix));
    }
    _hasCachedInvocationTools = true;
    _cachedInvocationId = invocationId;
    _cachedPrefixedTools = prefixedTools;
    return prefixedTools;
  }

  /// Mutates outgoing [llmRequest] before model execution.
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    // Intentionally empty. Toolsets can override.
  }

  /// Returns auth config for this toolset, if tool listing/calls require auth.
  ///
  /// When non-null, the LLM flow resolves credentials before calling
  /// `getTools*` and can emit `adk_request_credential` interruption events.
  AuthConfig? getAuthConfig() => null;

  /// Releases resources held by this toolset.
  Future<void> close() async {}

  /// Returns whether [tool] should be visible in [readonlyContext].
  bool isToolSelected(BaseTool tool, ReadonlyContext? readonlyContext) {
    if (toolFilter == null) {
      return true;
    }

    if (toolFilter is ToolPredicate) {
      final ToolPredicate predicate = toolFilter as ToolPredicate;
      return predicate(tool, readonlyContext);
    }

    if (toolFilter is Iterable) {
      return (toolFilter as Iterable).contains(tool.name);
    }

    return false;
  }
}

class _PrefixedTool extends BaseTool {
  _PrefixedTool({required this.delegate, required this.prefix})
    : super(
        name: '${prefix}_${delegate.name}',
        description: delegate.description,
        title: delegate.title,
        isLongRunning: delegate.isLongRunning,
        defersResponse: delegate.defersResponse,
        customMetadata: delegate.customMetadata == null
            ? null
            : Map<String, dynamic>.from(delegate.customMetadata!),
        behavior: delegate.behavior,
        responseScheduling: delegate.responseScheduling,
      );

  final BaseTool delegate;
  final String prefix;

  @override
  FunctionDeclaration? getDeclaration() {
    final FunctionDeclaration? declaration = delegate.getDeclaration();
    if (declaration == null) {
      return null;
    }

    return declaration.copyWith(name: '${prefix}_${declaration.name}');
  }

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) {
    return delegate.run(args: args, toolContext: toolContext);
  }

  @override
  Future<bool> checkRequireConfirmation(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) {
    return delegate.checkRequireConfirmation(args, toolContext);
  }

  @override
  String getConfirmationHint(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) {
    return delegate.getConfirmationHint(args, toolContext);
  }

  @override
  String? detectErrorInResponse(Object? response) {
    return delegate.detectErrorInResponse(response);
  }

  @override
  Future<void> processLlmRequest({
    required ToolContext toolContext,
    required LlmRequest llmRequest,
  }) async {
    await delegate.processLlmRequest(
      toolContext: toolContext,
      llmRequest: llmRequest,
    );
    if (llmRequest.toolsDict.remove(delegate.name) != null) {
      llmRequest.toolsDict[name] = this;
      final FunctionDeclaration? decl = getDeclaration();
      if (decl != null && llmRequest.config.tools != null) {
        for (final ToolDeclaration td in llmRequest.config.tools!) {
          final List<FunctionDeclaration> fds = td.functionDeclarations;
          for (int i = 0; i < fds.length; i += 1) {
            if (fds[i].name == delegate.name) {
              fds[i] = decl;
            }
          }
        }
      }
    }
  }
}
