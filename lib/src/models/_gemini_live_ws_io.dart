/// `dart:io` WebSocket implementation for Gemini Live API sessions.
library;

import 'dart:async';
import 'dart:io';

import '_gemini_live_ws.dart';

class _IoGeminiWebSocketChannel implements GeminiWebSocketChannel {
  _IoGeminiWebSocketChannel(this._socket);

  final WebSocket _socket;

  @override
  Stream<Object?> get stream => _socket;

  @override
  void sendText(String text) {
    _socket.add(text);
  }

  @override
  Future<void> close([int? code, String? reason]) {
    return _socket.close(code, reason);
  }
}

/// Connects to a Gemini Live WebSocket endpoint using `dart:io` [WebSocket].
Future<GeminiWebSocketChannel> connectGeminiWebSocket(
  Uri uri, {
  Map<String, String>? headers,
}) async {
  final WebSocket socket = await WebSocket.connect(
    uri.toString(),
    headers: headers,
  );
  return _IoGeminiWebSocketChannel(socket);
}
