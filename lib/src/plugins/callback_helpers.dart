/// Shared callback helpers and tool-result classification types for observability plugins.
library;

import '../auth/auth_credential.dart';
import '../events/event.dart';
import '../tools/base_tool.dart';
import '../tools/tool_context.dart';
import '../utils/function_call_names.dart';
import 'reflect_retry_tool_plugin.dart';

/// Error codes copied from an `LlmResponse` into [Event.errorCode] when the
/// model stops or is blocked.
///
/// These represent model termination reasons rather than durable workflow node
/// failures.
const Set<String> llmResponseErrorCodes = <String>{
  'FINISH_REASON_UNSPECIFIED',
  'STOP',
  'MAX_TOKENS',
  'SAFETY',
  'RECITATION',
  'LANGUAGE',
  'OTHER',
  'BLOCKLIST',
  'PROHIBITED_CONTENT',
  'SPII',
  'MALFORMED_FUNCTION_CALL',
  'IMAGE_SAFETY',
  'UNEXPECTED_TOOL_CALL',
  'IMAGE_PROHIBITED_CONTENT',
  'NO_IMAGE',
  'BLOCKED_REASON_UNSPECIFIED',
  'MODEL_ARMOR',
  'JAILBREAK',
};

const String _mcpToolErrorMessage =
    'Tool returned an MCP result with isError=true.';
const String _reflectAndRetryToolErrorMessage =
    'Tool raised an error that ReflectAndRetryToolPlugin handled.';
const String _classifiedToolErrorMessage =
    'tool_result_classifier classified the tool result as an error.';

const Set<String> _resultFieldNames = <String>{
  'response_type',
  'error_details',
  'error_type',
  'isError',
  'is_error',
};

/// Returns whether [event] reports that a durable workflow node failed.
///
/// Partial events and events whose [Event.errorCode] is a model finish or
/// blocked reason are not treated as workflow node failures.
bool isDurableNodeError(Event event) {
  final String? code = event.errorCode;
  return event.partial != true &&
      code != null &&
      code.isNotEmpty &&
      !llmResponseErrorCodes.contains(code);
}

/// Verdict returned by a [ToolResultClassifier] for a tool result.
///
/// ```dart
/// ToolResultClassification? classify({
///   required BaseTool tool,
///   required Map<String, dynamic> toolArgs,
///   required ToolContext toolContext,
///   required Object? result,
/// }) {
///   if (result is Map && result['status'] == 'ERROR') {
///     return ToolResultClassification(
///       status: 'ERROR',
///       errorMessage: 'Tool reported status=ERROR',
///     );
///   }
///   return null;
/// }
/// ```
class ToolResultClassification {
  /// Creates a tool result classification verdict.
  ///
  /// Throws an [ArgumentError] if [status] is not `'OK'` or `'ERROR'`.
  ToolResultClassification({required this.status, this.errorMessage}) {
    if (status != 'OK' && status != 'ERROR') {
      throw ArgumentError.value(
        status,
        'status',
        "status must be 'OK' or 'ERROR'.",
      );
    }
  }

  /// Classification status: `'OK'` for a completed call or `'ERROR'` for a
  /// tool error.
  final String status;

  /// Optional error message recorded when [status] is `'ERROR'`.
  final String? errorMessage;
}

/// Synchronous classifier signature used by observability plugins to classify
/// tool results that report failures without throwing.
typedef ToolResultClassifier =
    ToolResultClassification? Function({
      required BaseTool tool,
      required Map<String, dynamic> toolArgs,
      required ToolContext toolContext,
      required Object? result,
    });

Map<String, Object?> _extractResultFields(Object? result) {
  if (result is Map) {
    final Map<String, Object?> fields = <String, Object?>{};
    for (final MapEntry<Object?, Object?> entry in result.entries) {
      final Object? key = entry.key;
      if (key is String && _resultFieldNames.contains(key)) {
        fields[key] = entry.value;
      }
    }
    return fields;
  }
  return const <String, Object?>{};
}

String? _retryAnswerErrorMessage(Map<String, Object?> fields) {
  if (fields['response_type'] != reflectAndRetryResponseType) {
    return null;
  }
  for (final String key in const <String>['error_details', 'error_type']) {
    final Object? value = fields[key];
    if (value is String && value.isNotEmpty) {
      return value;
    }
  }
  return _reflectAndRetryToolErrorMessage;
}

