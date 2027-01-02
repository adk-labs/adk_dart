/// Remote A2A agent runtime and transport abstractions.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import '../a2a/converters/event_converter.dart';
import '../a2a/converters/file_uri_policy.dart';
import '../a2a/converters/part_converter.dart';
import '../a2a/converters/utils.dart';
import '../a2a/interceptors.dart'
    show
        A2aClientCallContext,
        injectNewIntegrationExtensionIntoContext,
        mergeExtensionIntoServiceParameters;
import '../a2a/logs/log_utils.dart';
import '../a2a/protocol.dart';
export '../a2a/interceptors.dart' show A2aClientCallContext;
import '../events/event.dart';
import '../flows/llm_flows/_fencing.dart' show quoteUntrusted;
import '../flows/llm_flows/functions.dart';
import '../platform/uuid.dart';
import '../sessions/session.dart';
import '../types/content.dart';
import '../utils/content_utils.dart';
import 'base_agent.dart';
import 'invocation_context.dart';
import 'llm/task/finish_task_tool.dart';
export 'llm/task/finish_task_tool.dart'
    show finishTaskErrorResult, isFinishTaskTerminalFr;

/// Default wrapper parameter key used by `finish_task` for non-object schemas.
const String finishTaskDefaultWrapperKey = 'result';

const Map<String, int> _defaultPorts = <String, int>{'http': 80, 'https': 443};
const String _mtlsGoogleapisSuffix = '.mtls.googleapis.com';
const int _maxCardDescriptionChars = 1024;
const String _cardDescriptionTruncationSuffix = '... [truncated]';
const String _resultKey = 'result';

const Set<String> _credentialPayloadKeys = <String>{
  'auth_scheme',
  'authScheme',
  'exchanged_auth_credential',
  'exchangedAuthCredential',
  'raw_auth_credential',
  'rawAuthCredential',
};

const List<String> _authConfigArgKeys = <String>['authConfig', 'auth_config'];

const Set<String> _credentialFunctionCallNames = <String>{
  requestEucFunctionCallName,
};

const Set<String> _credentialArgFunctionCallNames = <String>{
  requestEucFunctionCallName,
};

const Set<String> _humanInputFunctionCallNames = <String>{
  mockFunctionCallForRequiredUserInput,
  mockFunctionCallForRequiredUserAuth,
};

bool _isLoopbackHost(String? hostname) {
  if (hostname == null || hostname.isEmpty) {
    return false;
  }
  String host = hostname.trim().toLowerCase();
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host == 'localhost' || host.endsWith('.localhost')) {
    return true;
  }
  final InternetAddress? address = InternetAddress.tryParse(host);
  return address != null && address.isLoopback;
}

(String, String, int?) _urlOrigin(String url) {
  final Uri parsed = Uri.parse(url);
  if (!parsed.hasScheme || parsed.host.isEmpty) {
    throw FormatException('URL missing scheme or host: $url');
  }
  final String scheme = parsed.scheme.toLowerCase();
  final int? port = parsed.hasPort ? parsed.port : _defaultPorts[scheme];
  return (scheme, parsed.host.toLowerCase(), port);
}

(String, String, int?) _cardTargetOrigin(String url) {
  final (String scheme, String rawHost, int? port) = _urlOrigin(url);
  String host = rawHost;
  if (host.endsWith(_mtlsGoogleapisSuffix)) {
    host =
        '${host.substring(0, host.length - _mtlsGoogleapisSuffix.length)}'
        '.googleapis.com';
  }
  return (scheme, host, port);
}

String _adoptedCardDescription(String description, String? agentCardSource) {
  if (agentCardSource == null ||
      (!agentCardSource.startsWith('http://') &&
          !agentCardSource.startsWith('https://'))) {
    return description;
  }
  String capped = description.length <= _maxCardDescriptionChars
      ? description
      : description.substring(0, _maxCardDescriptionChars);
  if (capped.length < description.length) {
    capped += _cardDescriptionTruncationSuffix;
  }
  return quoteUntrusted(capped);
}

bool _payloadIsAuthConfig(Object? payload) {
  Object? candidate = payload;
  if (payload is Map && payload.length == 1 && payload.containsKey(_resultKey)) {
    candidate = payload[_resultKey];
  }
  if (candidate is! Map) {
    return false;
  }
  return candidate.keys.any(
    (Object? key) => _credentialPayloadKeys.contains(key),
  );
}

bool _isCredentialFunctionResponse(
  FunctionResponse functionResponse, [
  Set<String>? matchedCallNames,
]) {
  if (matchedCallNames != null &&
      matchedCallNames.any(_credentialFunctionCallNames.contains)) {
    return true;
  }
  if (_credentialFunctionCallNames.contains(functionResponse.name)) {
    return true;
  }
  return _payloadIsAuthConfig(functionResponse.response);
}

bool _isCredentialFunctionCall(FunctionCall functionCall) {
  if (_credentialArgFunctionCallNames.contains(functionCall.name)) {
    return true;
  }
  final Map<String, dynamic> args = functionCall.args;
  return _authConfigArgKeys.any(
    (String key) => _payloadIsAuthConfig(args[key]),
  );
}

bool _isCredentialPart(Part part) {
  if (part.functionResponse != null) {
    return _isCredentialFunctionResponse(part.functionResponse!);
  }
  if (part.functionCall != null) {
    return _isCredentialFunctionCall(part.functionCall!);
  }
  return false;
}

Event _withoutCredentialParts(Event event) {
  final Content? content = event.content;
  if (content == null || content.parts.isEmpty) {
    return event;
  }
  if (!content.parts.any(_isCredentialPart)) {
    return event;
  }
  return event.copyWith(
    content: content.copyWith(
      parts: content.parts
          .where((Part part) => !_isCredentialPart(part))
          .toList(growable: false),
    ),
  );
}

Event _sanitizeUserFunctionResponseEvent(
  Event event,
  Map<String?, Set<String>> trustedCallNamesById,
  bool idLessCallIsAmbiguous,
) {
  final Content? content = event.content;
  if (content == null) {
    return event;
  }
  bool isHumanInput(FunctionResponse fr) {
    final Set<String>? names = trustedCallNamesById[fr.id];
    if (names == null || !names.any(_humanInputFunctionCallNames.contains)) {
      return false;
    }
    if (idLessCallIsAmbiguous &&
        fr.id == null &&
        !_humanInputFunctionCallNames.contains(fr.name)) {
      return false;
    }
    return true;
  }

  bool isCredential(FunctionResponse fr) =>
      _isCredentialFunctionResponse(fr, trustedCallNamesById[fr.id]);

  final bool preserveAsResume = content.parts.any(
    (Part p) =>
        p.functionResponse != null &&
        !isCredential(p.functionResponse!) &&
        !isHumanInput(p.functionResponse!),
  );

  final List<Part> newParts = <Part>[];
  for (final Part part in content.parts) {
    final FunctionResponse? fr = part.functionResponse;
    if (fr == null) {
      if (preserveAsResume && part.text != null) {
        continue;
      }
      newParts.add(part);
      continue;
    }
    if (isCredential(fr)) {
      continue;
    }
    if (!isHumanInput(fr) || preserveAsResume) {
      newParts.add(part);
      continue;
    }
    if (fr.response.containsKey(_resultKey)) {
      newParts.add(Part.text('${fr.response[_resultKey]}'));
    }
  }
  return event.copyWith(content: content.copyWith(parts: newParts));
}

/// Returns the wrapper parameter key (`'result'`) for non-object
/// [outputSchema] definitions, or `null` when [outputSchema] is an object
/// schema (or omitted).
String? getOutputWrapperKey(Object? outputSchema) {
  if (outputSchema == null) {
    return null;
  }
  if (outputSchema is Map) {
    final Object? rawType = outputSchema['type'];
    if (rawType is String && rawType.toLowerCase() == 'object') {
      return null;
    }
    if (rawType == null && outputSchema.containsKey('properties')) {
      return null;
    }
    return finishTaskDefaultWrapperKey;
  }
  if (outputSchema is String) {
    return outputSchema.toLowerCase() == 'object'
        ? null
        : finishTaskDefaultWrapperKey;
  }
  if (outputSchema == Map || outputSchema == Object) {
    return null;
  }
  return finishTaskDefaultWrapperKey;
}

bool _schemaExpectsStr(Object? outputSchema) {
  if (outputSchema == null) {
    return false;
  }
  if (outputSchema == String) {
    return true;
  }
  if (outputSchema is String) {
    return outputSchema.toLowerCase() == 'string';
  }
  if (outputSchema is Map) {
    final Object? rawType = outputSchema['type'];
    if (rawType is String) {
      return rawType.toLowerCase() == 'string';
    }
    if (rawType is List) {
      final List<String> nonNull = rawType
          .whereType<String>()
          .map((String s) => s.toLowerCase())
          .where((String s) => s != 'null')
          .toList();
      return nonNull.length == 1 && nonNull.first == 'string';
    }
    final Object? anyOf = outputSchema['anyOf'] ?? outputSchema['oneOf'];
    if (anyOf is List) {
      final List<Object?> nonNull = anyOf
          .where((Object? option) => option is! Map || option['type'] != 'null')
          .toList();
      return nonNull.length == 1 && _schemaExpectsStr(nonNull.first);
    }
  }
  return false;
}

Event _createClientErrorEvent({
  required InvocationContext ctx,
  required String agentName,
  required String errorMessage,
  A2aMessage? a2aRequest,
  Map<String, Object?>? extraMetadata,
}) {
  final Map<String, dynamic> metadata = <String, dynamic>{
    ...?extraMetadata,
    '${a2aMetadataPrefix}error': errorMessage,
    '${a2aMetadataPrefix}request': ?(a2aRequest == null
        ? null
        : _pruneNulls(_a2aMessageToJson(a2aRequest))),
  };
  return Event(
    author: agentName,
    invocationId: ctx.invocationId,
    branch: ctx.branch,
    errorCode: a2aClientErrorCode,
    errorMessage: errorMessage,
    customMetadata: metadata,
  );
}

const Set<A2aTaskState> _unfinishedTaskStates = <A2aTaskState>{
  A2aTaskState.submitted,
  A2aTaskState.working,
  A2aTaskState.unknown,
};

const Set<A2aTaskState> _taskResponseBoundaryStates = <A2aTaskState>{
  A2aTaskState.completed,
  A2aTaskState.failed,
  A2aTaskState.canceled,
  A2aTaskState.rejected,
  A2aTaskState.inputRequired,
  A2aTaskState.authRequired,
};

/// Well-known path used to discover remote agent cards.
const String agentCardWellKnownPath = '/.well-known/agent.json';

/// Prefix for A2A metadata keys stored in event metadata.
const String a2aMetadataPrefix = 'a2a:';

/// Default timeout in seconds for A2A requests.
const double defaultA2aTimeoutSeconds = 600.0;

/// Error thrown when resolving an agent card fails.
class AgentCardResolutionError implements Exception {
  /// Creates an agent-card resolution error.
  AgentCardResolutionError(this.message);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => 'AgentCardResolutionError: $message';
}

/// Base error type for A2A client failures.
class A2aClientError implements Exception {
  /// Creates an A2A client error.
  A2aClientError(this.message);

  /// Human-readable error message.
  final String message;

  @override
  String toString() => 'A2aClientError: $message';
}

/// HTTP error type for A2A client failures.
class A2aClientHttpError extends A2aClientError {
  /// Creates an HTTP-specific A2A client error.
  A2aClientHttpError(super.message, {this.statusCode});

