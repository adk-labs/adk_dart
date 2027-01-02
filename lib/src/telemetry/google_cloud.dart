/// Telemetry configuration, exporters, and tracing helpers.
library;

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:http/http.dart' as http;

import '_agent_engine.dart';
import '_agent_engine_metric_exporter.dart';
import 'setup.dart';

/// Environment key for overriding default Cloud Logging log name.
const String gcpLogNameEnvVariableName = 'GCP_DEFAULT_LOG_NAME';

/// Default Cloud Logging log name used by ADK telemetry.
const String defaultGcpLogName = 'adk-otel';

/// Default Cloud Logging log name used on Agent Engine runtimes.
const String defaultAgentEngineLogName =
    'aiplatform.googleapis.com/reasoning_engine_stdout';

/// Default Cloud Trace OTLP endpoint.
const String defaultTelemetryTracesEndpoint =
    'https://telemetry.googleapis.com/v1/traces';

/// Default mTLS Cloud Trace OTLP endpoint.
const String defaultMtlsTelemetryTracesEndpoint =
    'https://telemetry.mtls.googleapis.com/v1/traces';

/// Default Cloud Monitoring OTLP metrics endpoint.
const String defaultTelemetryMetricsEndpoint =
    'https://telemetry.googleapis.com/v1/metrics';

/// Default mTLS Cloud Monitoring OTLP metrics endpoint.
const String defaultMtlsTelemetryMetricsEndpoint =
    'https://telemetry.mtls.googleapis.com/v1/metrics';

/// Default Cloud Logging OTLP logs endpoint.
const String defaultTelemetryLogsEndpoint =
    'https://telemetry.googleapis.com/v1/logs';

/// Default mTLS Cloud Logging OTLP logs endpoint.
const String defaultMtlsTelemetryLogsEndpoint =
    'https://telemetry.mtls.googleapis.com/v1/logs';

enum _MtlsEndpoint { auto, always, never }

/// Google authentication payload for telemetry exporters.
class GoogleAuthResult {
  /// Creates a Google authentication result.
  const GoogleAuthResult({required this.credentials, required this.projectId});

  /// Credential object used by exporters.
  final Object credentials;

  /// Resolved Google Cloud project identifier.
  final String? projectId;
}

/// Resolver callback that provides [GoogleAuthResult].
typedef GoogleAuthResolver = GoogleAuthResult Function();

GoogleAuthResolver _googleAuthResolver = _defaultGoogleAuthResolver;

GoogleAuthResult _defaultGoogleAuthResolver() {
  final Map<String, String> env = Platform.environment;
  String? projectId =
      _firstNonEmpty(<String?>[
        env['GOOGLE_CLOUD_PROJECT'],
        env['GCLOUD_PROJECT'],
        env['GCP_PROJECT'],
      ]);

  Object credentials = Object();
  final String? adcPath = _resolveAdcFilePath(env);
  if (adcPath != null) {
    try {
      final File adcFile = File(adcPath);
      if (adcFile.existsSync()) {
        final Object? decoded = jsonDecode(adcFile.readAsStringSync());
        if (decoded is Map<String, Object?>) {
          credentials = decoded;
          projectId ??= _firstNonEmpty(<String?>[
            decoded['project_id'] as String?,
            decoded['quota_project_id'] as String?,
          ]);
        }
      }
    } catch (_) {
      // Ignore malformed ADC file; leave projectId/credentials as resolved.
    }
  }

  return GoogleAuthResult(credentials: credentials, projectId: projectId);
}

String? _firstNonEmpty(List<String?> candidates) {
  for (final String? candidate in candidates) {
    if (candidate != null && candidate.trim().isNotEmpty) {
      return candidate.trim();
    }
  }
  return null;
}

String? _resolveAdcFilePath(Map<String, String> env) {
  final String? explicit = env['GOOGLE_APPLICATION_CREDENTIALS'];
  if (explicit != null && explicit.trim().isNotEmpty) {
    return explicit.trim();
  }
  final String? home = env['HOME'] ?? env['USERPROFILE'];
  if (home == null || home.trim().isEmpty) {
    return null;
  }
  return '$home${Platform.pathSeparator}.config${Platform.pathSeparator}'
      'gcloud${Platform.pathSeparator}application_default_credentials.json';
}

