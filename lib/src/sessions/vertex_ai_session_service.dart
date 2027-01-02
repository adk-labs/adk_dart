/// Vertex AI-backed session service and API client implementations.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:http/http.dart' as http;

import '../events/event.dart';
import '../events/event_actions.dart';
import '../events/ui_widget.dart';
import '../platform/time.dart';
import '../tools/_google_access_token.dart';
import '../types/content.dart';
import '../utils/google_client_headers.dart';
import '../utils/system_environment/system_environment.dart';
import '../utils/vertex_ai_utils.dart';
import 'base_session_service.dart';
import 'schemas/v1.dart' show decodeEventData, encodeEventData;
import 'session.dart';
import 'session_util.dart';
import 'state.dart';

/// API client interface for Vertex AI session operations.
abstract class VertexAiSessionApiClient {
  /// Creates a session for [userId] under [reasoningEngineId].
  Future<Map<String, Object?>?> createSession({
    required String reasoningEngineId,
    required String userId,
    required Map<String, Object?> config,
  });

  /// Returns a session payload for [sessionId], if present.
  Future<Map<String, Object?>?> getSession({
    required String reasoningEngineId,
    required String sessionId,
  });

  /// Lists session payloads for [reasoningEngineId].
  Stream<Map<String, Object?>> listSessions({
    required String reasoningEngineId,
    String? userId,
  });

  /// Deletes [sessionId] under [reasoningEngineId].
  Future<void> deleteSession({
    required String reasoningEngineId,
    required String sessionId,
  });

  /// Lists event payloads for [sessionId].
  Stream<Map<String, Object?>> listEvents({
    required String reasoningEngineId,
    required String sessionId,
    double? afterTimestamp,
  });

  /// Appends one event payload into [sessionId].
  Future<void> appendEvent({
    required String reasoningEngineId,
    required String sessionId,
    required String author,
    required String invocationId,
    required double timestamp,
    required Map<String, Object?> config,
  });
}

/// Factory signature for creating [VertexAiSessionApiClient] instances.
typedef VertexAiSessionApiClientFactory =
    VertexAiSessionApiClient Function({
      String? project,
      String? location,
      String? apiKey,
    });

/// Access-token provider signature for Vertex session API calls.
typedef VertexAiSessionAccessTokenProvider = Future<String?> Function();

/// URI builder signature for Vertex session API operations.
typedef VertexAiSessionUriBuilder =
    Uri Function({
      required String operation,
      required String reasoningEngineId,
      required String? sessionId,
      required String? project,
      required String? location,
      required String apiVersion,
      required String? apiKey,
    });

const String _compactionCustomMetadataKey = '_compaction';
const String _usageMetadataCustomMetadataKey = '_usage_metadata';
final RegExp _sessionIdPattern = RegExp(r'^[A-Za-z0-9_-]+$');

void _validateSessionId(String sessionId) {
  if (!_sessionIdPattern.hasMatch(sessionId)) {
    throw ArgumentError.value(
      sessionId,
      'sessionId',
      'must match ${_sessionIdPattern.pattern}',
    );
  }
}

String _extractShortSessionId(
  String sessionId, {
  String? expectedEngineId,
}) {
  if (sessionId.contains('/')) {
    final List<String> parts = sessionId.split('/');
    if (parts.length >= 2 && parts[parts.length - 2] == 'sessions') {
      if (parts.length >= 4 &&
          parts[parts.length - 4] == 'reasoningEngines' &&
          expectedEngineId != null &&
          expectedEngineId.isNotEmpty) {
        final String passedEngineId = parts[parts.length - 3];
        if (passedEngineId != expectedEngineId) {
          throw ArgumentError(
            'Session resource name mismatch: session belongs to '
            'reasoningEngine "$passedEngineId", but service is configured for '
            '"$expectedEngineId".',
          );
        }
      }
      return parts.last;
    }
  }
  return sessionId;
}

String _quoteFilterLiteral(String value) {
  final String escaped = value.replaceAll('\\', '\\\\').replaceAll('"', '\\"');
  return '"$escaped"';
}

void _dropVertexUnsupportedPartFields(Map<String, Object?> contentMap) {
  final Object? partsRaw = contentMap['parts'];
  if (partsRaw is! List) {
    return;
  }
  for (final Object? part in partsRaw) {
    if (part is Map) {
      part.remove('part_metadata');
      part.remove('partMetadata');
    }
  }
}

class _VertexAiHttpException extends HttpException {
  _VertexAiHttpException(super.message, {required this.statusCode});

  final int statusCode;
}

void _setInternalCustomMetadata({
  required Map<String, Object?> metadata,
  required String key,
  required Map<String, Object?> value,
}) {
  final Map<String, Object?> customMetadata = _asObjectMap(
    metadata['custom_metadata'],
  );
  customMetadata[key] = Map<String, Object?>.from(value);
  metadata['custom_metadata'] = customMetadata;
}

VertexAiSessionApiClient _defaultSessionApiClientFactory({
  String? project,
  String? location,
  String? apiKey,
}) {
  final bool hasProjectAndLocation =
      (project?.isNotEmpty ?? false) && (location?.isNotEmpty ?? false);
  if (hasProjectAndLocation || (apiKey?.isNotEmpty ?? false)) {
    return VertexAiSessionHttpApiClient(
      project: project,
      location: location,
      apiKey: apiKey,
    );
  }
  throw ArgumentError(
    'VertexAiSessionService requires either project/location or '
    'expressModeApiKey.',
  );
}

/// HTTP client for Vertex AI session APIs.
class VertexAiSessionHttpApiClient implements VertexAiSessionApiClient {
  /// Creates an HTTP-based Vertex session API client.
  VertexAiSessionHttpApiClient({
    this.project,
    this.location,
    this.apiKey,
    this._apiVersion = 'v1beta1',
    http.Client? httpClient,
    VertexAiSessionAccessTokenProvider? accessTokenProvider,
    VertexAiSessionUriBuilder? uriBuilder,
  }) : _ownsHttpClient = httpClient == null,
       _httpClient = httpClient ?? http.Client(),
       _accessTokenProvider =
           accessTokenProvider ?? _defaultVertexAiAccessTokenProvider,
       _uriBuilder = uriBuilder ?? _defaultVertexAiSessionUriBuilder;

  /// Optional GCP project for non-express mode.
  final String? project;

  /// Optional GCP location for non-express mode.
  final String? location;

  /// Optional express mode API key.
  final String? apiKey;
  final String _apiVersion;
  final bool _ownsHttpClient;
  final http.Client _httpClient;
  final VertexAiSessionAccessTokenProvider _accessTokenProvider;
  final VertexAiSessionUriBuilder _uriBuilder;

  /// Closes the underlying HTTP client if owned by this API client.
  void close() {
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }

  @override
  Future<Map<String, Object?>?> createSession({
    required String reasoningEngineId,
    required String userId,
    required Map<String, Object?> config,
  }) async {
    final Map<String, Object?> payload = <String, Object?>{
      'user_id': userId,
      ...config,
    };
    final Map<String, Object?> response = await _requestJson(
      method: 'POST',
      operation: 'createSession',
      reasoningEngineId: reasoningEngineId,
      payload: payload,
    );
    final Map<String, Object?> resolved = await _maybePollCreateSessionLro(
      response,
    );
    return _extractSessionFromCreateResponse(resolved);
  }

