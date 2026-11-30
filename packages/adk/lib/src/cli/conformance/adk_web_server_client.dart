/// Lightweight HTTP client for ADK web-server conformance flows.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Minimal ADK web-server API client used by conformance utilities.
class AdkWebServerClient {
  /// Creates a client targeting [baseUri] with an optional [timeout].
  AdkWebServerClient(
    this.baseUri, {
    HttpClient? httpClient,
    this.timeout = const Duration(seconds: 30),
  }) : _httpClient = httpClient ?? HttpClient() {
    _httpClient.connectionTimeout = timeout;
  }

  /// Base URI of the target ADK server.
  final Uri baseUri;
  final HttpClient _httpClient;

  /// Request timeout applied to HTTP calls.
  final Duration timeout;

  /// Closes the underlying HTTP client.
  Future<void> close() async {
    _httpClient.close(force: true);
  }

  /// Creates a session for [userId], optionally scoped to [appName].
  Future<Map<String, Object?>> createSession({
    required String userId,
    String? appName,
    Map<String, Object?>? state,
  }) async {
    if (appName == null || appName.trim().isEmpty) {
      return requestJson('POST', '/api/sessions', <String, Object?>{
        'userId': userId,
      });
    }
    return requestJson(
      'POST',
      '/apps/${Uri.encodeComponent(appName)}/users/${Uri.encodeComponent(userId)}/sessions',
      <String, Object?>{
        if (state case final Map<String, Object?> nonNullState)
          'state': nonNullState,
      },
    );
  }

