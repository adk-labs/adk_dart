part of 'bigquery_agent_analytics_plugin.dart';

List<String> _strictAncestorNodePaths(String nodePath) {
  final List<String> segments = nodePath.split('/');
  final List<String> ancestors = <String>[];
  for (int end = 1; end < segments.length; end += 1) {
    ancestors.add(segments.sublist(0, end).join('/'));
  }
  return ancestors;
}

class _WorkflowNodeObservation {
  _WorkflowNodeObservation({
    required this.nodePath,
    required this.nodeRunId,
    required this.nodeParentRunId,
    required this.firstSourceEventId,
    required this.lastSourceEventId,
    this.firstSourceEventTimestamp,
    this.lastSourceEventTimestamp,
  });

  final String nodePath;
  final String? nodeRunId;
  final String? nodeParentRunId;
  final String firstSourceEventId;
  String lastSourceEventId;
  double? firstSourceEventTimestamp;
  double? lastSourceEventTimestamp;
  int observedEventCount = 1;
  bool nodeInterruptObserved = false;
  bool descendantInterruptObserved = false;
  int nodeErrorObservedCount = 0;
}

class _WorkflowObservationSegment {
  _WorkflowObservationSegment({required this.segmentId});

  final String segmentId;
  final Map<String, _WorkflowNodeObservation> nodes =
      <String, _WorkflowNodeObservation>{};
  final Set<String> overflowNodePaths = <String>{};
  int untrackedPathEvents = 0;
  final Set<String> interruptedAncestorPaths = <String>{};
}

/// Retry policy used by BigQuery event delivery.
class RetryConfig {
  /// Creates a retry policy.
  RetryConfig({
    this.maxRetries = 3,
    this.initialDelay = 1.0,
    this.multiplier = 2.0,
    this.maxDelay = 10.0,
  });

  /// The maximum number of retry attempts.
  final int maxRetries;

  /// The initial retry delay in seconds.
  final double initialDelay;

  /// The exponential backoff multiplier applied after each retry.
  final double multiplier;

  /// The maximum retry delay in seconds.
  final double maxDelay;
}

/// Formats raw event content before it is serialized for BigQuery.
typedef BigQueryContentFormatter =
    Object? Function(Object? content, String eventType);

/// Uploads analytics content to Cloud Storage and returns a `gs://` URI.
typedef BigQueryGcsUploadProvider =
    Future<String> Function({
      required List<int> data,
      required String contentType,
      required String path,
    });

/// Executes generated analytics view SQL statements.
typedef BigQueryAnalyticsViewExecutor =
    Future<void> Function(List<String> statements);

/// Metadata for an existing BigQuery view inspected during setup.
class BigQueryViewMetadata {
  /// Creates view metadata with [query] and [useLegacySql].
  const BigQueryViewMetadata({this.query, this.useLegacySql = false});

  /// Stored SQL query body of the view, or `null` if unavailable.
  final String? query;

  /// Whether the stored view uses legacy SQL.
  final bool useLegacySql;
}

/// Inspects existing BigQuery views keyed by view name before DDL execution.
typedef BigQueryStoredViewInspector =
    Future<Map<String, BigQueryViewMetadata>> Function(Set<String> viewNames);

/// Snapshot of dropped or degraded analytics event counts.
class BigQueryDropStats {
  /// Creates a drop statistics snapshot.
  const BigQueryDropStats({
    this.queueFull = 0,
    this.writeFailed = 0,
    this.shutdownDropped = 0,
    this.formatFailed = 0,
    this.gcsUploadFailed = 0,
    this.workflowObservationCapacity = 0,
  });

  /// Events dropped because the internal queue was at capacity.
  final int queueFull;

  /// Events dropped because writing to the BigQuery sink failed.
  final int writeFailed;

  /// Events dropped because the plugin was shutting down.
  final int shutdownDropped;

  /// Events whose content formatting failed and fell back to `null`.
  final int formatFailed;

  /// Multimodal or oversized text parts whose GCS offload failed.
  final int gcsUploadFailed;

  /// Workflow observation summaries not written because observed node paths
  /// exceeded [BigQueryLoggerConfig.maxObservationSummariesPerSegment].
  final int workflowObservationCapacity;

  /// Total events dropped from BigQuery delivery.
  int get total =>
      queueFull + writeFailed + shutdownDropped + workflowObservationCapacity;

  /// Serializes this snapshot as a JSON-compatible map.
  Map<String, int> toJson() => <String, int>{
    'queue_full': queueFull,
    'write_failed': writeFailed,
    'shutdown_dropped': shutdownDropped,
    'format_failed': formatFailed,
    'gcs_upload_failed': gcsUploadFailed,
    'workflow_observation_capacity': workflowObservationCapacity,
    'total': total,
  };
}

/// Configuration for [BigQueryAgentAnalyticsPlugin].
class BigQueryLoggerConfig {
  /// Creates a BigQuery logging configuration.
  BigQueryLoggerConfig({
    this.enabled = true,
    this.eventAllowlist,
    this.eventDenylist,
    this.maxContentLength = 500 * 1024,
    this.tableId = 'agent_events',
    List<String>? clusteringFields,
    this.logMultiModalContent = true,
    RetryConfig? retryConfig,
    this.batchSize = 1,
    this.batchFlushInterval = 1,
    this.shutdownTimeout = 10,
    this.queueMaxSize = 10000,
    this.contentFormatter,
    bool logContentFormatterErrorDetails = false,
    bool? debugContentFormatterErrors,
    this.gcsBucketName,
    this.gcsUploadProvider,
    this.gcsUploadTimeout = const Duration(seconds: 10),
    this.connectionId,
    this.logSessionMetadata = true,
    Map<String, Object?>? customTags,
    this.autoSchemaUpgrade = true,
    this.createViews = true,
    this.viewPrefix = 'v',
    this.exactlyOnceDelivery = false,
    Set<String>? finalResponseToolNames,
    this.createEvalViews = false,
    this.evalViewMode = 'full',
    this.payloadColumnDenylist,
    this.maxObservationSummariesPerSegment = 200,
    this.toolResultClassifier,
    this.responseTextKey,
    this.enableOtelCorrelation = false,
    this.customMetadataAllowlist,
    this.flushOnRunEnd = true,
    this.onSchemaError,
    this.onSchemaReady,
  }) : clusteringFields =
           clusteringFields ?? <String>['event_type', 'agent', 'user_id'],
       retryConfig = retryConfig ?? RetryConfig(),
       logContentFormatterErrorDetails =
           debugContentFormatterErrors ?? logContentFormatterErrorDetails,
       customTags = customTags ?? <String, Object?>{},
       finalResponseToolNames = finalResponseToolNames ?? <String>{} {
    validatePayloadColumnDenylist(payloadColumnDenylist);
    if (responseTextKey != null && responseTextKey!.trim().isEmpty) {
      throw ArgumentError.value(
        responseTextKey,
        'responseTextKey',
        'response_text_key must be a non-empty str or None.',
      );
    }
  }

