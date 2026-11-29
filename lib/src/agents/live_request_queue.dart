/// Queue models for live request streaming.
library;

import 'dart:async';
import 'dart:collection';

import '../types/content.dart';

/// Marker indicating the start of a live activity segment.
class LiveActivityStart {
  /// Creates a start marker.
  const LiveActivityStart();
}

/// Marker indicating the end of a live activity segment.
class LiveActivityEnd {
  /// Creates an end marker.
  const LiveActivityEnd();
}

/// A single queued live request payload.
class LiveRequest {
  /// Creates a live request envelope.
  LiveRequest({
    this.content,
    this.blob,
    this.activityStart,
    this.activityEnd,
    this.audioStreamEnd = false,
    this.partial = false,
    this.close = false,
    this.stateDelta,
  });

  /// Structured content payload.
  Content? content;

  /// Opaque realtime blob payload.
  Object? blob;

  /// Activity-start marker payload.
  LiveActivityStart? activityStart;

  /// Activity-end marker payload.
  LiveActivityEnd? activityEnd;

  /// Whether to signal the end of the audio stream to flush cached audio.
  bool audioStreamEnd;

  /// Whether [content] is an intermediate streamed chunk (`true`) or terminal
  /// single-value payload (`false`).
  bool partial;

  /// Whether this request closes the queue.
  bool close;

  /// Optional session state delta applied regardless of other fields.
  Map<String, Object?>? stateDelta;
}

/// In-memory FIFO queue for live requests.
class LiveRequestQueue {
  /// Creates an empty live-request queue.
  LiveRequestQueue();

  final Queue<LiveRequest> _queue = Queue<LiveRequest>();
  final Queue<Completer<LiveRequest>> _waiters = Queue<Completer<LiveRequest>>();
  bool _closed = false;

  /// Whether the client has closed this queue.
  bool get closed => _closed;

  /// Closes the queue and enqueues a terminal request.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _enqueue(LiveRequest(close: true));
  }

  /// Enqueues [content] as a live request.
  void sendContent(Content content, {bool partial = false}) {
    if (_closed) {
      return;
    }
    _enqueue(LiveRequest(content: content, partial: partial));
  }

  /// Enqueues raw realtime [blob] data.
  void sendRealtime(Object blob) {
    if (_closed) {
      return;
    }
    _enqueue(LiveRequest(blob: blob));
  }

  /// Enqueues a live activity-start marker.
  void sendActivityStart() {
    if (_closed) {
      return;
    }
    _enqueue(LiveRequest(activityStart: const LiveActivityStart()));
  }

  /// Enqueues a live activity-end marker.
  void sendActivityEnd() {
    if (_closed) {
      return;
    }
    _enqueue(LiveRequest(activityEnd: const LiveActivityEnd()));
  }

  /// Enqueues an audio-stream-end signal to force flush cached audio.
  void sendAudioStreamEnd() {
    if (_closed) {
      return;
    }
    _enqueue(LiveRequest(audioStreamEnd: true));
  }

  /// Enqueues [request] unless the queue is closed.
  void send(LiveRequest request) {
    if (request.close) {
      close();
      return;
    }
    if (_closed) {
      return;
    }
    _enqueue(request);
  }

  /// Returns the next queued request, waiting when empty.
  Future<LiveRequest> get() {
    if (_queue.isNotEmpty) {
      return Future<LiveRequest>.value(_queue.removeFirst());
    }

    final Completer<LiveRequest> waiter = Completer<LiveRequest>();
    _waiters.addLast(waiter);
    return waiter.future;
  }

  /// Returns the next queued request, or `null` if [cancelSignal] completes
  /// before a request is delivered.
  Future<LiveRequest?> getWithCancel(Future<void> cancelSignal) {
    if (_queue.isNotEmpty) {
      return Future<LiveRequest?>.value(_queue.removeFirst());
    }
    final Completer<LiveRequest> queueWaiter = Completer<LiveRequest>();
    final Completer<LiveRequest?> result = Completer<LiveRequest?>();
    _waiters.addLast(queueWaiter);
    queueWaiter.future.then((LiveRequest request) {
      if (!result.isCompleted) {
        result.complete(request);
      } else {
        _requeueFront(request);
      }
    });
    cancelSignal.whenComplete(() {
      if (!result.isCompleted) {
        _waiters.remove(queueWaiter);
        result.complete(null);
      }
    });
    return result.future;
  }

  void _requeueFront(LiveRequest request) {
    while (_waiters.isNotEmpty) {
      final Completer<LiveRequest> waiter = _waiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(request);
        return;
      }
    }
    _queue.addFirst(request);
  }

  void _enqueue(LiveRequest request) {
    while (_waiters.isNotEmpty) {
      final Completer<LiveRequest> waiter = _waiters.removeFirst();
      if (!waiter.isCompleted) {
        waiter.complete(request);
        return;
      }
    }

    _queue.addLast(request);
  }
}
