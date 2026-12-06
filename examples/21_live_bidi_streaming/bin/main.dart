/// Demonstrates bidirectional Live streaming with [Runner.runLive] and [GeminiWebSocketLiveSession].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';

/// Runs the bidirectional Live streaming example.
Future<void> main() async {
  final String? apiKey =
      Platform.environment['GEMINI_API_KEY'] ??
      Platform.environment['GOOGLE_API_KEY'];

  HttpServer? mockServer;
  Gemini model;

  if (apiKey != null && apiKey.isNotEmpty) {
    final String liveModel =
        Platform.environment['LIVE_MODEL'] ??
        'gemini-2.5-flash-native-audio-preview-09-2025';
    print('Connecting to live Gemini WebSocket ($liveModel)...');
    model = Gemini(
      model: liveModel,
      environment: <String, String>{'GEMINI_API_KEY': apiKey},
    );
  } else {
    print('GEMINI_API_KEY not set; starting local loopback BidiGenerateContent server...');
    mockServer = await _startMockLiveServer();
    model = Gemini(
      model: 'gemini-2.5-flash-native-audio-preview-09-2025',
      baseUrl: 'http://127.0.0.1:${mockServer.port}',
      apiBackendOverride: GoogleLLMVariant.geminiApi,
      environment: const <String, String>{'GEMINI_API_KEY': 'local-demo-key'},
    );
  }

  try {
    final Agent agent = Agent(
      name: 'live_assistant',
      model: model,
      instruction: 'You are a concise, helpful realtime assistant.',
    );

    final InMemoryRunner runner = InMemoryRunner(agent: agent);
    final Session session = await runner.sessionService.createSession(
      appName: runner.appName,
      userId: 'live_user',
      sessionId: 'live_session_1',
    );

    final LiveRequestQueue queue = LiveRequestQueue();
    final RunConfig runConfig = RunConfig(
      streamingMode: StreamingMode.bidi,
      responseModalities: const <String>['TEXT'],
    );

    final StreamSubscription<Event> sub = runner
        .runLive(
          userId: 'live_user',
          sessionId: session.id,
          liveRequestQueue: queue,
          runConfig: runConfig,
        )
        .listen((Event event) {
          final String text =
              event.content?.parts
                  .where((Part p) => p.text != null)
                  .map((Part p) => p.text!)
                  .join('') ??
              '';
          if (text.isNotEmpty) {
            print('[${event.author}] $text');
          }
          if (event.turnComplete == true) {
            print('[system] turnComplete=true');
          }
        });

    queue.sendContent(Content.userText('Hello! Summarize ADK Live streaming in one sentence.'));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    queue.close();

    await sub.asFuture<void>().timeout(
      const Duration(seconds: 5),
      onTimeout: () {},
    );
    await sub.cancel();
  } finally {
    await mockServer?.close(force: true);
  }
}

Future<HttpServer> _startMockLiveServer() async {
  final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((HttpRequest req) async {
    if (!WebSocketTransformer.isUpgradeRequest(req)) {
      req.response.statusCode = HttpStatus.badRequest;
      await req.response.close();
      return;
    }
    final WebSocket socket = await WebSocketTransformer.upgrade(req);
    socket.listen((Object? raw) {
      final Map<String, Object?> frame =
          (jsonDecode(raw as String) as Map).cast<String, Object?>();
      if (frame.containsKey('setup')) {
        socket.add(
          jsonEncode(<String, Object?>{
            'setupComplete': <String, Object?>{'sessionId': 'loopback-live-1'},
          }),
        );
      } else if (frame.containsKey('clientContent')) {
        socket.add(
          jsonEncode(<String, Object?>{
            'serverContent': <String, Object?>{
              'modelTurn': <String, Object?>{
                'role': 'model',
                'parts': <Map<String, Object?>>[
                  <String, Object?>{
                    'text':
                        'ADK Live streaming uses a persistent bidirectional WebSocket channel for low-latency text, audio, and tool exchanges.',
                  },
                ],
              },
              'turnComplete': true,
            },
          }),
        );
      }
    });
  });
  return server;
}