/// Overrides the Google auth resolver.
///
/// This is intended for tests.
void setGoogleAuthResolverForTest(GoogleAuthResolver resolver) {
  _googleAuthResolver = resolver;
}

/// Restores the default Google auth resolver.
///
/// This is intended for tests.
void resetGoogleAuthResolverForTest() {
  _googleAuthResolver = _defaultGoogleAuthResolver;
}

/// Returns telemetry hooks for Google Cloud exporters.
OTelHooks getGcpExporters({
  bool enableCloudTracing = false,
  bool enableCloudMetrics = false,
  bool enableCloudLogging = false,
  GoogleAuthResult? googleAuth,
  Map<String, String>? environment,
}) {
  final GoogleAuthResult auth = googleAuth ?? _googleAuthResolver();
  final String? projectId = auth.projectId;

  if (projectId == null || projectId.isEmpty) {
    developer.log(
      'Cannot determine GCP Project. OTel GCP Exporters cannot be set up. '
      'Please make sure to log into correct GCP Project.',
      name: 'adk_dart.telemetry',
    );
    return OTelHooks();
  }

  final List<SpanProcessor> spanProcessors = <SpanProcessor>[];
  if (enableCloudTracing) {
    spanProcessors.add(
      getGcpSpanExporter(auth.credentials, environment: environment),
    );
  }

  final List<MetricReader> metricReaders = <MetricReader>[];
  if (enableCloudMetrics) {
    final OtlpMetricExporter metricExporter = OtlpMetricExporter(
      session: auth.credentials,
      endpoint: resolveTelemetryMetricsEndpoint(environment: environment),
      headers: telemetryUserAgentHeaders(environment: environment),
    );
    final MetricsState? agentEngineMetrics = getAgentEngineMetricsSetup(
      exporter: metricExporter,
      environment: environment,
    );
    if (agentEngineMetrics != null) {
      metricReaders.add(agentEngineMetrics.reader);
      spanProcessors.add(agentEngineMetrics.spanProcessor);
    } else {
      metricReaders.add(
        getGcpMetricsExporter(
          projectId,
          credentials: auth.credentials,
          environment: environment,
        ),
      );
    }
  }

  final List<LogRecordProcessor> logRecordProcessors = <LogRecordProcessor>[];
  if (enableCloudLogging) {
    logRecordProcessors.add(
      getGcpLogsExporter(
        projectId,
        credentials: auth.credentials,
        environment: environment,
      ),
    );
  }

  return OTelHooks(
    spanProcessors: spanProcessors,
    metricReaders: metricReaders,
    logRecordProcessors: logRecordProcessors,
  );
}

/// Returns a Cloud Trace span exporter hook.
SpanProcessor getGcpSpanExporter(
  Object credentials, {
  Map<String, String>? environment,
  bool hasDefaultClientCertificate = false,
  bool? useClientCertificate,
}) {
  return BatchSpanProcessor(
    OtlpSpanExporter(
      session: credentials,
      endpoint: resolveTelemetryTracesEndpoint(
        environment: environment,
        hasDefaultClientCertificate: hasDefaultClientCertificate,
        useClientCertificate: useClientCertificate,
      ),
      headers: telemetryUserAgentHeaders(environment: environment),
    ),
  );
}

/// Resolves the telemetry trace endpoint using Google API mTLS environment.
String resolveTelemetryTracesEndpoint({
  Map<String, String>? environment,
  bool hasDefaultClientCertificate = false,
  bool? useClientCertificate,
}) {
  return _resolveTelemetryEndpoint(
    defaultEndpoint: defaultTelemetryTracesEndpoint,
    mtlsEndpoint: defaultMtlsTelemetryTracesEndpoint,
    environment: environment,
    hasDefaultClientCertificate: hasDefaultClientCertificate,
    useClientCertificate: useClientCertificate,
  );
}

