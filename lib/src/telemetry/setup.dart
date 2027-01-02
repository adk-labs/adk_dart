/// Telemetry configuration, exporters, and tracing helpers.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../utils/system_environment/system_environment.dart';

/// Environment key for the base OTLP endpoint.
const String otelExporterOtlpEndpoint = 'OTEL_EXPORTER_OTLP_ENDPOINT';

/// Environment key for the OTLP traces endpoint.
const String otelExporterOtlpTracesEndpoint =
    'OTEL_EXPORTER_OTLP_TRACES_ENDPOINT';

/// Environment key for the OTLP metrics endpoint.
const String otelExporterOtlpMetricsEndpoint =
    'OTEL_EXPORTER_OTLP_METRICS_ENDPOINT';

/// Environment key for the OTLP logs endpoint.
const String otelExporterOtlpLogsEndpoint = 'OTEL_EXPORTER_OTLP_LOGS_ENDPOINT';

/// Environment key for service name resource attribute.
const String otelServiceName = 'OTEL_SERVICE_NAME';

/// Environment key for comma-separated OpenTelemetry resource attributes.
const String otelResourceAttributes = 'OTEL_RESOURCE_ATTRIBUTES';

/// HTTP POST callback used by OTLP/HTTP exporters.
typedef OtlpHttpPost =
    Future<void> Function(
      Uri uri,
      Map<String, String> headers,
      List<int> body,
    );

Future<void> _defaultOtlpHttpPost(
  Uri uri,
  Map<String, String> headers,
  List<int> body,
) async {
  final http.Client client = http.Client();
  try {
    final Map<String, String> resolvedHeaders = <String, String>{
      ...headers,
      'content-type': 'application/json',
    };
    await client.post(uri, headers: resolvedHeaders, body: body);
  } catch (_) {
    // Telemetry export is best-effort and must not fail agent execution.
  } finally {
    client.close();
  }
}

/// OpenTelemetry resource attributes used by telemetry providers.
class OTelResource {
  /// Creates a resource with optional [attributes].
  OTelResource({Map<String, Object?>? attributes})
    : attributes = attributes ?? <String, Object?>{};

  /// Resource attributes keyed by attribute name.
  final Map<String, Object?> attributes;

  /// Merges this resource with [other].
  ///
  /// Values in [other] override keys from this resource.
  OTelResource merge(OTelResource other) {
    final Map<String, Object?> merged = <String, Object?>{}
      ..addAll(attributes)
      ..addAll(other.attributes);
    return OTelResource(attributes: merged);
  }
}

/// Interface for span processors used by a tracer provider.
abstract class SpanProcessor {
  /// Processor kind identifier.
  String get kind;

  /// Exporter instance used by this processor.
  Object get exporter;
}

/// Interface for metric readers used by a meter provider.
abstract class MetricReader {
  /// Reader kind identifier.
  String get kind;

  /// Exporter instance used by this reader.
  Object get exporter;
}

/// Interface for log record processors used by a logger provider.
abstract class LogRecordProcessor {
  /// Processor kind identifier.
  String get kind;

  /// Exporter instance used by this processor.
  Object get exporter;
}

/// Batch span processor wrapper.
class BatchSpanProcessor implements SpanProcessor {
  /// Creates a batch span processor for [exporter].
  BatchSpanProcessor(this.exporter);

  @override
  final Object exporter;

  @override
  String get kind => 'batch_span_processor';

  /// Exports a finished span payload via [exporter] when configured.
  void onEndPayload(Map<String, Object?> spanPayload) {
    final Object exp = exporter;
    if (exp is OtlpSpanExporter) {
      unawaited(exp.exportPayload(spanPayload));
    }
  }
}

/// Metric reader that periodically exports telemetry.
class PeriodicExportingMetricReader implements MetricReader {
  /// Creates a periodic metric reader.
  PeriodicExportingMetricReader(
    this.exporter, {
    this.exportIntervalMillis = 60000,
  });

  @override
  final Object exporter;

  /// Export interval in milliseconds.
  final int exportIntervalMillis;

  @override
  String get kind => 'periodic_metric_reader';
}

/// Batch log record processor wrapper.
class BatchLogRecordProcessor implements LogRecordProcessor {
  /// Creates a batch log record processor for [exporter].
  BatchLogRecordProcessor(this.exporter);

  @override
  final Object exporter;

  @override
  String get kind => 'batch_log_record_processor';