  Future<Map<String, Object?>> _maybePollCreateSessionLro(
    Map<String, Object?> response,
  ) async {
    final String? opName = _readStringByKeys(response, const <String>['name']);
    final bool isOperation =
        opName != null &&
        opName.contains('/operations/') &&
        response['done'] != true &&
        response['response'] == null;
    if (!isOperation) {
      return response;
    }

    final String baseUrl = (location?.isNotEmpty ?? false)
        ? 'https://$location-aiplatform.googleapis.com/'
        : 'https://aiplatform.googleapis.com/';
    final String normalizedOp = opName.startsWith('/')
        ? opName.substring(1)
        : opName;
    Uri opUri = Uri.parse(baseUrl).resolve('$_apiVersion/$normalizedOp');
    final String? resolvedApiKey = apiKey?.trim();
    if (resolvedApiKey != null && resolvedApiKey.isNotEmpty) {
      opUri = opUri.replace(
        queryParameters: <String, String>{
          ...opUri.queryParameters,
          'key': resolvedApiKey,
        },
      );
    }

    Map<String, Object?> current = response;
    Duration delay = const Duration(milliseconds: 250);
    for (int attempt = 0; attempt < 20; attempt += 1) {
      if (attempt > 0) {
        await Future<void>.delayed(delay);
        final int nextMs = delay.inMilliseconds * 2;
        delay = Duration(milliseconds: nextMs > 2000 ? 2000 : nextMs);
      }
      final String? accessToken = await _accessTokenProvider();
      final Map<String, String> headers = mergeTrackingHeaders(<String, String>{
        'accept': 'application/json',
        if (accessToken != null && accessToken.isNotEmpty)
          HttpHeaders.authorizationHeader: 'Bearer $accessToken',
      });
      final http.Request request = http.Request('GET', opUri)
        ..headers.addAll(headers);
      final http.StreamedResponse streamed = await _httpClient.send(request);
      final String body = await streamed.stream.bytesToString();
      if (streamed.statusCode >= 400) {
        throw _VertexAiHttpException(
          'Vertex Session LRO poll failed (${streamed.statusCode}): $body',
          statusCode: streamed.statusCode,
        );
      }
      final Object? decoded = body.trim().isEmpty ? null : jsonDecode(body);
      if (decoded is Map) {
        current = decoded.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
      }
      if (current['error'] != null) {
        throw _VertexAiHttpException(
          'Vertex Session createSession operation failed: ${current['error']}',
          statusCode: 500,
        );
      }
      if (current['done'] == true || current['response'] != null) {
        break;
      }
    }
    return current;
  }

  @override
  Future<Map<String, Object?>?> getSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {
    _validateSessionId(sessionId);
    return _requestJsonOrNull(
      method: 'GET',
      operation: 'getSession',
      reasoningEngineId: reasoningEngineId,
      sessionId: sessionId,
      allowNotFound: true,
    );
  }

  @override
  Stream<Map<String, Object?>> listSessions({
    required String reasoningEngineId,
    String? userId,
  }) async* {
    String? pageToken;
    while (true) {
      final Map<String, String> query = <String, String>{
        if (userId != null && userId.isNotEmpty)
          'filter': 'user_id=${_quoteFilterLiteral(userId)}',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      };
      final Map<String, Object?> page = await _requestJson(
        method: 'GET',
        operation: 'listSessions',
        reasoningEngineId: reasoningEngineId,
        queryParameters: query,
      );
      final List<Object?> rows = _asList(
        page['sessions'] ?? page['items'] ?? page['data'],
      );
      for (final Object? row in rows) {
        final Map<String, Object?> mapped = _asStringMap(row);
        if (mapped.isNotEmpty) {
          yield mapped;
        }
      }
      pageToken = _readStringByKeys(page, const <String>[
        'next_page_token',
        'nextPageToken',
      ]);
      if (pageToken == null || pageToken.isEmpty) {
        break;
      }
    }
  }

  @override
  Future<void> deleteSession({
    required String reasoningEngineId,
    required String sessionId,
  }) async {
    _validateSessionId(sessionId);
    await _requestJson(
      method: 'DELETE',
      operation: 'deleteSession',
      reasoningEngineId: reasoningEngineId,
      sessionId: sessionId,
      allowEmptyBody: true,
    );
  }

  @override
  Stream<Map<String, Object?>> listEvents({
    required String reasoningEngineId,
    required String sessionId,
    double? afterTimestamp,
  }) async* {
    _validateSessionId(sessionId);
    String? pageToken;
    while (true) {
      final Map<String, String> query = <String, String>{
        if (afterTimestamp != null)
          'filter':
              'timestamp>="${DateTime.fromMillisecondsSinceEpoch((afterTimestamp * 1000).round(), isUtc: true).toIso8601String()}"',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      };
      final Map<String, Object?> page = await _requestJson(
        method: 'GET',
        operation: 'listEvents',
        reasoningEngineId: reasoningEngineId,
        sessionId: sessionId,
        queryParameters: query,
      );
      final List<Object?> rows = _asList(
        page['events'] ?? page['items'] ?? page['data'],
      );
      for (final Object? row in rows) {
        final Map<String, Object?> mapped = _asStringMap(row);
        if (mapped.isNotEmpty) {
          yield mapped;
        }
      }
      pageToken = _readStringByKeys(page, const <String>[
        'next_page_token',
        'nextPageToken',
      ]);
      if (pageToken == null || pageToken.isEmpty) {
        break;
      }
    }
  }

  @override
  Future<void> appendEvent({
    required String reasoningEngineId,
    required String sessionId,
    required String author,
    required String invocationId,
    required double timestamp,
    required Map<String, Object?> config,
  }) async {
    _validateSessionId(sessionId);
    await _requestJson(
      method: 'POST',
      operation: 'appendEvent',
      reasoningEngineId: reasoningEngineId,
      sessionId: sessionId,
      payload: <String, Object?>{
        'author': author,
        'invocation_id': invocationId,
        'timestamp': DateTime.fromMillisecondsSinceEpoch(
          (timestamp * 1000).round(),
          isUtc: true,
        ).toIso8601String(),
        ...config,
      },
      allowEmptyBody: true,
    );
  }

