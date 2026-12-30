/// Request, card, and execution interceptors for A2A agents and executors.
library;

import 'dart:async';

import '../agents/invocation_context.dart';
import '../artifacts/base_artifact_service.dart';
import '../events/event.dart';
import '../runners/runner.dart';
import '../types/content.dart';
import 'converters/part_converter.dart';
import 'protocol.dart';

/// Standard HTTP header used to advertise A2A extensions on v0.3 peers.
const String a2aHttpExtensionHeader = 'X-A2A-Extensions';

/// Standard HTTP header used to advertise A2A extensions on v1.x peers.
const String a2aV1HttpExtensionHeader = 'A2A-Extensions';

/// URI identifying the ADK A2A integration extension.
const String newA2aAdkIntegrationExtension =
    'https://google.github.io/adk-docs/a2a/a2a-extension/';

/// Mutable call context passed to A2A client transports.
class A2aClientCallContext {
  /// Creates an [A2aClientCallContext].
  A2aClientCallContext({
    Map<String, Object?>? state,
    Map<String, String>? serviceParameters,
  }) : state = state ?? <String, Object?>{},
       serviceParameters = serviceParameters ?? <String, String>{};

  /// Arbitrary transport state (such as `http_kwargs`).
  Map<String, Object?> state;

  /// Transport-level service parameters mapped to HTTP headers or metadata.
  Map<String, String> serviceParameters;
}

/// Parameters configuration passed through A2A request interceptors.
class ParametersConfig {
  /// Creates a [ParametersConfig].
  ParametersConfig({
    this.clientCallContext,
    Map<String, Object?>? requestMetadata,
  }) : requestMetadata = requestMetadata ?? <String, Object?>{};

  /// Optional client call context holding HTTP headers and transport options.
  A2aClientCallContext? clientCallContext;

  /// Metadata dictionary attached to the outgoing A2A request.
  final Map<String, Object?> requestMetadata;
}

/// Configuration for fetching an A2A agent card.
class A2aCardRequestConfig {
  /// Creates an [A2aCardRequestConfig].
  A2aCardRequestConfig({
    this.url,
    Map<String, String>? headers,
    this.timeout,
  }) : headers = headers ?? <String, String>{};

  /// Optional override URL for fetching the agent card.
  String? url;

  /// HTTP headers sent when requesting the agent card.
  final Map<String, String> headers;

  /// Optional request timeout.
  Duration? timeout;
}

/// Interceptor invoked before/after fetching an A2A agent card.
class CardRequestInterceptor {
  /// Creates a [CardRequestInterceptor].
  const CardRequestInterceptor({
    this.beforeRequest,
    this.afterRequest,
  });

  /// Callback invoked before requesting the agent card.
  final FutureOr<A2aCardRequestConfig> Function(A2aCardRequestConfig config)?
  beforeRequest;

  /// Callback invoked after receiving the agent card.
  final FutureOr<AgentCard> Function(AgentCard card)? afterRequest;
}

/// Interceptor invoked before/after sending an A2A message request.
///
/// ```dart
/// final interceptor = newIntegrationExtensionInterceptor;
/// ```
class RequestInterceptor {
  /// Creates a [RequestInterceptor].
  const RequestInterceptor({
    this.beforeRequest,
    this.afterRequest,
  });

  /// Callback invoked before sending an [A2aMessage].
  ///
  /// Returns a record of `(messageOrShortCircuitEvent, updatedParams)`.
  final FutureOr<(Object, ParametersConfig)> Function(
    InvocationContext context,
    A2aMessage a2aRequest,
    ParametersConfig params,
  )?
  beforeRequest;

  /// Callback invoked after receiving an A2A response event.
  final FutureOr<Event?> Function(
    InvocationContext context,
    Object a2aResponse,
    Event? adkEvent,
  )?
  afterRequest;
}

/// Execution context exposed to [ExecuteInterceptor] callbacks.
class ExecutorContext {
  /// Creates an [ExecutorContext].
  const ExecutorContext({
    required this.appName,
    required this.userId,
    required this.sessionId,
    required this.runner,
  });

  /// Active application name.
  final String appName;

  /// Active user ID.
  final String userId;

  /// Active session ID.
  final String sessionId;

  /// Runner executing the ADK agent.
  final Runner runner;
}

/// Interceptor invoked around A2A agent executor event emission.
class ExecuteInterceptor {
  /// Creates an [ExecuteInterceptor].
  const ExecuteInterceptor({
    this.beforeAgent,
    this.afterEvent,
    this.afterAgent,
  });

  /// Optional callback invoked before agent execution starts.
  final FutureOr<A2aRequestContext> Function(A2aRequestContext context)?
  beforeAgent;