  /// Exports a log record payload via [exporter] when configured.
  void onEmitPayload(Map<String, Object?> logPayload) {
    final Object exp = exporter;
    if (exp is OtlpLogExporter) {
      unawaited(exp.exportPayload(logPayload));
    }
  }
}

/// OTLP/HTTP span exporter.
class OtlpSpanExporter {
  /// Creates an OTLP span exporter.
  OtlpSpanExporter({
    this.endpoint,
    this.session,
    this.headers,
    OtlpHttpPost? httpPost,
  }) : _httpPost = httpPost ?? _defaultOtlpHttpPost;

  /// Optional endpoint override.
  final String? endpoint;

  /// Optional HTTP session or transport handle.
  final Object? session;

  /// Optional extra HTTP headers.
  final Map<String, String>? headers;

  final OtlpHttpPost _httpPost;

  /// Exports one OTLP JSON span [payload] to [endpoint], if configured.
  Future<void> exportPayload(Map<String, Object?> payload) async {
    final String? target = endpoint;
    if (target == null || target.isEmpty) {
      return;
    }
    final Uri? uri = Uri.tryParse(target);
    if (uri == null || !uri.hasScheme) {
      return;
    }
    final Map<String, String> mergedHeaders = <String, String>{
      'content-type': 'application/json',
      ...?headers,
    };
    final List<int> body = utf8.encode(
      jsonEncode(<String, Object?>{
        'resourceSpans': <Object?>[
          <String, Object?>{
            'scopeSpans': <Object?>[
              <String, Object?>{
                'spans': <Object?>[payload],
              },
            ],
          },
        ],
      }),
    );
    await _httpPost(uri, mergedHeaders, body);
  }
}

/// OTLP/HTTP metric exporter.
class OtlpMetricExporter {
  /// Creates an OTLP metric exporter.
  const OtlpMetricExporter({
    this.endpoint,
    this.session,
    this.headers,
    this._httpPost,
  });

  /// Optional endpoint override.
  final String? endpoint;

  /// Optional HTTP session or transport handle.
  final Object? session;

  /// Optional extra HTTP headers.
  final Map<String, String>? headers;

  final OtlpHttpPost? _httpPost;

  /// Exports one OTLP JSON metric [payload] to [endpoint], if configured.
  Future<void> exportPayload(Map<String, Object?> payload) async {
    final String? target = endpoint;
    if (target == null || target.isEmpty) {
      return;
    }
    final Uri? uri = Uri.tryParse(target);
    if (uri == null || !uri.hasScheme) {
      return;
    }
    final Map<String, String> mergedHeaders = <String, String>{
      'content-type': 'application/json',
      ...?headers,
    };
    final List<int> body = utf8.encode(
      jsonEncode(<String, Object?>{
        'resourceMetrics': <Object?>[payload],
      }),
    );
    await (_httpPost ?? _defaultOtlpHttpPost)(uri, mergedHeaders, body);
  }
}

/// OTLP/HTTP log exporter.
class OtlpLogExporter {
  /// Creates an OTLP log exporter.
  const OtlpLogExporter({
    this.endpoint,
    this.session,
    this.headers,
    this._httpPost,
  });

  /// Optional endpoint override.
  final String? endpoint;

  /// Optional HTTP session or transport handle.
  final Object? session;

  /// Optional extra HTTP headers.
  final Map<String, String>? headers;

  final OtlpHttpPost? _httpPost;

  /// Exports one OTLP JSON log [payload] to [endpoint], if configured.
  Future<void> exportPayload(Map<String, Object?> payload) async {
    final String? target = endpoint;
    if (target == null || target.isEmpty) {
      return;
    }
    final Uri? uri = Uri.tryParse(target);
    if (uri == null || !uri.hasScheme) {
      return;
    }
    final Map<String, String> mergedHeaders = <String, String>{
      'content-type': 'application/json',
      ...?headers,
    };
    final List<int> body = utf8.encode(
      jsonEncode(<String, Object?>{
        'resourceLogs': <Object?>[
          <String, Object?>{
            'scopeLogs': <Object?>[
              <String, Object?>{
                'logRecords': <Object?>[payload],
              },
            ],
          },
        ],
      }),
    );
    await (_httpPost ?? _defaultOtlpHttpPost)(uri, mergedHeaders, body);
  }
}

/// Collection of telemetry hooks to register on providers.
class OTelHooks {
  /// Creates telemetry hook groups.
  OTelHooks({
    List<SpanProcessor>? spanProcessors,
    List<MetricReader>? metricReaders,
    List<LogRecordProcessor>? logRecordProcessors,
  }) : spanProcessors = spanProcessors ?? <SpanProcessor>[],
       metricReaders = metricReaders ?? <MetricReader>[],
       logRecordProcessors = logRecordProcessors ?? <LogRecordProcessor>[];