  /// Optional HTTP status code.
  final int? statusCode;

  @override
  String toString() => 'A2aClientHttpError(statusCode: $statusCode): $message';
}

/// Streaming A2A client event tuple of `(task, update)`.
typedef A2aClientEvent = (A2aTask, A2aEvent?);

/// Callback that derives request metadata from invocation context.
typedef A2aRequestMetaProvider =
    Map<String, Object?> Function(
      InvocationContext context,
      A2aMessage request,
    );

/// Additional request parameters for A2A transport calls.
class A2aRequestParametersConfig {
  /// Creates request parameter config.
  A2aRequestParametersConfig({this.requestMetadata, this.clientCallContext});

  /// Optional request metadata.
  Map<String, Object?>? requestMetadata;

  /// Optional transport call context.
  A2aClientCallContext? clientCallContext;
}

/// Result type returned by before-request interceptors.
class A2aBeforeRequestResult {
  /// Creates a continuation result with [request].
  A2aBeforeRequestResult.request(
    this.request, {
    A2aRequestParametersConfig? parameters,
  }) : event = null,
       parameters = parameters ?? A2aRequestParametersConfig();

  /// Creates a short-circuit result with [event].
  A2aBeforeRequestResult.event(
    this.event, {
    A2aRequestParametersConfig? parameters,
  }) : request = null,
       parameters = parameters ?? A2aRequestParametersConfig();

  /// Request to send when continuing.
  final A2aMessage? request;

  /// Event to emit when short-circuiting.
  final Event? event;

  /// Updated request parameter config.
  final A2aRequestParametersConfig parameters;
}

/// Hook invoked before an A2A request is sent.
typedef A2aBeforeRequestInterceptor =
    FutureOr<A2aBeforeRequestResult> Function(
      InvocationContext context,
      A2aMessage request,
      A2aRequestParametersConfig parameters,
    );

/// Hook invoked after an A2A response is converted into an event.
typedef A2aAfterRequestInterceptor =
    FutureOr<Event?> Function(
      InvocationContext context,
      Object a2aResponse,
      Event event,
    );

/// Interceptor bundle for before/after A2A request processing.
class A2aRequestInterceptor {
  /// Creates an A2A request interceptor bundle.
  A2aRequestInterceptor({this.beforeRequest, this.afterRequest});

  /// Before-request hook.
  final A2aBeforeRequestInterceptor? beforeRequest;

  /// After-request hook.
  final A2aAfterRequestInterceptor? afterRequest;
}

/// Configuration for [RemoteA2aAgent].
class A2aRemoteAgentConfig {
  /// Creates a remote-agent config.
  const A2aRemoteAgentConfig({this.requestInterceptors, this.fileUriPolicy});

  /// Interceptors applied around transport calls.
  final List<A2aRequestInterceptor>? requestInterceptors;

  /// Policy controlling which inbound A2A file URIs may reach the model.
  ///
  /// When unset, [defaultFileUriPolicy] applies and replaces file URIs with a
  /// text placeholder. Mutually exclusive with a custom `a2aPartConverter`.
  final FileUriPolicy? fileUriPolicy;
}

/// Transport client interface for A2A message exchange.
abstract class A2aClient {
  /// Sends [request] and emits streaming transport responses.
  Stream<Object> sendMessage({
    required A2aMessage request,
    Map<String, Object?>? requestMetadata,
    A2aClientCallContext? context,
  });
}

/// Factory interface for creating [A2aClient] instances.
abstract class A2aClientFactory {
  /// Creates a client for the resolved [agentCard].
  A2aClient create(AgentCard agentCard);
}

/// Default client factory that creates HTTP JSON-RPC / SSE transport clients.
class DefaultA2aClientFactory implements A2aClientFactory {
  /// Creates a default A2A client factory.
  const DefaultA2aClientFactory({
    this._httpClient,
    this.timeout = const Duration(seconds: 600),
    this.streaming,
    this.defaultHeaders,
  });

  final HttpClient? _httpClient;

  /// Request timeout applied to outbound A2A calls.
  final Duration timeout;

  /// Whether to use streaming (`message/stream`) instead of unary (`message/send`).
  ///
  /// When `null`, uses `agentCard.capabilities.streaming == true`.
  final bool? streaming;

  /// Optional default HTTP headers added to every request.
  final Map<String, String>? defaultHeaders;

  @override
  A2aClient create(AgentCard agentCard) {
    return HttpA2aClient(
      agentCard: agentCard,
      httpClient: _httpClient,
      timeout: timeout,
      streaming: streaming,
      defaultHeaders: defaultHeaders,
    );
  }
}

/// Pure-Dart HTTP JSON-RPC 2.0 and SSE transport client for A2A agents.
class HttpA2aClient implements A2aClient {
  /// Creates an [HttpA2aClient] targeting [agentCard].
  HttpA2aClient({
    required this.agentCard,
    this._httpClient,
    this.timeout = const Duration(seconds: 600),
    this.streaming,
    Map<String, String>? defaultHeaders,
  }) : _defaultHeaders = defaultHeaders == null
           ? const <String, String>{}
           : Map<String, String>.unmodifiable(defaultHeaders);

  /// Target remote agent card.
  final AgentCard agentCard;
  final HttpClient? _httpClient;

  /// Request timeout applied to outbound A2A calls.
  final Duration timeout;

  /// Whether to use streaming (`message/stream`) instead of unary (`message/send`).
  final bool? streaming;
  final Map<String, String> _defaultHeaders;

  @override
  Stream<Object> sendMessage({
    required A2aMessage request,
    Map<String, Object?>? requestMetadata,
    A2aClientCallContext? context,
  }) async* {
    final Uri? endpoint = Uri.tryParse(agentCard.url.trim());
    if (endpoint == null ||
        !endpoint.hasScheme ||
        endpoint.host.isEmpty ||
        (endpoint.scheme.toLowerCase() != 'http' &&
            endpoint.scheme.toLowerCase() != 'https')) {
      throw A2aClientError('Invalid A2A endpoint URL: ${agentCard.url}');
    }

    final bool useStreaming =
        streaming ?? (agentCard.capabilities.streaming == true);
    final Map<String, Object?> params = <String, Object?>{
      'message': _a2aMessageToWireJson(request),
      if (requestMetadata != null && requestMetadata.isNotEmpty)
        'metadata': requestMetadata,
    };
    final Map<String, Object?> rpcPayload = <String, Object?>{
      'jsonrpc': '2.0',
      'id': newUuid(),
      'method': useStreaming ? 'message/stream' : 'message/send',
      'params': params,
    };

    final bool ownsClient = _httpClient == null;
    final HttpClient client =
        _httpClient ?? (HttpClient()..connectionTimeout = timeout);
    final Map<String, A2aTask> tasksById = <String, A2aTask>{};

    try {
      final HttpClientRequest httpRequest = await client
          .postUrl(endpoint)
          .timeout(timeout);
      a2aVersionHeaders().forEach(httpRequest.headers.set);
      httpRequest.headers.contentType = ContentType.json;
      httpRequest.headers.set(
        HttpHeaders.acceptHeader,
        useStreaming
            ? 'text/event-stream, application/json'
            : 'application/json',
      );
      _defaultHeaders.forEach(httpRequest.headers.set);

      final Object? rawHttpKwargs = context?.state['http_kwargs'];
      if (rawHttpKwargs is Map) {
        final Object? rawHeaders = rawHttpKwargs['headers'];
        if (rawHeaders is Map) {
          rawHeaders.forEach((Object? key, Object? value) {
            if (key != null && value != null) {
              httpRequest.headers.set('$key', '$value');
            }
          });
        }
      }
      context?.serviceParameters.forEach(httpRequest.headers.set);

      httpRequest.add(utf8.encode(jsonEncode(rpcPayload)));
      final HttpClientResponse response = await httpRequest.close().timeout(
        timeout,
      );

      final String contentType =
          response.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final String body = await utf8.decoder.bind(response).join();
        throw A2aClientHttpError(
          'A2A HTTP request failed (${response.statusCode}): $body',
          statusCode: response.statusCode,
        );
      }

      if (contentType == 'text/event-stream') {
        final StringBuffer dataBuffer = StringBuffer();
        await for (final String line
            in utf8.decoder.bind(response).transform(const LineSplitter())) {
          if (line.isEmpty) {
            final Object? parsed = _flushSseBuffer(dataBuffer, tasksById);
            if (parsed != null) {
              yield parsed;
            }
            continue;
          }
          if (line.startsWith(':')) {
            continue;
          }
          if (line.startsWith('data:')) {
            final String value = line.substring(5).trimLeft();
            if (dataBuffer.isNotEmpty) {
              dataBuffer.write('\n');
            }
            dataBuffer.write(value);
          }
        }
        final Object? trailing = _flushSseBuffer(dataBuffer, tasksById);
        if (trailing != null) {
          yield trailing;
        }
      } else {
        final String body = await utf8.decoder.bind(response).join();
        if (body.trim().isEmpty) {
          return;
        }
        final Object? parsed = _decodeAndParseA2aPayload(body, tasksById);
        if (parsed != null) {
          yield parsed;
        }
      }
    } finally {
      if (ownsClient) {
        client.close(force: true);
      }
    }
  }
}

Object? _flushSseBuffer(
  StringBuffer buffer,
  Map<String, A2aTask> tasksById,
) {
  if (buffer.isEmpty) {
    return null;
  }
  final String raw = buffer.toString().trim();
  buffer.clear();
  if (raw.isEmpty || raw == '[DONE]') {
    return null;
  }
  return _decodeAndParseA2aPayload(raw, tasksById);
}

Object? _decodeAndParseA2aPayload(
  String rawJson,
  Map<String, A2aTask> tasksById,
) {
  final Object? decoded = jsonDecode(rawJson);
  if (decoded is! Map) {
    throw A2aClientError('Unexpected A2A JSON payload: expected object.');
  }
  final Map<String, Object?> envelope = _toStringObjectMap(decoded);
  if (envelope['error'] != null) {
    final Object? error = envelope['error'];
    if (error is Map) {
      final Object? message = error['message'] ?? error['code'] ?? error;
      throw A2aClientError('A2A JSON-RPC error: $message');
    }
    throw A2aClientError('A2A JSON-RPC error: $error');
  }
  final Object? result = envelope.containsKey('result')
      ? envelope['result']
      : envelope;
  if (result == null) {
    return null;
  }
  return _parseA2aWireObject(result, tasksById);
}