  /// Optional callback invoked after each ADK event is converted to an A2A event.
  ///
  /// May return `null`, a single [A2aEvent], or a `List<A2aEvent>` / `List<Object>`.
  final FutureOr<Object?> Function(
    ExecutorContext context,
    A2aEvent a2aEvent,
    Event adkEvent,
  )?
  afterEvent;

  /// Optional callback invoked before emitting the final status update event.
  final FutureOr<A2aTaskStatusUpdateEvent> Function(
    ExecutorContext context,
    A2aTaskStatusUpdateEvent finalEvent,
  )?
  afterAgent;
}

/// Extracts non-empty string values for [headerName] from a header mapping.
List<String> extractExtensionHeaderValues(Object? headers, String headerName) {
  if (headers is! Map) {
    return const <String>[];
  }
  final String targetLower = headerName.toLowerCase();
  final List<String> values = <String>[];
  headers.forEach((Object? key, Object? value) {
    if (key is! String || key.toLowerCase() != targetLower) {
      return;
    }
    if (value is String && value.isNotEmpty) {
      values.add(value);
    } else if (value is Iterable) {
      for (final Object? item in value) {
        if (item is String && item.isNotEmpty) {
          values.add(item);
        }
      }
    }
  });
  return values;
}

List<String> _splitExtensionUris(Iterable<String> values) {
  final Set<String> unique = <String>{};
  for (final String value in values) {
    for (final String part in value.split(',')) {
      final String trimmed = part.trim();
      if (trimmed.isNotEmpty) {
        unique.add(trimmed);
      }
    }
  }
  return unique.toList();
}

bool _hasHeaderCaseInsensitive(Map<String, String> headers, String name) {
  final String targetLower = name.toLowerCase();
  for (final String key in headers.keys) {
    if (key.toLowerCase() == targetLower) {
      return true;
    }
  }
  return false;
}

List<String> _legacyStateExtensionValues(
  Map<String, Object?> state,
  String headerName,
) {
  final Object? rawHttpKwargs = state['http_kwargs'];
  if (rawHttpKwargs is! Map) {
    return const <String>[];
  }
  return extractExtensionHeaderValues(rawHttpKwargs['headers'], headerName);
}

/// Returns a copy of [headers] with extension URIs merged under [headerName].
///
/// Existing keys matching [headerName] case-insensitively are combined and
/// replaced by a single [headerName] entry containing deduplicated URIs in
/// `[prependUris, existing, extraUris]` order.
Map<String, String> mergeExtensionHeaders(
  Map<String, String>? headers,
  Iterable<String> extraUris, {
  required String headerName,
  Iterable<String> prependUris = const <String>[],
}) {
  final Map<String, String> merged = <String, String>{};
  final List<String> existingValues = <String>[];
  final String targetLower = headerName.toLowerCase();
  if (headers != null) {
    headers.forEach((String key, String value) {
      if (key.toLowerCase() == targetLower) {
        if (value.isNotEmpty) {
          existingValues.add(value);
        }
      } else {
        merged[key] = value;
      }
    });
  }
  final List<String> uris = _splitExtensionUris(<String>[
    ...prependUris,
    ...existingValues,
    ...extraUris,
  ]);
  if (uris.isNotEmpty) {
    merged[headerName] = uris.join(',');
  }
  return merged;
}

/// Writes the ADK integration extension header into [clientCallContext]'s
/// `state['http_kwargs']['headers']` without mutating caller-owned maps.
void injectNewIntegrationExtensionIntoContext(
  A2aClientCallContext clientCallContext, {
  String headerName = a2aV1HttpExtensionHeader,
}) {
  final Map<String, Object?> state = Map<String, Object?>.from(
    clientCallContext.state,
  );
  final Object? rawHttpKwargs = state['http_kwargs'];
  final Map<String, Object?> httpKwargs = rawHttpKwargs is Map
      ? Map<String, Object?>.from(rawHttpKwargs)
      : <String, Object?>{};
  final Object? rawHeaders = httpKwargs['headers'];
  final Map<String, String>? headers = rawHeaders is Map
      ? rawHeaders.map((Object? k, Object? v) => MapEntry('$k', '$v'))
      : null;
  httpKwargs['headers'] = mergeExtensionHeaders(
    headers,
    const <String>[newA2aAdkIntegrationExtension],
    headerName: headerName,
  );
  state['http_kwargs'] = httpKwargs;
  clientCallContext.state = state;
}