  /// Whether event logging is enabled.
  bool enabled;

  /// Optional event names to include.
  ///
  /// When provided, only listed events are logged.
  List<String>? eventAllowlist;

  /// Optional event names to exclude.
  List<String>? eventDenylist;

  /// The maximum serialized payload length per field.
  int maxContentLength;

  /// The destination table identifier.
  String tableId;

  /// BigQuery clustering fields for table creation workflows.
  List<String> clusteringFields;

  /// Whether multimodal parts are logged separately in `content_parts`.
  bool logMultiModalContent;

  /// Retry settings used by transport layers.
  RetryConfig retryConfig;

  /// The number of rows to buffer before flushing.
  int batchSize;

  /// The periodic flush interval in seconds.
  double batchFlushInterval;

  /// The shutdown flush timeout in seconds.
  double shutdownTimeout;

  /// The maximum number of queued events.
  int queueMaxSize;

  /// Optional payload formatter applied before truncation.
  BigQueryContentFormatter? contentFormatter;

  /// Whether to record `contentFormatter` exception details in BigQuery rows
  /// (`error_message` and `attributes.adk.content_formatter_error`).
  ///
  /// Defaults to `false` so exception messages that may contain raw payload
  /// fragments are not written to BigQuery unless explicitly opted in.
  bool logContentFormatterErrorDetails;

  /// Whether content formatter error details are logged.
  ///
  /// Alias for [logContentFormatterErrorDetails].
  bool get debugContentFormatterErrors => logContentFormatterErrorDetails;

  set debugContentFormatterErrors(bool value) {
    logContentFormatterErrorDetails = value;
  }

  /// Optional Cloud Storage bucket for overflow or archival integrations.
  String? gcsBucketName;

  /// Optional uploader used when [gcsBucketName] is configured.
  BigQueryGcsUploadProvider? gcsUploadProvider;

  /// Timeout applied to each GCS offload upload before pausing uploads for one
  /// cooldown window.
  Duration gcsUploadTimeout;

  /// Optional BigQuery connection identifier for external integrations.
  String? connectionId;

  /// Whether to include session metadata in event attributes.
  bool logSessionMetadata;

  /// Static key-value tags added to each event row.
  Map<String, Object?> customTags;

  /// Whether schema compatibility upgrades are allowed automatically.
  bool autoSchemaUpgrade;

  /// Whether per-event analytics views should be created.
  bool createViews;

  /// Prefix used for created BigQuery analytics and evaluation views.
  String viewPrefix;

  /// Whether deterministic row `insertId` values are used for deduplication.
  bool exactlyOnceDelivery;

  /// Tool names whose successful completion carries the agent's final answer.
  /// When a completed tool's name is in this set, its call args are logged as
  /// an `AGENT_RESPONSE` event.
  Set<String> finalResponseToolNames;

  /// Whether agent evaluation views (`v_eval_session`, `v_eval_turn`) should
  /// be created automatically.
  bool createEvalViews;

  /// Evaluation view event requirement mode: `'full'` (default) or
  /// `'conversation_only'`.
  String evalViewMode;

  /// Optional list of projectable payload columns (`'content'`,
  /// `'content_parts'`, `'attributes'`, `'latency_ms'`) to omit from logged rows.
  List<String>? payloadColumnDenylist;

  /// Maximum number of `WORKFLOW_NODE_OBSERVATION_SUMMARY` rows written when
  /// a runner call ends. Must be an integer >= 1.
  int maxObservationSummariesPerSegment;

  /// Optional classifier for tool results that report errors without throwing.
  ToolResultClassifier? toolResultClassifier;

  /// Optional JSON object key used to populate `content.text_summary` on
  /// structured `AGENT_RESPONSE` events while keeping `content.response`.
  String? responseTextKey;

  /// Whether to capture ambient OpenTelemetry span context when available.
  bool enableOtelCorrelation;

  /// Optional allowlist of keys to capture from `event.customMetadata` into
  /// `attributes.adk.custom_metadata`.
  List<String>? customMetadataAllowlist;

  /// Whether to flush queued rows synchronously at the end of each run.
  bool flushOnRunEnd;

  /// Optional callback invoked when schema or view setup fails.
  void Function(Object error, StackTrace stackTrace)? onSchemaError;

  /// Optional callback invoked when schema and view setup succeeds.
  void Function()? onSchemaReady;
}

/// Per-event metadata captured in BigQuery rows.
class EventData {
  /// Creates event metadata.
  EventData({
    this.traceIdOverride,
    this.spanIdOverride,
    this.parentSpanIdOverride,
    this.latencyMs,
    this.timeToFirstTokenMs,
    this.model,
    this.modelVersion,
    this.usageMetadata,
    this.cacheMetadata,
    this.status = 'OK',
    this.errorMessage,
    this.sourceEvent,
    this.timestampOverride,
    this.skipHeldFlush = false,
    Map<String, Object?>? adkExtras,
    Map<String, Object?>? extraAttributes,
  }) : adkExtras = adkExtras ?? <String, Object?>{},
       extraAttributes = extraAttributes ?? <String, Object?>{};

  /// Explicit trace identifier to use for this event.
  final String? traceIdOverride;

  /// Explicit span identifier to use for this event.
  final String? spanIdOverride;

  /// Explicit parent span identifier to use for this event.
  final String? parentSpanIdOverride;

  /// End-to-end latency in milliseconds.
  final int? latencyMs;

  /// Time-to-first-token latency in milliseconds.
  final int? timeToFirstTokenMs;

  /// The logical model name associated with this event.
  final String? model;

  /// The provider model version associated with this event.
  final String? modelVersion;

  /// Raw usage metadata emitted by model providers.
  final Object? usageMetadata;

  /// Context cache metadata emitted by model providers.
  final Object? cacheMetadata;

  /// Event status string stored in the `status` column.
  final String status;

  /// Optional error message for failed operations.
  final String? errorMessage;

  /// Optional source [Event] used to populate the `attributes.adk` envelope.
  final Event? sourceEvent;

  /// Optional explicit UTC timestamp used when writing deferred rows.
  final DateTime? timestampOverride;

  /// Whether `_logEvent` should skip draining held requests (used internally).
  final bool skipHeldFlush;

  /// Producer-supplied extras merged into `attributes.adk`.
  final Map<String, Object?> adkExtras;

  /// Additional attributes merged into the row metadata.
  final Map<String, Object?> extraAttributes;
}

/// Event sink abstraction used by [BigQueryAgentAnalyticsPlugin].
abstract class BigQueryEventSink {
  /// Appends one event row.
  Future<void> append(Map<String, Object?> row);

