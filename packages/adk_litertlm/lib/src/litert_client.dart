/// Client abstractions and default `litertlm_dart` implementations.
library;

import 'dart:async';

import 'package:litertlm_dart/litertlm_dart.dart' as litert;

/// Conversation client abstraction for `LiteRtLmModel`.
abstract interface class LiteRtLmConversationClient {
  /// Sends [message] and awaits a complete response message.
  Future<litert.Message> sendMessage(litert.Message message);

  /// Sends [message] and streams response message chunks.
  Stream<litert.Message> sendMessageStream(litert.Message message);

  /// Releases resources associated with this conversation.
  Future<void> close();
}

/// Engine client abstraction for `LiteRtLmModel`.
abstract interface class LiteRtLmEngineClient {
  /// Opens a conversation configured with optional [config].
  Future<LiteRtLmConversationClient> createConversation([
    litert.ConversationConfig? config,
  ]);

  /// Releases resources associated with this engine.
  Future<void> close();
}

/// Default [LiteRtLmConversationClient] backed by `litertlm_dart`'s [litert.Conversation].
class DartLiteRtLmConversationClient implements LiteRtLmConversationClient {
  /// Creates a conversation client wrapping [conversation].
  DartLiteRtLmConversationClient(this.conversation);

  /// The underlying `litertlm_dart` conversation.
  final litert.Conversation conversation;

  @override
  Future<litert.Message> sendMessage(litert.Message message) =>
      conversation.sendMessage(message);

  @override
  Stream<litert.Message> sendMessageStream(litert.Message message) =>
      conversation.sendMessageStream(message);

  @override
  Future<void> close() => conversation.close();
}

/// Default [LiteRtLmEngineClient] backed by `litertlm_dart`'s [litert.Engine].
class DartLiteRtLmEngineClient implements LiteRtLmEngineClient {
  /// Creates an engine client wrapping an initialized [engine].
  DartLiteRtLmEngineClient(litert.Engine engine)
    : _engine = engine,
      _config = null;

  /// Creates an engine client that lazily initializes a [litert.Engine] from
  /// [config] on the first [createConversation] call.
  DartLiteRtLmEngineClient.fromConfig(litert.EngineConfig config)
    : _engine = null,
      _config = config;

  litert.Engine? _engine;
  final litert.EngineConfig? _config;
  Future<litert.Engine>? _pendingEngine;

  Future<litert.Engine> _ensureEngine() async {
    final litert.Engine? existing = _engine;
    if (existing != null) {
      return existing;
    }
    final Future<litert.Engine>? pending = _pendingEngine;
    if (pending != null) {
      return pending;
    }
    final litert.EngineConfig? config = _config;
    if (config == null) {
      throw StateError('LiteRtLmEngineClient has neither an Engine nor a config.');
    }
    final Future<litert.Engine> created = litert.Engine.create(config);
    _pendingEngine = created;
    try {
      final litert.Engine resolved = await created;
      _engine = resolved;
      return resolved;
    } catch (_) {
      _pendingEngine = null;
      rethrow;
    }
  }

  @override
  Future<LiteRtLmConversationClient> createConversation([
    litert.ConversationConfig? config,
  ]) async {
    final litert.Engine engine = await _ensureEngine();
    final litert.Conversation conversation = await engine.createConversation(
      config,
    );
    return DartLiteRtLmConversationClient(conversation);
  }

  @override
  Future<void> close() async {
    final litert.Engine? existing = _engine;
    if (existing != null) {
      _engine = null;
      _pendingEngine = null;
      await existing.close();
      return;
    }
    final Future<litert.Engine>? pending = _pendingEngine;
    if (pending != null) {
      _pendingEngine = null;
      final litert.Engine resolved = await pending;
      await resolved.close();
    }
  }
}