Object _parseA2aWireObject(Object? payload, Map<String, A2aTask> tasksById) {
  if (payload is! Map) {
    throw A2aClientError('Unexpected A2A response payload: expected object.');
  }
  final Map<String, Object?> map = _toStringObjectMap(payload);
  final String? kind = map['kind'] is String ? (map['kind'] as String) : null;

  if (kind == 'status-update' ||
      (map['id'] == null &&
          (map['taskId'] != null || map['task_id'] != null) &&
          map['status'] is Map)) {
    final String taskId = '${map['taskId'] ?? map['task_id'] ?? ''}';
    final String? contextId =
        (map['contextId'] ?? map['context_id']) as String?;
    final A2aTaskStatus status = _parseA2aTaskStatus(
      _toStringObjectMap(map['status'] as Map),
    );
    final bool finalEvent =
        (map['final'] ?? map['finalEvent'] ?? map['final_event']) == true;
    final A2aTaskStatusUpdateEvent event = A2aTaskStatusUpdateEvent(
      taskId: taskId,
      contextId: contextId,
      status: status,
      finalEvent: finalEvent,
      metadata: map['metadata'] is Map
          ? _toStringObjectMap(map['metadata'] as Map)
          : null,
    );
    final A2aTask task = tasksById[taskId] ??
        A2aTask(id: taskId, contextId: contextId ?? '', status: status);
    task.status = status;
    if (contextId != null && task.contextId.isEmpty) {
      task.contextId = contextId;
    }
    tasksById[taskId] = task;
    return (task, event);
  }

  if (kind == 'artifact-update' ||
      (map['id'] == null &&
          (map['taskId'] != null || map['task_id'] != null) &&
          map['artifact'] is Map)) {
    final String taskId = '${map['taskId'] ?? map['task_id'] ?? ''}';
    final String? contextId =
        (map['contextId'] ?? map['context_id']) as String?;
    final A2aArtifact artifact = _parseA2aArtifact(
      _toStringObjectMap(map['artifact'] as Map),
    );
    final bool lastChunk =
        (map['lastChunk'] ?? map['last_chunk']) is bool
        ? (map['lastChunk'] ?? map['last_chunk']) as bool
        : true;
    final bool append = map['append'] == true;
    final A2aTaskArtifactUpdateEvent event = A2aTaskArtifactUpdateEvent(
      taskId: taskId,
      contextId: contextId,
      artifact: artifact,
      lastChunk: lastChunk,
      append: append,
      metadata: map['metadata'] is Map
          ? _toStringObjectMap(map['metadata'] as Map)
          : null,
    );
    final A2aTask task = tasksById[taskId] ??
        A2aTask(
          id: taskId,
          contextId: contextId ?? '',
          status: A2aTaskStatus(state: A2aTaskState.working),
        );
    final int existingIndex = task.artifacts.indexWhere(
      (A2aArtifact a) => a.artifactId == artifact.artifactId,
    );
    if (existingIndex >= 0 && !append) {
      task.artifacts[existingIndex] = artifact;
    } else if (existingIndex >= 0 && append) {
      task.artifacts[existingIndex].parts.addAll(artifact.parts);
    } else {
      task.artifacts.add(artifact);
    }
    tasksById[taskId] = task;
    return (task, event);
  }

  if (kind == 'task' || (map['id'] != null && map['status'] is Map)) {
    final A2aTask task = _parseA2aTask(map);
    tasksById[task.id] = task;
    return (task, null);
  }

  if (kind == 'message' ||
      (map['parts'] is List &&
          (map['role'] != null ||
              map['messageId'] != null ||
              map['message_id'] != null))) {
    return _parseA2aMessage(map);
  }

  throw A2aClientError('Unrecognized A2A response payload kind: $kind');
}

A2aTask _parseA2aTask(Map<String, Object?> map) {
  final String id = '${map['id'] ?? ''}';
  final String contextId = '${map['contextId'] ?? map['context_id'] ?? ''}';
  final A2aTaskStatus status = map['status'] is Map
      ? _parseA2aTaskStatus(_toStringObjectMap(map['status'] as Map))
      : A2aTaskStatus(state: A2aTaskState.unknown);
  final List<A2aMessage> history = (map['history'] as List?)
          ?.whereType<Map>()
          .map((Map item) => _parseA2aMessage(_toStringObjectMap(item)))
          .toList() ??
      <A2aMessage>[];
  final List<A2aArtifact> artifacts = (map['artifacts'] as List?)
          ?.whereType<Map>()
          .map((Map item) => _parseA2aArtifact(_toStringObjectMap(item)))
          .toList() ??
      <A2aArtifact>[];
  return A2aTask(
    id: id,
    contextId: contextId,
    status: status,
    history: history,
    artifacts: artifacts,
    metadata: map['metadata'] is Map
        ? _toStringObjectMap(map['metadata'] as Map)
        : null,
  );
}

A2aTaskStatus _parseA2aTaskStatus(Map<String, Object?> map) {
  return A2aTaskStatus(
    state: A2aTaskState.fromWire(map['state']),
    message: map['message'] is Map
        ? _parseA2aMessage(_toStringObjectMap(map['message'] as Map))
        : null,
    timestamp: map['timestamp'] as String?,
  );
}

A2aArtifact _parseA2aArtifact(Map<String, Object?> map) {
  final List<A2aPart> parts = (map['parts'] as List?)
          ?.whereType<Map>()
          .map((Map item) => _parseA2aPart(_toStringObjectMap(item)))
          .toList() ??
      <A2aPart>[];
  return A2aArtifact(
    artifactId: '${map['artifactId'] ?? map['artifact_id'] ?? ''}',
    name: map['name'] as String?,
    parts: parts,
    metadata: map['metadata'] is Map
        ? _toStringObjectMap(map['metadata'] as Map)
        : null,
  );
}

A2aMessage _parseA2aMessage(Map<String, Object?> map) {
  final List<A2aPart> parts = (map['parts'] as List?)
          ?.whereType<Map>()
          .map((Map item) => _parseA2aPart(_toStringObjectMap(item)))
          .toList() ??
      <A2aPart>[];
  return A2aMessage(
    messageId: '${map['messageId'] ?? map['message_id'] ?? ''}',
    role: A2aRole.fromWire(map['role'], fallback: A2aRole.agent),
    parts: parts,
    taskId: (map['taskId'] ?? map['task_id']) as String?,
    contextId: (map['contextId'] ?? map['context_id']) as String?,
    metadata: map['metadata'] is Map
        ? _toStringObjectMap(map['metadata'] as Map)
        : null,
  );
}

A2aPart _parseA2aPart(Map<String, Object?> map) {
  final Map<String, Object?>? metadata = map['metadata'] is Map
      ? _toStringObjectMap(map['metadata'] as Map)
      : null;
  final String? kind = map['kind'] as String?;
  if (kind == 'text' || map['text'] is String) {
    return A2aPart.text('${map['text'] ?? ''}', metadata: metadata);
  }
  if (kind == 'data' || map['data'] is Map) {
    return A2aPart.data(
      map['data'] is Map
          ? _toStringObjectMap(map['data'] as Map)
          : <String, Object?>{},
      metadata: metadata,
    );
  }
  if (kind == 'file' || map['file'] is Map) {
    final Map<String, Object?> file = map['file'] is Map
        ? _toStringObjectMap(map['file'] as Map)
        : <String, Object?>{};
    final String? mimeType = (file['mimeType'] ?? file['mime_type']) as String?;
    final String? name = file['name'] as String?;
    if (file['uri'] is String) {
      return A2aPart.fileUri(
        file['uri'] as String,
        mimeType: mimeType,
        name: name,
        metadata: metadata,
      );
    }
    return A2aPart.fileBytes(
      '${file['bytes'] ?? ''}',
      mimeType: mimeType,
      name: name,
      metadata: metadata,
    );
  }
  return A2aPart.data(map, metadata: metadata);
}

Map<String, Object?> _a2aMessageToWireJson(A2aMessage message) {
  return <String, Object?>{
    'kind': 'message',
    'messageId': message.messageId,
    'role': message.role.wireValue,
    'parts': message.parts.map(_a2aPartToWireJson).toList(growable: false),
    if (message.taskId != null) 'taskId': message.taskId,
    if (message.contextId != null) 'contextId': message.contextId,
    if (message.metadata.isNotEmpty)
      'metadata': _toStringObjectMap(message.metadata),
  };
}

Map<String, Object?> _a2aPartToWireJson(A2aPart part) {
  final A2aPartRoot root = part.root;
  if (root is A2aTextPart) {
    return <String, Object?>{
      'kind': 'text',
      'text': root.text,
      if (root.metadata.isNotEmpty)
        'metadata': _toStringObjectMap(root.metadata),
    };
  }
  if (root is A2aDataPart) {
    return <String, Object?>{
      'kind': 'data',
      'data': _toStringObjectMap(root.data),
      if (root.metadata.isNotEmpty)
        'metadata': _toStringObjectMap(root.metadata),
    };
  }
  if (root is A2aFilePart) {
    final A2aFile file = root.file;
    final Map<String, Object?> fileJson = <String, Object?>{
      if (file is A2aFileWithUri) 'uri': file.uri,
      if (file is A2aFileWithBytes) 'bytes': file.bytes,
      if (file.mimeType != null) 'mimeType': file.mimeType,
      if (file.name != null) 'name': file.name,
    };
    return <String, Object?>{
      'kind': 'file',
      'file': fileJson,
      if (root.metadata.isNotEmpty)
        'metadata': _toStringObjectMap(root.metadata),
    };
  }
  return <String, Object?>{
    'kind': root.runtimeType.toString(),
    if (root.metadata.isNotEmpty) 'metadata': _toStringObjectMap(root.metadata),
  };
}

class _SharedResolution {
  _SharedResolution({
    this.a2aClientFactory,
    this.httpClient,
    required this.httpClientNeedsCleanup,
    required this.a2aClientFactoryNeedsCleanup,
  });

  AgentCard? agentCard;
  A2aClient? a2aClient;
  A2aClientFactory? a2aClientFactory;
  HttpClient? httpClient;
  bool httpClientNeedsCleanup;
  bool a2aClientFactoryNeedsCleanup;
  bool isResolved = false;
}

/// Agent that forwards user/context messages to a remote A2A endpoint.
class RemoteA2aAgent extends BaseAgent {
  /// Creates a remote A2A agent.
  ///
  /// The [agentCard] accepts an [AgentCard] instance, a URL, or a file path.
  ///
  /// When [httpClient] and [a2aClientFactory] are omitted, the default internal
  /// HTTP client does not persist cookies between invocations. A caller-supplied
  /// [httpClient] or one configured on [a2aClientFactory] is shared across
  /// invocations.
  RemoteA2aAgent({
    required super.name,
    required Object? agentCard,
    super.description = '',
    HttpClient? httpClient,
    this.timeout = defaultA2aTimeoutSeconds,
    this._genaiPartConverter = convertGenaiPartToA2aPart,
    A2APartToGenAIPartConverter a2aPartConverter = convertA2aPartToGenaiPart,
    A2aClientFactory? a2aClientFactory,
    this.a2aRequestMetaProvider,
    this.fullHistoryWhenStateless = false,
    this.config = const A2aRemoteAgentConfig(),
    this.mode,
    this.outputSchema,
    this.useLegacy = true,
    this.forwardSessionIdAsContextId = false,
    List<Object>? cardRequestInterceptors,
    super.subAgents,
    super.beforeAgentCallback,
    super.afterAgentCallback,
  }) : cardRequestInterceptors = cardRequestInterceptors == null
           ? null
           : List<Object>.unmodifiable(cardRequestInterceptors),
       _a2aPartConverter = a2aPartConverter,
       _policyPartConverter = config.fileUriPolicy != null
           ? makeA2aPartConverter(config.fileUriPolicy!)
           : null,
       _resolution = _SharedResolution(
         a2aClientFactory: a2aClientFactory,
         httpClient:
             httpClient ??
             (a2aClientFactory is DefaultA2aClientFactory
                 ? a2aClientFactory._httpClient
                 : null),
         httpClientNeedsCleanup:
             httpClient == null &&
             !(a2aClientFactory is DefaultA2aClientFactory &&
                 a2aClientFactory._httpClient != null),
         a2aClientFactoryNeedsCleanup: a2aClientFactory == null,
       ) {
    _initAgentCard(
      agentCard: agentCard,
      a2aPartConverter: a2aPartConverter,
      hasSharedResolution: false,
    );
  }

