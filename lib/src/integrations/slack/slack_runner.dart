/// Slack integration surface for running ADK agents in Slack conversations.
library;

import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import '../../events/event.dart';
import '../../platform/time.dart';
import '../../runners/runner.dart';
import '../../types/content.dart';
import '../../utils/error_reporting.dart';

const int _maxProcessedEvents = 1024;
const double _processedEventTtlSeconds = 600.0;

/// Callback used to respond into a Slack thread.
typedef SlackSay =
    Future<Map<String, Object?>> Function({
      required String text,
      String? threadTs,
    });

/// Handler invoked for one Slack event.
typedef SlackEventHandler =
    Future<void> Function(Map<String, Object?> event, SlackSay say);

/// Minimal Slack API surface needed by [SlackRunner].
abstract class SlackApiClient {
  /// Updates a previously sent message.
  Future<void> chatUpdate({
    required String channel,
    required String ts,
    required String text,
  });

  /// Deletes a previously sent message.
  Future<void> chatDelete({required String channel, required String ts});
}

/// Minimal Slack app surface needed by [SlackRunner].
abstract class SlackAppAdapter {
  /// Slack Web API client.
  SlackApiClient get client;

  /// Registers one handler for a Slack event name.
  void onEvent(String eventName, SlackEventHandler handler);
}

/// Optional mixin/interface enabling [DefaultSlackSocketModeHandler] to
/// dispatch decoded Slack Events API payloads to registered handlers.
abstract class SlackEventDispatcher {
  /// Dispatches [event] to handlers registered under [eventType].
  Future<void> dispatchEvent(
    String eventType,
    Map<String, Object?> event,
    SlackSay say,
  );
}

/// Simple in-memory [SlackAppAdapter] that supports event dispatch.
class SimpleSlackAppAdapter
    implements SlackAppAdapter, SlackEventDispatcher {
  /// Creates a [SimpleSlackAppAdapter] backed by [client].
  SimpleSlackAppAdapter(this.client);

  @override
  final SlackApiClient client;

  final Map<String, List<SlackEventHandler>> _handlers =
      <String, List<SlackEventHandler>>{};

  @override
  void onEvent(String eventName, SlackEventHandler handler) {
    _handlers
        .putIfAbsent(eventName, () => <SlackEventHandler>[])
        .add(handler);
  }

  @override
  Future<void> dispatchEvent(
    String eventType,
    Map<String, Object?> event,
    SlackSay say,
  ) async {
    final List<SlackEventHandler>? handlers = _handlers[eventType];
    if (handlers == null || handlers.isEmpty) {
      return;
    }
    for (final SlackEventHandler handler in handlers) {
      await handler(event, say);
    }
  }
}

/// Socket mode handler abstraction used by [SlackRunner.start].
abstract class SlackSocketModeHandler {
  /// Starts the socket mode event loop.
  Future<void> start();
}

/// Factory for creating socket mode handlers.
typedef SlackSocketModeHandlerFactory =
    SlackSocketModeHandler Function(SlackAppAdapter app, String appToken);

/// Runner that bridges Slack events into an ADK [Runner].
class SlackRunner {
  /// Creates a Slack runner bound to [runner] and [slackApp].
  SlackRunner(this.runner, this.slackApp, {this.socketModeHandlerFactory}) {
    _setupHandlers();
  }

  /// ADK runner used to execute the root agent.
  final Runner runner;

  /// Slack app adapter used to register event handlers.
  final SlackAppAdapter slackApp;

  /// Optional factory used to start Slack Socket Mode.
  final SlackSocketModeHandlerFactory? socketModeHandlerFactory;

  final LinkedHashMap<(String, String), double> _processedEvents =
      LinkedHashMap<(String, String), double>();

  /// Records `(channelId, ts)` and returns whether it was seen within the TTL.
  bool isDuplicateEvent(String channelId, String? ts) {
    if (ts == null || ts.isEmpty) {
      return false;
    }
    final double now = getTime();
    final double expiredBefore = now - _processedEventTtlSeconds;
    while (_processedEvents.isNotEmpty &&
        _processedEvents.values.first < expiredBefore) {
      _processedEvents.remove(_processedEvents.keys.first);
    }
    final (String, String) eventKey = (channelId, ts);
    if (_processedEvents.containsKey(eventKey)) {
      return true;
    }
    _processedEvents[eventKey] = now;
    if (_processedEvents.length > _maxProcessedEvents) {
      _processedEvents.remove(_processedEvents.keys.first);
    }
    return false;
  }