  Future<Map<String, Object?>?> _requestJsonOrNull({
    required String method,
    required String operation,
    required String reasoningEngineId,
    String? sessionId,
    Map<String, Object?>? payload,
    Map<String, String>? queryParameters,
    bool allowNotFound = false,
    bool allowEmptyBody = false,
  }) async {
    final Uri baseUri = _uriBuilder(
      operation: operation,
      reasoningEngineId: reasoningEngineId,
      sessionId: sessionId,
      project: project,
      location: location,
      apiVersion: _apiVersion,
      apiKey: apiKey,
    );
    final Uri uri = (queryParameters == null || queryParameters.isEmpty)
        ? baseUri
        : baseUri.replace(
            queryParameters: <String, String>{
              ...baseUri.queryParameters,
              ...queryParameters,
            },
          );

    final String? accessToken = await _accessTokenProvider();
    final Map<String, String> headers = mergeTrackingHeaders(<String, String>{
      'accept': 'application/json',
      if (payload != null) 'content-type': 'application/json',
      if (accessToken != null && accessToken.isNotEmpty)
        HttpHeaders.authorizationHeader: 'Bearer $accessToken',
    });

    final http.Request request = http.Request(method, uri)
      ..headers.addAll(headers);
    if (payload != null) {
      request.body = jsonEncode(payload);
    }

    final http.StreamedResponse streamed = await _httpClient.send(request);
    final String body = await streamed.stream.bytesToString();
    if (allowNotFound && streamed.statusCode == 404) {
      return null;
    }
    if (streamed.statusCode >= 400) {
      throw _VertexAiHttpException(
        'Vertex Session API call failed (${streamed.statusCode}): $body',
        statusCode: streamed.statusCode,
      );
    }

    final String trimmed = body.trim();
    if (trimmed.isEmpty) {
      if (allowEmptyBody) {
        return <String, Object?>{};
      }
      return <String, Object?>{};
    }

    final Object? decoded = jsonDecode(trimmed);
    if (decoded is! Map) {
      return <String, Object?>{};
    }
    return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
  }

  Future<Map<String, Object?>> _requestJson({
    required String method,
    required String operation,
    required String reasoningEngineId,
    String? sessionId,
    Map<String, Object?>? payload,
    Map<String, String>? queryParameters,
    bool allowNotFound = false,
    bool allowEmptyBody = false,
  }) async {
    final Map<String, Object?>? result = await _requestJsonOrNull(
      method: method,
      operation: operation,
      reasoningEngineId: reasoningEngineId,
      sessionId: sessionId,
      payload: payload,
      queryParameters: queryParameters,
      allowNotFound: allowNotFound,
      allowEmptyBody: allowEmptyBody,
    );
    return result ?? <String, Object?>{};
  }
}

Future<String?> _defaultVertexAiAccessTokenProvider() async {
  final Map<String, String> environment = Platform.environment;
  final String? envToken =
      environment['GOOGLE_OAUTH_ACCESS_TOKEN'] ??
      environment['GOOGLE_ACCESS_TOKEN'] ??
      environment['ACCESS_TOKEN'];
  if (envToken != null && envToken.isNotEmpty) {
    return envToken;
  }
  try {
    final String token = await resolveDefaultGoogleAccessToken(
      scopes: const <String>['https://www.googleapis.com/auth/cloud-platform'],
    );
    return token.isEmpty ? null : token;
  } catch (_) {
    return null;
  }
}

Uri _defaultVertexAiSessionUriBuilder({
  required String operation,
  required String reasoningEngineId,
  required String? sessionId,
  required String? project,
  required String? location,
  required String apiVersion,
  required String? apiKey,
}) {
  final bool hasProjectAndLocation =
      (project?.isNotEmpty ?? false) && (location?.isNotEmpty ?? false);
  final String baseUrl = (location?.isNotEmpty ?? false)
      ? 'https://$location-aiplatform.googleapis.com/'
      : 'https://aiplatform.googleapis.com/';
  final String engineResource = hasProjectAndLocation
      ? 'projects/$project/locations/$location/reasoningEngines/$reasoningEngineId'
      : 'reasoningEngines/$reasoningEngineId';

  late final String operationPath;
  switch (operation) {
    case 'createSession':
    case 'listSessions':
      operationPath = '$apiVersion/$engineResource/sessions';
      break;
    case 'getSession':
    case 'deleteSession':
      if (sessionId == null || sessionId.isEmpty) {
        throw ArgumentError('sessionId is required for $operation');
      }
      operationPath = '$apiVersion/$engineResource/sessions/$sessionId';
      break;
    case 'listEvents':
      if (sessionId == null || sessionId.isEmpty) {
        throw ArgumentError('sessionId is required for listEvents');
      }
      operationPath = '$apiVersion/$engineResource/sessions/$sessionId/events';
      break;
    case 'appendEvent':
      if (sessionId == null || sessionId.isEmpty) {
        throw ArgumentError('sessionId is required for appendEvent');
      }
      operationPath =
          '$apiVersion/$engineResource/sessions/$sessionId:appendEvent';
      break;
    default:
      throw ArgumentError.value(
        operation,
        'operation',
        'Unsupported Vertex session operation.',
      );
  }

  final Uri uri = Uri.parse(baseUrl).resolve(operationPath);
  final String? resolvedApiKey = apiKey?.trim();
  if (resolvedApiKey == null || resolvedApiKey.isEmpty) {
    return uri;
  }
  return uri.replace(
    queryParameters: <String, String>{
      ...uri.queryParameters,
      'key': resolvedApiKey,
    },
  );
}

/// Optional test hook to override the 429 retry delay in [VertexAiSessionService.appendEvent].
Duration? vertexAiAppendRetryDelayForTest;

bool _hasHttpStatusCode(Object error, int targetStatus) {
  if (error is _VertexAiHttpException) {
    return error.statusCode == targetStatus;
  }
  final dynamic dyn = error;
  try {
    final Object? code = dyn.code;
    if (code == targetStatus || code == '$targetStatus') {
      return true;
    }
  } catch (_) {}
  try {
    final Object? statusCode = dyn.statusCode;
    if (statusCode == targetStatus || statusCode == '$targetStatus') {
      return true;
    }
  } catch (_) {}
  try {
    final Object? status = dyn.status;
    if (status == targetStatus || status == '$targetStatus') {
      return true;
    }
  } catch (_) {}
  if (error is HttpException) {
    final String msg = error.message;
    final Match? apiPrefixMatch = RegExp(
      r'^\s*Vertex Session API call failed \((\d+)\):',
    ).firstMatch(msg);
    if (apiPrefixMatch != null) {
      return apiPrefixMatch.group(1) == '$targetStatus';
    }
    return RegExp(
      '\\($targetStatus\\)|\\bHTTP\\s*$targetStatus\\b|\\b$targetStatus\\b',
    ).hasMatch(msg);
  }
  return false;
}

bool _is429Error(Object error) => _hasHttpStatusCode(error, 429);

bool _is400BadRequestError(Object error) => _hasHttpStatusCode(error, 400);

/// Session service implementation backed by Vertex AI.
class VertexAiSessionService extends BaseSessionService {
  /// Creates a Vertex AI-backed session service.
  VertexAiSessionService({
    String? project,
    String? location,
    this._agentEngineId,
    String? expressModeApiKey,
    VertexAiSessionApiClientFactory? clientFactory,
  }) : _clientFactory = clientFactory ?? _defaultSessionApiClientFactory {
    final String? resolvedExpressModeApiKey = getExpressModeApiKey(
      project: project,
      location: location,
      expressModeApiKey: expressModeApiKey,
    );
    _expressModeApiKey = resolvedExpressModeApiKey;
    if (resolvedExpressModeApiKey == null) {
      final Map<String, String> env = readSystemEnvironment();
      _project = (project != null && project.isNotEmpty)
          ? project
          : env['GOOGLE_CLOUD_PROJECT'];
      _location = (location != null && location.isNotEmpty)
          ? location
          : env['GOOGLE_CLOUD_LOCATION'];
    } else {
      _project = project;
      _location = location;
    }
  }