  /// Span processors to register.
  final List<SpanProcessor> spanProcessors;

  /// Metric readers to register.
  final List<MetricReader> metricReaders;

  /// Log record processors to register.
  final List<LogRecordProcessor> logRecordProcessors;
}

/// Tracer provider container used by ADK telemetry setup.
class TracerProvider {
  /// Creates a tracer provider bound to [resource].
  TracerProvider({required this.resource});

  /// The resource associated with this provider.
  final OTelResource resource;

  /// Registered span processors.
  final List<SpanProcessor> spanProcessors = <SpanProcessor>[];

  /// Adds a [processor] to this provider.
  void addSpanProcessor(SpanProcessor processor) {
    spanProcessors.add(processor);
  }
}

/// Meter provider container used by ADK telemetry setup.
class MeterProvider {
  /// Creates a meter provider.
  MeterProvider({required this.metricReaders, required this.resource});

  /// Registered metric readers.
  final List<MetricReader> metricReaders;

  /// The resource associated with this provider.
  final OTelResource resource;
}

/// Logger provider container used by ADK telemetry setup.
class LoggerProvider {
  /// Creates a logger provider bound to [resource].
  LoggerProvider({required this.resource});

  /// The resource associated with this provider.
  final OTelResource resource;

  /// Registered log record processors.
  final List<LogRecordProcessor> logRecordProcessors = <LogRecordProcessor>[];

  /// Adds a [processor] to this provider.
  void addLogRecordProcessor(LogRecordProcessor processor) {
    logRecordProcessors.add(processor);
  }
}

/// Event logger provider wrapper around [LoggerProvider].
class EventLoggerProvider {
  /// Creates an event logger provider.
  EventLoggerProvider(this.loggerProvider);

  /// Backing logger provider.
  final LoggerProvider loggerProvider;
}

/// Registry of globally configured telemetry providers.
class OTelProviders {
  /// Global tracer provider, if configured.
  TracerProvider? tracerProvider;

  /// Global meter provider, if configured.
  MeterProvider? meterProvider;

  /// Global logger provider, if configured.
  LoggerProvider? loggerProvider;

  /// Global event logger provider, if configured.
  EventLoggerProvider? eventLoggerProvider;
}

/// Mutable global telemetry provider registry.
final OTelProviders globalOtelProviders = OTelProviders();

/// Clears all global telemetry providers.
///
/// This is primarily used by tests.
void resetOtelProvidersForTest() {
  globalOtelProviders
    ..tracerProvider = null
    ..meterProvider = null
    ..loggerProvider = null
    ..eventLoggerProvider = null;
}

/// Initializes telemetry providers when exporters are available.
///
/// Existing providers in [providers] are preserved.
void maybeSetOtelProviders({
  List<OTelHooks>? otelHooksToSetup,
  OTelResource? otelResource,
  Map<String, String>? environment,
  OTelProviders? providers,
}) {
  final List<OTelHooks> hooks = List<OTelHooks>.from(
    otelHooksToSetup ?? <OTelHooks>[],
  )..add(getOtelExporters(environment: environment));
  final OTelResource resource =
      otelResource ??
      detectOtelResourceFromEnvironment(environment: environment);
  final OTelProviders providerRegistry = providers ?? globalOtelProviders;

  final List<SpanProcessor> spanProcessors = <SpanProcessor>[];
  final List<MetricReader> metricReaders = <MetricReader>[];
  final List<LogRecordProcessor> logRecordProcessors = <LogRecordProcessor>[];

  for (final OTelHooks hook in hooks) {
    spanProcessors.addAll(hook.spanProcessors);
    metricReaders.addAll(hook.metricReaders);
    logRecordProcessors.addAll(hook.logRecordProcessors);
  }

  if (spanProcessors.isNotEmpty && providerRegistry.tracerProvider == null) {
    final TracerProvider tracerProvider = TracerProvider(resource: resource);
    for (final SpanProcessor processor in spanProcessors) {
      tracerProvider.addSpanProcessor(processor);
    }
    providerRegistry.tracerProvider = tracerProvider;
  }

  if (metricReaders.isNotEmpty && providerRegistry.meterProvider == null) {
    providerRegistry.meterProvider = MeterProvider(
      metricReaders: metricReaders,
      resource: resource,
    );
  }

  if (logRecordProcessors.isNotEmpty &&
      providerRegistry.loggerProvider == null) {
    final LoggerProvider loggerProvider = LoggerProvider(resource: resource);
    for (final LogRecordProcessor processor in logRecordProcessors) {
      loggerProvider.addLogRecordProcessor(processor);
    }
    providerRegistry
      ..loggerProvider = loggerProvider
      ..eventLoggerProvider = EventLoggerProvider(loggerProvider);
  }
}