/// Resolves the telemetry metrics endpoint using Google API mTLS environment.
String resolveTelemetryMetricsEndpoint({
  Map<String, String>? environment,
  bool hasDefaultClientCertificate = false,
  bool? useClientCertificate,
}) {
  return _resolveTelemetryEndpoint(
    defaultEndpoint: defaultTelemetryMetricsEndpoint,
    mtlsEndpoint: defaultMtlsTelemetryMetricsEndpoint,
    environment: environment,
    hasDefaultClientCertificate: hasDefaultClientCertificate,
    useClientCertificate: useClientCertificate,
  );
}

/// Resolves the telemetry logs endpoint using Google API mTLS environment.
String resolveTelemetryLogsEndpoint({
  Map<String, String>? environment,
  bool hasDefaultClientCertificate = false,
  bool? useClientCertificate,
}) {
  return _resolveTelemetryEndpoint(
    defaultEndpoint: defaultTelemetryLogsEndpoint,
    mtlsEndpoint: defaultMtlsTelemetryLogsEndpoint,
    environment: environment,
    hasDefaultClientCertificate: hasDefaultClientCertificate,
    useClientCertificate: useClientCertificate,
  );
}

String _resolveTelemetryEndpoint({
  required String defaultEndpoint,
  required String mtlsEndpoint,
  Map<String, String>? environment,
  bool hasDefaultClientCertificate = false,
  bool? useClientCertificate,
}) {
  final Map<String, String> env = environment ?? Platform.environment;
  final bool clientCertEnabled =
      useClientCertificate ?? _useClientCertificateEffective(env);
  if (!clientCertEnabled) {
    return defaultEndpoint;
  }

  final String rawEndpoint = (env['GOOGLE_API_USE_MTLS_ENDPOINT'] ?? 'auto')
      .toLowerCase();
  final _MtlsEndpoint endpointMode = _parseMtlsEndpoint(rawEndpoint);

  if (endpointMode == _MtlsEndpoint.always ||
      (endpointMode == _MtlsEndpoint.auto && hasDefaultClientCertificate)) {
    return mtlsEndpoint;
  }
  return defaultEndpoint;
}

_MtlsEndpoint _parseMtlsEndpoint(String value) {
  switch (value) {
    case 'always':
      return _MtlsEndpoint.always;
    case 'never':
      return _MtlsEndpoint.never;
    case 'auto':
      return _MtlsEndpoint.auto;
    default:
      developer.log(
        'Environment variable `GOOGLE_API_USE_MTLS_ENDPOINT` must be one of '
        '[auto, always, never]. Defaulting to auto.',
        name: 'adk_dart.telemetry',
      );
      return _MtlsEndpoint.auto;
  }
}

bool _useClientCertificateEffective(Map<String, String> environment) {
  final String raw =
      (environment['GOOGLE_API_USE_CLIENT_CERTIFICATE'] ?? 'false')
          .toLowerCase();
  if (raw != 'true' && raw != 'false') {
    developer.log(
      'Environment variable `GOOGLE_API_USE_CLIENT_CERTIFICATE` must be '
      'either `true` or `false`.',
      name: 'adk_dart.telemetry',
    );
  }
  return raw == 'true';
}

/// Returns a Cloud Monitoring OTLP metrics exporter hook.
MetricReader getGcpMetricsExporter(
  String projectId, {
  Object? credentials,
  Map<String, String>? environment,
}) {
  final OtlpMetricExporter exporter = OtlpMetricExporter(
    session: credentials,
    endpoint: resolveTelemetryMetricsEndpoint(environment: environment),
    headers: telemetryUserAgentHeaders(environment: environment),
  );
  final MetricsState? agentEngineMetrics = getAgentEngineMetricsSetup(
    exporter: exporter,
    environment: environment,
  );
  if (agentEngineMetrics != null) {
    return agentEngineMetrics.reader;
  }
  return PeriodicExportingMetricReader(
    exporter,
    exportIntervalMillis: minExportIntervalMs.toInt(),
  );
}