  late final String? _project;
  late final String? _location;
  final String? _agentEngineId;
  String? _seenAppName;
  bool _warnedMultipleAppNames = false;
  late final String? _expressModeApiKey;
  final VertexAiSessionApiClientFactory _clientFactory;
  final Expando<VertexAiSessionApiClient> _apiClientPerZone =
      Expando<VertexAiSessionApiClient>('VertexAiSessionService._apiClientPerZone');
  final List<(WeakReference<Zone>, VertexAiSessionApiClient)> _ownedApiClients =
      <(WeakReference<Zone>, VertexAiSessionApiClient)>[];

  /// Project used by this service, when configured.
  String? get project => _project;

  /// Location used by this service, when configured.
  String? get location => _location;

  /// Express mode API key, when configured.
  String? get expressModeApiKey => _expressModeApiKey;

  VertexAiSessionApiClient _getApiClient() {
    final Zone currentZone = Zone.current;
    VertexAiSessionApiClient? client = _apiClientPerZone[currentZone];
    if (client == null) {
      client = _clientFactory(
        project: _project,
        location: _location,
        apiKey: _expressModeApiKey,
      );
      _apiClientPerZone[currentZone] = client;
      _ownedApiClients.add((WeakReference<Zone>(currentZone), client));
    }
    return client;
  }

  /// Closes any cached API/HTTP clients created by this service.
  Future<void> close() async {
    for (final (WeakReference<Zone> zoneRef, VertexAiSessionApiClient client)
        in _ownedApiClients) {
      final Zone? zone = zoneRef.target;
      if (zone != null) {
        _apiClientPerZone[zone] = null;
      }
      if (client is VertexAiSessionHttpApiClient) {
        client.close();
      } else {
        try {
          await Future<void>.value((client as dynamic).close());
        } catch (_) {}
      }
    }
    _ownedApiClients.clear();
  }

  static const Set<String> _allowedCreateSessionConfigKeys = <String>{
    'display_name',
    'displayName',
    'ttl',
    'expire_time',
    'expireTime',
    'labels',
  };

  /// Creates a new Vertex AI session.
  ///
  /// Session expiration can be configured via either [ttl] or [expireTime]
  /// (mutually exclusive; also accepted in [config]):
  /// - [ttl]: minimum duration is 24 hours (for example `ttl: '86400s'`).
  /// - [expireTime]: ISO-8601 UTC timestamp string or [DateTime]
  ///   (for example `'2027-10-01T00:00:00Z'`).
  @override
  Future<Session> createSession({
    required String appName,
    required String userId,
    Map<String, Object?>? state,
    String? sessionId,
    String? displayName,
    String? ttl,
    Object? expireTime,
    Map<String, String>? labels,
    Map<String, Object?>? config,
  }) async {
    if (config != null) {
      final List<String> unsupportedKeys = config.keys
          .where(
            (String key) => !_allowedCreateSessionConfigKeys.contains(key),
          )
          .toList(growable: false);
      if (unsupportedKeys.isNotEmpty) {
        throw ArgumentError(
          'Unsupported createSession config keys for VertexAiSessionService: '
          '${unsupportedKeys.join(', ')}',
        );
      }
    }

    final Object? resolvedDisplayName =
        displayName ?? config?['display_name'] ?? config?['displayName'];
    final Object? resolvedTtl = ttl ?? config?['ttl'];
    final Object? resolvedExpireTime =
        expireTime ?? config?['expire_time'] ?? config?['expireTime'];
    final Object? resolvedLabels = labels ?? config?['labels'];
    if (resolvedTtl != null && resolvedExpireTime != null) {
      throw ArgumentError('Cannot specify both ttl and expire_time.');
    }

    final String reasoningEngineId = _getReasoningEngineId(appName);
    String? requestedSessionId;
    if (sessionId != null && sessionId.isNotEmpty) {
      requestedSessionId = _extractShortSessionId(
        sessionId,
        expectedEngineId: reasoningEngineId,
      );
      _validateSessionId(requestedSessionId);
    }

    final VertexAiSessionApiClient apiClient = _getApiClient();
    final Map<String, Object?> filteredState = makeJsonSafeState(
      trimTempState(state),
    );
    final Map<String, Object?> apiConfig = <String, Object?>{
      if (filteredState.isNotEmpty) 'session_state': filteredState,
      'session_id': ?requestedSessionId,
      'display_name': ?resolvedDisplayName,
      'ttl': ?resolvedTtl,
      if (resolvedExpireTime != null)
        'expire_time': resolvedExpireTime is DateTime
            ? resolvedExpireTime.toUtc().toIso8601String()
            : resolvedExpireTime,
      'labels': ?resolvedLabels,
    };

    final Map<String, Object?>? created = await apiClient.createSession(
      reasoningEngineId: reasoningEngineId,
      userId: userId,
      config: apiConfig,
    );
    if (created == null || created.isEmpty) {
      throw StateError('Vertex session create response is empty.');
    }

    final String name =
        _readStringByKeys(created, const <String>['name']) ?? '';
    final String resolvedId = name.isEmpty
        ? (requestedSessionId ?? '')
        : name.split('/').last;
    final Map<String, Object?> sessionState = trimTempState(
      _asStringMap(created['session_state'] ?? created['sessionState']),
    );
    final double updateTime =
        _parseTimestamp(created['update_time'] ?? created['updateTime']) ??
        getTime();

    return Session(
      id: resolvedId,
      appName: appName,
      userId: userId,
      state: sessionState,
      events: <Event>[],
      lastUpdateTime: updateTime,
    );
  }

  /// Fetches one session and its events for [sessionId].
  @override
  Future<Session?> getSession({
    required String appName,
    required String userId,
    required String sessionId,
    GetSessionConfig? config,
  }) async {
    final String reasoningEngineId = _getReasoningEngineId(appName);
    final String shortSessionId = _extractShortSessionId(
      sessionId,
      expectedEngineId: reasoningEngineId,
    );
    _validateSessionId(shortSessionId);
    final VertexAiSessionApiClient apiClient = _getApiClient();

    final Map<String, Object?>? sessionJson;
    final List<Map<String, Object?>> eventRows;
    if (config?.numRecentEvents == 0) {
      sessionJson = await apiClient.getSession(
        reasoningEngineId: reasoningEngineId,
        sessionId: shortSessionId,
      );
      eventRows = const <Map<String, Object?>>[];
    } else {
      final Future<Map<String, Object?>?> sessionFuture = apiClient.getSession(
        reasoningEngineId: reasoningEngineId,
        sessionId: shortSessionId,
      );
      final Future<List<Map<String, Object?>>> eventsFuture = () async {
        final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
        final double? afterTimestamp = config?.afterTimestamp;
        await for (final Map<String, Object?> row in apiClient.listEvents(
          reasoningEngineId: reasoningEngineId,
          sessionId: shortSessionId,
          afterTimestamp: afterTimestamp,
        )) {
          rows.add(row);
        }
        return rows;
      }();

      final List<Object?> results = await Future.wait<Object?>(<Future<Object?>>[
        sessionFuture,
        eventsFuture,
      ]);
      sessionJson = results[0] as Map<String, Object?>?;
      eventRows = (results[1] as List<Map<String, Object?>>).toList(
        growable: false,
      );
    }

    if (sessionJson == null) {
      return null;
    }

    final String ownerUserId =
        _readStringByKeys(sessionJson, const <String>['user_id', 'userId']) ??
        '';
    if (ownerUserId != userId) {
      throw ArgumentError(
        'Session $shortSessionId does not belong to user $userId.',
      );
    }

    final List<Event> events = eventRows
        .map(_eventFromApiJson)
        .where((Event? event) => event != null)
        .cast<Event>()
        .toList(growable: true);

    if (config?.numRecentEvents != null && config!.numRecentEvents! == 0) {
      events.clear();
    } else if (config?.numRecentEvents != null &&
        config!.numRecentEvents! > 0) {
      final int n = config.numRecentEvents!;
      final int start = events.length > n ? events.length - n : 0;
      events
        ..clear()
        ..addAll(events.sublist(start));
    }

    final double updateTime =
        _parseTimestamp(
          sessionJson['update_time'] ?? sessionJson['updateTime'],
        ) ??
        0;

    return Session(
      id: shortSessionId,
      appName: appName,
      userId: userId,
      state: _asStringMap(
        sessionJson['session_state'] ?? sessionJson['sessionState'],
      ),
      events: events,
      lastUpdateTime: updateTime,
    );
  }