String? _mcpErrorMessage(Map<String, Object?> fields) {
  if (fields['isError'] == true || fields['is_error'] == true) {
    return _mcpToolErrorMessage;
  }
  return null;
}

String? _classificationErrorMessage(ToolResultClassification classification) {
  if (classification.status == 'OK') {
    return null;
  }
  if (classification.status != 'ERROR') {
    throw ArgumentError('ToolResultClassification.status is not OK or ERROR.');
  }
  final String? message = classification.errorMessage;
  if (message == null || message.isEmpty) {
    return _classifiedToolErrorMessage;
  }
  return message;
}

/// Returns the error message to record when [result] reports a tool failure,
/// or `null` when [result] should be recorded as a completed tool call.
String? classifyToolResultError({
  required BaseTool tool,
  required Map<String, dynamic> toolArgs,
  required ToolContext toolContext,
  required Object? result,
  ToolResultClassifier? toolResultClassifier,
  void Function(String message)? onWarning,
}) {
  final Map<String, Object?> fields = _extractResultFields(result);
  final String? retryMessage = _retryAnswerErrorMessage(fields);
  if (retryMessage != null) {
    return retryMessage;
  }
  if (toolResultClassifier != null) {
    bool classifierFailed = false;
    try {
      final ToolResultClassification? classification = toolResultClassifier(
        tool: tool,
        toolArgs: toolArgs,
        toolContext: toolContext,
        result: result,
      );
      if (classification != null) {
        return _classificationErrorMessage(classification);
      }
    } on Exception {
      classifierFailed = true;
    } on Error {
      classifierFailed = true;
    }
    if (classifierFailed && onWarning != null) {
      onWarning(
        'tool_result_classifier failed or returned an unusable verdict for '
        'tool ${tool.name}; applying the built-in rule instead.',
      );
    }
  }
  return _mcpErrorMessage(fields);
}

final Expando<Expando<bool>> _recordedToolErrorsByPlugin =
    Expando<Expando<bool>>('adk_tool_errors_recorded');

/// Marks that [plugin] recorded the failure of [toolContext] in
/// `onToolErrorCallback`.
void markToolErrorRecorded(Object plugin, ToolContext toolContext) {
  final Expando<bool> contexts = _recordedToolErrorsByPlugin[plugin] ??=
      Expando<bool>('adk_recorded_tool_contexts');
  contexts[toolContext] = true;
}

/// Reports and clears whether [plugin] already recorded the failure of
/// [toolContext].
bool popToolErrorRecorded(Object plugin, ToolContext toolContext) {
  final Expando<bool>? contexts = _recordedToolErrorsByPlugin[plugin];
  if (contexts == null) {
    return false;
  }
  final bool recorded = contexts[toolContext] == true;
  if (recorded) {
    contexts[toolContext] = null;
  }
  return recorded;
}

/// Sentinel string used to replace redacted secrets and credential payloads.
const String redactedSentinel = '[REDACTED]';

/// Maximum nesting depth walked when redacting debug/analytics payloads.
const int maxCredentialWalkDepth = 20;

const List<String> _statePrefixes = <String>['app:', 'user:'];
const List<String> _sensitiveStatePrefixes = <String>[
  'temp:',
  oauthCredentialStatePrefix,
];

/// Canonical lowercase snake_case keys treated as sensitive credentials.
const Set<String> sensitiveKeys = <String>{
  'access_token',
  'additional_headers',
  'api_key',
  'auth_code',
  'auth_response_uri',
  'authorization',
  'client_secret',
  'code_verifier',
  'cookie',
  'cookies',
  'exchanged_auth_credential',
  'google_access_id',
  'id_token',
  'password',
  'private_key',
  'private_key_id',
  'proxy_authorization',
  'raw_auth_credential',
  'refresh_token',
  'secret',
  'set_cookie',
  'sig',
  'signature',
  'token',
  'x_amz_credential',
  'x_amz_signature',
  'x_api_key',
  'x_goog_credential',
  'x_goog_security_token',
  'x_goog_signature',
};

final Set<String> _unseparatedSensitiveKeys = <String>{
  for (final String key in sensitiveKeys) key.replaceAll('_', ''),
};