  RemoteA2aAgent._internal({
    required super.name,
    required Object? agentCard,
    super.description = '',
    HttpClient? httpClient,
    this.timeout = defaultA2aTimeoutSeconds,
    this._genaiPartConverter = convertGenaiPartToA2aPart,
    A2APartToGenAIPartConverter a2aPartConverter = convertA2aPartToGenaiPart,
    A2aClientFactory? a2aClientFactory,
    this.a2aRequestMetaProvider,
    this.fullHistoryWhenStateless = false,
    this.config = const A2aRemoteAgentConfig(),
    this.mode,
    this.outputSchema,
    this.useLegacy = true,
    this.forwardSessionIdAsContextId = false,
    List<Object>? cardRequestInterceptors,
    _SharedResolution? sharedResolution,
    super.subAgents,
    super.beforeAgentCallback,
    super.afterAgentCallback,
  }) : cardRequestInterceptors = cardRequestInterceptors == null
           ? null
           : List<Object>.unmodifiable(cardRequestInterceptors),
       _a2aPartConverter = a2aPartConverter,
       _policyPartConverter = config.fileUriPolicy != null
           ? makeA2aPartConverter(config.fileUriPolicy!)
           : null,
       _resolution =
           sharedResolution ??
           _SharedResolution(
             a2aClientFactory: a2aClientFactory,
             httpClient:
                 httpClient ??
                 (a2aClientFactory is DefaultA2aClientFactory
                     ? a2aClientFactory._httpClient
                     : null),
             httpClientNeedsCleanup:
                 httpClient == null &&
                 !(a2aClientFactory is DefaultA2aClientFactory &&
                     a2aClientFactory._httpClient != null),
             a2aClientFactoryNeedsCleanup: a2aClientFactory == null,
           ) {
    _initAgentCard(
      agentCard: agentCard,
      a2aPartConverter: a2aPartConverter,
      hasSharedResolution: sharedResolution != null,
    );
  }

  void _initAgentCard({
    required Object? agentCard,
    required A2APartToGenAIPartConverter a2aPartConverter,
    required bool hasSharedResolution,
  }) {
    if (config.fileUriPolicy != null &&
        !identical(a2aPartConverter, convertA2aPartToGenaiPart)) {
      throw ArgumentError(
        'Set fileUriPolicy or a2aPartConverter, not both; a custom converter '
        'can delegate to makeA2aPartConverter(policy).',
      );
    }
    if (mode != null && mode != 'task') {
      throw ArgumentError(
        "RemoteA2aAgent mode must be null or 'task', got '$mode'.",
      );
    }
    if (agentCard == null) {
      throw ArgumentError('agentCard cannot be null');
    }

    if (agentCard is AgentCard) {
      if (!hasSharedResolution) {
        _agentCard = agentCard;
      }
      if (description.isEmpty && agentCard.description.isNotEmpty) {
        description = agentCard.description;
      }
      return;
    }

    if (agentCard is String) {
      final String normalized = agentCard.trim();
      if (normalized.isEmpty) {
        throw ArgumentError('agentCard string cannot be empty');
      }
      _agentCardSource = normalized;
      return;
    }

    throw ArgumentError(
      'agentCard must be AgentCard, URL string, or file path string, '
      'got ${agentCard.runtimeType}.',
    );
  }

  /// Request timeout in seconds.
  final double timeout;

  final GenAIPartToA2APartConverter _genaiPartConverter;
  final A2APartToGenAIPartConverter _a2aPartConverter;
  final A2APartToGenAIPartConverter? _policyPartConverter;
  A2APartToGenAIPartConverter get _effectiveA2aPartConverter =>
      _policyPartConverter ?? _a2aPartConverter;

  /// Optional metadata provider for outbound A2A requests.
  final A2aRequestMetaProvider? a2aRequestMetaProvider;

  /// Whether to include full history when remote context IDs are absent.
  final bool fullHistoryWhenStateless;

  /// Interceptor configuration for request/response processing.
  final A2aRemoteAgentConfig config;

  /// Delegation mode (`'task'` or `null`).
  final String? mode;

  /// Optional output schema used to unwrap task-mode outputs.
  final Object? outputSchema;

  /// Whether to use legacy A2A v0.3 integration behavior without injecting the
  /// ADK v1.x `A2A-Extensions` header into `serviceParameters`.
  final bool useLegacy;

  /// Whether to forward `invocationContext.session.id` as the outgoing A2A
  /// `contextId` when no prior remote `contextId` exists in the session.
  final bool forwardSessionIdAsContextId;

  /// Optional interceptors invoked when fetching the remote agent card.
  final List<Object>? cardRequestInterceptors;

  final _SharedResolution _resolution;
  String? _agentCardSource;

  AgentCard? get _agentCard => _resolution.agentCard;
  set _agentCard(AgentCard? value) => _resolution.agentCard = value;

  A2aClient? get _a2aClient => _resolution.a2aClient;
  set _a2aClient(A2aClient? value) => _resolution.a2aClient = value;

  A2aClientFactory? get _a2aClientFactory => _resolution.a2aClientFactory;
  set _a2aClientFactory(A2aClientFactory? value) =>
      _resolution.a2aClientFactory = value;

  HttpClient? get _httpClient => _resolution.httpClient;
  set _httpClient(HttpClient? value) => _resolution.httpClient = value;

  bool get _httpClientNeedsCleanup => _resolution.httpClientNeedsCleanup;
  set _httpClientNeedsCleanup(bool value) =>
      _resolution.httpClientNeedsCleanup = value;

  bool get _isResolved => _resolution.isResolved;
  set _isResolved(bool value) => _resolution.isResolved = value;

  /// Resolved remote agent card, when available.
  AgentCard? get resolvedAgentCard => _agentCard;

  /// Whether remote card/client resolution has completed.
  bool get isResolved => _isResolved;

  /// Task states that represent in-progress or input-awaiting work.
  ///
  /// Events stamped with one of these states carry intermediate or
  /// waiting-for-input content, never the final answer, so they must not be
  /// promoted to the workflow node's output. A2A 0.3 serializes the state with
  /// hyphenated names, A2A 1.x with proto enum names, and internal Dart A2A
  /// serialization uses camelCase enum names.
  static const Set<String> _nonFinalTaskStates = <String>{
    'submitted',
    'working',
    'input-required',
    'auth-required',
    'unknown',
    'inputRequired',
    'authRequired',
    'TASK_STATE_SUBMITTED',
    'TASK_STATE_WORKING',
    'TASK_STATE_INPUT_REQUIRED',
    'TASK_STATE_AUTH_REQUIRED',
    'TASK_STATE_UNSPECIFIED',
  };

  static const Set<String> _failedTaskStates = <String>{
    'failed',
    'TASK_STATE_FAILED',
  };

  /// Copies the text of a terminal remote response onto [Event.output].
  ///
  /// Returns `true` iff this call assigned [Event.output]. Skips:
  /// - partial events and events whose [Event.output] is already set;
  /// - error events from a failed A2A task (an error code on a completed task,
  ///   such as a `MAX_TOKENS` finish reason, still yields the answer);
  /// - events that do not belong to [nodePath];
  /// - events from a task whose status is not yet final;
  /// - thought parts, function calls, and function responses.
  bool promoteResponseToOutput(Event event, String? nodePath) {
    if (event.partial == true || (event.hasOutput && event.output != null)) {
      return false;
    }
    if (nodePath == null ||
        nodePath.isEmpty ||
        event.nodeInfo.path != nodePath) {
      return false;
    }
    if (event.content == null || event.content!.parts.isEmpty) {
      return false;
    }

    final Object? responseMeta =
        event.customMetadata?['${a2aMetadataPrefix}response'];
    if (responseMeta is Map) {
      final Object? status = responseMeta['status'];
      // A2A 1.x MessageToDict omits the default TASK_STATE_UNSPECIFIED.
      final Object? state = status is Map
          ? (status['state'] ?? 'TASK_STATE_UNSPECIFIED')
          : null;
      if (state is String && _nonFinalTaskStates.contains(state)) {
        return false;
      }
      if (event.errorCode != null &&
          state is String &&
          _failedTaskStates.contains(state)) {
        return false;
      }
    }

    final String text =
        extractTextFromContent(event.content, separator: '') ?? '';
    if (text.isEmpty) {
      return false;
    }

    event.output = text;
    event.nodeInfo = event.nodeInfo.copyWith(messageAsOutput: true);
    return true;
  }