/// Merges the ADK new-integration extension URI into
/// `clientCallContext.serviceParameters` without mutating prior maps.
///
/// Combines default headers, existing `serviceParameters`, and any extension
/// URIs set in `state['http_kwargs']['headers']` under [headerName] (defaulting
/// to `A2A-Extensions`), while preserving and updating legacy
/// `X-A2A-Extensions` headers when already present.
void mergeExtensionIntoServiceParameters(
  A2aClientCallContext clientCallContext, {
  Map<String, String>? defaultHeaders,
  String headerName = a2aV1HttpExtensionHeader,
}) {
  final Map<String, Object?> state = clientCallContext.state;
  Map<String, String> serviceParameters = mergeExtensionHeaders(
    clientCallContext.serviceParameters,
    <String>[
      ..._legacyStateExtensionValues(state, headerName),
      newA2aAdkIntegrationExtension,
    ],
    headerName: headerName,
    prependUris: extractExtensionHeaderValues(defaultHeaders, headerName),
  );

  if (headerName.toLowerCase() != a2aHttpExtensionHeader.toLowerCase()) {
    List<String> legacyXUris = _legacyStateExtensionValues(
      state,
      a2aHttpExtensionHeader,
    );
    final bool hasLegacyX = _hasHeaderCaseInsensitive(
      serviceParameters,
      a2aHttpExtensionHeader,
    );
    if (legacyXUris.isEmpty && !hasLegacyX) {
      legacyXUris = extractExtensionHeaderValues(
        defaultHeaders,
        a2aHttpExtensionHeader,
      );
    }
    if (legacyXUris.isNotEmpty || hasLegacyX) {
      serviceParameters = mergeExtensionHeaders(
        serviceParameters,
        const <String>[newA2aAdkIntegrationExtension],
        headerName: a2aHttpExtensionHeader,
        prependUris: legacyXUris,
      );
    }
  }

  clientCallContext.serviceParameters = serviceParameters;
}

Future<(Object, ParametersConfig)> _injectIntegrationExtensionBeforeRequest(
  InvocationContext _,
  A2aMessage a2aRequest,
  ParametersConfig params,
) async {
  params.clientCallContext ??= A2aClientCallContext();
  injectNewIntegrationExtensionIntoContext(params.clientCallContext!);
  return (a2aRequest, params);
}

/// Built-in [RequestInterceptor] that injects the ADK A2A integration extension header.
const RequestInterceptor newIntegrationExtensionInterceptor =
    RequestInterceptor(beforeRequest: _injectIntegrationExtensionBeforeRequest);

Future<Object> _includeArtifactsAfterEvent(
  ExecutorContext ctx,
  A2aEvent a2aEvent,
  Event adkEvent,
) async {
  String? taskId;
  String? contextId;
  Map<String, Object?>? metadata;

  if (a2aEvent is A2aTaskStatusUpdateEvent) {
    taskId = a2aEvent.taskId;
    contextId = a2aEvent.contextId;
    metadata = a2aEvent.metadata;
  } else if (a2aEvent is A2aTaskArtifactUpdateEvent) {
    taskId = a2aEvent.taskId;
    contextId = a2aEvent.contextId;
    metadata = a2aEvent.artifact.metadata;
  } else {
    return a2aEvent;
  }

  final BaseArtifactService? artifactService = ctx.runner.artifactService;
  if (artifactService == null || adkEvent.actions.artifactDelta.isEmpty) {
    return a2aEvent;
  }

  final List<Object> newEvents = <Object>[];
  for (final MapEntry<String, int> entry
      in adkEvent.actions.artifactDelta.entries) {
    final String filename = entry.key;
    final int version = entry.value;
    final Part? genaiPart = await artifactService.loadArtifact(
      appName: ctx.appName,
      userId: ctx.userId,
      sessionId: ctx.sessionId,
      filename: filename,
      version: version,
    );
    if (genaiPart != null) {
      final Object? converted = convertGenaiPartToA2aPart(genaiPart);
      final A2aPart? a2aPart = converted is A2aPart ? converted : null;
      if (a2aPart != null) {
        final A2aArtifact artifact = A2aArtifact(
          artifactId: '${filename}_$version',
          parts: <A2aPart>[a2aPart],
          metadata: <String, Object?>{
            'name': filename,
            ...metadata,
          },
        );
        newEvents.add(
          A2aTaskArtifactUpdateEvent(
            taskId: taskId,
            contextId: contextId,
            artifact: artifact,
            append: false,
            lastChunk: true,
          ),
        );
      }
    }
  }

  adkEvent.actions.artifactDelta.clear();
  if (newEvents.isNotEmpty) {
    return <A2aEvent>[a2aEvent, ...newEvents.cast<A2aEvent>()];
  }
  return a2aEvent;
}

/// Built-in [ExecuteInterceptor] that emits `A2aTaskArtifactUpdateEvent`s for
/// artifacts recorded in `adkEvent.actions.artifactDelta`.
const ExecuteInterceptor includeArtifactsInA2aEventInterceptor =
    ExecuteInterceptor(afterEvent: _includeArtifactsAfterEvent);