  /// Lists sessions for [appName] and optional [userId].
  @override
  Future<ListSessionsResponse> listSessions({
    required String appName,
    String? userId,
  }) async {
    final String reasoningEngineId = _getReasoningEngineId(appName);
    final VertexAiSessionApiClient apiClient = _getApiClient();

    final List<Session> sessions = <Session>[];
    await for (final Map<String, Object?> row in apiClient.listSessions(
      reasoningEngineId: reasoningEngineId,
      userId: userId,
    )) {
      final String name = _readStringByKeys(row, const <String>['name']) ?? '';
      final String id = name.isEmpty ? '' : name.split('/').last;
      final String rowUserId =
          _readStringByKeys(row, const <String>['user_id', 'userId']) ?? '';
      final double updateTime =
          _parseTimestamp(row['update_time'] ?? row['updateTime']) ?? 0;
      sessions.add(
        Session(
          id: id,
          appName: appName,
          userId: rowUserId,
          state: _asStringMap(row['session_state'] ?? row['sessionState']),
          events: <Event>[],
          lastUpdateTime: updateTime,
        ),
      );
    }

    sessions.sort((Session a, Session b) {
      final int timeCmp = a.lastUpdateTime.compareTo(b.lastUpdateTime);
      if (timeCmp != 0) {
        return timeCmp;
      }
      final int userCmp = a.userId.compareTo(b.userId);
      if (userCmp != 0) {
        return userCmp;
      }
      return a.id.compareTo(b.id);
    });

    return ListSessionsResponse(sessions: sessions);
  }

