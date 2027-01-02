/// Microsoft Teams integration runner for ADK agents.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;

import '../../errors/already_exists_error.dart';
import '../../events/event.dart';
import '../../runners/runner.dart';
import '../../sessions/session.dart';
import '../../types/content.dart';

const String _errorReply =
    'Sorry, something went wrong while handling your message.';
const int _maxSessionLocks = 1024;

/// Derives a deterministic, URL/path-safe ADK session ID from a Teams
/// [conversationId].
///
/// Returns `'teams-<32 hex chars of SHA-256>'`.
String sessionIdForConversation(String conversationId) {
  final String digest = crypto.sha256
      .convert(utf8.encode(conversationId))
      .toString()
      .substring(0, 32);
  return 'teams-$digest';
}

/// Handler invoked by a [TeamsAgentApplication] for an incoming Teams activity.
typedef TeamsActivityHandler =
    Future<void> Function(TeamsTurnContext context, [Object? state]);

/// Minimal representation of an incoming or outgoing Microsoft Teams activity.
class TeamsActivity {
  /// Creates a [TeamsActivity].
  const TeamsActivity({
    this.type = 'message',
    this.text,
    this.fromId,
    this.fromAadObjectId,
    this.conversationId,
  });

  /// Deserializes a [TeamsActivity] from a JSON map.
  factory TeamsActivity.fromJson(Map<String, Object?> json) {
    final Object? fromObj = json['from'] ?? json['from_property'];
    final Object? convObj = json['conversation'];
    String? rawFromId;
    String? rawAadObjectId;
    if (fromObj is Map) {
      rawFromId = fromObj['id'] as String?;
      rawAadObjectId =
          (fromObj['aadObjectId'] ?? fromObj['aad_object_id']) as String?;
    } else {
      rawFromId = json['fromId'] as String?;
      rawAadObjectId =
          (json['fromAadObjectId'] ??
                  json['aadObjectId'] ??
                  json['aad_object_id'])
              as String?;
    }
    return TeamsActivity(
      type: (json['type'] as String?) ?? 'message',
      text: json['text'] as String?,
      fromId: rawFromId,
      fromAadObjectId: rawAadObjectId,
      conversationId: convObj is Map
          ? (convObj['id'] as String?)
          : (json['conversationId'] as String?),
    );
  }

  /// Activity type (for example `'message'` or `'typing'`).
  final String type;

  /// Message text payload, if any.
  final String? text;

  /// Sender channel account identifier (`from.id`).
  final String? fromId;

  /// Sender Microsoft Entra object identifier (`from.aadObjectId`).
  final String? fromAadObjectId;

  /// Resolved ADK user identifier, preferring [fromAadObjectId] over [fromId].
  String? get userId {
    if (fromAadObjectId != null && fromAadObjectId!.isNotEmpty) {
      return fromAadObjectId;
    }
    return fromId;
  }

  /// Conversation identifier (`conversation.id`).
  final String? conversationId;

  /// Serializes this activity to a JSON-compatible map.
  Map<String, Object?> toJson() => <String, Object?>{
    'type': type,
    if (text != null) 'text': text,
    if (fromId != null || fromAadObjectId != null)
      'from': <String, Object?>{
        if (fromId != null) 'id': fromId,
        if (fromAadObjectId != null) 'aadObjectId': fromAadObjectId,
      },
    if (conversationId != null)
      'conversation': <String, Object?>{'id': conversationId},
  };
}

/// Turn context passed to [TeamsActivityHandler] callbacks.
abstract class TeamsTurnContext {
  /// Incoming activity for the current turn.
  TeamsActivity get activity;

  /// Sends a reply [activityOrText] (`String` or [TeamsActivity]) to the
  /// conversation.
  Future<Object?> sendActivity(Object activityOrText);
}

/// Default in-memory [TeamsTurnContext] implementation.
class SimpleTeamsTurnContext implements TeamsTurnContext {
  /// Creates a [SimpleTeamsTurnContext] for [activity].
  SimpleTeamsTurnContext({
    required this.activity,
    this._onSendActivity,
  });

  @override
  final TeamsActivity activity;

  final Future<Object?> Function(Object activityOrText)? _onSendActivity;

  /// Activities sent during this turn (`String` or [TeamsActivity]).
  final List<Object> sentActivities = <Object>[];

  @override
  Future<Object?> sendActivity(Object activityOrText) async {
    sentActivities.add(activityOrText);
    if (_onSendActivity != null) {
      return _onSendActivity(activityOrText);
    }
    return null;
  }
}

