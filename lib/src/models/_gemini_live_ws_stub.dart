/// Web/WASM stub WebSocket connector for Gemini Live API sessions.
library;

import '_gemini_live_ws.dart';

/// Throws [UnsupportedError] when no custom [GeminiWebSocketConnector] is
/// supplied on platforms without `dart:io`.
Future<GeminiWebSocketChannel> connectGeminiWebSocket(
  Uri uri, {
  Map<String, String>? headers,
}) {
  throw UnsupportedError(
    'Default dart:io WebSocket live transport is unavailable on this platform; '
    'supply a custom GeminiWebSocketConnector or liveSessionFactory.',
  );
}