  /// Flushes buffered rows to the destination.
  Future<void> flush();

  /// Closes the sink and releases resources.
  Future<void> close();
}

/// Async token provider used for BigQuery HTTP authentication.
typedef BigQueryAccessTokenProvider = Future<String?> Function();

const Set<String> _nonSchemaMetadataKeys = <String>{
  'sdk_version',
  'adk_schema_version',
  'project_id',
  'dataset_id',
  'table_id',
  'location',
  'insert_id',
};

/// [BigQueryEventSink] implementation that writes rows using `insertAll`.
class BigQueryInsertAllEventSink implements BigQueryEventSink {
  /// Creates an `insertAll` sink.
  BigQueryInsertAllEventSink({
    required this.projectId,
    required this.datasetId,
    required this.tableId,
    this.apiKey,
    this.maxBatchSize = 100,
    this.exactlyOnceDelivery = false,
    RetryConfig? retryConfig,
    http.Client? httpClient,
    BigQueryAccessTokenProvider? accessTokenProvider,
    Future<void> Function(Duration)? sleep,
  }) : retryConfig = retryConfig ?? RetryConfig(),
       _httpClient = httpClient ?? http.Client(),
       _accessTokenProvider =
           accessTokenProvider ?? _defaultBigQueryAccessTokenProvider,
       _sleep = sleep ?? Future<void>.delayed,
       _ownsHttpClient = httpClient == null;

  /// The Google Cloud project identifier.
  final String projectId;

  /// The BigQuery dataset identifier.
  final String datasetId;

  /// The BigQuery table identifier.
  final String tableId;

  /// Optional API key used when OAuth access token is unavailable.
  final String? apiKey;

  /// The maximum rows sent in a single request.
  final int maxBatchSize;

  /// Whether deterministic `insertId` deduplication is enabled.
  final bool exactlyOnceDelivery;

  /// Retry policy applied to transient `insertAll` failures.
  final RetryConfig retryConfig;

  final http.Client _httpClient;
  final BigQueryAccessTokenProvider _accessTokenProvider;
  final Future<void> Function(Duration) _sleep;
  final bool _ownsHttpClient;
  final List<Map<String, Object?>> _pendingRows = <Map<String, Object?>>[];
  bool _closed = false;

  @override
  Future<void> append(Map<String, Object?> row) async {
    if (_closed) {
      throw StateError('Cannot append rows after BigQuery sink is closed.');
    }
    _pendingRows.add(Map<String, Object?>.from(row));
    if (_pendingRows.length >= maxBatchSize) {
      await _flushBatch();
    }
  }

  @override
  Future<void> flush() async {
    while (_pendingRows.isNotEmpty) {
      await _flushBatch();
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    await flush();
    _closed = true;
    if (_ownsHttpClient) {
      _httpClient.close();
    }
  }

  Future<void> _flushBatch() async {
    if (_pendingRows.isEmpty) {
      return;
    }
    final int batchLimit = maxBatchSize <= 0 ? 1 : maxBatchSize;
    final int takeCount = _pendingRows.length < batchLimit
        ? _pendingRows.length
        : batchLimit;
    final List<Map<String, Object?>> batch = _pendingRows
        .sublist(0, takeCount)
        .map((Map<String, Object?> row) => Map<String, Object?>.from(row))
        .toList(growable: false);
    _pendingRows.removeRange(0, takeCount);

    final Uri uri = _buildInsertAllUri();
    final String? accessToken = await _accessTokenProvider();
    final Map<String, String> headers = <String, String>{
      'content-type': 'application/json',
      'accept': 'application/json',
    };
    if (accessToken != null && accessToken.isNotEmpty) {
      headers[HttpHeaders.authorizationHeader] = 'Bearer $accessToken';
    }

    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    for (final Map<String, Object?> row in batch) {
      final Object? explicitInsertId = row['insert_id'];
      final Object? eventId = row['event_id'];
      final String insertId = exactlyOnceDelivery
          ? ((explicitInsertId is String && explicitInsertId.isNotEmpty)
                ? explicitInsertId
                : (eventId is String && eventId.isNotEmpty)
                ? eventId
                : _deterministicInsertId(row))
          : _newInsertId();
      final Map<String, Object?> cleanRow = Map<String, Object?>.from(row)
        ..removeWhere((String key, Object? _) => _nonSchemaMetadataKeys.contains(key));
      rows.add(<String, Object?>{
        'insertId': insertId,
        'json': _toJsonSafeMap(cleanRow),
      });
    }
    final Map<String, Object?> payload = <String, Object?>{
      'kind': 'bigquery#tableDataInsertAllRequest',
      'skipInvalidRows': false,
      'ignoreUnknownValues': false,
      'rows': rows,
    };
    final String encodedPayload = jsonEncode(payload);

    int attempt = 0;
    double delaySeconds = retryConfig.initialDelay;
    while (true) {
      try {
        final http.Response response = await _httpClient.post(
          uri,
          headers: headers,
          body: encodedPayload,
        );
        if (response.statusCode >= 400) {
          throw _BigQueryInsertHttpException(
            statusCode: response.statusCode,
            message:
                'BigQuery insertAll failed (${response.statusCode}): ${response.body}',
          );
        }

        final String body = response.body.trim();
        if (body.isEmpty) {
          return;
        }
        final Object? decoded = jsonDecode(body);
        if (decoded is! Map) {
          return;
        }
        final Map<String, Object?> map = decoded.map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
        final Object? insertErrors = map['insertErrors'];
        if (insertErrors is List && insertErrors.isNotEmpty) {
          throw _RetryableWriteResponseError(
            'BigQuery insertAll returned insert errors: $insertErrors',
          );
        }
        return;
      } catch (error) {
        if (!_isRetryableBigQueryWriteError(error) ||
            attempt >= retryConfig.maxRetries) {
          developer.log(
            'BigQuery Batch Dropped after ${attempt + 1} attempts. '
            'Last error: ${error.runtimeType}: $error.',
            name: 'adk_dart.bigquery_agent_analytics',
          );
          rethrow;
        }
        attempt += 1;
        developer.log(
          'BigQuery write failed (Attempt $attempt), retrying... '
          'Error: ${error.runtimeType}: $error',
          name: 'adk_dart.bigquery_agent_analytics',
        );
        final double boundedDelay = delaySeconds > retryConfig.maxDelay
            ? retryConfig.maxDelay
            : delaySeconds;
        if (boundedDelay > 0) {
          await _sleep(
            Duration(microseconds: (boundedDelay * 1000000).round()),
          );
        }
        delaySeconds = (delaySeconds * retryConfig.multiplier).clamp(
          0.0,
          retryConfig.maxDelay,
        );
      }
    }
  }

  String _deterministicInsertId(Map<String, Object?> row) {
    final String seed =
        '${row['invocation_id']}|${row['event_type']}|${row['timestamp']}|${row['trace_id']}|${row['span_id']}';
    return sha256.convert(utf8.encode(seed)).toString();
  }

  Uri _buildInsertAllUri() {
    final Uri base = Uri.parse(
      'https://bigquery.googleapis.com/bigquery/v2/projects/'
      '$projectId/datasets/$datasetId/tables/$tableId/insertAll',
    );
    final String? resolvedApiKey = apiKey?.trim();
    if (resolvedApiKey == null || resolvedApiKey.isEmpty) {
      return base;
    }
    return base.replace(
      queryParameters: <String, String>{
        ...base.queryParameters,
        'key': resolvedApiKey,
      },
    );
  }
}

/// In-memory [BigQueryEventSink] for tests and local inspection.
class InMemoryBigQueryEventSink implements BigQueryEventSink {
  final List<Map<String, Object?>> _rows = <Map<String, Object?>>[];