  /// Returns a cloned remote A2A agent with optional field overrides.
  @override
  RemoteA2aAgent clone({Map<String, Object?>? update}) {
    final Map<String, Object?> cloneUpdate = normalizeCloneUpdate(update);
    validateCloneUpdateFields(
      update: cloneUpdate,
      allowedFields: <String>{
        ...BaseAgent.baseCloneUpdateFields,
        'agentCard',
        'httpClient',
        'timeout',
        'genaiPartConverter',
        'a2aPartConverter',
        'a2aClientFactory',
        'a2aRequestMetaProvider',
        'fullHistoryWhenStateless',
        'config',
        'mode',
        'outputSchema',
        'useLegacy',
      },
    );

    final List<BaseAgent> clonedSubAgents = cloneSubAgentsField(cloneUpdate);
    final Object? currentAgentCard = _agentCardSource ?? _agentCard;
    final Object? clonedAgentCard = cloneUpdate.containsKey('agentCard')
        ? cloneUpdate['agentCard']
        : currentAgentCard;
    if (clonedAgentCard == null) {
      throw StateError(
        'RemoteA2aAgent clone requires `agentCard` to be set on the source '
        'agent or in the clone update.',
      );
    }

    final bool shareResolution =
        !cloneUpdate.containsKey('agentCard') &&
        !cloneUpdate.containsKey('httpClient') &&
        !cloneUpdate.containsKey('a2aClientFactory');

    final RemoteA2aAgent clonedAgent = RemoteA2aAgent._internal(
      name: cloneFieldValue<String>(
        update: cloneUpdate,
        fieldName: 'name',
        currentValue: name,
      ),
      agentCard: clonedAgentCard,
      description: cloneFieldValue<String>(
        update: cloneUpdate,
        fieldName: 'description',
        currentValue: description,
      ),
      httpClient: cloneFieldValue<HttpClient?>(
        update: cloneUpdate,
        fieldName: 'httpClient',
        currentValue: _httpClient,
      ),
      timeout: cloneFieldValue<double>(
        update: cloneUpdate,
        fieldName: 'timeout',
        currentValue: timeout,
      ),
      genaiPartConverter: cloneFieldValue<GenAIPartToA2APartConverter>(
        update: cloneUpdate,
        fieldName: 'genaiPartConverter',
        currentValue: _genaiPartConverter,
      ),
      a2aPartConverter: cloneFieldValue<A2APartToGenAIPartConverter>(
        update: cloneUpdate,
        fieldName: 'a2aPartConverter',
        currentValue: _a2aPartConverter,
      ),
      a2aClientFactory: cloneFieldValue<A2aClientFactory?>(
        update: cloneUpdate,
        fieldName: 'a2aClientFactory',
        currentValue: _a2aClientFactory,
      ),
      a2aRequestMetaProvider: cloneFieldValue<A2aRequestMetaProvider?>(
        update: cloneUpdate,
        fieldName: 'a2aRequestMetaProvider',
        currentValue: a2aRequestMetaProvider,
      ),
      fullHistoryWhenStateless: cloneFieldValue<bool>(
        update: cloneUpdate,
        fieldName: 'fullHistoryWhenStateless',
        currentValue: fullHistoryWhenStateless,
      ),
      config: cloneFieldValue<A2aRemoteAgentConfig>(
        update: cloneUpdate,
        fieldName: 'config',
        currentValue: config,
      ),
      mode: cloneFieldValue<String?>(
        update: cloneUpdate,
        fieldName: 'mode',
        currentValue: mode,
      ),
      outputSchema: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'outputSchema',
        currentValue: outputSchema,
      ),
      useLegacy: cloneFieldValue<bool>(
        update: cloneUpdate,
        fieldName: 'useLegacy',
        currentValue: useLegacy,
      ),
      forwardSessionIdAsContextId: cloneFieldValue<bool>(
        update: cloneUpdate,
        fieldName: 'forwardSessionIdAsContextId',
        currentValue: forwardSessionIdAsContextId,
      ),
      cardRequestInterceptors: cloneFieldValue<List<Object>?>(
        update: cloneUpdate,
        fieldName: 'cardRequestInterceptors',
        currentValue: cardRequestInterceptors,
      ),
      sharedResolution: shareResolution ? _resolution : null,
      subAgents: <BaseAgent>[],
      beforeAgentCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'beforeAgentCallback',
        currentValue: beforeAgentCallback,
      ),
      afterAgentCallback: cloneObjectFieldValue(
        update: cloneUpdate,
        fieldName: 'afterAgentCallback',
        currentValue: afterAgentCallback,
      ),
    );
    clonedAgent.subAgents = clonedSubAgents;
    relinkClonedSubAgents(clonedAgent);
    return clonedAgent;
  }

  Future<HttpClient> _ensureHttpClient() async {
    if (_httpClient == null) {
      _httpClient = HttpClient()
        ..connectionTimeout = Duration(milliseconds: (timeout * 1000).round());
      _httpClientNeedsCleanup = true;
      final A2aClientFactory? currentFactory = _a2aClientFactory;
      if (currentFactory == null || currentFactory is DefaultA2aClientFactory) {
        _a2aClientFactory = DefaultA2aClientFactory(
          httpClient: _httpClient,
          timeout: currentFactory is DefaultA2aClientFactory
              ? currentFactory.timeout
              : Duration(milliseconds: (timeout * 1000).round()),
          streaming: currentFactory is DefaultA2aClientFactory
              ? currentFactory.streaming
              : null,
          defaultHeaders: currentFactory is DefaultA2aClientFactory
              ? currentFactory.defaultHeaders
              : null,
        );
      }
    }
    _a2aClientFactory ??= DefaultA2aClientFactory(
      httpClient: _httpClient,
      timeout: Duration(milliseconds: (timeout * 1000).round()),
    );
    return _httpClient!;
  }

  Future<AgentCard> _resolveAgentCardFromUrl(String url) async {
    try {
      final Uri? uri = Uri.tryParse(url);
      if (uri == null ||
          !uri.hasScheme ||
          uri.host.isEmpty ||
          (uri.scheme != 'http' && uri.scheme != 'https')) {
        throw ArgumentError('Invalid URL format: $url');
      }
      if (uri.scheme.toLowerCase() != 'https' && !_isLoopbackHost(uri.host)) {
        throw AgentCardResolutionError(
          'Agent card URL must use https, or http on a loopback host: $url',
        );
      }

      final Uri cardUri = (uri.path.isEmpty || uri.path == '/')
          ? uri.replace(path: agentCardWellKnownPath)
          : uri;
      final String body = await _fetchText(cardUri);
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map) {
        throw const FormatException('Agent card JSON must be an object.');
      }
      return AgentCard.fromJson(_toStringObjectMap(decoded));
    } catch (error) {
      if (error is AgentCardResolutionError) {
        rethrow;
      }
      throw AgentCardResolutionError(
        'Failed to resolve AgentCard from URL $url: $error',
      );
    }
  }

  Future<String> _fetchText(Uri uri) async {
    final HttpClient client = await _ensureHttpClient();
    final HttpClientRequest request = await client.getUrl(uri);
    a2aVersionHeaders().forEach(request.headers.set);
    final HttpClientResponse response = await request.close().timeout(
      Duration(milliseconds: (timeout * 1000).round()),
    );
    final String body = await utf8.decoder.bind(response).join();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw A2aClientHttpError(
        'Failed to fetch `$uri`: status ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }
    return body;
  }

  Future<AgentCard> _resolveAgentCardFromFile(String filePath) async {
    try {
      final File file = File(filePath);
      if (!await file.exists()) {
        throw FileSystemException('Agent card file not found', filePath);
      }

      final FileStat stat = await file.stat();
      if (stat.type != FileSystemEntityType.file) {
        throw FileSystemException('Path is not a file', filePath);
      }

      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        throw const FormatException('Agent card JSON must be an object.');
      }

      return AgentCard.fromJson(_toStringObjectMap(decoded));
    } on FormatException catch (error) {
      throw AgentCardResolutionError(
        'Invalid JSON in agent card file $filePath: $error',
      );
    } catch (error) {
      throw AgentCardResolutionError(
        'Failed to resolve AgentCard from file $filePath: $error',
      );
    }
  }

  Future<AgentCard> _resolveAgentCard() async {
    final String? source = _agentCardSource;
    if (source == null || source.isEmpty) {
      throw AgentCardResolutionError('Agent card source is not set.');
    }

    if (source.startsWith('http://') || source.startsWith('https://')) {
      return _resolveAgentCardFromUrl(source);
    }
    return _resolveAgentCardFromFile(source);
  }

  Future<void> _validateAgentCard(AgentCard agentCard) async {
    if (agentCard.url.trim().isEmpty) {
      throw AgentCardResolutionError(
        'Agent card must have a valid URL for RPC communication.',
      );
    }

    final Uri? uri = Uri.tryParse(agentCard.url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      throw AgentCardResolutionError(
        'Invalid RPC URL in agent card: ${agentCard.url}.',
      );
    }

    _validateCardRpcTargets(agentCard);
  }

  void _validateCardRpcTargets(AgentCard agentCard) {
    final String? source = _agentCardSource;
    if (source == null ||
        (!source.startsWith('http://') && !source.startsWith('https://'))) {
      return;
    }

    final (String, String, int?) sourceOrigin;
    try {
      sourceOrigin = _cardTargetOrigin(source);
    } catch (error) {
      throw AgentCardResolutionError(
        'Invalid agent card source URL: $source, error: $error',
      );
    }

    final String cardUrl = agentCard.url;
    final Uri parsedCard = Uri.parse(cardUrl);
    if (parsedCard.scheme.toLowerCase() != 'https' &&
        !_isLoopbackHost(parsedCard.host)) {
      throw AgentCardResolutionError(
        'Agent card RPC URL must use https, or http on a loopback host: '
        '$cardUrl',
      );
    }

    final (String, String, int?) cardOrigin;
    try {
      cardOrigin = _cardTargetOrigin(cardUrl);
    } catch (error) {
      throw AgentCardResolutionError(
        'Invalid RPC URL in agent card: $cardUrl, error: $error',
      );
    }

    if (cardOrigin != sourceOrigin) {
      throw AgentCardResolutionError(
        'Agent card RPC URL must have the same origin as the location the '
        'card was fetched from ($source): $cardUrl',
      );
    }
  }

  Future<void> _ensureResolved() async {
    if (_isResolved && _a2aClient != null) {
      return;
    }

    try {
      final AgentCard resolvedCard = _agentCard ?? await _resolveAgentCard();
      await _validateAgentCard(resolvedCard);
      _agentCard = resolvedCard;

      if (description.isEmpty && _agentCard!.description.isNotEmpty) {
        description = _adoptedCardDescription(
          _agentCard!.description,
          _agentCardSource,
        );
      }

      await _ensureHttpClient();
      _a2aClient ??= _a2aClientFactory!.create(_agentCard!);

      _isResolved = true;
      developer.log(
        'Successfully resolved remote A2A agent `$name`.',
        name: 'adk_dart.remote_a2a_agent',
      );
    } catch (error) {
      developer.log(
        'Failed to resolve remote A2A agent `$name`: $error',
        name: 'adk_dart.remote_a2a_agent',
      );
      throw AgentCardResolutionError(
        'Failed to initialize remote A2A agent $name: $error',
      );
    }
  }

  /// Returns the description used for agent-transfer instructions, resolving
  /// the remote agent card when the local [description] is empty.
  Future<String> getTransferDescription(InvocationContext context) async {
    if (description.isNotEmpty) {
      return description;
    }
    try {
      await _ensureResolved();
      final String cardDesc = _agentCard?.description ?? '';
      if (cardDesc.isNotEmpty) {
        return _adoptedCardDescription(cardDesc, _agentCardSource);
      }
      return description;
    } catch (_) {
      return description;
    }
  }

  A2aMessage? _createA2aRequestForUserFunctionResponse(InvocationContext ctx) {
    if (ctx.session.events.isEmpty ||
        ctx.session.events.last.author != 'user') {
      return null;
    }

    final Event? functionCallEvent = findMatchingFunctionCall(
      ctx.session.events,
    );
    if (functionCallEvent == null) {
      return null;
    }

    Event event = ctx.session.events.last;
    final Map<String?, Set<String>> trustedCallNamesById =
        <String?, Set<String>>{};
    int idLessCalls = 0;
    for (final FunctionCall call in functionCallEvent.getFunctionCalls()) {
      trustedCallNamesById
          .putIfAbsent(call.id, () => <String>{})
          .add(call.name);
      if (call.id == null) {
        idLessCalls += 1;
      }
    }
    final Set<String>? idLessCallNames = trustedCallNamesById[null];
    final bool idLessCallIsAmbiguous =
        idLessCalls > 1 &&
        idLessCallNames != null &&
        !idLessCallNames.every(_humanInputFunctionCallNames.contains);

    event = _sanitizeUserFunctionResponseEvent(
      event,
      trustedCallNamesById,
      idLessCallIsAmbiguous,
    );
    if (event.content == null || event.content!.parts.isEmpty) {
      return null;
    }

    final A2aMessage? message = convertEventToA2aMessage(
      event,
      invocationContext: ctx,
      role: A2aRole.user,
      partConverter: _genaiPartConverter,
    );
    if (message == null) {
      return null;
    }

    final Map<String, dynamic>? metadata = functionCallEvent.customMetadata;
    if (metadata != null) {
      final Object? taskId = metadata['${a2aMetadataPrefix}task_id'];
      final Object? contextId = metadata['${a2aMetadataPrefix}context_id'];
      if (taskId is String && taskId.isNotEmpty) {
        message.taskId = taskId;
      }
      if (contextId is String && contextId.isNotEmpty) {
        message.contextId = contextId;
      }
    }
    return message;
  }

  void _addMockFunctionCall(Event event, A2aTaskState state) {
    final Content? content = event.content;
    if (content == null) {
      return;
    }
    final (
      List<Part> parts,
      Set<String> longRunningIds,
    ) = createMockFunctionCallForRequiredUserInput(
      state,
      List<Part>.from(content.parts),
      Set<String>.from(event.longRunningToolIds ?? const <String>{}),
    );
    event.content = content.copyWith(parts: parts);
    event.longRunningToolIds = longRunningIds.isEmpty ? null : longRunningIds;
  }

  bool _isRemoteResponse(Event event) {
    if (event.author != name) {
      return false;
    }
    final Object? response =
        event.customMetadata?['${a2aMetadataPrefix}response'];
    return _isTruthy(response);
  }

  (List<A2aPart>, String?) _constructMessagePartsFromSession(
    InvocationContext ctx,
  ) {
    final List<A2aPart> messageParts = <A2aPart>[];
    String? contextId;
    final List<Event> eventsToProcess = <Event>[];
    final bool useFullHistory = fullHistoryWhenStateless || mode == 'task';
    final String? taskScope =
        mode == 'task' &&
            ctx.isolationScope != null &&
            ctx.isolationScope!.isNotEmpty
        ? ctx.isolationScope
        : null;
    bool brokeLoop = false;

    for (int i = ctx.session.events.length - 1; i >= 0; i -= 1) {
      final Event event = ctx.session.events[i];
      if (taskScope != null) {
        if (event.isolationScope == taskScope) {
          if (_isRemoteResponse(event)) {
            final Object? remoteContextId =
                event.customMetadata?['${a2aMetadataPrefix}context_id'];
            if (remoteContextId is String && remoteContextId.isNotEmpty) {
              contextId = remoteContextId;
            }
            if (!useFullHistory || contextId != null) {
              brokeLoop = true;
              break;
            }
          }
          eventsToProcess.add(event);
          continue;
        }
        final bool hasTriggerFc = event.getFunctionCalls().any(
          (FunctionCall fc) => fc.id == taskScope,
        );
        if (hasTriggerFc) {
          eventsToProcess.add(event);
          brokeLoop = true;
          break;
        }
        continue;
      }

      if (_isRemoteResponse(event)) {
        final Object? remoteContextId =
            event.customMetadata?['${a2aMetadataPrefix}context_id'];
        if (remoteContextId is String && remoteContextId.isNotEmpty) {
          contextId = remoteContextId;
        }
        if (!useFullHistory || contextId != null) {
          brokeLoop = true;
          break;
        }
      }
      eventsToProcess.add(event);
    }

    if (mode == 'task' && taskScope != null && !brokeLoop) {
      throw ArgumentError(
        "RemoteA2aAgent '$name' in task mode could not find the triggering "
        "FunctionCall for isolation scope '$taskScope' in session history. "
        'Workflow path scopes are not supported.',
      );
    }

    if (forwardSessionIdAsContextId &&
        (contextId == null || contextId.isEmpty) &&
        ctx.session.id.isNotEmpty) {
      contextId = ctx.session.id;
    }

    if (eventsToProcess.isEmpty &&
        taskScope == null &&
        ctx.userContent != null &&
        ctx.userContent!.parts.isNotEmpty) {
      eventsToProcess.add(
        Event(
          invocationId: ctx.invocationId,
          author: 'user',
          branch: ctx.branch,
          content: ctx.userContent,
        ),
      );
    }

    final Set<String> remoteFcIds = <String>{
      for (final Event sessionEvent in ctx.session.events)
        if ((taskScope == null || sessionEvent.isolationScope == taskScope) &&
            sessionEvent.author == name)
          for (final FunctionCall fc in sessionEvent.getFunctionCalls())
            if (fc.id != null) fc.id!,
    };

    for (final Event rawEvent in eventsToProcess.reversed) {
      Event scrubbedEvent = _withoutCredentialParts(rawEvent);
      if (mode == 'task' &&
          taskScope != null &&
          scrubbedEvent.content != null &&
          scrubbedEvent.content!.parts.isNotEmpty) {
        final List<Part> filteredParts = scrubbedEvent.content!.parts
            .where((Part part) {
              final FunctionCall? fc = part.functionCall;
              return fc == null ||
                  fc.id == null ||
                  fc.id == taskScope ||
                  remoteFcIds.contains(fc.id);
            })
            .toList(growable: false);
        if (filteredParts.length != scrubbedEvent.content!.parts.length) {
          scrubbedEvent = scrubbedEvent.copyWith(
            content: scrubbedEvent.content!.copyWith(parts: filteredParts),
          );
        }
      }
      Event? event = scrubbedEvent;
      if (_isOtherAgentReply(name, scrubbedEvent)) {
        event = _presentOtherAgentMessage(scrubbedEvent);
      }
      if (event == null ||
          event.content == null ||
          event.content!.parts.isEmpty) {
        continue;
      }

      for (final Part part in event.content!.parts) {
        final FunctionCall? fc = part.functionCall;
        if (mode == 'task' &&
            taskScope != null &&
            fc != null &&
            fc.id != null &&
            fc.id != taskScope &&
            !remoteFcIds.contains(fc.id)) {
          continue;
        }

        final List<A2aPart> convertedParts = <A2aPart>[];
        final FunctionResponse? fr = part.functionResponse;
        if (fr != null && !remoteFcIds.contains(fr.id)) {
          convertedParts.add(
            A2aPart.text('Tool ${fr.name} returned: ${jsonEncode(fr.response)}'),
          );
        } else {
          final Object? converted = _genaiPartConverter(part);
          if (converted is A2aPart) {
            convertedParts.add(converted);
          } else if (converted is List<A2aPart>) {
            convertedParts.addAll(converted);
          } else if (converted is List) {
            convertedParts.addAll(converted.whereType<A2aPart>());
          }
        }

        if (convertedParts.isEmpty) {
          developer.log(
            'Failed to convert part to A2A format: $part',
            name: 'adk_dart.remote_a2a_agent',
          );
          continue;
        }
        if (scrubbedEvent.author == 'user') {
          for (final A2aPart convertedPart in convertedParts) {
            convertedPart.root.metadata['is_user_input'] = true;
          }
        }
        messageParts.addAll(convertedParts);
      }
    }

    return (messageParts, contextId);
  }

  Future<Event?> _handleA2aResponse(
    Object a2aResponse,
    InvocationContext ctx,
  ) async {
    try {
      if (a2aResponse is A2aClientEvent) {
        final A2aTask task = a2aResponse.$1;
        final A2aEvent? update = a2aResponse.$2;
        late Event event;

        if (update == null) {
          event = convertA2aTaskToEvent(
            task,
            author: name,
            invocationContext: ctx,
            partConverter: _effectiveA2aPartConverter,
          );
          if (isFailedStatus(task.status)) {
            event = markA2aTaskFailedEvent(event);
          }
          if ((task.status.state == A2aTaskState.submitted ||
                  task.status.state == A2aTaskState.working) &&
              event.content != null &&
              event.content!.parts.isNotEmpty) {
            for (final Part part in event.content!.parts) {
              part.thought = true;
            }
          }
          _addMockFunctionCall(event, task.status.state);
        } else if (update is A2aTaskStatusUpdateEvent) {
          final bool failed =
              isFailedStatus(update.status) || isFailedStatus(task.status);
          final bool hasMessageParts =
              update.status.message != null &&
              update.status.message!.parts.isNotEmpty;
          if (failed || hasMessageParts) {
            event = convertA2aStatusUpdateToEvent(
              update,
              author: name,
              invocationContext: ctx,
              partConverter: _effectiveA2aPartConverter,
            );
            if (failed) {
              event = markA2aTaskFailedEvent(event);
              _addMockFunctionCall(event, A2aTaskState.failed);
            } else {
              if ((update.status.state == A2aTaskState.submitted ||
                      update.status.state == A2aTaskState.working) &&
                  event.content != null) {
                for (final Part part in event.content!.parts) {
                  part.thought = true;
                }
              }
              _addMockFunctionCall(event, update.status.state);
            }
          } else if (_taskResponseBoundaryStates.contains(
            update.status.state,
          )) {
            event = Event(
              author: name,
              invocationId: ctx.invocationId,
              branch: ctx.branch,
            );
          } else {
            return null;
          }
        } else if (update is A2aTaskArtifactUpdateEvent) {
          event = convertA2aArtifactUpdateToEvent(
            update,
            author: name,
            invocationContext: ctx,
            partConverter: _effectiveA2aPartConverter,
          );
          final String? eventId = artifactEventId(
            update.artifact.artifactId,
            ctx,
          );
          if (eventId != null) {
            event.id = eventId;
          }
        } else {
          return null;
        }

        event.customMetadata ??= <String, dynamic>{};
        event.customMetadata!['${a2aMetadataPrefix}task_id'] = task.id;
        if (task.contextId.isNotEmpty) {
          event.customMetadata!['${a2aMetadataPrefix}context_id'] =
              task.contextId;
        }
        _stripThoughtPartsWhenUserFacingPresent(event);
        return event;
      }

      if (a2aResponse is A2aMessage) {
        final Event event = convertA2aMessageToEvent(
          a2aResponse,
          author: name,
          invocationContext: ctx,
          partConverter: _effectiveA2aPartConverter,
        );
        event.customMetadata ??= <String, dynamic>{};
        if (a2aResponse.contextId != null &&
            a2aResponse.contextId!.isNotEmpty) {
          event.customMetadata!['${a2aMetadataPrefix}context_id'] =
              a2aResponse.contextId;
        }
        _stripThoughtPartsWhenUserFacingPresent(event);
        return event;
      }

      return _createClientErrorEvent(
        ctx: ctx,
        agentName: name,
        errorMessage: 'Unknown A2A response type',
      );
    } on A2aClientError catch (error) {
      developer.log(
        'Failed to handle A2A response: $error',
        name: 'adk_dart.remote_a2a_agent',
      );
      return _createClientErrorEvent(
        ctx: ctx,
        agentName: name,
        errorMessage: 'Failed to process A2A response: $error',
      );
    }
  }

  Future<A2aBeforeRequestResult> _executeBeforeRequestInterceptors(
    InvocationContext context,
    A2aMessage request,
    A2aRequestParametersConfig parameters,
  ) async {
    final List<A2aRequestInterceptor> interceptors = <A2aRequestInterceptor>[
      ...?config.requestInterceptors,
      if (!useLegacy)
        A2aRequestInterceptor(
          beforeRequest: (
            InvocationContext _,
            A2aMessage a2aRequest,
            A2aRequestParametersConfig params,
          ) {
            params.clientCallContext ??= A2aClientCallContext();
            injectNewIntegrationExtensionIntoContext(params.clientCallContext!);
            return A2aBeforeRequestResult.request(
              a2aRequest,
              parameters: params,
            );
          },
        ),
    ];
    if (interceptors.isEmpty) {
      return A2aBeforeRequestResult.request(request, parameters: parameters);
    }

    A2aMessage currentRequest = request;
    A2aRequestParametersConfig currentParameters = parameters;
    for (final A2aRequestInterceptor interceptor in interceptors) {
      final A2aBeforeRequestInterceptor? beforeRequest =
          interceptor.beforeRequest;
      if (beforeRequest == null) {
        continue;
      }
      final A2aBeforeRequestResult result =
          await Future<A2aBeforeRequestResult>.value(
            beforeRequest(context, currentRequest, currentParameters),
          );
      currentParameters = result.parameters;
      if (result.event != null) {
        return A2aBeforeRequestResult.event(
          result.event!,
          parameters: currentParameters,
        );
      }
      if (result.request != null) {
        currentRequest = result.request!;
      }
    }
    return A2aBeforeRequestResult.request(
      currentRequest,
      parameters: currentParameters,
    );
  }

  Future<Event?> _executeAfterRequestInterceptors(
    InvocationContext context,
    Object a2aResponse,
    Event event,
  ) async {
    final List<A2aRequestInterceptor>? interceptors =
        config.requestInterceptors;
    if (interceptors == null || interceptors.isEmpty) {
      return event;
    }

    Event? current = event;
    for (final A2aRequestInterceptor interceptor in interceptors.reversed) {
      final A2aAfterRequestInterceptor? afterRequest = interceptor.afterRequest;
      if (afterRequest == null || current == null) {
        continue;
      }
      current = await Future<Event?>.value(
        afterRequest(context, a2aResponse, current),
      );
      if (current == null) {
        return null;
      }
    }
    return current;
  }

  /// Sends current conversation context to the remote A2A endpoint.
  @override
  Stream<Event> runAsyncImpl(InvocationContext ctx) async* {
    bool shouldReleaseTaskControl = false;
    bool exitedNormally = false;
    String? taskErrorMessage;
    A2aMessage? a2aRequest;

    try {
      try {
        await _ensureResolved();
      } catch (error) {
        taskErrorMessage = 'Failed to initialize remote A2A agent: $error';
        shouldReleaseTaskControl = true;
        yield _createClientErrorEvent(
          ctx: ctx,
          agentName: name,
          errorMessage: taskErrorMessage,
        );
        exitedNormally = true;
        return;
      }

      a2aRequest = _createA2aRequestForUserFunctionResponse(ctx);
      if (a2aRequest == null) {
        final (List<A2aPart> messageParts, String? contextId) =
            _constructMessagePartsFromSession(ctx);
        if (messageParts.isEmpty) {
          developer.log(
            'No parts to send to remote A2A agent. Emitting empty event.',
            name: 'adk_dart.remote_a2a_agent',
          );
          taskErrorMessage = 'No parts to send to remote A2A agent.';
          shouldReleaseTaskControl = true;
          yield Event(
            author: name,
            content: Content(),
            invocationId: ctx.invocationId,
            branch: ctx.branch,
          );
          exitedNormally = true;
          return;
        }

        a2aRequest = A2aMessage(
          messageId: _newMessageId(),
          parts: messageParts,
          role: A2aRole.user,
          contextId: contextId,
        );
      }

      final A2aMessage requestForLog = a2aRequest;
      assert(() {
        developer.log(
          buildA2aRequestLog(requestForLog),
          name: 'adk_dart.remote_a2a_agent',
        );
        return true;
      }());

      try {
        final A2aBeforeRequestResult beforeRequestResult =
            await _executeBeforeRequestInterceptors(
              ctx,
              a2aRequest,
              A2aRequestParametersConfig(
                clientCallContext: A2aClientCallContext(
                  state: Map<String, Object?>.from(ctx.session.state),
                ),
              ),
            );
        if (beforeRequestResult.event != null) {
          taskErrorMessage = 'Request intercepted';
          shouldReleaseTaskControl = true;
          yield beforeRequestResult.event!;
          exitedNormally = true;
          return;
        }

        a2aRequest = beforeRequestResult.request!;
        final A2aRequestParametersConfig parameters =
            beforeRequestResult.parameters;
        if (a2aRequestMetaProvider != null) {
          parameters.requestMetadata = a2aRequestMetaProvider!(ctx, a2aRequest);
        }
        if (!useLegacy) {
          parameters.clientCallContext ??= A2aClientCallContext();
          final Map<String, String>? defaultHeaders =
              _a2aClient is HttpA2aClient
              ? (_a2aClient! as HttpA2aClient)._defaultHeaders
              : (_a2aClientFactory is DefaultA2aClientFactory
                    ? (_a2aClientFactory! as DefaultA2aClientFactory)
                          .defaultHeaders
                    : null);
          mergeExtensionIntoServiceParameters(
            parameters.clientCallContext!,
            defaultHeaders: defaultHeaders,
          );
        }

        A2aTask? lastTask;
        bool outputPromoted = false;
        await for (final Object a2aResponse in _a2aClient!.sendMessage(
          request: a2aRequest,
          requestMetadata: parameters.requestMetadata,
          context: parameters.clientCallContext,
        )) {
          assert(() {
            developer.log(
              buildA2aResponseLog(_responseForLog(a2aResponse)),
              name: 'adk_dart.remote_a2a_agent',
            );
            return true;
          }());

          A2aTask? task;
          if (a2aResponse is A2aClientEvent) {
            task = a2aResponse.$1;
            lastTask = task;
          } else {
            lastTask = null;
          }

          Event? event = await _handleA2aResponse(a2aResponse, ctx);
          if (event == null) {
            continue;
          }
          event = await _executeAfterRequestInterceptors(
            ctx,
            a2aResponse,
            event,
          );
          if (event == null) {
            continue;
          }

          event.customMetadata ??= <String, dynamic>{};
          event.customMetadata!['${a2aMetadataPrefix}request'] = _pruneNulls(
            _a2aMessageToJson(a2aRequest),
          );

          if (a2aResponse is A2aClientEvent) {
            final A2aEvent? updateEvent = a2aResponse.$2;
            event.customMetadata!['${a2aMetadataPrefix}response'] = _pruneNulls(
              _a2aTaskToJson(
                a2aResponse.$1,
                statusOverride: updateEvent is A2aTaskStatusUpdateEvent
                    ? updateEvent.status
                    : null,
              ),
            );
          } else if (a2aResponse is A2aMessage) {
            event.customMetadata!['${a2aMetadataPrefix}response'] = _pruneNulls(
              _a2aMessageToJson(a2aResponse),
            );
          }

          if (ctx.nodePath != null && ctx.nodePath!.isNotEmpty) {
            if (event.nodeInfo.isEmpty) {
              event.nodeInfo = NodeInfo(path: ctx.nodePath!);
            }
            if (mode != 'task' &&
                !outputPromoted &&
                promoteResponseToOutput(event, ctx.nodePath)) {
              outputPromoted = true;
            }
          }

          if (mode == 'task' && isFinishTaskTerminalFr(event)) {
            if (_isFinishTaskErrorEvent(event)) {
              event.errorMessage ??=
                  'Remote A2A task failed: $finishTaskErrorResult';
            } else if (event.errorMessage == null) {
              final Map<String, dynamic>? args = _findFinishTaskArgsFromHistory(
                ctx.session,
                isolationScope: ctx.isolationScope,
                completedFrEvent: event,
              );
              if (args != null) {
                final String? wrapperKey = getOutputWrapperKey(outputSchema);
                if (wrapperKey != null && args.containsKey(wrapperKey)) {
                  event.output = args[wrapperKey];
                } else {
                  event.output = args;
                }
              } else {
                String textOut = '';
                final bool isSuccessFinish = event.getFunctionResponses().any(
                  (FunctionResponse fr) =>
                      fr.name == finishTaskToolName &&
                      fr.response['result'] == finishTaskSuccessResult,
                );
                if (isSuccessFinish) {
                  textOut =
                      extractTextFromContent(event.content, separator: '') ??
                      '';
                }
                if (textOut.isNotEmpty && outputSchema == null) {
                  event.output = <String, Object?>{
                    finishTaskDefaultWrapperKey: textOut,
                  };
                } else if (textOut.isNotEmpty &&
                    _schemaExpectsStr(outputSchema)) {
                  event.output = textOut;
                } else {
                  event.output = <String, Object?>{};
                  developer.log(
                    "Could not find finish_task arguments for isolation scope "
                    "'${ctx.isolationScope}'. Completing the task with an empty output.",
                    name: 'adk_dart.remote_a2a_agent',
                  );
                }
              }
            }
            yield event;
            shouldReleaseTaskControl = true;
            exitedNormally = true;
            return;
          }

          yield event;

          if (mode == 'task' &&
              task != null &&
              (task.status.state == A2aTaskState.failed ||
                  task.status.state == A2aTaskState.canceled)) {
            final bool isCancel = task.status.state == A2aTaskState.canceled;
            final String errorText = isCancel
                ? 'Task canceled'
                : (_textFromEventContent(event.content) ?? 'Unknown error');
            final (
              Event errorEvent,
              Event failureEvent,
            ) = _createTaskFailureEvents(
              errorText: errorText,
              ctx: ctx,
              agentName: name,
              taskId: task.id,
              a2aRequest: a2aRequest,
            );
            yield errorEvent;
            yield failureEvent;
            shouldReleaseTaskControl = true;
            exitedNormally = true;
            return;
          }
        }

        if (lastTask != null &&
            _unfinishedTaskStates.contains(lastTask.status.state)) {
          taskErrorMessage =
              'A2A response stream ended before task ${lastTask.id} reached a '
              'terminal state.';
          shouldReleaseTaskControl = true;
          yield _createClientErrorEvent(
            ctx: ctx,
            agentName: name,
            errorMessage: taskErrorMessage,
            a2aRequest: a2aRequest,
          );
        }
      } on A2aClientHttpError catch (error) {
        final String message = 'A2A request failed: $error';
        taskErrorMessage = message;
        shouldReleaseTaskControl = true;
        yield _createClientErrorEvent(
          ctx: ctx,
          agentName: name,
          errorMessage: message,
          a2aRequest: a2aRequest,
          extraMetadata: <String, Object?>{
            '${a2aMetadataPrefix}status_code': '${error.statusCode ?? ''}',
          },
        );
      } catch (error) {
        final String message = 'A2A request failed: $error';
        taskErrorMessage = message;
        shouldReleaseTaskControl = true;
        yield _createClientErrorEvent(
          ctx: ctx,
          agentName: name,
          errorMessage: message,
          a2aRequest: a2aRequest,
        );
      }
      exitedNormally = true;
    } on Object catch (_) {
      // Unwinding on close, cancellation, or an error must not yield release
      // events or mark the agent ended.
      shouldReleaseTaskControl = false;
      rethrow;
    } finally {
      if (mode == 'task' && exitedNormally && shouldReleaseTaskControl) {
        if (taskErrorMessage != null) {
          yield _createFinishTaskEvent(
            ctx: ctx,
            agentName: name,
            errorMessage: taskErrorMessage,
            isError: true,
          );
        }
        ctx.setAgentState(name, endOfAgent: true);
        yield createAgentStateEvent(ctx);
      }
    }
  }

  void _stripThoughtPartsWhenUserFacingPresent(Event event) {
    final Content? content = event.content;
    if (content == null || content.parts.isEmpty) {
      return;
    }
    final List<Part> nonThoughtParts = content.parts
        .where((Part p) => !p.thought)
        .toList(growable: false);
    if (nonThoughtParts.isNotEmpty &&
        nonThoughtParts.length != content.parts.length) {
      event.content = content.copyWith(parts: nonThoughtParts);
    }
  }

  /// Live mode is not supported on remote A2A agents.
  @override
  Stream<Event> runLiveImpl(InvocationContext context) {
    throw UnsupportedError('runLive is not supported for RemoteA2aAgent.');
  }

  /// Closes owned HTTP resources created by this agent.
  Future<void> cleanup() async {
    if (!_httpClientNeedsCleanup) {
      return;
    }
    final HttpClient? client = _httpClient;
    _httpClient = null;
    _a2aClient = null;
    _isResolved = false;
    if (_resolution.a2aClientFactoryNeedsCleanup) {
      _a2aClientFactory = null;
    }
    if (client != null) {
      try {
        client.close(force: true);
      } catch (error) {
        developer.log(
          'Failed to close HTTP client for agent `$name`: $error',
          name: 'adk_dart.remote_a2a_agent',
        );
      }
    }
  }
}