  void _setupHandlers() {
    slackApp.onEvent('app_mention', (Map<String, Object?> event, SlackSay say) {
      return handleMessage(event, say);
    });
    slackApp.onEvent('message', (
      Map<String, Object?> event,
      SlackSay say,
    ) async {
      if (!shouldHandleMessageEvent(event)) {
        return;
      }
      await handleMessage(event, say);
    });
  }

  /// Whether [event] should be handled as an incoming user message.
  static bool shouldHandleMessageEvent(Map<String, Object?> event) {
    if (event['bot_id'] != null || event['bot_profile'] != null) {
      return false;
    }
    final bool isDirectMessage = '${event['channel_type'] ?? ''}' == 'im';
    final bool inThread = event['thread_ts'] != null;
    return isDirectMessage || inThread;
  }

  /// Handles one Slack message or app mention event.
  Future<void> handleMessage(Map<String, Object?> event, SlackSay say) async {
    final String text = '${event['text'] ?? ''}'.trim();
    final String userId = '${event['user'] ?? ''}'.trim();
    final String channelId = '${event['channel'] ?? ''}'.trim();
    final String threadTs = '${event['thread_ts'] ?? event['ts'] ?? ''}'.trim();

    if (text.isEmpty || userId.isEmpty || channelId.isEmpty) {
      return;
    }
    final Object? rawEventTs = event['ts'];
    final String? eventTs = rawEventTs is String
        ? rawEventTs
        : (rawEventTs != null ? '$rawEventTs' : null);
    if (isDuplicateEvent(channelId, eventTs)) {
      return;
    }

    final String rawSessionId = threadTs.isEmpty
        ? channelId
        : '$channelId-$threadTs';
    final String sessionId = rawSessionId.replaceAll(
      RegExp(r'[^A-Za-z0-9_-]'),
      '_',
    );
    String? thinkingTs;
    try {
      final Map<String, Object?> thinkingResponse = await say(
        text: '_Thinking..._',
        threadTs: threadTs.isEmpty ? null : threadTs,
      );
      final Object? responseTs = thinkingResponse['ts'];
      if (responseTs is String && responseTs.isNotEmpty) {
        thinkingTs = responseTs;
      }

      await for (final Event event in runner.runAsync(
        userId: userId,
        sessionId: sessionId,
        newMessage: Content.userText(text),
      )) {
        final Content? content = event.content;
        if (content == null || content.parts.isEmpty) {
          continue;
        }
        for (final Part part in content.parts) {
          // Thoughts are the model's reasoning, not part of its reply.
          if (part.thought) {
            continue;
          }
          final String messageText = (part.text ?? '').trim();
          if (messageText.isEmpty) {
            continue;
          }
          if (thinkingTs != null) {
            await slackApp.client.chatUpdate(
              channel: channelId,
              ts: thinkingTs,
              text: messageText,
            );
            thinkingTs = null;
          } else {
            await say(
              text: messageText,
              threadTs: threadTs.isEmpty ? null : threadTs,
            );
          }
        }
      }

      if (thinkingTs != null) {
        await slackApp.client.chatDelete(channel: channelId, ts: thinkingTs);
      }
    } catch (error, stackTrace) {
      final String errorMessage = reportError(
        error,
        summary: 'Sorry, I encountered an error.',
        logMessage: 'Error running ADK agent for Slack',
        stackTrace: stackTrace,
      );
      if (thinkingTs != null) {
        await slackApp.client.chatUpdate(
          channel: channelId,
          ts: thinkingTs,
          text: errorMessage,
        );
      } else {
        await say(
          text: errorMessage,
          threadTs: threadTs.isEmpty ? null : threadTs,
        );
      }
    }
  }

  /// Starts Slack Socket Mode using [appToken].
  Future<void> start(String appToken) async {
    final SlackSocketModeHandler handler = socketModeHandlerFactory != null
        ? socketModeHandlerFactory!(slackApp, appToken)
        : DefaultSlackSocketModeHandler(slackApp: slackApp, appToken: appToken);
    await handler.start();
  }
}

/// Default WebSocket-based Socket Mode handler for Slack.
class DefaultSlackSocketModeHandler implements SlackSocketModeHandler {
  /// Creates a [DefaultSlackSocketModeHandler].
  DefaultSlackSocketModeHandler({
    required this.slackApp,
    required this.appToken,
    this.botToken,
    this.connectionsOpenUri,
    this.postMessageUri,
    this.eventDispatcher,
  });