  /// Deletes [sessionId] from Vertex session storage.
  @override
  Future<void> deleteSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    final String reasoningEngineId = _getReasoningEngineId(appName);
    final String shortSessionId = _extractShortSessionId(
      sessionId,
      expectedEngineId: reasoningEngineId,
    );
    _validateSessionId(shortSessionId);
    final VertexAiSessionApiClient apiClient = _getApiClient();
    final Map<String, Object?>? existing = await apiClient.getSession(
      reasoningEngineId: reasoningEngineId,
      sessionId: shortSessionId,
    );
    if (existing == null) {
      return;
    }
    final String ownerUserId =
        _readStringByKeys(existing, const <String>['user_id', 'userId']) ?? '';
    if (ownerUserId != userId) {
      throw ArgumentError(
        'Session $shortSessionId does not belong to user $userId.',
      );
    }
    await apiClient.deleteSession(
      reasoningEngineId: reasoningEngineId,
      sessionId: shortSessionId,
    );
  }

  @override
  Future<Map<String, Object?>> getUserState({
    required String appName,
    required String userId,
  }) async {
    throw UnimplementedError(
      'VertexAiSessionService does not support getUserState. '
      'The Vertex AI Agent Engine API does not expose user state independently '
      'of a session. Enumerate sessions with listSessions and call getSession '
      'to read merged session state.',
    );
  }

  /// Appends [event] to the remote session and returns [event].
  @override
  Future<Event> appendEvent({
    required Session session,
    required Event event,
  }) async {
    if (event.partial == true) {
      return event;
    }
    final String reasoningEngineId = _getReasoningEngineId(session.appName);
    final String shortSessionId = _extractShortSessionId(
      session.id,
      expectedEngineId: reasoningEngineId,
    );
    _validateSessionId(shortSessionId);

    // Apply temp-scoped state to the in-memory session and strip it from the
    // event before the remote append succeeds. Normal state and the event
    // itself are only committed once the remote append succeeds.
    _applyTempStateToSession(session, event);
    final Event persistedEvent = eventForPersistence(event);

    final VertexAiSessionApiClient apiClient = _getApiClient();

    final Map<String, Object?> config = <String, Object?>{};
    if (persistedEvent.content != null) {
      final Map<String, Object?> contentJson = _contentToApiJson(
        persistedEvent.content!,
      );
      _dropVertexUnsupportedPartFields(contentJson);
      config['content'] = contentJson;
    }
    final Map<String, Object?> actions = <String, Object?>{
      'skip_summarization': persistedEvent.actions.skipSummarization,
      'state_delta': makeJsonSafeState(persistedEvent.actions.stateDelta),
      'artifact_delta': Map<String, int>.from(
        persistedEvent.actions.artifactDelta,
      ),
      'transfer_agent': persistedEvent.actions.transferToAgent,
      'escalate': persistedEvent.actions.escalate,
      'requested_auth_configs': makeJsonSafeState(
        persistedEvent.actions.requestedAuthConfigs.map(
          (String key, Object value) => MapEntry<String, Object?>(key, value),
        ),
      ),
    };
    actions.removeWhere((String _, Object? value) => value == null);
    config['actions'] = actions;
    if (persistedEvent.errorCode != null) {
      config['error_code'] = persistedEvent.errorCode!;
    }
    if (persistedEvent.errorMessage != null) {
      config['error_message'] = persistedEvent.errorMessage!;
    }

    final Map<String, Object?> metadata = <String, Object?>{
      'partial': persistedEvent.partial,
      'turn_complete': persistedEvent.turnComplete,
      'interrupted': persistedEvent.interrupted,
      'branch': persistedEvent.branch,
      'custom_metadata': persistedEvent.customMetadata,
      'long_running_tool_ids': persistedEvent.longRunningToolIds?.toList(
        growable: false,
      ),
      'grounding_metadata': persistedEvent.groundingMetadata,
    };
    if (persistedEvent.actions.compaction != null) {
      _setInternalCustomMetadata(
        metadata: metadata,
        key: _compactionCustomMetadataKey,
        value: <String, Object?>{
          'start_timestamp': persistedEvent.actions.compaction!.startTimestamp,
          'end_timestamp': persistedEvent.actions.compaction!.endTimestamp,
          'compacted_content': _contentToApiJson(
            persistedEvent.actions.compaction!.compactedContent,
          ),
        },
      );
    }
    if (persistedEvent.usageMetadata is Map<String, Object?>) {
      _setInternalCustomMetadata(
        metadata: metadata,
        key: _usageMetadataCustomMetadataKey,
        value: Map<String, Object?>.from(persistedEvent.usageMetadata! as Map),
      );
    } else if (persistedEvent.usageMetadata is Map) {
      _setInternalCustomMetadata(
        metadata: metadata,
        key: _usageMetadataCustomMetadataKey,
        value: (persistedEvent.usageMetadata! as Map).map(
          (Object? key, Object? value) => MapEntry('$key', value),
        ),
      );
    }
    metadata.removeWhere((String _, Object? value) => value == null);
    config['event_metadata'] = metadata;

    final Map<String, Object?> rawEvent = _asStringMap(
      makeJsonSafeValue(encodeEventData(persistedEvent)),
    );
    if (rawEvent['content'] is Map) {
      final Map<String, Object?> rawContent = _asStringMap(rawEvent['content']);
      _dropVertexUnsupportedPartFields(rawContent);
      rawEvent['content'] = rawContent;
    }
    if (persistedEvent.actions.renderUiWidgets.isNotEmpty) {
      final Map<String, Object?> rawActions = _asStringMap(
        rawEvent['actions'],
      );
      rawActions['render_ui_widgets'] = persistedEvent.actions.renderUiWidgets
          .map(
            (UiWidget widget) => <String, Object?>{
              'id': widget.id,
              'provider': widget.provider,
              'payload': makeJsonSafeValue(widget.payload),
            },
          )
          .toList(growable: false);
      rawEvent['actions'] = rawActions;
    }
    config['raw_event'] = rawEvent;

    bool retriedWithoutRawEvent = false;
    bool retriedOn429 = false;
    for (int attempt = 0; attempt < 3; attempt++) {
      try {
        await apiClient.appendEvent(
          reasoningEngineId: reasoningEngineId,
          sessionId: shortSessionId,
          author: persistedEvent.author,
          invocationId: persistedEvent.invocationId,
          timestamp: persistedEvent.timestamp,
          config: config,
        );
        session.lastUpdateTime = persistedEvent.timestamp;
        return commitEventToSession(session: session, event: persistedEvent);
      } catch (e) {
        if (!retriedWithoutRawEvent &&
            config.containsKey('raw_event') &&
            _is400BadRequestError(e)) {
          retriedWithoutRawEvent = true;
          warnEventFieldsNotStored(
            persistedEvent,
            serviceName: 'VertexAiSessionService',
          );
          config.remove('raw_event');
          continue;
        }
        if (!retriedOn429 && _is429Error(e)) {
          retriedOn429 = true;
          final Duration delay =
              vertexAiAppendRetryDelayForTest ??
              const Duration(milliseconds: 1000);
          if (delay > Duration.zero) {
            await Future<void>.delayed(delay);
          }
          continue;
        }
        rethrow;
      }
    }
    return persistedEvent;
  }

  void _applyTempStateToSession(Session session, Event event) {
    if (event.actions.stateDelta.isEmpty) {
      return;
    }
    event.actions.stateDelta.forEach((String key, Object? value) {
      if (key.startsWith(State.tempPrefix)) {
        session.state[key] = value;
      }
    });
  }

  String _getReasoningEngineId(String appName) {
    if (_agentEngineId != null && _agentEngineId.isNotEmpty) {
      if (_seenAppName == null) {
        _seenAppName = appName;
      } else if (_seenAppName != appName && !_warnedMultipleAppNames) {
        _warnedMultipleAppNames = true;
        developer.log(
          'VertexAiSessionService initialized with agentEngineId=$_agentEngineId '
          'received multiple appName values ($_seenAppName, $appName). '
          'All sessions will be scoped under the same Reasoning Engine.',
          name: 'adk_dart.sessions.vertex_ai',
          level: 900,
        );
      }
      return _agentEngineId;
    }
    if (RegExp(r'^\d+$').hasMatch(appName)) {
      return appName;
    }
    final RegExp pattern = RegExp(
      r'^projects\/([a-zA-Z0-9-_]+)\/locations\/([a-zA-Z0-9-_]+)\/reasoningEngines\/(\d+)$',
    );
    final Match? match = pattern.firstMatch(appName);
    if (match == null) {
      throw ArgumentError(
        'App name $appName is not valid. It should either be the full '
        'ReasoningEngine resource name, or the reasoning engine id.',
      );
    }
    return match.group(3)!;
  }
}

Map<String, Object?> _contentToApiJson(Content content) {
  final Map<String, Object?> payload = <String, Object?>{
    'parts': content.parts.map(_partToApiJson).toList(growable: false),
  };
  if (content.role != null) {
    payload['role'] = content.role!;
  }
  return payload;
}

Map<String, Object?> _partToApiJson(Part part) {
  final Map<String, Object?> payload = <String, Object?>{};
  if (part.text != null) {
    payload['text'] = part.text!;
  }
  if (part.thought) {
    payload['thought'] = true;
  }
  if (part.thoughtSignature != null) {
    payload['thought_signature'] = base64Encode(part.thoughtSignature!);
  }
  if (part.functionCall != null) {
    payload['function_call'] = <String, Object?>{
      'name': part.functionCall!.name,
      if (part.functionCall!.args.isNotEmpty)
        'args': Map<String, dynamic>.from(part.functionCall!.args),
      if (part.functionCall!.id != null) 'id': part.functionCall!.id!,
      if (part.functionCall!.partialArgs != null)
        'partial_args': part.functionCall!.partialArgs!
            .map((Map<String, Object?> row) => Map<String, Object?>.from(row))
            .toList(growable: false),
      if (part.functionCall!.willContinue != null)
        'will_continue': part.functionCall!.willContinue!,
    };
  }
  if (part.functionResponse != null) {
    payload['function_response'] = <String, Object?>{
      'name': part.functionResponse!.name,
      if (part.functionResponse!.response.isNotEmpty)
        'response': Map<String, dynamic>.from(part.functionResponse!.response),
      if (part.functionResponse!.id != null) 'id': part.functionResponse!.id!,
    };
  }
  if (part.inlineData != null) {
    payload['inline_data'] = <String, Object?>{
      'mime_type': part.inlineData!.mimeType,
      'data': base64Encode(part.inlineData!.data),
      if (part.inlineData!.displayName != null)
        'display_name': part.inlineData!.displayName!,
    };
  }
  if (part.fileData != null) {
    payload['file_data'] = <String, Object?>{
      'file_uri': part.fileData!.fileUri,
      if (part.fileData!.mimeType != null)
        'mime_type': part.fileData!.mimeType!,
      if (part.fileData!.displayName != null)
        'display_name': part.fileData!.displayName!,
    };
  }
  if (part.executableCode != null) {
    payload['executable_code'] = part.executableCode;
  }
  if (part.codeExecutionResult != null) {
    payload['code_execution_result'] = part.codeExecutionResult;
  }
  return payload;
}

Map<String, Object?>? _getRawEvent(Map<String, Object?> apiEvent) {
  final Object? raw = apiEvent['raw_event'] ?? apiEvent['rawEvent'];
  if (raw is Map) {
    final Map<String, Object?> mapped = _asStringMap(raw);
    return mapped.isEmpty ? null : mapped;
  }
  return null;
}