/// Sensitive key substrings matched after camelCase/hyphen normalization.
const List<String> sensitiveSubstrings = <String>[
  'api_key',
  'credentials',
  'passwd',
  'password',
  'private_key',
  'secret',
];

/// Sensitive key suffixes matched after camelCase/hyphen normalization.
const List<String> sensitiveSuffixes = <String>['_cookie', '_cookies', '_token'];

const Set<String> _safeCredentialResponseKeys = <String>{
  'auth_scheme',
  'authScheme',
  'auth_type',
  'authType',
  'credential_key',
  'credentialKey',
};

const Set<String> _recurseCredentialResponseKeys = <String>{
  'auth_config',
  'authConfig',
  'result',
};

final RegExp _camelBoundary = RegExp(
  r'(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z][a-z])',
);
final RegExp _namespacedIdentifierKeyRe = RegExp(
  r'^[A-Za-z0-9_.-]+(?::[A-Za-z0-9_.-]+)*$',
);
final RegExp _privateKeyBlockRe = RegExp(
  r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----.*?(-----END [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----|$)',
  dotAll: true,
);

bool _matchesSensitivePart(String part) {
  final String folded = part.toLowerCase().replaceAll('-', '_');
  if (_unseparatedSensitiveKeys.contains(folded.replaceAll('_', ''))) {
    return true;
  }
  final String splitCamel = part
      .replaceAllMapped(_camelBoundary, (_) => '_')
      .toLowerCase()
      .replaceAll('-', '_');
  for (final String candidate in <String>[splitCamel, folded]) {
    if (sensitiveKeys.contains(candidate) ||
        sensitiveSuffixes.any(candidate.endsWith) ||
        sensitiveSubstrings.any(candidate.contains)) {
      return true;
    }
  }
  return false;
}

/// Returns whether [key] names a sensitive state key or credential field.
bool isSensitiveKey(Object? key, {bool identifierOnly = false}) {
  if (key is! String) {
    return false;
  }
  final String lower = key.toLowerCase();
  if (_sensitiveStatePrefixes.any(lower.startsWith)) {
    return true;
  }
  if (_namespacedIdentifierKeyRe.hasMatch(key)) {
    return key.split(':').any(_matchesSensitivePart);
  }
  if (identifierOnly) {
    return false;
  }
  String stripped = key;
  for (final String prefix in _statePrefixes) {
    if (lower.startsWith(prefix)) {
      stripped = key.substring(prefix.length);
      break;
    }
  }
  return _matchesSensitivePart(stripped);
}

/// Replaces PEM private key blocks in [value] with [redactedSentinel].
String redactPrivateKeys(String value) {
  if (!value.contains('-----BEGIN ') || !value.contains('PRIVATE KEY')) {
    return value;
  }
  return value.replaceAll(_privateKeyBlockRe, redactedSentinel);
}

/// Returns whether [value] is a credential model instance that must be redacted.
bool isCredentialModel(Object? value) {
  return value is AuthCredential ||
      value is HttpAuth ||
      value is HttpCredentials ||
      value is OAuth2Auth ||
      value is ServiceAccountAuth ||
      value is ServiceAccountCredential;
}

/// Returns whether a function call/response is a credential HITL event.
bool isCredentialHitlPart({required String? name, required String? callId}) {
  return name == requestEucFunctionCallName ||
      (callId != null && callId.startsWith(workflowAuthInterruptPrefix));
}

/// Sanitizes an HITL credential function response payload before logging.
Object sanitizeCredentialResponse(Object? payload, {int depth = 0}) {
  if (payload == null) {
    return <String, Object?>{};
  }
  if (depth > maxCredentialWalkDepth) {
    return redactedSentinel;
  }
  if (payload is Map) {
    if (payload.isEmpty) {
      return <String, Object?>{};
    }
    final Map<String, Object?> sanitized = <String, Object?>{};
    payload.forEach((Object? key, Object? item) {
      final String keyStr = '$key';
      if (_safeCredentialResponseKeys.contains(keyStr)) {
        sanitized[keyStr] = item;
      } else if (_recurseCredentialResponseKeys.contains(keyStr) &&
          item is Map) {
        sanitized[keyStr] = sanitizeCredentialResponse(
          item,
          depth: depth + 1,
        );
      } else {
        sanitized[keyStr] = redactedSentinel;
      }
    });
    return sanitized;
  }
  return redactedSentinel;
}

/// Returns whether a URI path [segment] names an exact sensitive credential key.
///
/// Checks only the trailing colon-delimited segment so custom REST method
/// segments such as `token:usage` do not trigger false-positive redaction.
bool isSensitiveUriSegment(String segment) {
  if (segment.isEmpty) {
    return false;
  }
  final String lower = segment.toLowerCase();
  if (_sensitiveStatePrefixes.any(lower.startsWith)) {
    return true;
  }
  if (!_namespacedIdentifierKeyRe.hasMatch(segment)) {
    return false;
  }
  final int colonIndex = segment.lastIndexOf(':');
  final String stripped = colonIndex >= 0
      ? segment.substring(colonIndex + 1)
      : segment;
  final String normalized = stripped
      .replaceAllMapped(_camelBoundary, (_) => '_')
      .toLowerCase()
      .replaceAll('-', '_');
  final String folded = stripped.toLowerCase().replaceAll('-', '_');
  return sensitiveKeys.contains(normalized) ||
      sensitiveKeys.contains(folded) ||
      _unseparatedSensitiveKeys.contains(folded.replaceAll('_', ''));
}

/// Returns whether an ADK credential model is reachable from [obj].
///
/// Stops at [maxDepth] (returning [failClosedOnDepth]) and fails closed
/// (`true`) when the traversal node budget ([maxNodes]) is exhausted.
bool holdsCredential(
  Object? obj, {
  int depth = 0,
  int maxDepth = maxCredentialWalkDepth,
  int maxNodes = 4096,
  bool failClosedOnDepth = false,
}) {
  final Set<Object> active = Set<Object>.identity();
  int remaining = maxNodes;

  bool walk(Object? value, int currentDepth) {
    if (remaining <= 0) {
      return true;
    }
    remaining -= 1;
    if (value == null || value is num || value is bool || value is String) {
      return false;
    }
    if (isCredentialModel(value)) {
      return true;
    }
    if (currentDepth > maxDepth) {
      return failClosedOnDepth;
    }
    if (!active.add(value)) {
      return false;
    }
    try {
      if (value is Map) {
        for (final MapEntry<Object?, Object?> entry in value.entries) {
          if (walk(entry.key, currentDepth + 1) ||
              walk(entry.value, currentDepth + 1)) {
            return true;
          }
        }
        return false;
      }
      if (value is Iterable) {
        for (final Object? item in value) {
          if (walk(item, currentDepth + 1)) {
            return true;
          }
        }
        return false;
      }
      return false;
    } finally {
      active.remove(value);
    }
  }

  return walk(obj, depth);
}

/// Masks ADK credential models inside [dumped] by walking alongside [value].
///
/// Returns `(maskedValue, truncated)` where `truncated` is `true` only when a
/// depth or node-budget sentinel replaced payload data.
(Object?, bool) maskCredentialValues(
  Object? value,
  Object? dumped, {
  int maxDepth = maxCredentialWalkDepth,
  int maxNodes = 4096,
}) {
  bool truncated = false;
  int remaining = maxNodes;

  Object? walk(Object? live, Object? raw, int depth) {
    if (remaining <= 0) {
      truncated = true;
      return redactedSentinel;
    }
    remaining -= 1;
    if (isCredentialModel(live)) {
      return redactedSentinel;
    }
    if (depth > maxDepth) {
      truncated = true;
      return redactedSentinel;
    }
    if (live is Map && raw is Map) {
      final Map<Object?, Object?> out = <Object?, Object?>{};
      raw.forEach((Object? key, Object? rawVal) {
        if (live.containsKey(key)) {
          out[key] = walk(live[key], rawVal, depth + 1);
        } else {
          out[key] = rawVal;
        }
      });
      return out;
    }
    if (live is List && raw is List) {
      final List<Object?> out = <Object?>[];
      for (int i = 0; i < raw.length; i += 1) {
        final Object? liveItem = i < live.length ? live[i] : null;
        out.add(walk(liveItem, raw[i], depth + 1));
      }
      return out;
    }
    if (holdsCredential(
      live,
      depth: depth,
      maxDepth: maxDepth,
      maxNodes: remaining,
      failClosedOnDepth: true,
    )) {
      return redactedSentinel;
    }
    return raw;
  }

  return (walk(value, dumped, 0), truncated);
}
