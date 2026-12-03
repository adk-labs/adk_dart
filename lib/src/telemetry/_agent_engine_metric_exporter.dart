/// Request-driven metric reader and span processor for Agent Engine.
library;

import 'dart:async';
import '../utils/system_environment/system_environment.dart';

import 'setup.dart';

/// Default OTel metric export interval env var.
const String otelMetricExportIntervalEnvVar = 'OTEL_METRIC_EXPORT_INTERVAL';

/// Default OTel metric export timeout env var.
const String otelMetricExportTimeoutEnvVar = 'OTEL_METRIC_EXPORT_TIMEOUT';

/// Env var overriding the minimum collect spacing on Agent Engine (ms).
const String googleCloudAgentEngineMetricsCollectionIntervalFloorMsEnvVar =
    'GOOGLE_CLOUD_AGENT_ENGINE_METRICS_COLLECTION_INTERVAL_FLOOR_MS';

/// Single minimum spacing (ms) between metric exports to telemetry.googleapis.com.
const double minExportIntervalMs = 5000.0;

const String _genAiOperationNameKey = 'gen_ai.operation.name';

double _readEnvDouble(
  String name,
  double defaultValue, {
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  final String? raw = env[name];
  if (raw == null || raw.trim().isEmpty) {
    return defaultValue;
  }
  return double.tryParse(raw.trim()) ?? defaultValue;
}

double _defaultNowSeconds() =>
    DateTime.now().microsecondsSinceEpoch / 1000000.0;

/// A [MetricReader] whose collects are driven by the request lifecycle.
class RequestDrivenMetricReader implements MetricReader {
  /// Creates a request-driven metric reader wrapping [exporter].
  RequestDrivenMetricReader(
    this.exporter, {
    double? exportIntervalMillis,
    double? exportTimeoutMillis,
    double? floorMillis,
    double Function()? now,
    Future<void> Function(Object exporter)? onCollect,
    Map<String, String>? environment,
  }) : _now = now ?? _defaultNowSeconds,
       _onCollect = onCollect,
       _periodS =
           (exportIntervalMillis ??
               _readEnvDouble(
                 otelMetricExportIntervalEnvVar,
                 60000.0,
                 environment: environment,
               )) /
           1000.0,
       _exportTimeoutMillis =
           exportTimeoutMillis ??
           _readEnvDouble(
             otelMetricExportTimeoutEnvVar,
             30000.0,
             environment: environment,
           ),
       _floorS =
           (floorMillis ??
               _readEnvDouble(
                 googleCloudAgentEngineMetricsCollectionIntervalFloorMsEnvVar,
                 minExportIntervalMs,
                 environment: environment,
               )) /
           1000.0 {
    _nextDue = _now() + _periodS;
  }

  @override
  final Object exporter;

  @override
  String get kind => 'request_driven_metric_reader';

  final double Function() _now;
  final Future<void> Function(Object exporter)? _onCollect;
  final double _periodS;
  final double _exportTimeoutMillis;
  final double _floorS;

  int _inFlight = 0;
  double? _lastCollect;
  double? _busyStart;
  bool _collecting = false;
  late double _nextDue;
  bool _isShutdown = false;
  int _collectCount = 0;

  /// Number of completed collects (useful for diagnostics and tests).
  int get collectCount => _collectCount;

  /// Configured export timeout in milliseconds.
  double get exportTimeoutMillis => _exportTimeoutMillis;

  bool _due(double now) => now >= _nextDue;

  bool _floorOk(double now) =>
      _lastCollect == null || (now - _lastCollect!) >= _floorS;

  bool _overdue15(double now) {
    if (_busyStart == null) {
      return false;
    }
    double ref = _busyStart!;
    if (_lastCollect != null && _lastCollect! > ref) {
      ref = _lastCollect!;
    }
    return (now - ref) >= 1.5 * _periodS;
  }

  void _arm(double now) {
    _collecting = true;
    if (now >= _nextDue) {
      final int missed = ((now - _nextDue) ~/ _periodS) + 1;
      _nextDue += missed * _periodS;
    }
  }

  /// Called on request enter. Returns `true` if a collect should be submitted.
  bool noteRequestStart() {
    final double now = _now();
    final bool overlap = _inFlight >= 1;
    if (!overlap) {
      _busyStart = now;
    }
    _inFlight += 1;
    if (_collecting) {
      return false;
    }
    if (overlap && _due(now)) {
      if (_floorOk(now)) {
        _arm(now);
        return true;
      }
      _nextDue += _periodS;
    }
    return false;
  }

  /// Called after response body is sent. Returns `true` if a collect should be submitted.
  bool noteRequestEnd() {
    final double now = _now();
    _inFlight -= 1;
    if (_inFlight < 0) {
      _inFlight = 0;
    }
    if (_inFlight == 0 && !_collecting && _floorOk(now)) {
      _arm(now);
      return true;
    }
    return false;
  }

  /// Called on a `generate_content` span start. Returns `true` if a collect should be submitted.
  bool noteGenerateContentStart() {
    final double now = _now();
    if (!_collecting &&
        _inFlight >= 1 &&
        _overdue15(now) &&
        _floorOk(now)) {
      _arm(now);
      return true;
    }
    return false;
  }

  /// Runs a committed collect synchronously/asynchronously.
  Future<void> collectNow() async {
    _lastCollect = _now();
    try {
      if (_onCollect != null) {
        await _onCollect(exporter);
      }
      _collectCount += 1;
    } finally {
      _collecting = false;
    }
  }

  /// Schedules a collect and returns its [Future], or `null` if shut down.
  Future<void>? submitCollect() {
    if (_isShutdown) {
      _collecting = false;
      return null;
    }
    return Future<void>.microtask(collectNow);
  }

  /// Marks the reader shut down and performs a final best-effort collect.
  Future<void> shutdown() async {
    if (_isShutdown) {
      return;
    }
    _isShutdown = true;
    await collectNow();
  }
}

/// The metric-export handles wired up for Agent Engine.
class MetricsState {
  /// Creates a [MetricsState].
  const MetricsState({required this.reader, required this.spanProcessor});

  /// Request-driven metric reader installed on the MeterProvider.
  final RequestDrivenMetricReader reader;

  /// Span processor installed on the TracerProvider.
  final SpanProcessor spanProcessor;
}

/// Builds the request-driven reader and span processor that drives it.
MetricsState buildRequestDrivenMetrics(
  Object exporter, {
  double? exportIntervalMillis,
  double? exportTimeoutMillis,
  double? floorMillis,
  double Function()? now,
  Future<void> Function(Object exporter)? onCollect,
  Map<String, String>? environment,
}) {
  final RequestDrivenMetricReader reader = RequestDrivenMetricReader(
    exporter,
    exportIntervalMillis: exportIntervalMillis,
    exportTimeoutMillis: exportTimeoutMillis,
    floorMillis: floorMillis,
    now: now,
    onCollect: onCollect,
    environment: environment,
  );
  return MetricsState(
    reader: reader,
    spanProcessor: _MetricsFlushingSpanProcessor(reader),
  );
}

class _MetricsFlushingSpanProcessor implements SpanProcessor {
  _MetricsFlushingSpanProcessor(this._reader);

  final RequestDrivenMetricReader _reader;
  static const String _operation = 'generate_content';

  @override
  Object get exporter => _reader.exporter;

  @override
  String get kind => 'metrics_flushing_span_processor';

  /// Hook invoked when a span starts with [spanName] and [attributes].
  void onStart({
    required String spanName,
    Map<String, Object?> attributes = const <String, Object?>{},
  }) {
    if (attributes[_genAiOperationNameKey] == _operation ||
        spanName.startsWith(_operation)) {
      if (_reader.noteGenerateContentStart()) {
        unawaited(_reader.submitCollect());
      }
    }
  }
}