/// Builds an [OTelResource] from environment variables.
OTelResource detectOtelResourceFromEnvironment({
  Map<String, String>? environment,
}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  final Map<String, Object?> attributes = <String, Object?>{};

  final String? serviceName = env[otelServiceName];
  if (serviceName != null && serviceName.isNotEmpty) {
    attributes['service.name'] = serviceName;
  }

  final String? resourceAttrs = env[otelResourceAttributes];
  if (resourceAttrs != null && resourceAttrs.isNotEmpty) {
    for (final String pair in resourceAttrs.split(',')) {
      final int splitIndex = pair.indexOf('=');
      if (splitIndex <= 0 || splitIndex == pair.length - 1) {
        continue;
      }
      final String key = pair.substring(0, splitIndex).trim();
      final String value = pair.substring(splitIndex + 1).trim();
      if (key.isEmpty || value.isEmpty) {
        continue;
      }
      attributes[key] = value;
    }
  }

  return OTelResource(attributes: attributes);
}

/// Detects OTLP exporter hooks from environment variables.
OTelHooks getOtelExporters({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();

  final bool hasTraceExporter =
      _hasValue(env, otelExporterOtlpEndpoint) ||
      _hasValue(env, otelExporterOtlpTracesEndpoint);
  final bool hasMetricExporter =
      _hasValue(env, otelExporterOtlpEndpoint) ||
      _hasValue(env, otelExporterOtlpMetricsEndpoint);
  final bool hasLogExporter =
      _hasValue(env, otelExporterOtlpEndpoint) ||
      _hasValue(env, otelExporterOtlpLogsEndpoint);

  final List<SpanProcessor> spanProcessors = hasTraceExporter
      ? <SpanProcessor>[getOtelSpanExporter(environment: env)]
      : <SpanProcessor>[];
  final List<MetricReader> metricReaders = hasMetricExporter
      ? <MetricReader>[getOtelMetricsExporter(environment: env)]
      : <MetricReader>[];
  final List<LogRecordProcessor> logRecordProcessors = hasLogExporter
      ? <LogRecordProcessor>[getOtelLogsExporter(environment: env)]
      : <LogRecordProcessor>[];

  return OTelHooks(
    spanProcessors: spanProcessors,
    metricReaders: metricReaders,
    logRecordProcessors: logRecordProcessors,
  );
}

String? _resolveSignalEndpoint(
  Map<String, String> env,
  String signalKey,
  String signalPath,
) {
  final String? specific = env[signalKey];
  if (specific != null && specific.isNotEmpty) {
    return specific;
  }
  final String? base = env[otelExporterOtlpEndpoint];
  if (base != null && base.isNotEmpty) {
    final String normalized = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    return '$normalized$signalPath';
  }
  return null;
}

/// Default OTLP span exporter hook.
SpanProcessor getOtelSpanExporter({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  return BatchSpanProcessor(
    OtlpSpanExporter(
      endpoint: _resolveSignalEndpoint(
        env,
        otelExporterOtlpTracesEndpoint,
        '/v1/traces',
      ),
    ),
  );
}

/// Default OTLP metric exporter hook.
MetricReader getOtelMetricsExporter({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  return PeriodicExportingMetricReader(
    OtlpMetricExporter(
      endpoint: _resolveSignalEndpoint(
        env,
        otelExporterOtlpMetricsEndpoint,
        '/v1/metrics',
      ),
    ),
  );
}

/// Default OTLP log exporter hook.
LogRecordProcessor getOtelLogsExporter({Map<String, String>? environment}) {
  final Map<String, String> env = environment ?? readSystemEnvironment();
  return BatchLogRecordProcessor(
    OtlpLogExporter(
      endpoint: _resolveSignalEndpoint(
        env,
        otelExporterOtlpLogsEndpoint,
        '/v1/logs',
      ),
    ),
  );
}

bool _hasValue(Map<String, String> environment, String key) {
  final String? value = environment[key];
  return value != null && value.isNotEmpty;
}