  /// Logged rows captured by this sink.
  List<Map<String, Object?>> get rows =>
      List<Map<String, Object?>>.unmodifiable(_rows);

  @override
  Future<void> append(Map<String, Object?> row) async {
    _rows.add(Map<String, Object?>.from(row));
  }

  @override
  Future<void> close() async {}

  @override
  Future<void> flush() async {}
}

/// Batches BigQuery rows with [RetryConfig] exponential-backoff retries and a
/// periodic [batchFlushInterval] timer.
class BatchProcessor implements BigQueryEventSink {
  /// Creates a [BatchProcessor] wrapping [sink].
  BatchProcessor({
    required this.sink,
    this.batchSize = 1,
    this.batchFlushInterval = 1.0,
    RetryConfig? retryConfig,
    Future<void> Function(Duration)? sleep,
    void Function(Object error, StackTrace stackTrace)? onFlushError,
  }) : retryConfig = retryConfig ?? RetryConfig(),
       _sleep = sleep ?? Future<void>.delayed,
       _onFlushError = onFlushError {
    if (batchFlushInterval > 0) {
      final Duration interval = Duration(
        microseconds: (batchFlushInterval * 1000000).round(),
      );
      _timer = Timer.periodic(interval, (_) {
        if (!_closed && _buffer.isNotEmpty) {
          unawaited(
            flush().catchError((Object error, StackTrace st) {
              _onFlushError?.call(error, st);
            }),
          );
        }
      });
    }
  }

  /// Downstream sink receiving flushed rows.
  final BigQueryEventSink sink;

  /// Maximum buffered rows before an automatic flush.
  final int batchSize;

  /// Periodic flush interval in seconds (`<= 0` disables the periodic timer).
  final double batchFlushInterval;

  /// Exponential-backoff retry configuration.
  final RetryConfig retryConfig;

  final Future<void> Function(Duration) _sleep;
  final void Function(Object error, StackTrace stackTrace)? _onFlushError;
  final List<Map<String, Object?>> _buffer = <Map<String, Object?>>[];
  Timer? _timer;
  bool _closed = false;

  /// Current number of buffered rows awaiting flush.
  int get pendingCount => _buffer.length;

  @override
  Future<void> append(Map<String, Object?> row) async {
    if (_closed) {
      throw StateError('Cannot append rows after BatchProcessor is closed.');
    }
    _buffer.add(Map<String, Object?>.from(row));
    final int threshold = batchSize <= 0 ? 1 : batchSize;
    if (_buffer.length >= threshold) {
      await flush();
    }
  }

  @override
  Future<void> flush() async {
    if (_buffer.isEmpty) {
      await sink.flush();
      return;
    }
    final List<Map<String, Object?>> batch = List<Map<String, Object?>>.from(
      _buffer,
    );
    _buffer.clear();

    int attempt = 0;
    double delaySeconds = retryConfig.initialDelay;
    while (true) {
      try {
        for (final Map<String, Object?> row in batch) {
          await sink.append(row);
        }
        await sink.flush();
        return;
      } catch (error) {
        if (attempt >= retryConfig.maxRetries) {
          rethrow;
        }
        attempt += 1;
        final double boundedDelay = delaySeconds > retryConfig.maxDelay
            ? retryConfig.maxDelay
            : delaySeconds;
        if (boundedDelay > 0) {
          await _sleep(
            Duration(microseconds: (boundedDelay * 1000000).round()),
          );
        }
        delaySeconds = (delaySeconds * retryConfig.multiplier).clamp(
          0.0,
          retryConfig.maxDelay,
        );
      }
    }
  }

  @override
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _timer?.cancel();
    _timer = null;
    try {
      await flush();
    } finally {
      _closed = true;
      await sink.close();
    }
  }
}

/// Offloads oversized BigQuery analytics payloads to Cloud Storage.
class GCSOffloader {
  /// Creates a [GCSOffloader] for [bucketName] using [uploadProvider].
  const GCSOffloader({
    required this.bucketName,
    required BigQueryGcsUploadProvider uploadProvider,
  }) : _uploadProvider = uploadProvider;

  /// Target GCS bucket name.
  final String bucketName;

  final BigQueryGcsUploadProvider _uploadProvider;

  /// Uploads [data] with [contentType] to [path] and returns its `gs://` URI.
  Future<String> offload({
    required List<int> data,
    required String contentType,
    required String path,
  }) {
    return _uploadProvider(
      data: data,
      contentType: contentType,
      path: path,
    );
  }
}

class _GcsJsonUploadProvider {
  _GcsJsonUploadProvider({
    required this.bucketName,
    required http.Client httpClient,
    required BigQueryAccessTokenProvider accessTokenProvider,
  }) : _httpClient = httpClient,
       _accessTokenProvider = accessTokenProvider;

  final String bucketName;
  final http.Client _httpClient;
  final BigQueryAccessTokenProvider _accessTokenProvider;

  Future<String> uploadContent({
    required List<int> data,
    required String contentType,
    required String path,
  }) async {
    final String? accessToken = await _accessTokenProvider();
    final Map<String, String> headers = <String, String>{
      'content-type': contentType,
      'accept': 'application/json',
    };
    if (accessToken != null && accessToken.isNotEmpty) {
      headers[HttpHeaders.authorizationHeader] = 'Bearer $accessToken';
    }

    final Uri uri = Uri(
      scheme: 'https',
      host: 'storage.googleapis.com',
      pathSegments: <String>['upload', 'storage', 'v1', 'b', bucketName, 'o'],
      queryParameters: <String, String>{'uploadType': 'media', 'name': path},
    );

    final http.Response response = await _httpClient.post(
      uri,
      headers: headers,
      body: data,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        'GCS analytics offload failed (${response.statusCode}): '
        '${response.body}',
      );
    }
    return 'gs://$bucketName/$path';
  }
}

