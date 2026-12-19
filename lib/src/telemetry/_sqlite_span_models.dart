/// Telemetry configuration, exporters, and tracing helpers.
library;



/// Trace-state key-value container.
class TraceState {
  /// Creates trace state values.
  const TraceState([Map<String, String>? values])
    : values = values ?? const <String, String>{};

  /// Parses W3C `tracestate` header strings into a [TraceState].
  factory TraceState.fromHeader(List<String> headerList) {
    final Map<String, String> parsed = <String, String>{};
    for (final String header in headerList) {
      if (header.trim().isEmpty) {
        continue;
      }
      for (final String part in header.split(',')) {
        final String entry = part.trim();
        if (entry.isEmpty) {
          continue;
        }
        final int eq = entry.indexOf('=');
        if (eq <= 0 || eq >= entry.length - 1) {
          continue;
        }
        parsed[entry.substring(0, eq).trim()] = entry
            .substring(eq + 1)
            .trim();
      }
    }
    return parsed.isEmpty ? const TraceState() : TraceState(parsed);
  }

  /// Trace-state entries.
  final Map<String, String> values;

  /// Serializes [values] as a W3C `tracestate` header string.
  String toHeader() {
    if (values.isEmpty) {
      return '';
    }
    return values.entries
        .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
        .join(',');
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    if (other is! TraceState || other.values.length != values.length) {
      return false;
    }
    for (final MapEntry<String, String> entry in values.entries) {
      if (other.values[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(
    values.entries.map((MapEntry<String, String> e) => Object.hash(e.key, e.value)),
  );
}

/// Trace flags for span context.
class TraceFlags {
  /// Creates trace flags with raw [value].
  const TraceFlags(this.value);

  /// Raw trace flags value.
  final int value;

  /// Unsampled trace flag.
  static const TraceFlags none = TraceFlags(0x00);

  /// Sampled trace flag.
  static const TraceFlags sampled = TraceFlags(0x01);

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is TraceFlags && other.value == value);

  @override
  int get hashCode => value.hashCode;
}

/// Span context identifier fields.
class SpanContext {
  /// Creates a span context.
  ///
  /// [traceId] and [spanId] may be an `int`, a `BigInt`, or a hex `String`.
  const SpanContext({
    required Object traceId,
    required Object spanId,
    required this.isRemote,
    required this.traceFlags,
    required this.traceState,
  }) : _traceId = traceId,
       _spanId = spanId;

  final Object _traceId;
  final Object _spanId;

  /// Trace id as an unsigned [BigInt] (supports 128-bit trace IDs).
  BigInt get traceId => _toBigInt(_traceId, bitWidth: 128);

  /// Span id as an unsigned [BigInt] (supports unsigned 64-bit span IDs).
  BigInt get spanId => _toBigInt(_spanId, bitWidth: 64);

  /// Whether this context is remote.
  final bool isRemote;

  /// Trace flags.
  final TraceFlags traceFlags;

  /// Trace state.
  final TraceState traceState;

  /// 32-character hexadecimal trace id.
  String get traceIdHex => _toNormalizedHex(_traceId, width: 32);

  /// 16-character hexadecimal span id.
  String get spanIdHex => _toNormalizedHex(_spanId, width: 16);

  static BigInt _toBigInt(Object raw, {required int bitWidth}) {
    if (raw is BigInt) {
      return raw.toUnsigned(bitWidth);
    }
    if (raw is int) {
      return BigInt.from(raw).toUnsigned(bitWidth);
    }
    if (raw is String) {
      final String cleaned = _stripHexPrefix(raw);
      if (cleaned.isEmpty) {
        return BigInt.zero;
      }
      return BigInt.parse(cleaned, radix: 16).toUnsigned(bitWidth);
    }
    return BigInt.parse('$raw', radix: 16).toUnsigned(bitWidth);
  }

  static String _toNormalizedHex(Object raw, {required int width}) {
    if (raw is String) {
      final String cleaned = _stripHexPrefix(raw).toLowerCase();
      if (cleaned.length >= width) {
        return cleaned;
      }
      return cleaned.padLeft(width, '0');
    }
    return _toBigInt(
      raw,
      bitWidth: width * 4,
    ).toRadixString(16).padLeft(width, '0');
  }

  static String _stripHexPrefix(String value) {
    final String trimmed = value.trim();
    if (trimmed.startsWith('0x') || trimmed.startsWith('0X')) {
      return trimmed.substring(2);
    }
    return trimmed;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) {
      return true;
    }
    return other is SpanContext &&
        other.traceIdHex == traceIdHex &&
        other.spanIdHex == spanIdHex &&
        other.isRemote == isRemote &&
        other.traceFlags == traceFlags &&
        other.traceState == traceState;
  }

  @override
  int get hashCode =>
      Object.hash(traceIdHex, spanIdHex, isRemote, traceFlags, traceState);
}

/// OpenTelemetry span kind classification.
enum SpanKind {
  /// Default internal operation.
  internal('INTERNAL'),

  /// Server-side request handling.
  server('SERVER'),

  /// Outgoing client request.
  client('CLIENT'),

  /// Asynchronous message producer.
  producer('PRODUCER'),

  /// Asynchronous message consumer.
  consumer('CONSUMER');

  const SpanKind(this.wireName);

  /// Uppercase OpenTelemetry wire representation.
  final String wireName;

  /// Resolves a [SpanKind] from its [wireName], defaulting to [SpanKind.internal].
  static SpanKind fromWireName(String? value) {
    final String normalized = (value ?? '').trim().toUpperCase();
    for (final SpanKind kind in SpanKind.values) {
      if (kind.wireName == normalized) {
        return kind;
      }
    }
    return SpanKind.internal;
  }
}

/// OpenTelemetry span status code classification.
enum StatusCode {
  /// Default unset status.
  unset('UNSET'),

  /// Operation completed successfully.
  ok('OK'),

  /// Operation encountered an error.
  error('ERROR');

  const StatusCode(this.wireName);

  /// Uppercase OpenTelemetry wire representation.
  final String wireName;

  /// Resolves a [StatusCode] from its [wireName], defaulting to [StatusCode.unset].
  static StatusCode fromWireName(String? value) {
    final String normalized = (value ?? '').trim().toUpperCase();
    for (final StatusCode code in StatusCode.values) {
      if (code.wireName == normalized) {
        return code;
      }
    }
    return StatusCode.unset;
  }
}

/// OpenTelemetry span status consisting of a [statusCode] and optional [description].
class SpanStatus {
  /// Creates a span status.
  const SpanStatus({
    this.statusCode = StatusCode.unset,
    this.description,
  });

  /// Default unset span status.
  static const SpanStatus unset = SpanStatus();

  /// Status code (`UNSET`, `OK`, or `ERROR`).
  final StatusCode statusCode;

  /// Optional human-readable description (typically set for [StatusCode.error]).
  final String? description;

  /// Whether this status represents the default unset state.
  bool get isUnset =>
      statusCode == StatusCode.unset &&
      (description == null || description!.isEmpty);
}

/// Event recorded during a span's lifetime.
class SpanEvent {
  /// Creates a span event.
  SpanEvent({
    required this.name,
    Map<String, Object?>? attributes,
    this.timestampUnixNano,
  }) : attributes = attributes ?? <String, Object?>{};

  /// Event name.
  final String name;

  /// Event attributes.
  final Map<String, Object?> attributes;

  /// Event timestamp in Unix nanoseconds.
  final int? timestampUnixNano;

  /// Timestamp alias matching OpenTelemetry Python `Event.timestamp`.
  int? get timestamp => timestampUnixNano;
}

/// Link from a span to another span context.
class SpanLink {
  /// Creates a span link referencing [context] with optional [attributes].
  SpanLink({
    required this.context,
    Map<String, Object?>? attributes,
  }) : attributes = attributes == null
           ? null
           : Map<String, Object?>.unmodifiable(attributes);

  /// Linked span context.
  final SpanContext context;

  /// Optional link attributes.
  final Map<String, Object?>? attributes;
}

/// Readable span model used for export and retrieval.
class ReadableSpan {
  /// Creates a readable span.
  ReadableSpan({
    required this.name,
    required this.context,
    this.parent,
    Map<String, Object?>? attributes,
    this.startTimeUnixNano,
    this.endTimeUnixNano,
    this.kind = SpanKind.internal,
    this.status = SpanStatus.unset,
    List<SpanEvent>? events,
    List<SpanLink>? links,
  }) : attributes = attributes ?? <String, Object?>{},
       events = events ?? const <SpanEvent>[],
       links = links == null
           ? const <SpanLink>[]
           : List<SpanLink>.unmodifiable(links);

  /// Span name.
  final String name;

  /// Span context.
  final SpanContext context;

  /// Parent span context, if present.
  final SpanContext? parent;

  /// Span attributes.
  final Map<String, Object?> attributes;

  /// Span start time in Unix nanoseconds.
  final int? startTimeUnixNano;

  /// Span end time in Unix nanoseconds.
  final int? endTimeUnixNano;

  /// OpenTelemetry span kind.
  final SpanKind kind;

  /// OpenTelemetry span status.
  final SpanStatus status;

  /// Events recorded on this span.
  final List<SpanEvent> events;

  /// Links from this span to other span contexts.
  final List<SpanLink> links;
}

/// Export result status.
enum SpanExportResult {
  /// Spans were exported and persisted without error.
  success,

  /// Exporting or persisting spans failed.
  failure,
}

/// Span exporter interface.
abstract class SpanExporter {
  /// Exports [spans] and returns export status.
  SpanExportResult export(List<ReadableSpan> spans);

  /// Shuts down exporter resources.
  void shutdown();

  /// Flushes buffered spans before timeout.
  bool forceFlush({int timeoutMillis = 30000});
}