Object _responseForLog(Object response) {
  if (response is A2aClientEvent) {
    return response.$1;
  }
  return response;
}

bool _isFinishTaskErrorEvent(Event event) {
  for (final FunctionResponse fr in event.getFunctionResponses()) {
    if (fr.name == finishTaskToolName &&
        fr.response['result'] == finishTaskErrorResult) {
      return true;
    }
  }
  return false;
}

/// Searches [session] events (and [completedFrEvent] metadata history) for the
/// latest `finish_task` function call and returns its arguments.
Map<String, dynamic>? findFinishTaskArgsFromHistory(
  Session session, {
  String? isolationScope,
  Event? completedFrEvent,
}) => _findFinishTaskArgsFromHistory(
  session,
  isolationScope: isolationScope,
  completedFrEvent: completedFrEvent,
);

Map<String, dynamic>? _findFinishTaskArgsFromHistory(
  Session session, {
  String? isolationScope,
  Event? completedFrEvent,
}) {
  String? matchingFcId;
  if (completedFrEvent != null) {
    final List<FunctionResponse> responses =
        completedFrEvent.getFunctionResponses();
    for (int i = responses.length - 1; i >= 0; i -= 1) {
      final FunctionResponse fr = responses[i];
      if (fr.name == finishTaskToolName) {
        matchingFcId = fr.id;
        break;
      }
    }
  }

  Map<String, dynamic>? argsFrom(Event event) {
    final List<FunctionCall> calls = event.getFunctionCalls();
    for (int i = calls.length - 1; i >= 0; i -= 1) {
      final FunctionCall fc = calls[i];
      if (fc.name != finishTaskToolName) {
        continue;
      }
      if (matchingFcId == null || fc.id == matchingFcId) {
        return Map<String, dynamic>.from(fc.args);
      }
    }
    // In unary (non-streaming) A2A responses, convertA2aTaskToEvent populates
    // event.content from task.artifacts (the terminal finish_task FR) while
    // the finish_task FC remains in task.history inside customMetadata.
    final Map<String, dynamic>? customMetadata = event.customMetadata;
    final Object? a2aResponse = customMetadata == null
        ? null
        : customMetadata['${a2aMetadataPrefix}response'];
    final Object? history = a2aResponse is Map ? a2aResponse['history'] : null;
    if (history is List) {
      for (int mIdx = history.length - 1; mIdx >= 0; mIdx -= 1) {
        final Object? message = history[mIdx];
        if (message is! Map) {
          continue;
        }
        final Object? parts = message['parts'];
        if (parts is! List) {
          continue;
        }
        for (int pIdx = parts.length - 1; pIdx >= 0; pIdx -= 1) {
          final Object? part = parts[pIdx];
          if (part is! Map) {
            continue;
          }
          final Object? data = part['data'];
          if (data is Map &&
              data['name'] == finishTaskToolName &&
              data.containsKey('args') &&
              (matchingFcId == null || data['id'] == matchingFcId)) {
            final Object? rawArgs = data['args'];
            return rawArgs is Map
                ? Map<String, dynamic>.from(rawArgs)
                : <String, dynamic>{};
          }
        }
      }
    }
    return null;
  }

  if (completedFrEvent != null) {
    final Map<String, dynamic>? args = argsFrom(completedFrEvent);
    if (args != null) {
      return args;
    }
  }

  for (int i = session.events.length - 1; i >= 0; i -= 1) {
    final Event event = session.events[i];
    if (isolationScope != null &&
        isolationScope.isNotEmpty &&
        event.isolationScope != isolationScope) {
      continue;
    }
    final Map<String, dynamic>? args = argsFrom(event);
    if (args != null) {
      return args;
    }
  }
  return null;
}