/// Minimal contract for a Microsoft Agents SDK `AgentApplication`.
abstract class TeamsAgentApplication {
  /// Adapter used to process incoming HTTP requests, if available.
  Object? get adapter => null;

  /// Registers [handler] for activities of [activityType] (e.g. `'message'`).
  void registerActivityHandler(
    String activityType,
    TeamsActivityHandler handler,
  );
}

/// In-memory [TeamsAgentApplication] implementation for local servers and tests.
class SimpleTeamsAgentApplication extends TeamsAgentApplication {
  final Map<String, List<TeamsActivityHandler>> _handlers =
      <String, List<TeamsActivityHandler>>{};

  /// Registered handlers keyed by activity type.
  Map<String, List<TeamsActivityHandler>> get handlers =>
      Map<String, List<TeamsActivityHandler>>.unmodifiable(_handlers);

  @override
  void registerActivityHandler(
    String activityType,
    TeamsActivityHandler handler,
  ) {
    _handlers
        .putIfAbsent(activityType, () => <TeamsActivityHandler>[])
        .add(handler);
  }

  /// Decorator-style registration matching Python's `agent_app.activity("message")`.
  TeamsActivityHandler Function(TeamsActivityHandler handler) activity(
    String activityType,
  ) {
    return (TeamsActivityHandler handler) {
      registerActivityHandler(activityType, handler);
      return handler;
    };
  }

  /// Dispatches [context] to all handlers registered for `context.activity.type`.
  Future<void> dispatch(TeamsTurnContext context, [Object? state]) async {
    final List<TeamsActivityHandler>? list = _handlers[context.activity.type];
    if (list == null) {
      return;
    }
    for (final TeamsActivityHandler handler in list) {
      await handler(context, state);
    }
  }
}

/// HTTP application wrapper created by [TeamsRunner.createApp].
class TeamsHttpApp {
  /// Creates a [TeamsHttpApp].
  TeamsHttpApp({
    required this.agentApp,
    required this.authConfiguration,
    required this._onMessage,
    this.jwksFetcher,
    this.outboundTokenProvider,
  });

  /// Underlying Teams agent application.
  final TeamsAgentApplication agentApp;

  /// Authentication configuration bound to the `/api/messages` endpoint.
  final Object? authConfiguration;

  /// Optional custom JWKS JSON fetcher used during RS256 verification.
  final Future<Map<String, Object?>> Function(Uri jwksUri)? jwksFetcher;

  /// Optional provider returning an outbound Bearer token for Bot Framework
  /// reply requests.
  final Future<String?> Function()? outboundTokenProvider;

  final Future<void> Function(TeamsTurnContext context, [Object? state])
  _onMessage;

  /// Handles a decoded JSON activity payload on `/api/messages`.
  Future<List<Object>> handleMessagesPayload(
    Map<String, Object?> payload, {
    String? authorizationHeader,
  }) async {
    if (_requiresAsyncJwksValidation(authConfiguration)) {
      await validateBearerTokenAsync(
        authorizationHeader,
        jwksFetcher: jwksFetcher,
      );
    } else {
      validateBearerToken(authorizationHeader);
    }
    final TeamsActivity activity = TeamsActivity.fromJson(payload);
    final String? serviceUrl = payload['serviceUrl'] as String?;
    final String? conversationId = activity.conversationId;
    final String? activityId = payload['id'] as String?;
    final SimpleTeamsTurnContext context = SimpleTeamsTurnContext(
      activity: activity,
      onSendActivity:
          (serviceUrl != null &&
              serviceUrl.isNotEmpty &&
              conversationId != null &&
              conversationId.isNotEmpty)
          ? (Object reply) => _postReplyToServiceUrl(
              serviceUrl: serviceUrl,
              conversationId: conversationId,
              replyToId: activityId,
              activityOrText: reply,
            )
          : null,
    );
    if (agentApp is SimpleTeamsAgentApplication) {
      await (agentApp as SimpleTeamsAgentApplication).dispatch(context);
    } else if (activity.type == 'message') {
      await _onMessage(context);
    }
    return context.sentActivities;
  }

