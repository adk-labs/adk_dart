/// Dart VM SQLite implementation of [SqliteSpanExporter].
library;

import 'dart:convert';
import 'dart:io';

import 'package:sqlite3/sqlite3.dart' as sqlite;

import '_sqlite_span_models.dart';

/// SQLite-backed [SpanExporter] implementation.
class SqliteSpanExporter implements SpanExporter {
  static const int _defaultBusyTimeoutMillis = 30000;

  /// Creates a SQLite span exporter storing data at [dbPath].
  SqliteSpanExporter({required this.dbPath}) : _storeFile = File(dbPath) {
    _ensureSchema();
  }

  /// SQLite database path.
  final String dbPath;
  final File _storeFile;
  late final sqlite.Database _database = sqlite.sqlite3.open(dbPath);
  bool _closed = false;

  void _ensureSchema() {
    final Directory parent = _storeFile.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    _database.execute('PRAGMA busy_timeout = $_defaultBusyTimeoutMillis;');
    final sqlite.ResultSet versionRows = _database.select(
      'PRAGMA user_version;',
    );
    final int userVersion = versionRows.isEmpty
        ? 0
        : (versionRows.first.values.first as int? ?? 0);
    if (userVersion >= 4) {
      return;
    }

    _database.execute('BEGIN IMMEDIATE');
    try {
      final sqlite.ResultSet lockedVersionRows = _database.select(
        'PRAGMA user_version;',
      );
      final int lockedVersion = lockedVersionRows.isEmpty
          ? 0
          : (lockedVersionRows.first.values.first as int? ?? 0);
      if (lockedVersion < 4) {
        _database.execute('''
          CREATE TABLE IF NOT EXISTS spans (
            span_id TEXT PRIMARY KEY,
            trace_id TEXT NOT NULL,
            parent_span_id TEXT,
            name TEXT NOT NULL,
            start_time_unix_nano INTEGER,
            end_time_unix_nano INTEGER,
            session_id TEXT,
            invocation_id TEXT,
            event_id TEXT,
            attributes_json TEXT NOT NULL,
            kind TEXT NOT NULL DEFAULT 'INTERNAL',
            status_code TEXT NOT NULL DEFAULT 'UNSET',
            status_description TEXT,
            events_json TEXT NOT NULL DEFAULT '[]',
            links_json TEXT NOT NULL DEFAULT '[]'
          )
        ''');
        final sqlite.ResultSet columns = _database.select(
          'PRAGMA table_info(spans);',
        );
        final Set<String> existingColumns = columns
            .map((sqlite.Row row) => '${row['name'] ?? ''}')
            .toSet();
        if (!existingColumns.contains('kind')) {
          _database.execute(
            "ALTER TABLE spans ADD COLUMN kind TEXT NOT NULL DEFAULT 'INTERNAL'",
          );
        }
        if (!existingColumns.contains('status_code')) {
          _database.execute(
            "ALTER TABLE spans ADD COLUMN status_code TEXT NOT NULL DEFAULT 'UNSET'",
          );
        }
        if (!existingColumns.contains('status_description')) {
          _database.execute(
            'ALTER TABLE spans ADD COLUMN status_description TEXT',
          );
        }
        if (!existingColumns.contains('events_json')) {
          _database.execute(
            "ALTER TABLE spans ADD COLUMN events_json TEXT NOT NULL DEFAULT '[]'",
          );
        }
        if (!existingColumns.contains('links_json')) {
          _database.execute(
            "ALTER TABLE spans ADD COLUMN links_json TEXT NOT NULL DEFAULT '[]'",
          );
        }
        _database.execute(
          'CREATE INDEX IF NOT EXISTS idx_spans_session_id ON spans(session_id)',
        );
        _database.execute(
          'CREATE INDEX IF NOT EXISTS idx_spans_trace_id ON spans(trace_id)',
        );
        _database.execute(
          'CREATE INDEX IF NOT EXISTS idx_spans_event_id ON spans(event_id)',
        );
        _database.execute('PRAGMA user_version = 4');
      }
      _database.execute('COMMIT');
    } catch (_) {
      try {
        _database.execute('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
  }

  String _serializeAttributes(Map<String, Object?> attributes) {
    try {
      return jsonEncode(_normalizeJsonValue(attributes));
    } catch (_) {
      return '{}';
    }
  }

  Map<String, Object?> _deserializeAttributes(Object? attributesJson) {
    if (attributesJson == null) {
      return <String, Object?>{};
    }
    try {
      final Object? decoded = attributesJson is String
          ? jsonDecode(attributesJson)
          : attributesJson;
      if (decoded is Map) {
        return decoded.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
      }
      return <String, Object?>{};
    } catch (_) {
      return <String, Object?>{};
    }
  }

  String _serializeEvents(List<SpanEvent> events) {
    if (events.isEmpty) {
      return '[]';
    }
    try {
      final List<Map<String, Object?>> payload = events
          .map(
            (SpanEvent event) => <String, Object?>{
              'name': event.name,
              'timestamp': event.timestampUnixNano,
              'attributes': _normalizeJsonValue(event.attributes),
            },
          )
          .toList(growable: false);
      return jsonEncode(payload);
    } catch (_) {
      return '[]';
    }
  }

  List<SpanEvent> _deserializeEvents(Object? eventsJson) {
    if (eventsJson == null) {
      return const <SpanEvent>[];
    }
    try {
      final Object? decoded = eventsJson is String
          ? jsonDecode(eventsJson)
          : eventsJson;
      if (decoded is! List) {
        return const <SpanEvent>[];
      }
      final List<SpanEvent> result = <SpanEvent>[];
      for (final Object? entry in decoded) {
        if (entry is! Map) {
          continue;
        }
        final Object? rawName = entry['name'];
        final Object? rawTimestamp =
            entry['timestamp'] ?? entry['timestamp_unix_nano'];
        final Object? rawAttributes = entry['attributes'];
        result.add(
          SpanEvent(
            name: '${rawName ?? ''}',
            timestampUnixNano: rawTimestamp is num
                ? rawTimestamp.toInt()
                : (rawTimestamp is String ? int.tryParse(rawTimestamp) : null),
            attributes: _deserializeAttributes(rawAttributes),
          ),
        );
      }
      return List<SpanEvent>.unmodifiable(result);
    } catch (_) {
      return const <SpanEvent>[];
    }
  }

  String _serializeLinks(List<SpanLink> links) {
    if (links.isEmpty) {
      return '[]';
    }
    try {
      final List<Map<String, Object?>> serialized = links
          .map((SpanLink link) {
            final Map<String, Object?>? attrs = link.attributes;
            return <String, Object?>{
              'trace_id': link.context.traceIdHex,
              'span_id': link.context.spanIdHex,
              'is_remote': link.context.isRemote,
              'trace_flags': link.context.traceFlags.value,
              'trace_state': link.context.traceState.toHeader(),
              'attributes': attrs == null ? null : _normalizeJsonValue(attrs),
            };
          })
          .toList(growable: false);
      return jsonEncode(serialized);
    } catch (_) {
      return '[]';
    }
  }

  List<SpanLink> _deserializeLinks(Object? linksJson) {
    String raw;
    if (linksJson is String) {
      raw = linksJson;
    } else if (linksJson is List<int>) {
      try {
        raw = utf8.decode(linksJson);
      } catch (_) {
        return const <SpanLink>[];
      }
    } else {
      return const <SpanLink>[];
    }
    if (raw.isEmpty) {
      return const <SpanLink>[];
    }
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const <SpanLink>[];
    }
    if (decoded is! List) {
      return const <SpanLink>[];
    }
    final List<SpanLink> links = <SpanLink>[];
    for (final Object? item in decoded) {
      if (item is! Map) {
        continue;
      }
      try {
        final Object? rawTraceId = item['trace_id'];
        final Object? rawSpanId = item['span_id'];
        final Object? rawIsRemote = item['is_remote'];
        final Object? rawTraceFlags = item['trace_flags'];
        final Object? rawTraceState = item['trace_state'];
        if (rawTraceId is! String ||
            rawSpanId is! String ||
            rawIsRemote is! bool ||
            rawTraceFlags is! int ||
            rawTraceState is! String ||
            !item.containsKey('attributes')) {
          continue;
        }
        final BigInt traceId = BigInt.parse(rawTraceId, radix: 16).toUnsigned(
          128,
        );
        final BigInt spanId = BigInt.parse(rawSpanId, radix: 16).toUnsigned(64);
        final Object? rawAttributes = item['attributes'];
        final Map<String, Object?>? attributes = rawAttributes is Map
            ? rawAttributes.map(
                (Object? key, Object? value) => MapEntry('$key', value),
              )
            : null;
        links.add(
          SpanLink(
            context: SpanContext(
              traceId: traceId,
              spanId: spanId,
              isRemote: rawIsRemote,
              traceFlags: TraceFlags(rawTraceFlags),
              traceState: TraceState.fromHeader(<String>[rawTraceState]),
            ),
            attributes: attributes,
          ),
        );
      } catch (_) {
        // Skip malformed entries without dropping the span or other links.
      }
    }
    return links;
  }

  SpanStatus _deserializeStatus(Object? rawCode, Object? rawDescription) {
    final StatusCode code = StatusCode.fromWireName(rawCode as String?);
    final String? description = rawDescription is String ? rawDescription : null;
    if (code == StatusCode.unset &&
        (description == null || description.isEmpty)) {
      return SpanStatus.unset;
    }
    return SpanStatus(statusCode: code, description: description);
  }

  @override
  SpanExportResult export(List<ReadableSpan> spans) {
    if (_closed) {
      return SpanExportResult.failure;
    }
    try {
      _database.execute('BEGIN');
      try {
        final sqlite.PreparedStatement statement = _database.prepare('''
          INSERT INTO spans (
            span_id,
            trace_id,
            parent_span_id,
            name,
            start_time_unix_nano,
            end_time_unix_nano,
            session_id,
            invocation_id,
            event_id,
            attributes_json,
            kind,
            status_code,
            status_description,
            events_json,
            links_json
          )
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          ON CONFLICT(span_id) DO UPDATE SET
            trace_id = excluded.trace_id,
            parent_span_id = excluded.parent_span_id,
            name = excluded.name,
            start_time_unix_nano = excluded.start_time_unix_nano,
            end_time_unix_nano = excluded.end_time_unix_nano,
            session_id = excluded.session_id,
            invocation_id = excluded.invocation_id,
            event_id = excluded.event_id,
            attributes_json = excluded.attributes_json,
            kind = excluded.kind,
            status_code = excluded.status_code,
            status_description = excluded.status_description,
            events_json = excluded.events_json,
            links_json = excluded.links_json
        ''');
        try {
          for (final ReadableSpan span in spans) {
            final Map<String, Object?> attributes = Map<String, Object?>.from(
              span.attributes,
            );
            final Object? sessionId =
                attributes['gcp.vertex.agent.session_id'] ??
                attributes['gen_ai.conversation.id'];
            final Object? invocationId =
                attributes['gcp.vertex.agent.invocation_id'];
            final Object? eventId = attributes['gcp.vertex.agent.event_id'];
            statement.execute(<Object?>[
              span.context.spanIdHex,
              span.context.traceIdHex,
              span.parent?.spanIdHex,
              span.name,
              span.startTimeUnixNano,
              span.endTimeUnixNano,
              sessionId == null ? null : '$sessionId',
              invocationId == null ? null : '$invocationId',
              eventId == null ? null : '$eventId',
              _serializeAttributes(attributes),
              span.kind.wireName,
              span.status.statusCode.wireName,
              span.status.description,
              _serializeEvents(span.events),
              _serializeLinks(span.links),
            ]);
          }
        } finally {
          statement.close();
        }
        _database.execute('COMMIT');
      } catch (_) {
        try {
          _database.execute('ROLLBACK');
        } catch (_) {}
        rethrow;
      }
      return SpanExportResult.success;
    } catch (_) {
      return SpanExportResult.failure;
    }
  }

  @override
  void shutdown() {
    if (_closed) {
      return;
    }
    _closed = true;
    _database.close();
  }

  @override
  bool forceFlush({int timeoutMillis = 30000}) {
    return true;
  }

  ReadableSpan _rowToReadableSpan(sqlite.Row row) {
    final String traceIdHex = '${row['trace_id'] ?? '0'}';
    final String spanIdHex = '${row['span_id'] ?? '0'}';
    final BigInt traceId = BigInt.parse(traceIdHex, radix: 16).toUnsigned(128);
    final BigInt spanId = BigInt.parse(spanIdHex, radix: 16).toUnsigned(64);

    final SpanContext context = SpanContext(
      traceId: traceId,
      spanId: spanId,
      isRemote: false,
      traceFlags: TraceFlags.sampled,
      traceState: const TraceState(),
    );

    SpanContext? parent;
    final Object? parentSpanIdHex = row['parent_span_id'];
    if (parentSpanIdHex != null && '$parentSpanIdHex'.isNotEmpty) {
      parent = SpanContext(
        traceId: traceId,
        spanId: BigInt.parse('$parentSpanIdHex', radix: 16).toUnsigned(64),
        isRemote: false,
        traceFlags: TraceFlags.sampled,
        traceState: const TraceState(),
      );
    }

    return ReadableSpan(
      name: '${row['name'] ?? ''}',
      context: context,
      parent: parent,
      attributes: _deserializeAttributes(row['attributes_json']),
      startTimeUnixNano: row['start_time_unix_nano'] as int?,
      endTimeUnixNano: row['end_time_unix_nano'] as int?,
      kind: SpanKind.fromWireName(row['kind'] as String?),
      status: _deserializeStatus(
        row['status_code'],
        row['status_description'],
      ),
      events: _deserializeEvents(row['events_json']),
      links: _deserializeLinks(row['links_json']),
    );
  }

  /// Returns all spans in traces associated with [sessionId].
  List<ReadableSpan> getAllSpansForSession(String sessionId) {
    final sqlite.ResultSet rows = _database.select(
      '''
      SELECT
        span_id,
        trace_id,
        parent_span_id,
        name,
        start_time_unix_nano,
        end_time_unix_nano,
        session_id,
        attributes_json,
        kind,
        status_code,
        status_description,
        events_json,
        links_json
      FROM spans
      WHERE trace_id IN (
        SELECT DISTINCT trace_id FROM spans WHERE session_id = ?
      )
      ORDER BY COALESCE(start_time_unix_nano, 0), span_id
    ''',
      <Object?>[sessionId],
    );

    return rows.map((sqlite.Row row) => _rowToReadableSpan(row)).toList();
  }

  /// Returns one trace row mapped by [eventId], if available.
  Map<String, Object?>? getTraceByEventId(String eventId) {
    final sqlite.ResultSet rows = _database.select(
      '''
      SELECT
        span_id,
        trace_id,
        parent_span_id,
        name,
        start_time_unix_nano,
        end_time_unix_nano,
        session_id,
        invocation_id,
        event_id,
        attributes_json,
        status_code,
        status_description,
        events_json,
        links_json
      FROM spans
      WHERE event_id = ?
      ORDER BY COALESCE(start_time_unix_nano, 0), span_id
      LIMIT 1
    ''',
      <Object?>[eventId],
    );
    if (rows.isEmpty) {
      return null;
    }
    final sqlite.Row row = rows.first;
    final SpanStatus status = _deserializeStatus(
      row['status_code'],
      row['status_description'],
    );
    final List<SpanEvent> events = _deserializeEvents(row['events_json']);
    final List<SpanLink> links = _deserializeLinks(row['links_json']);
    return <String, Object?>{
      'name': '${row['name'] ?? ''}',
      'span_id': '${row['span_id'] ?? ''}',
      'trace_id': '${row['trace_id'] ?? ''}',
      'start_time': row['start_time_unix_nano'],
      'end_time': row['end_time_unix_nano'],
      'attributes': _deserializeAttributes(row['attributes_json']),
      'parent_span_id': row['parent_span_id'],
      'event_id': row['event_id'],
      'session_id': row['session_id'],
      'invocation_id': row['invocation_id'],
      if (!status.isUnset)
        'status': <String, Object?>{
          'status_code': status.statusCode.wireName,
          if (status.description != null) 'description': status.description,
        },
      if (events.isNotEmpty)
        'events': events
            .map(
              (SpanEvent event) => <String, Object?>{
                'name': event.name,
                'timestamp': event.timestampUnixNano,
                'attributes': event.attributes,
              },
            )
            .toList(growable: false),
      if (links.isNotEmpty)
        'links': links
            .map(
              (SpanLink link) => <String, Object?>{
                'trace_id': link.context.traceIdHex,
                'span_id': link.context.spanIdHex,
                'is_remote': link.context.isRemote,
                'trace_flags': link.context.traceFlags.value,
                'trace_state': link.context.traceState.toHeader(),
                'attributes': link.attributes,
              },
            )
            .toList(growable: false),
    };
  }

  Object? _normalizeJsonValue(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is Map) {
      return value.map(
        (Object? key, Object? nestedValue) =>
            MapEntry('$key', _normalizeJsonValue(nestedValue)),
      );
    }
    if (value is Iterable) {
      return value.map(_normalizeJsonValue).toList();
    }
    return '<not serializable>';
  }
}
