/// Converters from A2A request envelopes to runner request payloads.
library;

import 'dart:developer' as developer;

import '../../agents/run_config.dart';
import '../../types/content.dart';
import '../protocol.dart';
import '_user_parts.dart';
import 'part_converter.dart';

/// Normalized runner request derived from an A2A request.
class AgentRunRequest {
  /// Creates an agent-run request.
  AgentRunRequest({
    this.userId,
    this.sessionId,
    this.invocationId,
    this.newMessage,
    this.stateDelta,
    this.runConfig,
  });

  /// User identifier.
  String? userId;

  /// Session identifier.
  String? sessionId;

  /// Invocation identifier.
  String? invocationId;

  /// Incoming user message content.
  Content? newMessage;

  /// Optional state delta applied before execution.
  Map<String, Object?>? stateDelta;

  /// Optional run configuration.
  RunConfig? runConfig;
}

/// Converter signature from [A2aRequestContext] to [AgentRunRequest].
typedef A2ARequestToAgentRunRequestConverter =
    AgentRunRequest Function(
      A2aRequestContext request,
      A2APartToGenAIPartConverter partConverter,
    );

bool _warnedUnauthenticatedUserName = false;

void _warnUnauthenticatedUserNameOnce() {
  if (_warnedUnauthenticatedUserName) {
    return;
  }
  _warnedUnauthenticatedUserName = true;
  developer.log(
    'Ignoring the user name of an unauthenticated A2A caller. Requests '
    'without an authenticated user run as A2A_USER_<context_id>, so '
    'sessions, state, artifacts and memory stored under an unverified name '
    'are no longer used.',
    name: 'adk_dart.a2a_request_converter',
  );
}

String _getUserId(A2aRequestContext request) {
  final A2aUser? user = request.callContext?.user;
  if (user != null && user.userName.trim().isNotEmpty) {
    if (user.isAuthenticated) {
      return user.userName;
    }
    _warnUnauthenticatedUserNameOnce();
  }
  return 'A2A_USER_${request.contextId}';
}

/// Converts an [A2aRequestContext] into an [AgentRunRequest].
AgentRunRequest convertA2aRequestToAgentRunRequest(
  A2aRequestContext request, {
  A2APartToGenAIPartConverter partConverter = convertA2aPartToGenaiPart,
}) {
  final A2aMessage? message = request.message;
  if (message == null) {
    throw ArgumentError('Request message cannot be null.');
  }

  final Map<String, dynamic> customMetadata = <String, dynamic>{};
  if (request.metadata.isNotEmpty) {
    customMetadata['a2a_metadata'] = Map<String, Object?>.from(
      request.metadata,
    );
  }

  final List<Part> outputParts = <Part>[];
  for (final A2aPart a2aPart in message.parts) {
    final Object? converted = partConverter(a2aPart);
    if (converted is Part) {
      outputParts.add(converted);
      continue;
    }
    if (converted is List<Part>) {
      outputParts.addAll(converted);
    }
  }

  // The runner rejects a function response mixed with text parts.
  if (outputParts.any((Part p) => p.functionResponse != null)) {
    outputParts.removeWhere(isFileUriPlaceholder);
  }
  final List<Part> userParts = toUserParts(outputParts);

  return AgentRunRequest(
    userId: _getUserId(request),
    sessionId: request.contextId,
    newMessage: Content(role: 'user', parts: userParts),
    runConfig: RunConfig(customMetadata: customMetadata),
  );
}