  /// Validates an incoming Bot Framework / Entra JWT bearer token against
  /// [authConfiguration] when configured.
  void validateBearerToken(String? authorizationHeader) {
    final String? expectedAudience = _extractExpectedAudience(
      authConfiguration,
    );
    if (expectedAudience == null && authConfiguration == null) {
      return;
    }
    if (authorizationHeader == null ||
        !authorizationHeader.toLowerCase().startsWith('bearer ')) {
      throw const HttpException('Missing or invalid Bearer authorization.');
    }
    final String token = authorizationHeader.substring(7).trim();
    final List<String> parts = token.split('.');
    if (parts.length != 3) {
      throw const HttpException('Invalid JWT format.');
    }
    final Object? decoded;
    try {
      final String normalized = base64Url.normalize(parts[1]);
      decoded = jsonDecode(utf8.decode(base64Url.decode(normalized)));
    } catch (_) {
      throw const HttpException('Malformed JWT claims.');
    }
    if (decoded is! Map) {
      throw const HttpException('Malformed JWT claims.');
    }
    final Object? exp = decoded['exp'];
    if (exp is num) {
      final int nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (exp.toInt() < nowSeconds) {
        throw const HttpException('JWT token has expired.');
      }
    }
    if (expectedAudience != null && expectedAudience.isNotEmpty) {
      final Object? aud = decoded['aud'];
      final bool matches = aud is String
          ? aud == expectedAudience
          : (aud is List && aud.contains(expectedAudience));
      if (!matches) {
        throw const HttpException('JWT audience mismatch.');
      }
    }
    final List<String> allowedIssuers = _extractAllowedIssuers(
      authConfiguration,
    );
    if (allowedIssuers.isNotEmpty) {
      final Object? iss = decoded['iss'];
      if (iss is! String || !allowedIssuers.contains(iss)) {
        throw const HttpException('JWT issuer mismatch.');
      }
    }
    final Object? nbf = decoded['nbf'];
    if (nbf is num) {
      final int nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (nbf.toInt() > nowSeconds + 60) {
        throw const HttpException('JWT token is not yet valid.');
      }
    }
  }