class _SpanRecord {
  _SpanRecord({
    required this.spanId,
    required this.startMicros,
    this.name = '',
    this.parentSpanId,
    this.agentName,
    this.isLlmAgent = false,
    List<String>? childAgentNames,
  }) : childAgentNames = childAgentNames ?? const <String>[];

  final String spanId;
  final int startMicros;
  final String name;
  final String? parentSpanId;
  final String? agentName;
  final bool isLlmAgent;
  final List<String> childAgentNames;
  int? firstTokenMicros;
  bool taskDelegated = false;
}

class _CompletedInvocationTrace {
  _CompletedInvocationTrace({
    required this.traceId,
    required this.rootSpanId,
    required this.rootAgentName,
    this.sessionId,
  });

  final String traceId;
  final String? rootSpanId;
  final String? rootAgentName;
  final String? sessionId;
}

class _TracePair {
  _TracePair({this.spanId, this.parentSpanId});

  final String? spanId;
  final String? parentSpanId;
}

class _PopResult {
  _PopResult({this.spanId, this.parentSpanId, this.durationMs});

  final String? spanId;
  final String? parentSpanId;
  final int? durationMs;
}

String? _getNestedParentInvocationId(CallbackContext? callbackContext) {
  if (callbackContext == null) {
    return null;
  }
  final String? parentInvId =
      callbackContext.invocationContext.parentInvocationId;
  if (parentInvId != null &&
      parentInvId.isNotEmpty &&
      parentInvId != callbackContext.invocationId) {
    return parentInvId;
  }
  return null;
}

/// Tracks trace and span state across callback boundaries.
class _TraceManager {
  static const int maxCompletedInvocations = 1024;
  static final Map<String, List<_SpanRecord>> _spanRecordsByInvocation =
      <String, List<_SpanRecord>>{};
  static final Map<String, String> _rootAgentNameByInvocation =
      <String, String>{};
  static final Map<String, String> _rootSpanIdByInvocation = <String, String>{};
  static final Map<String, String> _traceIdByInvocation = <String, String>{};
  static final Map<String, String> _sessionIdByInvocation = <String, String>{};
  static final Map<String, String?> _enclosingParentSpanIdByInvocation =
      <String, String?>{};
  static final Map<String, String> _parentSessionIdByInvocation =
      <String, String>{};
  static final Map<String, _CompletedInvocationTrace> _completedInvocations =
      <String, _CompletedInvocationTrace>{};
  static final Random _random = Random();

  static void _recordSessionAndParentLinkage(CallbackContext callbackContext) {
    final String invocationId = callbackContext.invocationId;
    final String sessionId = callbackContext.session.id;
    if (sessionId.isNotEmpty) {
      _sessionIdByInvocation[invocationId] = sessionId;
    }
    final String? parentInvId = _getNestedParentInvocationId(callbackContext);
    if (parentInvId != null) {
      _traceIdByInvocation.putIfAbsent(
        invocationId,
        () =>
            _traceIdByInvocation[parentInvId] ??
            _completedInvocations[parentInvId]?.traceId ??
            parentInvId,
      );
      _enclosingParentSpanIdByInvocation.putIfAbsent(
        invocationId,
        () => _getCurrentSpanIdByInvocationId(parentInvId),
      );
      final String? parentSessId =
          _sessionIdByInvocation[parentInvId] ??
          _completedInvocations[parentInvId]?.sessionId ??
          (callbackContext.invocationContext.privateMetadata[
                  '_adk_parent_session_id']
              as String?);
      if (parentSessId != null && parentSessId.isNotEmpty) {
        _parentSessionIdByInvocation.putIfAbsent(
          invocationId,
          () => parentSessId,
        );
      }
    } else {
      _traceIdByInvocation.putIfAbsent(invocationId, () => invocationId);
    }
  }

  /// Initializes trace state for an invocation if missing.
  static void initTrace(CallbackContext callbackContext) {
    final String invocationId = callbackContext.invocationId;
    _completedInvocations.remove(invocationId);
    _recordSessionAndParentLinkage(callbackContext);
    _spanRecordsByInvocation.putIfAbsent(
      invocationId,
      () => <_SpanRecord>[],
    );
    _rootAgentNameByInvocation.putIfAbsent(
      invocationId,
      () => callbackContext.invocationContext.agent.rootAgent.name,
    );
  }

  /// Ensures an `invocation` root span is present on the current invocation's
  /// stack, linking it to any enclosing parent `AgentTool` span.
  static String ensureInvocationSpan(CallbackContext callbackContext) {
    initTrace(callbackContext);
    final String invocationId = callbackContext.invocationId;
    final List<_SpanRecord> stack = _spanRecordsByInvocation.putIfAbsent(
      invocationId,
      () => <_SpanRecord>[],
    );
    if (stack.isNotEmpty) {
      return stack.first.spanId;
    }
    final String? enclosingParentSpanId =
        _enclosingParentSpanIdByInvocation[invocationId];
    return pushSpan(
      callbackContext,
      'invocation',
      parentSpanId: enclosingParentSpanId,
    );
  }

  /// The trace identifier for the current invocation.
  static String getTraceId(CallbackContext callbackContext) {
    _recordSessionAndParentLinkage(callbackContext);
    final String invocationId = callbackContext.invocationId;
    return _traceIdByInvocation[invocationId] ??
        _completedInvocations[invocationId]?.traceId ??
        invocationId;
  }

  /// Returns the enclosing parent `session_id` when running inside `AgentTool`.
  static String? getNestedParentSessionId(CallbackContext callbackContext) {
    final String? parentInvId = _getNestedParentInvocationId(callbackContext);
    if (parentInvId == null) {
      return null;
    }
    _recordSessionAndParentLinkage(callbackContext);
    return _parentSessionIdByInvocation[callbackContext.invocationId] ??
        _sessionIdByInvocation[parentInvId] ??
        _completedInvocations[parentInvId]?.sessionId ??
        (callbackContext.invocationContext.privateMetadata[
                '_adk_parent_session_id']
            as String?);
  }

  /// Returns the enclosing parent span ID for a nested `AgentTool` invocation.
  static String? getEnclosingParentSpanId(CallbackContext callbackContext) {
    final String? parentInvId = _getNestedParentInvocationId(callbackContext);
    if (parentInvId == null) {
      return null;
    }
    _recordSessionAndParentLinkage(callbackContext);
    return _enclosingParentSpanIdByInvocation[callbackContext.invocationId] ??
        _getCurrentSpanIdByInvocationId(parentInvId);
  }