  /// Slack app adapter receiving dispatched events.
  final SlackAppAdapter slackApp;

  /// Slack App-Level Token (`xapp-...`) used for `apps.connections.open`.
  final String appToken;

  /// Optional Slack Bot Token (`xoxb-...`) used for `chat.postMessage`.
  final String? botToken;

  /// Optional override for the `apps.connections.open` endpoint.
  final Uri? connectionsOpenUri;

  /// Optional override for the `chat.postMessage` endpoint.
  final Uri? postMessageUri;

  /// Optional explicit dispatcher (defaults to [slackApp] if it implements
  /// [SlackEventDispatcher]).
  final SlackEventDispatcher? eventDispatcher;

  /// Dispatches one decoded Socket Mode envelope map to registered handlers.
  Future<void> handleEnvelope(Map<Object?, Object?> envelope) async {
    if (envelope['type'] != 'events_api') {
      return;
    }
    final Object? payload = envelope['payload'];
    if (payload is! Map) {
      return;
    }
    final Object? rawEvent = payload['event'];
    if (rawEvent is! Map) {
      return;
    }
    final Map<String, Object?> event = rawEvent.map(
      (Object? key, Object? value) => MapEntry('$key', value),
    );
    final String? eventType = event['type'] as String?;
    final String? channelId = event['channel'] as String?;
    if (eventType == null || eventType.isEmpty) {
      return;
    }
    final SlackEventDispatcher? dispatcher =
        eventDispatcher ??
        (slackApp is SlackEventDispatcher
            ? slackApp as SlackEventDispatcher
            : null);
    if (dispatcher == null) {
      return;
    }
    Future<Map<String, Object?>> say({
      required String text,
      String? threadTs,
    }) async {
      if (channelId == null ||
          channelId.isEmpty ||
          botToken == null ||
          botToken!.isEmpty) {
        return const <String, Object?>{};
      }
      final Uri uri =
          postMessageUri ??
          Uri.parse('https://slack.com/api/chat.postMessage');
      final HttpClient client = HttpClient();
      try {
        final HttpClientRequest req = await client.postUrl(uri);
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $botToken');
        req.headers.contentType = ContentType.json;
        req.write(
          jsonEncode(<String, Object?>{
            'channel': channelId,
            'text': text,
            'thread_ts': ?threadTs,
          }),
        );
        final HttpClientResponse res = await req.close();
        final String body = await utf8.decoder.bind(res).join();
        final Object? decoded = body.trim().isEmpty ? null : jsonDecode(body);
        if (decoded is Map) {
          return decoded.map(
            (Object? key, Object? value) => MapEntry('$key', value),
          );
        }
        return const <String, Object?>{};
      } finally {
        client.close(force: true);
      }
    }

    await dispatcher.dispatchEvent(eventType, event, say);
  }

  @override
  Future<void> start() async {
    final Uri openUri =
        connectionsOpenUri ??
        Uri.parse('https://slack.com/api/apps.connections.open');
    final HttpClient httpClient = HttpClient();
    late final String wssUrl;
    try {
      final HttpClientRequest request = await httpClient.postUrl(openUri);
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $appToken');
      request.headers.contentType = ContentType.json;
      final HttpClientResponse response = await request.close();
      final String bodyText = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Slack apps.connections.open failed (${response.statusCode}): $bodyText',
          uri: openUri,
        );
      }
      final Object? decoded = jsonDecode(bodyText);
      if (decoded is! Map || decoded['ok'] != true || decoded['url'] is! String) {
        throw StateError('Slack apps.connections.open returned invalid payload: $bodyText');
      }
      wssUrl = decoded['url'] as String;
    } finally {
      httpClient.close(force: true);
    }

    final WebSocket socket = await WebSocket.connect(wssUrl);
    try {
      await for (final Object? rawMessage in socket) {
        if (rawMessage is! String || rawMessage.trim().isEmpty) {
          continue;
        }
        final Object? decoded = jsonDecode(rawMessage);
        if (decoded is! Map) {
          continue;
        }
        final String? envelopeId = decoded['envelope_id'] as String?;
        if (envelopeId != null && envelopeId.isNotEmpty) {
          socket.add(jsonEncode(<String, Object?>{'envelope_id': envelopeId}));
        }
        await handleEnvelope(decoded);
      }
    } finally {
      await socket.close();
    }
  }
}