  /// Validates an incoming JWT bearer token including RS256 JWKS signature
  /// verification when `jwks` or `jwksUri` is present in [authConfiguration].
  Future<void> validateBearerTokenAsync(
    String? authorizationHeader, {
    Future<Map<String, Object?>> Function(Uri)? jwksFetcher,
  }) async {
    validateBearerToken(authorizationHeader);
    if (authorizationHeader == null ||
        !authorizationHeader.toLowerCase().startsWith('bearer ')) {
      return;
    }
    final Map<String, Object?>? jwks = await _resolveJwks(
      authConfiguration,
      fetcher: jwksFetcher ?? this.jwksFetcher,
    );
    if (jwks == null) {
      return;
    }
    final String token = authorizationHeader.substring(7).trim();
    final List<String> parts = token.split('.');
    if (parts.length != 3) {
      throw const HttpException('Invalid JWT format.');
    }
    final Object? headerObj = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[0]))),
    );
    if (headerObj is! Map) {
      throw const HttpException('Malformed JWT header.');
    }
    if (headerObj['alg'] != 'RS256') {
      throw HttpException(
        'Unsupported JWT algorithm: ${headerObj['alg']}. Expected RS256.',
      );
    }
    final String? kid = headerObj['kid'] as String?;
    final List<Object?> keys = jwks['keys'] is List
        ? (jwks['keys'] as List<Object?>)
        : const <Object?>[];
    Map<Object?, Object?>? matchingKey;
    for (final Object? entry in keys) {
      if (entry is! Map) {
        continue;
      }
      if (kid == null || entry['kid'] == kid) {
        matchingKey = entry;
        break;
      }
    }
    if (matchingKey == null) {
      throw HttpException('No matching JWKS key found for kid "$kid".');
    }
    final String? nB64 = matchingKey['n'] as String?;
    final String? eB64 = matchingKey['e'] as String?;
    if (nB64 == null || eB64 == null) {
      throw const HttpException('JWKS key is missing modulus or exponent.');
    }
    final List<int> signingInput = utf8.encode('${parts[0]}.${parts[1]}');
    final List<int> signature = base64Url.decode(base64Url.normalize(parts[2]));
    final bool valid = _verifyRsaPkcs1Sha256(
      message: signingInput,
      signature: signature,
      modulusBytes: base64Url.decode(base64Url.normalize(nB64)),
      exponentBytes: base64Url.decode(base64Url.normalize(eB64)),
    );
    if (!valid) {
      throw const HttpException('JWT signature verification failed.');
    }
  }

  static bool _requiresAsyncJwksValidation(Object? authConfig) {
    return authConfig is Map &&
        (authConfig['jwks'] is Map ||
            (authConfig['jwksUri'] is String &&
                (authConfig['jwksUri'] as String).isNotEmpty));
  }

  static List<String> _extractAllowedIssuers(Object? authConfig) {
    if (authConfig is! Map) {
      return const <String>[];
    }
    final Object? raw =
        authConfig['allowedIssuers'] ??
        authConfig['issuers'] ??
        authConfig['expectedIssuer'] ??
        authConfig['issuer'];
    if (raw is String && raw.trim().isNotEmpty) {
      return <String>[raw.trim()];
    }
    if (raw is List) {
      return raw
          .whereType<String>()
          .map((String s) => s.trim())
          .where((String s) => s.isNotEmpty)
          .toList(growable: false);
    }
    return const <String>[];
  }

  static Future<Map<String, Object?>?> _resolveJwks(
    Object? authConfig, {
    Future<Map<String, Object?>> Function(Uri)? fetcher,
  }) async {
    if (authConfig is! Map) {
      return null;
    }
    final Object? inlineJwks = authConfig['jwks'];
    if (inlineJwks is Map) {
      return inlineJwks.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
    }
    final Object? rawUri = authConfig['jwksUri'];
    if (rawUri is! String || rawUri.trim().isEmpty) {
      return null;
    }
    final Uri uri = Uri.parse(rawUri.trim());
    if (fetcher != null) {
      return fetcher(uri);
    }
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest req = await client.getUrl(uri);
      final HttpClientResponse res = await req.close();
      final String body = await utf8.decoder.bind(res).join();
      if (res.statusCode < 200 || res.statusCode >= 300) {
        throw HttpException(
          'Failed to fetch JWKS (${res.statusCode}): $body',
          uri: uri,
        );
      }
      final Object? decoded = jsonDecode(body);
      if (decoded is Map) {
        return decoded.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
      }
      throw const HttpException('JWKS response is not a JSON object.');
    } finally {
      client.close(force: true);
    }
  }

  static BigInt _bytesToBigInt(List<int> bytes) {
    BigInt result = BigInt.zero;
    for (final int byte in bytes) {
      result = (result << 8) | BigInt.from(byte & 0xff);
    }
    return result;
  }

  static List<int> _bigIntToFixedBytes(BigInt value, int length) {
    final List<int> out = List<int>.filled(length, 0);
    BigInt current = value;
    for (int i = length - 1; i >= 0; i -= 1) {
      out[i] = (current & BigInt.from(0xff)).toInt();
      current >>= 8;
    }
    return out;
  }

  static const List<int> _sha256DigestInfoPrefix = <int>[
    0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86,
    0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01, 0x05,
    0x00, 0x04, 0x20,
  ];

  static bool _verifyRsaPkcs1Sha256({
    required List<int> message,
    required List<int> signature,
    required List<int> modulusBytes,
    required List<int> exponentBytes,
  }) {
    final BigInt modulus = _bytesToBigInt(modulusBytes);
    final BigInt exponent = _bytesToBigInt(exponentBytes);
    final int k = (modulus.bitLength + 7) ~/ 8;
    if (signature.length != k || k < _sha256DigestInfoPrefix.length + 32 + 11) {
      return false;
    }
    final BigInt sigInt = _bytesToBigInt(signature);
    if (sigInt >= modulus) {
      return false;
    }
    final List<int> em = _bigIntToFixedBytes(
      sigInt.modPow(exponent, modulus),
      k,
    );
    final List<int> hash = crypto.sha256.convert(message).bytes;
    final List<int> t = <int>[..._sha256DigestInfoPrefix, ...hash];
    final int psLen = k - t.length - 3;
    if (psLen < 8 || em[0] != 0x00 || em[1] != 0x01) {
      return false;
    }
    for (int i = 2; i < 2 + psLen; i += 1) {
      if (em[i] != 0xff) {
        return false;
      }
    }
    if (em[2 + psLen] != 0x00) {
      return false;
    }
    int diff = 0;
    for (int i = 0; i < t.length; i += 1) {
      diff |= em[3 + psLen + i] ^ t[i];
    }
    return diff == 0;
  }

  Future<String?> _resolveOutboundToken() async {
    if (outboundTokenProvider != null) {
      return outboundTokenProvider!();
    }
    if (authConfiguration is Map) {
      final Map<Object?, Object?> config =
          authConfiguration as Map<Object?, Object?>;
      final Object? raw = config['accessToken'] ?? config['outboundToken'];
      if (raw is String && raw.trim().isNotEmpty) {
        return raw.trim();
      }
      final Object? provider = config['tokenProvider'];
      if (provider is Future<String?> Function()) {
        return provider();
      }
    }
    return null;
  }

  static String? _extractExpectedAudience(Object? authConfig) {
    if (authConfig == null) {
      return null;
    }
    if (authConfig is String) {
      final String trimmed = authConfig.trim();
      return trimmed.isEmpty ? null : trimmed;
    }
    if (authConfig is Map) {
      final Object? raw =
          authConfig['clientId'] ??
          authConfig['CLIENT_ID'] ??
          authConfig['appId'] ??
          authConfig['microsoftAppId'];
      if (raw is String && raw.trim().isNotEmpty) {
        return raw.trim();
      }
    }
    return null;
  }

  Future<Object?> _postReplyToServiceUrl({
    required String serviceUrl,
    required String conversationId,
    String? replyToId,
    required Object activityOrText,
  }) async {
    final String base = serviceUrl.endsWith('/')
        ? serviceUrl.substring(0, serviceUrl.length - 1)
        : serviceUrl;
    final Uri uri = Uri.parse(
      '$base/v3/conversations/${Uri.encodeComponent(conversationId)}/activities',
    );
    final Map<String, Object?> body = activityOrText is TeamsActivity
        ? activityOrText.toJson()
        : <String, Object?>{
            'type': 'message',
            'text': '$activityOrText',
            if (replyToId != null && replyToId.isNotEmpty)
              'replyToId': replyToId,
          };
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.postUrl(uri);
      request.headers.contentType = ContentType.json;
      final String? outboundToken = await _resolveOutboundToken();
      if (outboundToken != null && outboundToken.isNotEmpty) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $outboundToken',
        );
      }
      request.write(jsonEncode(body));
      final HttpClientResponse response = await request.close();
      final String text = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Bot Framework reply failed (${response.statusCode}): $text',
          uri: uri,
        );
      }
      return text.trim().isEmpty ? null : jsonDecode(text);
    } finally {
      client.close(force: true);
    }
  }
}