/// Batching log record processor that keeps Cloud Logging log names and labels
/// stable across local and Agent Engine environments.
class GCPBatchLogRecordProcessor extends BatchLogRecordProcessor {
  /// Creates a [GCPBatchLogRecordProcessor] for [exporter] and [projectId].
  GCPBatchLogRecordProcessor(
    super.exporter,
    this.projectId, {
    Map<String, String>? environment,
  }) : _environment = environment {
    final Map<String, String> env = environment ?? Platform.environment;
    final String fallbackLogName =
        (env[googleCloudAgentEngineIdEnvVar] ?? '').isNotEmpty
        ? defaultAgentEngineLogName
        : defaultGcpLogName;
    defaultLogName =
        env[gcpLogNameEnvVariableName] ??
        env['GOOGLE_CLOUD_DEFAULT_LOG_NAME'] ??
        fallbackLogName;
    logResource = _agentEngineLogResource(projectId, env);
  }

  /// Google Cloud project identifier.
  final String projectId;

  /// Effective default `gcp.log_name`.
  late final String defaultLogName;

  /// MonitoredResource hints for Cloud Logging on Agent Engine.
  late final OTelResource logResource;

  final Map<String, String>? _environment;

  static OTelResource _agentEngineLogResource(
    String projectId,
    Map<String, String> env,
  ) {
    final String agentEngineId = env[googleCloudAgentEngineIdEnvVar] ?? '';
    if (agentEngineId.isEmpty) {
      return OTelResource();
    }
    final String location =
        env['GOOGLE_CLOUD_AGENT_ENGINE_LOCATION'] ??
        env['GOOGLE_CLOUD_LOCATION'] ??
        '';
    return OTelResource(
      attributes: <String, Object?>{
        'gcp.resource_type': 'aiplatform.googleapis.com/ReasoningEngine',
        'location': location,
        'reasoning_engine_id': agentEngineId,
        'resource_container': 'projects/$projectId',
      },
    );
  }

  /// Rewrites [logPayload] with `event.name`, `gcp.log_name`, Agent Engine
  /// resource hints, and `service.version`, then forwards to [exporter].
  Map<String, Object?> prepareLogPayload(
    Map<String, Object?> logPayload, {
    OTelResource? resource,
  }) {
    final Map<String, String> env = _environment ?? Platform.environment;
    final Map<String, Object?> copy = Map<String, Object?>.from(logPayload);
    final Map<String, Object?> attributes = Map<String, Object?>.from(
      (copy['attributes'] as Map?)?.map(
            (Object? k, Object? v) => MapEntry<String, Object?>('$k', v),
          ) ??
          const <String, Object?>{},
    );

    final Object? eventName = copy['event_name'];
    if (eventName is String && eventName.isNotEmpty) {
      attributes.putIfAbsent('event.name', () => eventName);
      if ((env[googleCloudAgentEngineIdEnvVar] ?? '').isNotEmpty) {
        copy['event_name'] = null;
      }
    }
    attributes.putIfAbsent('gcp.log_name', () => defaultLogName);

    final OTelResource mergedResource = (resource ?? OTelResource()).merge(
      logResource,
    );
    final Object? serviceVersion =
        mergedResource.attributes['service.version'];
    if (serviceVersion != null) {
      attributes.putIfAbsent('service.version', () => serviceVersion);
    }

    copy['attributes'] = attributes;
    if (mergedResource.attributes.isNotEmpty) {
      copy['resource'] = Map<String, Object?>.from(mergedResource.attributes);
    }
    return copy;
  }

  @override
  void onEmitPayload(Map<String, Object?> logPayload) {
    super.onEmitPayload(prepareLogPayload(logPayload));
  }
}

/// Returns a Cloud Logging OTLP exporter hook.
LogRecordProcessor getGcpLogsExporter(
  String projectId, {
  Object? credentials,
  Map<String, String>? environment,
}) {
  return GCPBatchLogRecordProcessor(
    OtlpLogExporter(
      session: credentials,
      endpoint: resolveTelemetryLogsEndpoint(environment: environment),
      headers: telemetryUserAgentHeaders(environment: environment),
    ),
    projectId,
    environment: environment,
  );
}