  static String? _getCurrentSpanIdByInvocationId(String invocationId) {
    final List<_SpanRecord>? stack = _spanRecordsByInvocation[invocationId];
    if (stack == null || stack.isEmpty) {
      return _completedInvocations[invocationId]?.rootSpanId;
    }
    return stack.last.spanId;
  }

  /// Pushes a new span and returns its identifier.
  static String pushSpan(
    CallbackContext callbackContext,
    String spanName, {
    BaseAgent? agent,
    String? agentName,
    String? parentSpanId,
  }) {
    final String? resolvedAgentName =
        (agentName != null && agentName.isNotEmpty)
        ? agentName
        : _safeAgentName(agent);
    final String invocationId = callbackContext.invocationId;
    final _CompletedInvocationTrace? completed =
        _completedInvocations[invocationId];
    if (completed != null) {
      // Late callback after afterRunCallback: do not resurrect active tracking,
      // but push onto the transient stack seeded with the completed root span.
      final List<_SpanRecord> stack = _spanRecordsByInvocation.putIfAbsent(
        invocationId,
        () => <_SpanRecord>[
          if (completed.rootSpanId != null)
            _SpanRecord(
              spanId: completed.rootSpanId!,
              startMicros: DateTime.now().microsecondsSinceEpoch,
              name: 'invocation',
            ),
        ],
      );
      final String spanId = _newSpanId();
      stack.add(
        _SpanRecord(
          spanId: spanId,
          startMicros: DateTime.now().microsecondsSinceEpoch,
          name: spanName,
          parentSpanId: stack.isEmpty ? parentSpanId : null,
          agentName: resolvedAgentName,
          isLlmAgent: agent is LlmAgent,
          childAgentNames: agent == null
              ? const <String>[]
              : agent.subAgents
                    .map((BaseAgent sub) => sub.name)
                    .toList(growable: false),
        ),
      );
      return spanId;
    }

    initTrace(callbackContext);

    final List<_SpanRecord> stack = _spanRecordsByInvocation.putIfAbsent(
      invocationId,
      () => <_SpanRecord>[],
    );
    if (spanName == 'agent' && agent != null && stack.isNotEmpty) {
      // Retire a prior activation of the same LLM agent that was interrupted
      // by task delegation when control returns after finish_task.
      for (int i = stack.length - 1; i >= 0; i -= 1) {
        final _SpanRecord record = stack[i];
        if (record.name == 'agent' &&
            record.agentName == agent.name &&
            record.taskDelegated) {
          stack.removeRange(i, stack.length);
          break;
        }
      }
    }

    String spanId = _newSpanId();
    final String? effectiveBottomParent = stack.isEmpty
        ? (parentSpanId ?? _enclosingParentSpanIdByInvocation[invocationId])
        : null;
    while (spanId == effectiveBottomParent ||
        (stack.isNotEmpty && spanId == stack.last.spanId)) {
      spanId = _newSpanId();
    }
    stack.add(
      _SpanRecord(
        spanId: spanId,
        startMicros: DateTime.now().microsecondsSinceEpoch,
        name: spanName,
        parentSpanId: effectiveBottomParent,
        agentName: resolvedAgentName,
        isLlmAgent: agent is LlmAgent,
        childAgentNames: agent == null
            ? const <String>[]
            : agent.subAgents
                  .map((BaseAgent sub) => sub.name)
                  .toList(growable: false),
      ),
    );
    _rootSpanIdByInvocation[invocationId] ??= spanId;
    return spanId;
  }

  /// Pops a task-mode agent span when `finish_task` completes and marks only a
  /// direct LLM parent that configured the task sub-agent as `taskDelegated`.
  static _PopResult popTaskAgentSpan(
    CallbackContext callbackContext,
    String taskAgentName,
  ) {
    final List<_SpanRecord>? stack =
        _spanRecordsByInvocation[callbackContext.invocationId];
    if (stack == null || stack.isEmpty) {
      return _PopResult();
    }
    int taskIndex = -1;
    for (int i = stack.length - 1; i >= 0; i -= 1) {
      if (stack[i].name == 'agent' && stack[i].agentName == taskAgentName) {
        taskIndex = i;
        break;
      }
    }
    if (taskIndex < 0) {
      return _PopResult();
    }
    final _SpanRecord record = stack.removeAt(taskIndex);
    final String? parentSpanId = taskIndex > 0
        ? stack[taskIndex - 1].spanId
        : record.parentSpanId;
    if (parentSpanId != null) {
      for (int j = 0; j < stack.length; j += 1) {
        final _SpanRecord candidate = stack[j];
        if (candidate.spanId == parentSpanId &&
            candidate.name == 'agent' &&
            candidate.isLlmAgent &&
            candidate.childAgentNames.contains(taskAgentName)) {
          candidate.taskDelegated = true;
          break;
        }
      }
    }
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    final int durationMs = ((nowMicros - record.startMicros) / 1000).round();
    return _PopResult(
      spanId: record.spanId,
      parentSpanId: parentSpanId == record.spanId ? null : parentSpanId,
      durationMs: durationMs,
    );
  }

  /// Pops the matching active `agent` span, unwinding orphaned child
  /// `llm_request`, `tool`, or non-matching `agent` spans above it.
  ///
  /// Leaves the stack untouched and returns an empty [_PopResult] if no
  /// matching `agent` span exists above the invocation root (or any other
  /// non-child span kind).
  static _PopResult popAgentSpan(
    CallbackContext callbackContext, {
    String? expectedAgentName,
  }) {
    final String invocationId = callbackContext.invocationId;
    final List<_SpanRecord>? stack = _spanRecordsByInvocation[invocationId];
    if (stack == null || stack.isEmpty) {
      return _PopResult();
    }
    final String? normalizedExpected =
        (expectedAgentName != null && expectedAgentName.isNotEmpty)
        ? expectedAgentName
        : null;

    bool matchesAgentName(_SpanRecord record) =>
        record.agentName == null || record.agentName == normalizedExpected;

    for (int idx = stack.length - 1; idx >= 0; idx -= 1) {
      final _SpanRecord record = stack[idx];
      if (record.name == 'agent' && matchesAgentName(record)) {
        stack.removeRange(idx, stack.length);
        final int nowMicros = DateTime.now().microsecondsSinceEpoch;
        final int durationMs = ((nowMicros - record.startMicros) / 1000).round();
        final String? parentSpanId = stack.isEmpty
            ? (record.parentSpanId ??
                  getEnclosingParentSpanId(callbackContext) ??
                  _completedInvocations[invocationId]?.rootSpanId)
            : stack.last.spanId;
        return _PopResult(
          spanId: record.spanId,
          parentSpanId: parentSpanId == record.spanId ? null : parentSpanId,
          durationMs: durationMs,
        );
      }
      if (record.name != 'llm_request' &&
          record.name != 'tool' &&
          record.name != 'agent') {
        return _PopResult();
      }
    }
    return _PopResult();
  }