  /// Fetches session details for [appName], [userId], and [sessionId].
  Future<Map<String, Object?>> getSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    return requestJson(
      'GET',
      '/apps/${Uri.encodeComponent(appName)}/users/${Uri.encodeComponent(userId)}/sessions/${Uri.encodeComponent(sessionId)}',
      null,
    );
  }

  /// Updates session state without running the agent.
  Future<Map<String, Object?>> updateSession({
    required String appName,
    required String userId,
    required String sessionId,
    required Map<String, Object?> stateDelta,
  }) async {
    return requestJson(
      'PATCH',
      '/apps/${Uri.encodeComponent(appName)}/users/${Uri.encodeComponent(userId)}/sessions/${Uri.encodeComponent(sessionId)}',
      <String, Object?>{'state_delta': stateDelta},
    );
  }

  /// Deletes a session for [appName], [userId], and [sessionId].
  Future<void> deleteSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {
    await requestJson(
      'DELETE',
      '/apps/${Uri.encodeComponent(appName)}/users/${Uri.encodeComponent(userId)}/sessions/${Uri.encodeComponent(sessionId)}',
      null,
    );
  }

  /// Returns server version metadata from `/version`.
  Future<Map<String, Object?>> getVersionData() async {
    return requestJson('GET', '/version', null);
  }

  /// Retrieves metadata for a specific artifact [version].
  Future<Map<String, Object?>> getArtifactVersionMetadata({
    required String appName,
    required String userId,
    required String sessionId,
    required String artifactName,
    required int version,
  }) async {
    return requestJson(
      'GET',
      '/apps/${Uri.encodeComponent(appName)}/users/${Uri.encodeComponent(userId)}/sessions/${Uri.encodeComponent(sessionId)}/artifacts/${Uri.encodeComponent(artifactName)}/versions/$version/metadata',
      null,
    );
  }

  /// Lists metadata for all versions of an artifact.
  Future<List<Map<String, Object?>>> listArtifactVersionsMetadata({
    required String appName,
    required String userId,
    required String sessionId,
    required String artifactName,
  }) async {
    final Object? decoded = await _requestJsonValue(
      'GET',
      '/apps/${Uri.encodeComponent(appName)}/users/${Uri.encodeComponent(userId)}/sessions/${Uri.encodeComponent(sessionId)}/artifacts/${Uri.encodeComponent(artifactName)}/versions/metadata',
      null,
    );
    if (decoded is! List) {
      throw const FormatException('Response must be a JSON list.');
    }
    return decoded
        .whereType<Map>()
        .map(
          (Map item) =>
              item.map((Object? key, Object? value) => MapEntry('$key', value)),
        )
        .toList(growable: false);
  }

  /// Runs an agent via `/run_sse` and incrementally yields decoded event payloads.
  Stream<Map<String, Object?>> runAgent({
    required String appName,
    required String userId,
    required String sessionId,
    Object? newMessage,
    Map<String, Object?>? stateDelta,
    bool streaming = false,
    String? mode,
    String? testCaseDir,
    int? userMessageIndex,
  }) async* {
    Map<String, Object?>? effectiveStateDelta = stateDelta == null
        ? null
        : Map<String, Object?>.from(stateDelta);

    if (mode != null) {
      if (testCaseDir == null || userMessageIndex == null) {
        throw ArgumentError(
          'testCaseDir and userMessageIndex must be provided when mode is specified',
        );
      }
      effectiveStateDelta ??= <String, Object?>{};
      final Map<String, Object?> modeConfig = <String, Object?>{
        'dir': testCaseDir,
        'user_message_index': userMessageIndex,
        'streaming_mode': streaming ? 'sse' : 'none',
      };
      if (mode == 'replay') {
        effectiveStateDelta['_adk_replay_config'] = modeConfig;
      } else if (mode == 'record') {
        effectiveStateDelta['_adk_recordings_config'] = modeConfig;
      } else {
        throw ArgumentError.value(mode, 'mode', 'Unsupported mode');
      }
    }

    final Uri uri = baseUri.resolve('/run_sse');
    final HttpClientRequest request = await _httpClient
        .postUrl(uri)
        .timeout(timeout);
    request.headers.contentType = ContentType.json;
    request.write(
      jsonEncode(<String, Object?>{
        'app_name': appName,
        'user_id': userId,
        'session_id': sessionId,
        if (newMessage case final Object message) 'new_message': message,
        if (effectiveStateDelta case final Map<String, Object?> nonNullDelta)
          'state_delta': nonNullDelta,
        'streaming': streaming,
      }),
    );
    final HttpClientResponse response = await request.close().timeout(timeout);
    if (response.statusCode >= 400) {
      final String body = await utf8.decoder
          .bind(response)
          .join()
          .timeout(timeout);
      throw HttpException(
        'Request failed with ${response.statusCode}: $body',
        uri: uri,
      );
    }

    await for (final String line
        in utf8.decoder.bind(response).transform(const LineSplitter())) {
      final String trimmed = line.trim();
      if (!trimmed.startsWith('data:')) {
        continue;
      }
      final String payload = trimmed.substring('data:'.length).trim();
      if (payload.isEmpty) {
        continue;
      }
      final Object? decoded = jsonDecode(payload);
      if (decoded is! Map) {
        continue;
      }
      final Map<String, Object?> data = decoded.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
      if (data.containsKey('error')) {
        throw StateError('${data['error']}');
      }
      yield data;
    }
  }

  /// Runs an agent via `/run_sse` and returns all decoded event payloads.
  Future<List<Map<String, Object?>>> runAgentSse({
    required String appName,
    required String userId,
    required String sessionId,
    Object? newMessage,
    Map<String, Object?>? stateDelta,
    bool streaming = false,
    String? mode,
    String? testCaseDir,
    int? userMessageIndex,
  }) {
    return runAgent(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      newMessage: newMessage,
      stateDelta: stateDelta,
      streaming: streaming,
      mode: mode,
      testCaseDir: testCaseDir,
      userMessageIndex: userMessageIndex,
    ).toList();
  }

  /// Sends a user [text] message to a legacy session endpoint.
  Future<Map<String, Object?>> sendMessage({
    required String sessionId,
    required String userId,
    required String text,
  }) async {
    return requestJson(
      'POST',
      '/api/sessions/$sessionId/messages',
      <String, Object?>{'userId': userId, 'text': text},
    );
  }

  /// Reads legacy event history for [sessionId] and [userId].
  Future<Map<String, Object?>> getEvents({
    required String sessionId,
    required String userId,
  }) async {
    final Uri uri = baseUri.resolve(
      '/api/sessions/$sessionId/events?userId=${Uri.encodeQueryComponent(userId)}',
    );
    final HttpClientRequest request = await _httpClient
        .getUrl(uri)
        .timeout(timeout);
    final HttpClientResponse response = await request.close().timeout(timeout);
    final String body = await utf8.decoder
        .bind(response)
        .join()
        .timeout(timeout);
    if (response.statusCode >= 400) {
      throw HttpException(
        'Request failed with ${response.statusCode}: $body',
        uri: uri,
      );
    }
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      throw const FormatException('Response must be a JSON object.');
    }
    return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
  }

  /// Performs an HTTP request against the base server URI and decodes the JSON map.
  Future<Map<String, Object?>> requestJson(
    String method,
    String path, [
    Map<String, Object?>? payload,
  ]) async {
    final Object? decoded = await _requestJsonValue(method, path, payload);
    if (decoded == null) {
      return <String, Object?>{};
    }
    if (decoded is! Map) {
      throw const FormatException('Response must be a JSON object.');
    }
    return decoded.map((Object? key, Object? value) => MapEntry('$key', value));
  }

  Future<Object?> _requestJsonValue(
    String method,
    String path,
    Map<String, Object?>? payload,
  ) async {
    final Uri uri = baseUri.resolve(path);
    final HttpClientRequest request = switch (method.toUpperCase()) {
      'POST' => await _httpClient.postUrl(uri).timeout(timeout),
      'GET' => await _httpClient.getUrl(uri).timeout(timeout),
      'DELETE' => await _httpClient.deleteUrl(uri).timeout(timeout),
      'PATCH' => await _httpClient.patchUrl(uri).timeout(timeout),
      _ => throw ArgumentError('Unsupported HTTP method: $method'),
    };
    if (payload != null) {
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(payload));
    }
    final HttpClientResponse response = await request.close().timeout(timeout);
    final String body = await utf8.decoder
        .bind(response)
        .join()
        .timeout(timeout);
    if (response.statusCode >= 400) {
      throw HttpException(
        'Request failed with ${response.statusCode}: $body',
        uri: uri,
      );
    }
    if (body.trim().isEmpty) {
      return null;
    }
    return jsonDecode(body);
  }
}