/// Cloud Monitoring metrics exporter backed by the Cloud Monitoring REST API.
class CloudMonitoringMetricsExporter {
  /// Creates a Cloud Monitoring metrics exporter.
  const CloudMonitoringMetricsExporter({
    required this.projectId,
    this._httpClient,
    this.accessTokenProvider,
    this.endpoint,
  });

  /// Google Cloud project identifier.
  final String projectId;

  final http.Client? _httpClient;

  /// Optional bearer access token provider.
  final Future<String?> Function()? accessTokenProvider;

  /// Optional endpoint override for Cloud Monitoring `timeSeries`.
  final Uri? endpoint;

  /// Exports [timeSeries] payloads to Cloud Monitoring.
  Future<void> exportTimeSeries(List<Map<String, Object?>> timeSeries) async {
    if (timeSeries.isEmpty) {
      return;
    }
    final Uri uri =
        endpoint ??
        Uri.parse(
          'https://monitoring.googleapis.com/v3/projects/$projectId/timeSeries',
        );
    final String? token = accessTokenProvider != null
        ? await accessTokenProvider!()
        : null;
    final http.Client client = _httpClient ?? http.Client();
    try {
      final http.Response response = await client.post(
        uri,
        headers: <String, String>{
          'content-type': 'application/json',
          if (token != null && token.isNotEmpty)
            'authorization': 'Bearer $token',
        },
        body: jsonEncode(<String, Object?>{'timeSeries': timeSeries}),
      );
      if (response.statusCode >= 400) {
        throw StateError(
          'Cloud Monitoring export failed (${response.statusCode}): '
          '${response.body}',
        );
      }
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }
}

/// Cloud Logging exporter backed by the Cloud Logging REST API.
class CloudLoggingExporter {
  /// Creates a Cloud Logging exporter.
  const CloudLoggingExporter({
    required this.projectId,
    required this.defaultLogName,
    this._httpClient,
    this.accessTokenProvider,
    this.endpoint,
  });

  /// Google Cloud project identifier.
  final String projectId;

  /// Default log name used when writing entries.
  final String defaultLogName;

  final http.Client? _httpClient;

  /// Optional bearer access token provider.
  final Future<String?> Function()? accessTokenProvider;

  /// Optional endpoint override for Cloud Logging `entries:write`.
  final Uri? endpoint;

  /// Writes [entries] to Cloud Logging `entries:write`.
  Future<void> exportEntries(List<Map<String, Object?>> entries) async {
    if (entries.isEmpty) {
      return;
    }
    final Uri uri =
        endpoint ??
        Uri.parse('https://logging.googleapis.com/v2/entries:write');
    final String? token = accessTokenProvider != null
        ? await accessTokenProvider!()
        : null;
    final http.Client client = _httpClient ?? http.Client();
    try {
      final http.Response response = await client.post(
        uri,
        headers: <String, String>{
          'content-type': 'application/json',
          if (token != null && token.isNotEmpty)
            'authorization': 'Bearer $token',
        },
        body: jsonEncode(<String, Object?>{
          'logName': 'projects/$projectId/logs/$defaultLogName',
          'entries': entries,
        }),
      );
      if (response.statusCode >= 400) {
        throw StateError(
          'Cloud Logging export failed (${response.statusCode}): '
          '${response.body}',
        );
      }
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }
}

/// Builds an OpenTelemetry resource enriched with Google Cloud attributes.
OTelResource getGcpResource({
  String? projectId,
  Map<String, String>? environment,
  OTelResource Function()? gcpResourceDetector,
}) {
  OTelResource resource = OTelResource(
    attributes: projectId == null
        ? <String, Object?>{}
        : <String, Object?>{'gcp.project_id': projectId},
  );
  resource = resource.merge(
    detectOtelResourceFromEnvironment(environment: environment),
  );
  if (gcpResourceDetector != null) {
    resource = resource.merge(gcpResourceDetector());
  }
  return resource;
}