  /// Pops the current span and returns timing information.
  ///
  /// When [expectedKind] is provided and the top span's `name` does not match,
  /// leaves the stack intact and returns an empty [_PopResult].
  static _PopResult popSpan(
    CallbackContext callbackContext, {
    String? expectedKind,
  }) {
    final String invocationId = callbackContext.invocationId;
    final List<_SpanRecord>? stack = _spanRecordsByInvocation[invocationId];
    if (stack == null || stack.isEmpty) {
      if (expectedKind != null) {
        return _PopResult();
      }
      final _CompletedInvocationTrace? completed =
          _completedInvocations[invocationId];
      if (completed != null) {
        return _PopResult(
          spanId: completed.rootSpanId,
          parentSpanId: null,
        );
      }
      return _PopResult();
    }

    if (expectedKind != null && stack.last.name != expectedKind) {
      return _PopResult();
    }

    final _SpanRecord record = stack.removeLast();
    final int nowMicros = DateTime.now().microsecondsSinceEpoch;
    final int durationMs = ((nowMicros - record.startMicros) / 1000).round();
    final String? parentSpanId = stack.isEmpty
        ? (record.parentSpanId ??
              getEnclosingParentSpanId(callbackContext) ??
              _completedInvocations[invocationId]?.rootSpanId)
        : stack.last.spanId;
    return _PopResult(
      spanId: record.spanId,
      parentSpanId: parentSpanId == record.spanId ? null : parentSpanId,
      durationMs: durationMs,
    );
  }

  /// Pops the run-end root `invocation` span, optionally unwinding unclosed
  /// child spans (`unwindChildren: true` on normal `afterRunCallback`, `false`
  /// on `onRunErrorCallback`).
  static _PopResult popRunEndSpan(
    CallbackContext callbackContext, {
    required bool unwindChildren,
  }) {
    final String invocationId = callbackContext.invocationId;
    final List<_SpanRecord>? stack = _spanRecordsByInvocation[invocationId];
    final String? enclosingParent = getEnclosingParentSpanId(callbackContext);
    if (stack == null || stack.isEmpty) {
      return _PopResult(parentSpanId: enclosingParent);
    }
    if (unwindChildren) {
      for (int i = stack.length - 1; i >= 0; i -= 1) {
        if (stack[i].name == 'invocation') {
          final _SpanRecord record = stack[i];
          stack.removeRange(i, stack.length);
          final int nowMicros = DateTime.now().microsecondsSinceEpoch;
          final int durationMs = ((nowMicros - record.startMicros) / 1000)
              .round();
          final String? parentSpanId = stack.isEmpty
              ? (record.parentSpanId ?? enclosingParent)
              : stack.last.spanId;
          return _PopResult(
            spanId: record.spanId,
            parentSpanId: parentSpanId == record.spanId ? null : parentSpanId,
            durationMs: durationMs,
          );
        }
      }
      stack.clear();
      return _PopResult(parentSpanId: enclosingParent);
    }

    final _PopResult popped = popSpan(
      callbackContext,
      expectedKind: 'invocation',
    );
    if (popped.spanId == null) {
      stack.clear();
      return _PopResult(parentSpanId: enclosingParent);
    }
    return _PopResult(
      spanId: popped.spanId,
      parentSpanId: popped.parentSpanId ?? enclosingParent,
      durationMs: popped.durationMs,
    );
  }

  /// The current span and parent span identifiers.
  static _TracePair getCurrentSpanAndParent(CallbackContext callbackContext) {
    final String invocationId = callbackContext.invocationId;
    final List<_SpanRecord>? stack = _spanRecordsByInvocation[invocationId];
    if (stack == null || stack.isEmpty) {
      final _CompletedInvocationTrace? completed =
          _completedInvocations[invocationId];
      if (completed != null) {
        return _TracePair(spanId: completed.rootSpanId, parentSpanId: null);
      }
      return _TracePair(
        spanId: null,
        parentSpanId: getEnclosingParentSpanId(callbackContext),
      );
    }
    final String spanId = stack.last.spanId;
    final String? parentSpanId = stack.length > 1
        ? stack[stack.length - 2].spanId
        : (stack.first.parentSpanId ??
              getEnclosingParentSpanId(callbackContext) ??
              _completedInvocations[invocationId]?.rootSpanId);
    return _TracePair(
      spanId: spanId,
      parentSpanId: parentSpanId == spanId ? null : parentSpanId,
    );
  }

  /// The current span identifier, if present.
  static String? getCurrentSpanId(CallbackContext callbackContext) {
    final String invocationId = callbackContext.invocationId;
    final List<_SpanRecord>? stack = _spanRecordsByInvocation[invocationId];
    if (stack == null || stack.isEmpty) {
      return _completedInvocations[invocationId]?.rootSpanId;
    }
    return stack.last.spanId;
  }

  /// Records the first token timestamp for [spanId].
  ///
  /// Returns `true` when the timestamp is recorded for the first time.
  static bool recordFirstToken(CallbackContext callbackContext, String spanId) {
    final _SpanRecord? record = _findRecord(callbackContext, spanId);
    if (record == null || record.firstTokenMicros != null) {
      return false;
    }
    record.firstTokenMicros = DateTime.now().microsecondsSinceEpoch;
    return true;
  }

  /// Elapsed time in milliseconds for [spanId], if available.
  static int? elapsedMs(CallbackContext callbackContext, String spanId) {
    final _SpanRecord? record = _findRecord(callbackContext, spanId);
    if (record == null) {
      return null;
    }
    return ((DateTime.now().microsecondsSinceEpoch - record.startMicros) / 1000)
        .round();
  }

  /// Time-to-first-token in milliseconds for [spanId], if available.
  static int? timeToFirstTokenMs(
    CallbackContext callbackContext,
    String spanId,
  ) {
    final _SpanRecord? record = _findRecord(callbackContext, spanId);
    final int? firstTokenMicros = record?.firstTokenMicros;
    if (record == null || firstTokenMicros == null) {
      return null;
    }
    return ((firstTokenMicros - record.startMicros) / 1000).round();
  }

  /// The root agent name associated with the current invocation.
  static String? getRootAgentName(CallbackContext callbackContext) {
    final String invocationId = callbackContext.invocationId;
    return _rootAgentNameByInvocation[invocationId] ??
        _completedInvocations[invocationId]?.rootAgentName ??
        callbackContext.invocationContext.agent.rootAgent.name;
  }