Event? _eventFromApiJson(Map<String, Object?> apiEvent) {
  final Map<String, Object?>? rawEvent = _getRawEvent(apiEvent);
  if (rawEvent != null) {
    final String? apiInvocationId = _readStringByKeys(apiEvent, const <String>[
      'invocation_id',
      'invocationId',
    ]);
    final String? apiAuthor = _readStringByKeys(apiEvent, const <String>[
      'author',
    ]);
    final String? rawId = _readStringByKeys(rawEvent, const <String>['id']);
    final String resolvedId =
        (rawId != null && rawId.isNotEmpty)
        ? rawId
        : (_extractEventId(apiEvent) ?? Event.newId());
    final double? apiTimestamp = _parseTimestamp(apiEvent['timestamp']);
    final Event decoded = decodeEventData(
      rawEvent,
      id: resolvedId,
      invocationId: apiInvocationId,
      timestamp: apiTimestamp,
    );
    final Map<String, Object?> rawActions = _asStringMap(rawEvent['actions']);
    final Object? rawWidgets =
        rawActions['render_ui_widgets'] ?? rawActions['renderUiWidgets'];
    if (rawWidgets is List && decoded.actions.renderUiWidgets.isEmpty) {
      final List<UiWidget> restoredWidgets = <UiWidget>[];
      for (final Object? item in rawWidgets) {
        if (item is Map) {
          final Map<String, Object?> widgetMap = _asStringMap(item);
          restoredWidgets.add(
            UiWidget(
              id: '${widgetMap['id'] ?? ''}',
              provider: '${widgetMap['provider'] ?? ''}',
              payload: _asStringMap(widgetMap['payload']),
            ),
          );
        }
      }
      if (restoredWidgets.isNotEmpty) {
        decoded.actions = decoded.actions.copyWith(
          renderUiWidgets: restoredWidgets,
        );
      }
    }
    if (apiAuthor != null && apiAuthor.isNotEmpty) {
      decoded.author = apiAuthor;
    }
    if (!rawEvent.containsKey('long_running_tool_ids_json') &&
        !rawEvent.containsKey('longRunningToolIds') &&
        !rawEvent.containsKey('long_running_tool_ids')) {
      decoded.longRunningToolIds = null;
    }
    return decoded;
  }

  final String invocationId =
      _readStringByKeys(apiEvent, const <String>[
        'invocation_id',
        'invocationId',
      ]) ??
      '';
  final String author =
      _readStringByKeys(apiEvent, const <String>['author']) ?? '';
  final String id =
      _extractEventId(apiEvent) ??
      (invocationId.isNotEmpty ? invocationId : Event.newId());
  final double timestamp = _parseTimestamp(apiEvent['timestamp']) ?? getTime();

  final Map<String, Object?> actionsJson = _asStringMap(apiEvent['actions']);
  final Map<String, Object?> metadata = _asStringMap(
    apiEvent['event_metadata'],
  );
  final Content? content = _contentFromApiJson(
    _asStringMap(apiEvent['content']),
  );
  final Map<String, dynamic> customMetadata = _asDynamicMap(
    metadata['custom_metadata'],
  );
  final Map<String, Object?> compactionMetadataRaw = _asObjectMap(
    customMetadata.remove(_compactionCustomMetadataKey),
  );
  final Map<String, Object?> usageMetadataRaw = _asObjectMap(
    customMetadata.remove(_usageMetadataCustomMetadataKey),
  );
  final Map<String, Object?>? compactionMetadata = compactionMetadataRaw.isEmpty
      ? null
      : compactionMetadataRaw;
  final Map<String, Object?>? usageMetadata = usageMetadataRaw.isEmpty
      ? null
      : usageMetadataRaw;
  final EventCompaction? compaction = _compactionFromApiJson(
    compactionMetadata,
  );
  final Map<String, dynamic>? userCustomMetadata = customMetadata.isEmpty
      ? null
      : customMetadata;

  return Event(
    id: id,
    invocationId: invocationId,
    author: author,
    timestamp: timestamp,
    content: content,
    actions: EventActions(
      skipSummarization: _asBool(actionsJson['skip_summarization']),
      stateDelta: _asObjectMap(actionsJson['state_delta']),
      artifactDelta: _asIntMap(actionsJson['artifact_delta']),
      transferToAgent: _readStringByKeys(actionsJson, const <String>[
        'transfer_agent',
      ]),
      escalate: _asBool(actionsJson['escalate']),
      requestedAuthConfigs: _asStrictObjectMap(
        actionsJson['requested_auth_configs'],
      ),
      requestedToolConfirmations: _asStrictObjectMap(
        actionsJson['requested_tool_confirmations'],
      ),
      renderUiWidgets: _asList(
        actionsJson['render_ui_widgets'],
      ).map(_uiWidgetFromApiJson).toList(growable: false),
      route: actionsJson['route'],
      compaction: compaction,
    ),
    errorCode: _readStringByKeys(apiEvent, const <String>[
      'error_code',
      'errorCode',
    ]),
    errorMessage: _readStringByKeys(apiEvent, const <String>[
      'error_message',
      'errorMessage',
    ]),
    partial: _asBool(metadata['partial']),
    turnComplete: _asBool(
      metadata['turn_complete'] ?? metadata['turnComplete'],
    ),
    interrupted: _asBool(metadata['interrupted']),
    branch: _readStringByKeys(metadata, const <String>['branch']),
    isolationScope: _readStringByKeys(metadata, const <String>[
      'isolation_scope',
      'isolationScope',
    ]),
    nodeInfo: eventNodeInfoFromJson(
      _asObjectMap(metadata['node_info'] ?? metadata['nodeInfo']),
    ),
    customMetadata: userCustomMetadata,
    groundingMetadata: metadata['grounding_metadata'],
    longRunningToolIds: _asStringSet(metadata['long_running_tool_ids']),
    usageMetadata: usageMetadata,
  );
}

EventCompaction? _compactionFromApiJson(Map<String, Object?>? json) {
  if (json == null || json.isEmpty) {
    return null;
  }
  final Content? compactedContent = _contentFromApiJson(
    _asStringMap(json['compacted_content']),
  );
  final double? startTimestamp = _asDouble(
    json['start_timestamp'] ?? json['startTimestamp'],
  );
  final double? endTimestamp = _asDouble(
    json['end_timestamp'] ?? json['endTimestamp'],
  );
  if (compactedContent == null ||
      startTimestamp == null ||
      endTimestamp == null) {
    return null;
  }
  return EventCompaction(
    startTimestamp: startTimestamp,
    endTimestamp: endTimestamp,
    compactedContent: compactedContent,
  );
}

