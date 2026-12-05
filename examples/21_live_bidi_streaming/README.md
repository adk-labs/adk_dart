# 21. Live Bidirectional Streaming (`Runner.runLive` + `GeminiWebSocketLiveSession`)

Demonstrates ADK bidirectional (Bidi) streaming using `LiveRequestQueue`, `RunConfig(streamingMode: StreamingMode.bidi)`, and `GeminiWebSocketLiveSession`.

- When `GEMINI_API_KEY` (or `GOOGLE_API_KEY`) is set, connects directly to the Gemini Live WebSocket endpoint (`BidiGenerateContent`).
- When no API key is set, starts an in-process local WebSocket server implementing the `BidiGenerateContent` wire protocol so the example runs end-to-end offline.

## Run

```bash
dart pub get
dart run bin/main.dart
```
