/// Browser/Web/WASM WebSocket implementation for Gemini Live API sessions.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import '_gemini_live_ws.dart';

@JS('WebSocket')
extension type _JsWebSocket._(JSObject _) implements JSObject {
  external factory _JsWebSocket(JSString url);
  external void send(JSString data);
  external void close([JSNumber? code, JSString? reason]);
  external set onopen(JSFunction? fn);
  external set onmessage(JSFunction? fn);
  external set onerror(JSFunction? fn);
  external set onclose(JSFunction? fn);
}

@JS()
extension type _JsMessageEvent._(JSObject _) implements JSObject {
  external JSAny? get data;
}

class _WebGeminiWebSocketChannel implements GeminiWebSocketChannel {
  _WebGeminiWebSocketChannel(this._socket, this._controller);

  final _JsWebSocket _socket;
  final StreamController<Object?> _controller;
  bool _closed = false;

  @override
  Stream<Object?> get stream => _controller.stream;

  @override
  void sendText(String text) {
    if (_closed) {
      return;
    }
    _socket.send(text.toJS);
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (_closed) {
      return;
    }
    _closed = true;
    try {
      if (code != null && reason != null) {
        _socket.close(code.toJS, reason.toJS);
      } else if (code != null) {
        _socket.close(code.toJS);
      } else {
        _socket.close();
      }
    } catch (_) {}
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

/// Connects to a Gemini Live WebSocket endpoint using browser `WebSocket`.
///
/// Browser `WebSocket` APIs do not support custom HTTP headers; pass API keys
/// or auth tokens via the endpoint query parameters when targeting browsers.
Future<GeminiWebSocketChannel> connectGeminiWebSocket(
  Uri uri, {
  Map<String, String>? headers,
}) async {
  final StreamController<Object?> controller = StreamController<Object?>();
  final _JsWebSocket socket = _JsWebSocket(uri.toString().toJS);
  final Completer<GeminiWebSocketChannel> openCompleter =
      Completer<GeminiWebSocketChannel>();
  final _WebGeminiWebSocketChannel channel = _WebGeminiWebSocketChannel(
    socket,
    controller,
  );

  socket.onopen = ((JSAny? _) {
    if (!openCompleter.isCompleted) {
      openCompleter.complete(channel);
    }
  }).toJS;

  socket.onmessage = ((_JsMessageEvent event) {
    final JSAny? data = event.data;
    if (data == null) {
      return;
    }
    if (data.isA<JSString>()) {
      controller.add((data as JSString).toDart);
    } else if (data.isA<JSArrayBuffer>()) {
      controller.add((data as JSArrayBuffer).toDart.asUint8List());
    } else if (data.isA<JSUint8Array>()) {
      final Uint8List bytes = (data as JSUint8Array).toDart;
      controller.add(bytes);
    } else {
      controller.add(data.dartify());
    }
  }).toJS;

  socket.onerror = ((JSAny? _) {
    final StateError err = StateError(
      'WebSocket error connecting to Gemini Live endpoint: $uri',
    );
    if (!openCompleter.isCompleted) {
      openCompleter.completeError(err);
    } else if (!controller.isClosed) {
      controller.addError(err);
    }
  }).toJS;

  socket.onclose = ((JSAny? _) {
    if (!openCompleter.isCompleted) {
      openCompleter.completeError(
        StateError('WebSocket closed before opening: $uri'),
      );
    }
    if (!controller.isClosed) {
      controller.close();
    }
  }).toJS;

  return openCompleter.future;
}