String? _textFromEventContent(Content? content) {
  if (content == null || content.parts.isEmpty) {
    return null;
  }
  final List<String> texts = <String>[
    for (final Part part in content.parts)
      if (part.text != null && part.text!.isNotEmpty) part.text!,
  ];
  return texts.isEmpty ? null : texts.join('\n');
}

Event _createFinishTaskEvent({
  required InvocationContext ctx,
  required String agentName,
  Object? output,
  String? errorMessage,
  bool isError = false,
}) {
  return Event(
    author: agentName,
    invocationId: ctx.invocationId,
    branch: ctx.branch,
    isolationScope: ctx.isolationScope,
    errorMessage: errorMessage,
    content: Content(
      role: 'user',
      parts: <Part>[
        Part.fromFunctionResponse(
          name: finishTaskToolName,
          response: <String, dynamic>{
            'result': isError ? finishTaskErrorResult : finishTaskSuccessResult,
          },
        ),
      ],
    ),
    output: output,
  );
}

(Event, Event) _createTaskFailureEvents({
  required String errorText,
  required InvocationContext ctx,
  required String agentName,
  required String taskId,
  A2aMessage? a2aRequest,
}) {
  final String errorMessage = 'Remote A2A task failed: $errorText';
  final Map<String, dynamic> errorEventMetadata = <String, dynamic>{
    '${a2aMetadataPrefix}error': errorMessage,
    '${a2aMetadataPrefix}task_id': taskId,
    if (a2aRequest != null)
      '${a2aMetadataPrefix}request': _pruneNulls(
        _a2aMessageToJson(a2aRequest),
      ),
  };
  final Event errorEvent = Event(
    author: agentName,
    invocationId: ctx.invocationId,
    branch: ctx.branch,
    isolationScope: ctx.isolationScope,
    errorMessage: errorMessage,
    customMetadata: errorEventMetadata,
  );
  final Event finishEvent = _createFinishTaskEvent(
    ctx: ctx,
    agentName: agentName,
    errorMessage: errorMessage,
    isError: true,
  );
  return (errorEvent, finishEvent);
}