class _AsyncMutex {
  Future<void>? _active;

  bool get isLocked => _active != null;

  Future<T> synchronized<T>(Future<T> Function() action) async {
    while (_active != null) {
      try {
        await _active;
      } catch (_) {}
    }
    final Completer<void> completer = Completer<void>();
    _active = completer.future;
    try {
      return await action();
    } finally {
      _active = null;
      completer.complete();
    }
  }
}

/// Connects an ADK [Runner] to a Microsoft Teams [TeamsAgentApplication].
///
/// Registers a `'message'` activity handler that forwards user messages to
/// [runner], sends a typing indicator, and streams non-partial, non-thought
/// text replies back via [TeamsTurnContext.sendActivity].
class TeamsRunner {
  /// Initializes [TeamsRunner] and registers message handlers on [agentApp].
  TeamsRunner(this.runner, this.agentApp) {
    _registerHandlers();
  }

  /// Underlying ADK [Runner] that executes the agent.
  final Runner runner;

  /// Teams [TeamsAgentApplication] receiving incoming activities.
  final TeamsAgentApplication agentApp;

  final Set<Future<void>> _backgroundTasks = <Future<void>>{};
  final LinkedHashMap<(String, String), _AsyncMutex> _sessionLocks =
      LinkedHashMap<(String, String), _AsyncMutex>();

  /// Currently running background reply futures.
  Set<Future<void>> get backgroundTasks =>
      Set<Future<void>>.unmodifiable(_backgroundTasks);

  /// Waits for all currently scheduled background reply tasks to complete.
  Future<void> waitForBackgroundTasks() async {
    while (_backgroundTasks.isNotEmpty) {
      await Future.wait(List<Future<void>>.from(_backgroundTasks));
    }
  }

  void _registerHandlers() {
    agentApp.registerActivityHandler('message', _onMessage);
  }

  _AsyncMutex _getSessionLock((String, String) key) {
    final _AsyncMutex? existing = _sessionLocks.remove(key);
    if (existing != null) {
      _sessionLocks[key] = existing;
      return existing;
    }
    final _AsyncMutex lock = _AsyncMutex();
    _sessionLocks[key] = lock;
    if (_sessionLocks.length > _maxSessionLocks) {
      final List<(String, String)> keys = _sessionLocks.keys.toList(
        growable: false,
      );
      for (final (String, String) k in keys) {
        if (k == key) {
          continue;
        }
        final _AsyncMutex? candidate = _sessionLocks[k];
        if (candidate != null && !candidate.isLocked) {
          _sessionLocks.remove(k);
          break;
        }
      }
    }
    return lock;
  }

