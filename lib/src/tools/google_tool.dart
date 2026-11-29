/// Google-credential-aware function tool wrappers.
library;

import 'dart:async';

import '../models/llm_request.dart';
import 'function_tool.dart';
import 'tool_context.dart';
import '_google_credentials.dart';

/// Function tool that resolves Google credentials before invocation.
class GoogleTool extends FunctionTool {
  /// Creates a function tool that injects Google credentials and settings.
  GoogleTool({
    required super.func,
    BaseGoogleCredentialsConfig? credentialsConfig,
    this.toolSettings,
    super.name,
    super.description,
    super.requireConfirmation,
    super.declaration,
  }) : _credentialsManager = credentialsConfig == null
           ? null
           : GoogleCredentialsManager(credentialsConfig);

  final GoogleCredentialsManager? _credentialsManager;

  /// Optional tool settings injected as `settings` during invocation.
  final Object? toolSettings;

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    try {
      final Object? credentials = await _credentialsManager
          ?.getValidCredentials(toolContext);
      if (credentials == null && _credentialsManager != null) {
        return 'User authorization is required to access Google services for $name. Please complete the authorization flow.';
      }

      final Map<String, dynamic> declarationArgs = _alignArgsWithDeclaration(
        args,
        getDeclaration(),
      );
      final Map<String, dynamic> enrichedArgs = Map<String, dynamic>.from(
        declarationArgs,
      );
      enrichedArgs['credentials'] = credentials ?? const Object();
      if (toolSettings != null) {
        enrichedArgs['settings'] = toolSettings;
      }

      try {
        return await super.run(args: enrichedArgs, toolContext: toolContext);
      } on StateError catch (error, stackTrace) {
        // Mirror Python behavior: only fall back when the callable signature
        // does not accept injected credentials/settings.
        if (!_isInvocationMismatchError(stackTrace)) {
          rethrow;
        }
        return await super.run(args: declarationArgs, toolContext: toolContext);
      }
    } catch (error) {
      return <String, Object?>{'status': 'ERROR', 'error_details': '$error'};
    }
  }

  @override
  Map<String, dynamic> prepareInvocationArgs(Map<String, dynamic> args) {
    return _normalizeArgsToCamelCase(args);
  }

  static Map<String, dynamic> _alignArgsWithDeclaration(
    Map<String, dynamic> args,
    FunctionDeclaration? declaration,
  ) {
    if (declaration == null) {
      return args;
    }
    final Object? rawProps = declaration.parameters['properties'];
    if (rawProps is! Map || rawProps.isEmpty) {
      return args;
    }
    final Map<String, String> camelToDeclKey = <String, String>{};
    for (final Object? key in rawProps.keys) {
      final String declKey = '$key';
      camelToDeclKey[_snakeToCamel(declKey)] = declKey;
    }
    final Map<String, dynamic> aligned = <String, dynamic>{};
    for (final MapEntry<String, dynamic> entry in args.entries) {
      if (rawProps.containsKey(entry.key)) {
        aligned[entry.key] = entry.value;
      } else {
        final String? mapped = camelToDeclKey[entry.key];
        if (mapped != null) {
          aligned.putIfAbsent(mapped, () => entry.value);
        } else {
          aligned[entry.key] = entry.value;
        }
      }
    }
    return aligned;
  }

  static Map<String, dynamic> _normalizeArgsToCamelCase(
    Map<String, dynamic> args,
  ) {
    final Map<String, dynamic> normalized = <String, dynamic>{};
    for (final MapEntry<String, dynamic> entry in args.entries) {
      final String camelKey = _snakeToCamel(entry.key);
      if (camelKey == entry.key) {
        normalized[camelKey] = entry.value;
      } else {
        normalized.putIfAbsent(camelKey, () => entry.value);
      }
    }
    return normalized;
  }

  static String _snakeToCamel(String key) {
    if (!key.contains('_')) {
      return key;
    }
    final List<String> parts = key.split('_');
    final StringBuffer buffer = StringBuffer(parts.first);
    for (int i = 1; i < parts.length; i++) {
      final String part = parts[i];
      if (part.isEmpty) {
        continue;
      }
      buffer.write(part[0].toUpperCase());
      if (part.length > 1) {
        buffer.write(part.substring(1));
      }
    }
    return buffer.toString();
  }

  bool _isInvocationMismatchError(StackTrace stackTrace) {
    final String firstFrame = stackTrace.toString().trim().split('\n').first;
    return firstFrame.contains('FunctionTool._invokeFunction') &&
        firstFrame.contains('function_tool.dart');
  }
}