Content? _contentFromApiJson(Map<String, Object?> json) {
  if (json.isEmpty) {
    return null;
  }
  final List<Object?> partsRaw = _asList(json['parts']);
  final List<Part> parts = <Part>[];
  for (final Object? row in partsRaw) {
    final Map<String, Object?> partJson = _asStringMap(row);
    if (partJson.isEmpty) {
      continue;
    }
    parts.add(
      Part(
        text: _readStringByKeys(partJson, const <String>['text']),
        thought: _asBool(partJson['thought']) ?? false,
        thoughtSignature: _decodeBytes(partJson['thought_signature']),
        functionCall: _functionCallFromJson(
          _asStringMap(partJson['function_call']),
        ),
        functionResponse: _functionResponseFromJson(
          _asStringMap(partJson['function_response']),
        ),
        inlineData: _inlineDataFromJson(_asStringMap(partJson['inline_data'])),
        fileData: _fileDataFromJson(_asStringMap(partJson['file_data'])),
        executableCode: partJson['executable_code'],
        codeExecutionResult: partJson['code_execution_result'],
      ),
    );
  }
  return Content(
    role: _readStringByKeys(json, const <String>['role']),
    parts: parts,
  );
}

FunctionCall? _functionCallFromJson(Map<String, Object?> json) {
  if (json.isEmpty) {
    return null;
  }
  final String? name = _readStringByKeys(json, const <String>['name']);
  if (name == null || name.isEmpty) {
    return null;
  }
  return FunctionCall(
    name: name,
    args: _asDynamicMap(json['args']),
    id: _readStringByKeys(json, const <String>['id']),
    partialArgs: _asList(json['partial_args'])
        .map(_asStringMap)
        .where((Map<String, Object?> row) => row.isNotEmpty)
        .toList(growable: false),
    willContinue: _asBool(json['will_continue']),
  );
}

FunctionResponse? _functionResponseFromJson(Map<String, Object?> json) {
  if (json.isEmpty) {
    return null;
  }
  final String? name = _readStringByKeys(json, const <String>['name']);
  if (name == null || name.isEmpty) {
    return null;
  }
  return FunctionResponse(
    name: name,
    response: _asDynamicMap(json['response']),
    id: _readStringByKeys(json, const <String>['id']),
  );
}

InlineData? _inlineDataFromJson(Map<String, Object?> json) {
  if (json.isEmpty) {
    return null;
  }
  final String? mimeType = _readStringByKeys(json, const <String>[
    'mime_type',
    'mimeType',
  ]);
  if (mimeType == null || mimeType.isEmpty) {
    return null;
  }
  final List<int>? data = _decodeBytes(json['data']);
  if (data == null) {
    return null;
  }
  return InlineData(
    mimeType: mimeType,
    data: data,
    displayName: _readStringByKeys(json, const <String>[
      'display_name',
      'displayName',
    ]),
  );
}

FileData? _fileDataFromJson(Map<String, Object?> json) {
  if (json.isEmpty) {
    return null;
  }
  final String? fileUri = _readStringByKeys(json, const <String>[
    'file_uri',
    'fileUri',
  ]);
  if (fileUri == null || fileUri.isEmpty) {
    return null;
  }
  return FileData(
    fileUri: fileUri,
    mimeType: _readStringByKeys(json, const <String>['mime_type', 'mimeType']),
    displayName: _readStringByKeys(json, const <String>[
      'display_name',
      'displayName',
    ]),
  );
}

Map<String, Object?>? _extractSessionFromCreateResponse(
  Map<String, Object?> response,
) {
  final Map<String, Object?> direct = _asStringMap(response);
  if (_readStringByKeys(direct, const <String>['name']) != null &&
      (direct.containsKey('session_state') ||
          direct.containsKey('update_time'))) {
    return direct;
  }
  final Map<String, Object?> nestedResponse = _asStringMap(
    response['response'],
  );
  if (nestedResponse.isNotEmpty) {
    return nestedResponse;
  }
  return direct.isEmpty ? null : direct;
}

String? _extractEventId(Map<String, Object?> apiEvent) {
  final String? id = _readStringByKeys(apiEvent, const <String>['id']);
  if (id != null && id.isNotEmpty) {
    return id;
  }
  final String? name = _readStringByKeys(apiEvent, const <String>['name']);
  if (name == null || name.isEmpty) {
    return null;
  }
  return name.split('/').last;
}

Map<String, Object?> _asStringMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, Object?>{};
}

Map<String, dynamic> _asDynamicMap(Object? value) {
  if (value is Map<String, dynamic>) {
    return Map<String, dynamic>.from(value);
  }
  if (value is Map<String, Object?>) {
    return value.map((String key, Object? item) => MapEntry(key, item));
  }
  if (value is Map) {
    return value.map((Object? key, Object? item) => MapEntry('$key', item));
  }
  return <String, dynamic>{};
}

List<Object?> _asList(Object? value) {
  if (value is List) {
    return List<Object?>.from(value);
  }
  return const <Object?>[];
}

Map<String, Object?> _asObjectMap(Object? value) {
  final Map<String, Object?> mapped = _asStringMap(value);
  return Map<String, Object?>.from(mapped);
}

Map<String, int> _asIntMap(Object? value) {
  final Map<String, Object?> mapped = _asStringMap(value);
  final Map<String, int> result = <String, int>{};
  mapped.forEach((String key, Object? row) {
    if (row is num) {
      result[key] = row.toInt();
    }
  });
  return result;
}

Map<String, Object> _asStrictObjectMap(Object? value) {
  final Map<String, Object?> mapped = _asStringMap(value);
  final Map<String, Object> out = <String, Object>{};
  mapped.forEach((String key, Object? row) {
    if (row != null) {
      out[key] = row;
    }
  });
  return out;
}

UiWidget _uiWidgetFromApiJson(Object? value) {
  if (value is Map<String, Object?>) {
    return UiWidget.fromJson(value);
  }
  if (value is Map) {
    return UiWidget.fromJson(
      value.map((Object? key, Object? item) => MapEntry('$key', item)),
    );
  }
  return UiWidget(id: '', provider: '');
}

Set<String>? _asStringSet(Object? value) {
  if (value is! List) {
    return null;
  }
  final Set<String> out = <String>{};
  for (final Object? item in value) {
    if (item == null) {
      continue;
    }
    out.add('$item');
  }
  return out.isEmpty ? null : out;
}

String? _readStringByKeys(Map<String, Object?> json, List<String> keys) {
  for (final String key in keys) {
    final Object? value = json[key];
    if (value == null) {
      continue;
    }
    final String text = '$value';
    if (text.isNotEmpty) {
      return text;
    }
  }
  return null;
}

bool? _asBool(Object? value) {
  if (value is bool) {
    return value;
  }
  if (value is String) {
    if (value.toLowerCase() == 'true') {
      return true;
    }
    if (value.toLowerCase() == 'false') {
      return false;
    }
  }
  return null;
}

double? _asDouble(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String && value.isNotEmpty) {
    return double.tryParse(value);
  }
  return null;
}

double? _parseTimestamp(Object? value) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String && value.isNotEmpty) {
    final DateTime? parsed = DateTime.tryParse(value);
    if (parsed != null) {
      return parsed.toUtc().microsecondsSinceEpoch /
          Duration.microsecondsPerSecond;
    }
    return double.tryParse(value);
  }
  return null;
}

List<int>? _decodeBytes(Object? value) {
  if (value is String && value.isNotEmpty) {
    try {
      return base64Decode(value);
    } on FormatException {
      return null;
    }
  }
  if (value is List<int>) {
    return List<int>.from(value);
  }
  if (value is List) {
    return value.map((Object? row) => (row as num).toInt()).toList();
  }
  return null;
}