  /// Archives and clears active trace state for a completed invocation.
  static void clear(CallbackContext callbackContext) {
    final String invocationId = callbackContext.invocationId;
    final List<_SpanRecord>? stack = _spanRecordsByInvocation.remove(
      invocationId,
    );
    final String rootAgentName =
        _rootAgentNameByInvocation.remove(invocationId) ??
        callbackContext.invocationContext.agent.rootAgent.name;
    final String? rootSpanId =
        _rootSpanIdByInvocation.remove(invocationId) ??
        (stack != null && stack.isNotEmpty ? stack.first.spanId : null);
    final String traceId =
        _traceIdByInvocation.remove(invocationId) ?? invocationId;
    final String? sessionId =
        _sessionIdByInvocation.remove(invocationId) ??
        (callbackContext.session.id.isNotEmpty
            ? callbackContext.session.id
            : null);
    _enclosingParentSpanIdByInvocation.remove(invocationId);
    _parentSessionIdByInvocation.remove(invocationId);
    if (invocationId.isNotEmpty) {
      _completedInvocations.remove(invocationId);
      _completedInvocations[invocationId] = _CompletedInvocationTrace(
        traceId: traceId,
        rootSpanId: rootSpanId,
        rootAgentName: rootAgentName,
        sessionId: sessionId,
      );
      while (_completedInvocations.length > maxCompletedInvocations) {
        _completedInvocations.remove(_completedInvocations.keys.first);
      }
    }
  }

  static _SpanRecord? _findRecord(
    CallbackContext callbackContext,
    String spanId,
  ) {
    final List<_SpanRecord>? stack =
        _spanRecordsByInvocation[callbackContext.invocationId];
    if (stack == null) {
      return null;
    }
    for (int i = stack.length - 1; i >= 0; i -= 1) {
      final _SpanRecord record = stack[i];
      if (record.spanId == spanId) {
        return record;
      }
    }
    return null;
  }

  static String _newSpanId() {
    final int value =
        DateTime.now().microsecondsSinceEpoch ^ _random.nextInt(1 << 31);
    final String hex = value.toUnsigned(64).toRadixString(16);
    return hex.padLeft(16, '0').substring(0, 16);
  }
}

class _TruncateResult {
  _TruncateResult({required this.value, required this.isTruncated});

  final Object? value;
  final bool isTruncated;
}

class _BigQueryInsertHttpException extends HttpException {
  _BigQueryInsertHttpException({
    required this.statusCode,
    required String message,
  }) : super(message);

  final int statusCode;
}

class _RetryableWriteResponseError implements Exception {
  _RetryableWriteResponseError(this.message);

  final String message;

  @override
  String toString() => 'RetryableWriteResponseError: $message';
}

bool _isRetryableBigQueryWriteError(Object error) {
  if (error is _RetryableWriteResponseError || error is TimeoutException) {
    return true;
  }
  if (error is _BigQueryInsertHttpException) {
    return error.statusCode == 409 ||
        error.statusCode == 429 ||
        error.statusCode == 500 ||
        error.statusCode == 503 ||
        error.statusCode == 504;
  }
  return false;
}

/// Compares [existing] and [desired] BigQuery schema field descriptors
/// case-insensitively, returning `(newFields, updatedRecords)`.
({
  List<Map<String, Object?>> newFields,
  List<Map<String, Object?>> updatedRecords,
})
schemaFieldsMatch(
  List<Map<String, Object?>> existing,
  List<Map<String, Object?>> desired,
) {
  final Map<String, Map<String, Object?>> existingByName =
      <String, Map<String, Object?>>{
        for (final Map<String, Object?> field in existing)
          if (field['name'] is String)
            (field['name'] as String).toLowerCase(): field,
      };
  final List<Map<String, Object?>> newFields = <Map<String, Object?>>[];
  final List<Map<String, Object?>> updatedRecords = <Map<String, Object?>>[];

  for (final Map<String, Object?> desiredField in desired) {
    final String? name = desiredField['name'] as String?;
    if (name == null) {
      continue;
    }
    final Map<String, Object?>? existingField = existingByName[name.toLowerCase()];
    if (existingField == null) {
      newFields.add(Map<String, Object?>.from(desiredField));
      continue;
    }

    final Object? desiredSubRaw = desiredField['fields'];
    final Object? existingSubRaw = existingField['fields'];
    if (desiredSubRaw is List && existingSubRaw is List) {
      final List<Map<String, Object?>> desiredSub = desiredSubRaw
          .whereType<Map>()
          .map((Map m) => m.map((Object? k, Object? v) => MapEntry('$k', v)))
          .toList(growable: false);
      final List<Map<String, Object?>> existingSub = existingSubRaw
          .whereType<Map>()
          .map((Map m) => m.map((Object? k, Object? v) => MapEntry('$k', v)))
          .toList(growable: false);
      final ({
        List<Map<String, Object?>> newFields,
        List<Map<String, Object?>> updatedRecords,
      })
      subDiff = schemaFieldsMatch(existingSub, desiredSub);
      if (subDiff.newFields.isNotEmpty || subDiff.updatedRecords.isNotEmpty) {
        final Map<String, Map<String, Object?>> subUpdatedByName =
            <String, Map<String, Object?>>{
              for (final Map<String, Object?> u in subDiff.updatedRecords)
                if (u['name'] is String)
                  (u['name'] as String).toLowerCase(): u,
            };
        final List<Map<String, Object?>> mergedSub = <Map<String, Object?>>[
          for (final Map<String, Object?> f in existingSub)
            subUpdatedByName['${f['name'] ?? ''}'.toLowerCase()] ??
                Map<String, Object?>.from(f),
          ...subDiff.newFields,
        ];
        final Map<String, Object?> rebuilt = Map<String, Object?>.from(
          existingField,
        );
        rebuilt['fields'] = mergedSub;
        updatedRecords.add(rebuilt);
      }
    }
  }

  return (newFields: newFields, updatedRecords: updatedRecords);
}

/// Merges [existing] BigQuery schema fields with [newFields] and
/// [updatedRecords] case-insensitively while preserving existing column casing.
List<Map<String, Object?>> mergeSchemaFields(
  List<Map<String, Object?>> existing,
  List<Map<String, Object?>> newFields,
  List<Map<String, Object?>> updatedRecords,
) {
  final Map<String, Map<String, Object?>> updatedByName =
      <String, Map<String, Object?>>{
        for (final Map<String, Object?> u in updatedRecords)
          if (u['name'] is String) (u['name'] as String).toLowerCase(): u,
      };
  return <Map<String, Object?>>[
    for (final Map<String, Object?> f in existing)
      updatedByName['${f['name'] ?? ''}'.toLowerCase()] ??
          Map<String, Object?>.from(f),
    ...newFields.map((Map<String, Object?> f) => Map<String, Object?>.from(f)),
  ];
}

String? _safeAgentName(BaseAgent? agent) {
  if (agent == null) {
    return null;
  }
  try {
    final String name = agent.name;
    return name.isNotEmpty ? name : null;
  } catch (_) {
    return null;
  }
}