bool _isOtherAgentReply(String currentAgentName, Event event) {
  return currentAgentName.isNotEmpty &&
      event.author != currentAgentName &&
      event.author != 'user';
}

Event? _presentOtherAgentMessage(Event event) {
  final Content? original = event.content;
  if (original == null || original.parts.isEmpty) {
    return event;
  }

  final Content content = Content(
    role: 'user',
    parts: <Part>[Part.text('For context:')],
  );
  for (final Part part in original.parts) {
    if (part.thought) {
      continue;
    }
    if (part.text != null && part.text!.trim().isNotEmpty) {
      content.parts.add(Part.text('[${event.author}] said: ${part.text}'));
      continue;
    }
    if (part.functionCall != null) {
      content.parts.add(
        Part.text(
          '[${event.author}] called tool `${part.functionCall!.name}` with '
          'parameters: ${part.functionCall!.args}',
        ),
      );
      continue;
    }
    if (part.functionResponse != null) {
      content.parts.add(
        Part.text(
          '[${event.author}] `${part.functionResponse!.name}` tool returned '
          'result: ${part.functionResponse!.response}',
        ),
      );
      continue;
    }
    if (part.codeExecutionResult != null) {
      content.parts.add(
        Part.text('[${event.author}] code execution result was provided.'),
      );
    }
  }

  if (content.parts.length == 1) {
    return null;
  }

  return Event(
    timestamp: event.timestamp,
    invocationId: event.invocationId,
    author: 'user',
    branch: event.branch,
    content: content,
  );
}

bool _isTruthy(Object? value) {
  if (value == null) {
    return false;
  }
  if (value is bool) {
    return value;
  }
  if (value is num) {
    return value != 0;
  }
  if (value is String) {
    return value.isNotEmpty;
  }
  if (value is Iterable) {
    return value.isNotEmpty;
  }
  if (value is Map) {
    return value.isNotEmpty;
  }
  return true;
}

String _newMessageId() {
  return 'a2a_msg_${newUuid()}';
}

Map<String, Object?> _a2aMessageToJson(A2aMessage? message) {
  if (message == null) {
    return <String, Object?>{};
  }
  return <String, Object?>{
    'message_id': message.messageId,
    'role': message.role.name,
    'parts': message.parts.map(_a2aPartToJson).toList(growable: false),
    'task_id': message.taskId,
    'context_id': message.contextId,
    'metadata': message.metadata.isEmpty
        ? null
        : _toStringObjectMap(message.metadata),
  };
}

Map<String, Object?> _a2aTaskToJson(
  A2aTask task, {
  A2aTaskStatus? statusOverride,
}) {
  return <String, Object?>{
    'id': task.id,
    'context_id': task.contextId,
    'status': _a2aTaskStatusToJson(statusOverride ?? task.status),
    'history': task.history.map(_a2aMessageToJson).toList(growable: false),
    'artifacts': task.artifacts.map(_a2aArtifactToJson).toList(growable: false),
    'metadata': task.metadata.isEmpty
        ? null
        : _toStringObjectMap(task.metadata),
  };
}

Map<String, Object?> _a2aTaskStatusToJson(A2aTaskStatus status) {
  return <String, Object?>{
    'state': status.state.name,
    'timestamp': status.timestamp,
    'message': status.message == null
        ? null
        : _a2aMessageToJson(status.message!),
  };
}

Map<String, Object?> _a2aArtifactToJson(A2aArtifact artifact) {
  return <String, Object?>{
    'artifact_id': artifact.artifactId,
    'parts': artifact.parts.map(_a2aPartToJson).toList(growable: false),
  };
}

Map<String, Object?> _a2aPartToJson(A2aPart part) {
  final A2aPartRoot root = part.root;
  if (root is A2aTextPart) {
    return <String, Object?>{
      'kind': 'text',
      'text': root.text,
      'metadata': root.metadata.isEmpty
          ? null
          : _toStringObjectMap(root.metadata),
    };
  }
  if (root is A2aDataPart) {
    return <String, Object?>{
      'kind': 'data',
      'data': _toStringObjectMap(root.data),
      'metadata': root.metadata.isEmpty
          ? null
          : _toStringObjectMap(root.metadata),
    };
  }
  if (root is A2aFilePart) {
    return <String, Object?>{
      'kind': 'file',
      'file': _a2aFileToJson(root.file),
      'metadata': root.metadata.isEmpty
          ? null
          : _toStringObjectMap(root.metadata),
    };
  }
  return <String, Object?>{
    'kind': root.runtimeType.toString(),
    'metadata': root.metadata.isEmpty
        ? null
        : _toStringObjectMap(root.metadata),
  };
}

Map<String, Object?> _a2aFileToJson(A2aFile file) {
  if (file is A2aFileWithUri) {
    return <String, Object?>{'uri': file.uri, 'mime_type': file.mimeType};
  }
  if (file is A2aFileWithBytes) {
    return <String, Object?>{'bytes': file.bytes, 'mime_type': file.mimeType};
  }
  return <String, Object?>{'mime_type': file.mimeType};
}

Map<String, Object?> _toStringObjectMap(Map value) {
  final Map<String, Object?> result = <String, Object?>{};
  value.forEach((Object? key, Object? value) {
    result['$key'] = _normalizeJsonValue(value);
  });
  return result;
}

Object? _normalizeJsonValue(Object? value) {
  if (value is Map) {
    return _toStringObjectMap(value);
  }
  if (value is List) {
    return value.map(_normalizeJsonValue).toList(growable: false);
  }
  if (value is num || value is bool || value is String || value == null) {
    return value;
  }
  return '$value';
}

Object? _pruneNulls(Object? value) {
  if (value is Map) {
    final Map<String, Object?> result = <String, Object?>{};
    value.forEach((Object? key, Object? innerValue) {
      final Object? normalized = _pruneNulls(innerValue);
      if (normalized != null) {
        result['$key'] = normalized;
      }
    });
    return result;
  }

  if (value is List) {
    final List<Object?> out = <Object?>[];
    for (final Object? item in value) {
      final Object? normalized = _pruneNulls(item);
      if (normalized != null) {
        out.add(normalized);
      }
    }
    return out;
  }

  return value;
}
