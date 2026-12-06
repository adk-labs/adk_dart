/// Web/WASM stub implementation of [SqliteSpanExporter].
library;

import '_sqlite_span_models.dart';

/// Web/WASM stub for [SqliteSpanExporter], which requires local SQLite file I/O.
class SqliteSpanExporter implements SpanExporter {
  /// Creates a SQLite span exporter stub.
  SqliteSpanExporter({required this.dbPath});

  /// SQLite database path.
  final String dbPath;

  @override
  SpanExportResult export(List<ReadableSpan> spans) {
    throw UnsupportedError(
      'SqliteSpanExporter is not supported on Web/WASM platforms.',
    );
  }

  @override
  bool forceFlush({int timeoutMillis = 30000}) => false;

  @override
  void shutdown() {}

  /// Returns all stored spans for [sessionId] (unsupported on Web/WASM).
  List<ReadableSpan> getAllSpansForSession(String sessionId) {
    throw UnsupportedError(
      'SqliteSpanExporter is not supported on Web/WASM platforms.',
    );
  }

  /// Returns trace data for [eventId] (unsupported on Web/WASM).
  Map<String, Object?>? getTraceByEventId(String eventId) {
    throw UnsupportedError(
      'SqliteSpanExporter is not supported on Web/WASM platforms.',
    );
  }

  /// Closes the exporter.
  void close() {}
}
