/// Platform-conditional WebSocket transport primitives for Gemini Live API.
library;

import 'dart:async';

import '_gemini_live_ws_stub.dart'
    if (dart.library.io) '_gemini_live_ws_io.dart'
    if (dart.library.js_interop) '_gemini_live_ws_web.dart'
    as impl;

/// Minimal bidirectional text WebSocket channel used by Gemini Live sessions.
abstract class GeminiWebSocketChannel {
  /// Stream of incoming text or binary frames from the WebSocket server.
  Stream<Object?> get stream;

  /// Sends a JSON-encoded text frame to the WebSocket server.
  void sendText(String text);

  /// Closes the WebSocket connection cleanly.
  Future<void> close([int? code, String? reason]);
}

/// Factory callback that opens a [GeminiWebSocketChannel] to [uri].
typedef GeminiWebSocketConnector =
    Future<GeminiWebSocketChannel> Function(
      Uri uri, {
      Map<String, String>? headers,
    });

/// Connects a WebSocket channel to [uri] using the current platform backend.
Future<GeminiWebSocketChannel> connectGeminiWebSocket(
  Uri uri, {
  Map<String, String>? headers,
}) => impl.connectGeminiWebSocket(uri, headers: headers);
