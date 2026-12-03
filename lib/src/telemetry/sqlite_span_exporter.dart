/// SQLite-backed OpenTelemetry span exporter and span data models.
library;

export '_sqlite_span_models.dart';
export 'sqlite_span_exporter_store_stub.dart'
    if (dart.library.io) 'sqlite_span_exporter_store_io.dart';