  Future<void> _onMessage(TeamsTurnContext context, [Object? state]) async {
    final TeamsActivity activity = context.activity;
    final String text = (activity.text ?? '').trim();
    if (text.isEmpty) {
      return;
    }
    final String? userId = activity.userId;
    final String? conversationId = activity.conversationId;
    if (userId == null ||
        userId.isEmpty ||
        conversationId == null ||
        conversationId.isEmpty) {
      return;
    }
    final String sessionId = sessionIdForConversation(conversationId);

    late final Future<void> task;
    task = _replyInBackground(context, userId, sessionId, text).whenComplete(
      () {
        _backgroundTasks.remove(task);
      },
    );
    _backgroundTasks.add(task);
  }

  Future<void> _replyInBackground(
    TeamsTurnContext context,
    String userId,
    String sessionId,
    String text,
  ) async {
    final _AsyncMutex lock = _getSessionLock((userId, sessionId));
    await lock.synchronized(() async {
      try {
        await context.sendActivity(const TeamsActivity(type: 'typing'));

        Session? session = await runner.sessionService.getSession(
          appName: runner.appName,
          userId: userId,
          sessionId: sessionId,
        );
        if (session == null) {
          try {
            session = await runner.sessionService.createSession(
              appName: runner.appName,
              userId: userId,
              sessionId: sessionId,
            );
          } on AlreadyExistsError {
            session = await runner.sessionService.getSession(
              appName: runner.appName,
              userId: userId,
              sessionId: sessionId,
            );
          } catch (_) {
            session = await runner.sessionService.getSession(
              appName: runner.appName,
              userId: userId,
              sessionId: sessionId,
            );
          }
          if (session == null) {
            throw StateError(
              'Failed to create or load session $sessionId for user $userId',
            );
          }
        }

        final Content userContent = Content(
          role: 'user',
          parts: <Part>[Part.text(text)],
        );

        await for (final Event event in runner.runAsync(
          userId: userId,
          sessionId: session.id,
          newMessage: userContent,
        )) {
          if (event.partial == true) {
            continue;
          }
          final bool hasContent =
              event.content != null && event.content!.parts.isNotEmpty;
          if (event.errorCode != null || event.errorMessage != null) {
            if (!hasContent) {
              await context.sendActivity(_errorReply);
              continue;
            }
          }
          if (!hasContent) {
            continue;
          }
          for (final Part part in event.content!.parts) {
            if (part.text != null &&
                part.text!.isNotEmpty &&
                !part.thought) {
              await context.sendActivity(part.text!);
            }
          }
        }
      } catch (_) {
        try {
          await context.sendActivity(_errorReply);
        } catch (_) {}
      }
    });
  }

  /// Creates a [TeamsHttpApp] wired to `/api/messages` with [authConfiguration].
  TeamsHttpApp createApp(Object? authConfiguration) {
    return TeamsHttpApp(
      agentApp: agentApp,
      authConfiguration: authConfiguration,
      onMessage: _onMessage,
    );
  }

  /// Starts an HTTP server listening on [host]:[port] for `/api/messages`.
  Future<HttpServer> start(
    Object? authConfiguration, {
    String host = 'localhost',
    int port = 3978,
  }) async {
    final TeamsHttpApp app = createApp(authConfiguration);
    final HttpServer server = await HttpServer.bind(host, port);
    server.listen((HttpRequest request) async {
      if (request.method == 'POST' && request.uri.path == '/api/messages') {
        try {
          app.validateBearerToken(
            request.headers.value(HttpHeaders.authorizationHeader),
          );
          final String body = await utf8.decoder.bind(request).join();
          final Object? decoded = body.isEmpty ? null : jsonDecode(body);
          if (decoded is Map) {
            final Map<String, Object?> map = <String, Object?>{
              for (final MapEntry<Object?, Object?> e in decoded.entries)
                '${e.key}': e.value,
            };
            await app.handleMessagesPayload(
              map,
              authorizationHeader: request.headers.value(
                HttpHeaders.authorizationHeader,
              ),
            );
          }
          request.response.statusCode = HttpStatus.ok;
        } on HttpException {
          request.response.statusCode = HttpStatus.unauthorized;
        } catch (_) {
          request.response.statusCode = HttpStatus.internalServerError;
        } finally {
          await request.response.close();
        }
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    });
    return server;
  }
}
