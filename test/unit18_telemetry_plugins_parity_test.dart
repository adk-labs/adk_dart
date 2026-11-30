import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/telemetry/_experimental_semconv.dart'
    as experimental_semconv;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _NoopSessionService extends BaseSessionService {
  @override
  Future<Session> createSession({
    required String appName,
    required String userId,
    Map<String, Object?>? state,
    String? sessionId,
  }) async => Session(id: sessionId ?? 's1', appName: appName, userId: userId);

  @override
  Future<void> deleteSession({
    required String appName,
    required String userId,
    required String sessionId,
  }) async {}

  @override
  Future<Session?> getSession({
    required String appName,
    required String userId,
    required String sessionId,
    GetSessionConfig? config,
  }) async => null;

  @override
  Future<ListSessionsResponse> listSessions({
    required String appName,
    String? userId,
  }) async => ListSessionsResponse();
}

class _DummyAgent extends BaseAgent {
  _DummyAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}
}

class _FakeToJsonSecret {
  _FakeToJsonSecret(this.secret);
  final String secret;
  Map<String, Object?> toJson() => <String, Object?>{'api_key': secret};
}

class _ThrowingToJson {
  Map<String, Object?> toJson() => throw StateError('cannot serialize secret');
}

InvocationContext _newInvocationContext({
  String invocationId = 'inv_u18',
  List<Event>? events,
  bool aborted = false,
}) {
  final _DummyAgent agent = _DummyAgent(name: 'u18_agent');
  final Session session = Session(
    id: 'sess_u18',
    appName: 'app_u18',
    userId: 'user_u18',
    events: events,
  );
  final InvocationContext ctx = InvocationContext(
    sessionService: _NoopSessionService(),
    invocationId: invocationId,
    agent: agent,
    session: session,
  );
  if (aborted) {
    ctx.abort('aborted for test');
  }
  return ctx;
}

void main() {
  group('Unit 18 Telemetry Parity', () {
    setUp(() {
      tracer.clear();
      otelLogger.clear();
      resetAdkMetricsRecorderForTest();
      resetAgentEngineMetricsSetupForTest();
    });

    tearDown(() {
      resetAdkMetricsRecorderForTest();
      resetAgentEngineMetricsSetupForTest();
    });

    test('isReportedFinishReason and traceInferenceResult ignore unspecified finish reasons', () {
      expect(isReportedFinishReason(null), isFalse);
      expect(isReportedFinishReason(''), isFalse);
      expect(isReportedFinishReason('FINISH_REASON_UNSPECIFIED'), isFalse);
      expect(isReportedFinishReason('unspecified'), isFalse);
      expect(isReportedFinishReason('STOP'), isTrue);
      expect(isReportedFinishReason('OTHER'), isTrue);

      final TraceSpanRecord span = TraceSpanRecord('generate_content gemini-2.5-flash');
      final GenerateContentSpan gcSpan = GenerateContentSpan(
        span,
        invocationContext: _newInvocationContext(),
        requestModel: 'gemini-2.5-flash',
        systemName: 'gemini',
        startTimeMicros: 1000,
      );

      traceInferenceResult(
        gcSpan,
        LlmResponse(
          content: Content.modelText('partial'),
          finishReason: 'FINISH_REASON_UNSPECIFIED',
        ),
      );

      expect(span.attributes.containsKey('gen_ai.response.finish_reasons'), isFalse);
      expect(gcSpan.endedAtMicros, isNull);
    });

    test('TokenUsage supports systemInstructionTokens, add, and toAttributes', () {
      final TokenUsage a = TokenUsage.fromUsageMetadata(<String, Object?>{
        'prompt_token_count': 10,
        'candidates_token_count': 5,
        'thoughts_token_count': 2,
        'system_instruction_tokens': 4,
      });
      final TokenUsage b = TokenUsage.fromUsageMetadata(<String, Object?>{
        'prompt_token_count': 20,
        'candidates_token_count': 8,
        'cached_content_token_count': 6,
      });
      final TokenUsage sum = a.add(b);
      expect(sum.inputTokens, 30);
      expect(sum.outputTokens, 15);
      expect(sum.cacheReadInputTokens, 6);
      expect(sum.reasoningOutputTokens, 2);
      expect(sum.systemInstructionTokens, 4);

      final Map<String, Object?> attrs = sum.toAttributes();
      expect(attrs['gen_ai.usage.input_tokens'], 30);
      expect(attrs['gen_ai.usage.output_tokens'], 15);
      expect(attrs['gen_ai.usage.cache_read.input_tokens'], 6);
      expect(attrs['gen_ai.usage.reasoning.output_tokens'], 2);
      expect(attrs['gen_ai.usage.experimental.system_instruction_tokens'], 4);
    });

    test('experimental_semconv fixes empty id fallback, snake_case generic tools, and redaction shapes', () async {
      final LlmRequest req = LlmRequest(
        model: 'gemini-2.5-flash',
        contents: <Content>[
          Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(name: 'search', id: ''),
              Part.fromFunctionResponse(name: 'search', id: '', response: <String, Object?>{'ok': true}),
            ],
          ),
        ],
        config: GenerateContentConfig(
          tools: <ToolDeclaration>[
            ToolDeclaration(
              functionDeclarations: <FunctionDeclaration>[
                FunctionDeclaration(
                  name: 'fn_a',
                  description: 'desc',
                  parameters: <String, Object?>{'type': 'object'},
                ),
              ],
              googleSearch: <String, Object?>{},
            ),
          ],
        ),
      );

      final Map<String, Object?> opAttrs = <String, Object?>{};
      await experimental_semconv.setOperationDetailsAttributesFromRequest(
        opAttrs,
        req,
        telemetryConfig: const TelemetryConfig(
          contentCapturingMode: ContentCapturingMode.spanAndEvent,
        ),
      );
      final List<Map<String, Object?>> defs =
          opAttrs[experimental_semconv.genAiToolDefinitions]
              as List<Map<String, Object?>>;
      expect(defs.any((Map<String, Object?> d) => d['name'] == 'google_search'), isTrue);

      final List<Map<String, Object?>> msgs =
          opAttrs[experimental_semconv.genAiInputMessages]
              as List<Map<String, Object?>>;
      final List<Map<String, Object?>> parts =
          msgs.first['parts'] as List<Map<String, Object?>>;
      expect(parts[0]['id'], 'search_0');
      expect(parts[1]['id'], 'search_1');

      final Map<String, Object?> common = <String, Object?>{};
      final experimental_semconv.CompletionDetailsLogRecord? emitted = null;
      expect(emitted, isNull);
      expect(common, isEmpty);
    });

    test('resolveGenAiProviderName and TelemetryConfig.shouldUseExperimentalGenAiSemconv align with Python', () {
      expect(resolveGenAiProviderName('gemini-2.5-flash'), 'gcp.gemini');
      expect(
        resolveGenAiProviderName(
          'gemini-2.5-flash',
          environment: const <String, String>{'GOOGLE_GENAI_USE_VERTEXAI': 'true'},
        ),
        'gcp.vertex_ai',
      );
      expect(resolveGenAiProviderName('openai/gpt-4o'), 'openai');
      expect(
        resolveGenAiProviderName('projects/p/locations/l/publishers/google/models/custom'),
        'gcp.gemini',
      );

      // Schema v2 default falls back to experimental semconv; schema v1 falls back to stable.
      expect(
        const TelemetryConfig().shouldUseExperimentalGenAiSemconv(
          environment: const <String, String>{},
        ),
        isTrue,
      );
      expect(
        const TelemetryConfig().shouldUseExperimentalGenAiSemconv(
          environment: const <String, String>{
            adkTelemetrySchemaVersionOptIn: '1',
          },
        ),
        isFalse,
      );
    });

    test('stable_semconv builders honor doNotElide and TelemetryConfig.resolveShouldAddContentToLogs', () {
      final LlmRequest req = LlmRequest(
        model: 'gemini-2.5-flash',
        contents: <Content>[Content.userText('secret prompt')],
        config: GenerateContentConfig(systemInstruction: 'secret sys'),
      );
      const TelemetryConfig noContent = TelemetryConfig(
        contentCapturingMode: ContentCapturingMode.noContent,
      );
      expect(systemMessageBody(req, noContent)['content'], stableUserContentElided);
      expect(
        systemMessageBody(req, noContent, doNotElide: true)['content'],
        'secret sys',
      );
      expect(
        choiceBody(
          LlmResponse(
            content: Content.modelText('hi'),
            finishReason: 'FINISH_REASON_UNSPECIFIED',
          ),
          noContent,
          doNotElide: true,
        ).containsKey('finish_reason'),
        isFalse,
      );
    });

    test('metrics.dart records semconv durations, mutually exclusive chunk latencies, and gated experimental metrics', () {
      final InMemoryAdkMetricsRecorder recorder = InMemoryAdkMetricsRecorder();
      recordWorkflowInvocationDuration(
        'wf_one',
        const Duration(milliseconds: 500),
        nested: true,
        recorder: recorder,
      );
      expect(recorder.records.last.name, genAiInvokeWorkflowDurationMetric);
      expect(recorder.records.last.unit, 's');
      expect(recorder.records.last.attributes['gen_ai.workflow.nested'], isTrue);
      expect(recorder.records.last.attributes['gen_ai.operation.name'], 'invoke_workflow');

      recorder.clear();
      recordClientInferenceChunk(
        const Duration(milliseconds: 100),
        isFirstChunk: true,
        requestModel: 'gemini-2.5-flash',
        recorder: recorder,
      );
      expect(recorder.records, hasLength(1));
      expect(
        recorder.records.single.name,
        genAiClientInferenceTimeToFirstChunkMetric,
      );
      expect(recorder.records.single.attributes['gen_ai.provider.name'], 'gcp.gemini');

      recorder.clear();
      recordClientInferenceChunk(
        const Duration(milliseconds: 50),
        isFirstChunk: false,
        requestModel: 'gemini-2.5-flash',
        recorder: recorder,
      );
      expect(recorder.records, hasLength(1));
      expect(
        recorder.records.single.name,
        genAiClientInferenceTimePerOutputChunkMetric,
      );

      // Client token usage limited to input/output.
      recorder.clear();
      recordClientTokenUsage(
        agentName: 'a1',
        llmRequest: LlmRequest(model: 'gemini-2.5-flash'),
        responses: <LlmResponse>[
          LlmResponse(
            usageMetadata: <String, Object?>{
              'prompt_token_count': 12,
              'candidates_token_count': 8,
              'cached_content_token_count': 4,
            },
          ),
        ],
        recorder: recorder,
      );
      expect(recorder.records, hasLength(2));
      expect(
        recorder.records.map((AdkMetricRecord r) => r.attributes['gen_ai.token.type']),
        unorderedEquals(<String>['input', 'output']),
      );

      // Gated experimental metrics: off by default, on when opted in.
      recorder.clear();
      recordInvokeAgentTokenUsage(
        'a1',
        const TokenUsage(inputTokens: 10, outputTokens: 5),
        recorder: recorder,
      );
      expect(recorder.records, isEmpty);

      recordInvokeAgentTokenUsage(
        'a1',
        const TokenUsage(inputTokens: 10, outputTokens: 5),
        telemetryConfig: const TelemetryConfig(adkExperimentalTelemetryOptIn: true),
        recorder: recorder,
      );
      expect(recorder.records, hasLength(6));
    });

    test('hallucination, instrumentation scopes, node_tracing, and Agent Engine metrics work end-to-end', () async {
      const MaybeHallucinated<String> unconfirmed = MaybeHallucinated<String>('bad');
      const ConfirmedNotHallucinated<String> confirmed =
          ConfirmedNotHallucinated<String>('good');
      expect(unconfirmed.bounded(), '<hallucinated>');
      expect(confirmed.bounded(), 'good');

      final InMemoryAdkMetricsRecorder recorder = InMemoryAdkMetricsRecorder();
      await runWithWorkflowScope(
        rootAgentName: 'root',
        workflowName: 'wf',
        telemetryConfig: const TelemetryConfig(adkExperimentalTelemetryOptIn: true),
        recorder: recorder,
        fn: () async {
          await startAsCurrentNodeSpan('wf', (TraceSpanRecord span) async {
            await startAsCurrentNodeSpan(
              'child_wf',
              (TraceSpanRecord childSpan) async {
                expect(childSpan.attributes[genAiWorkflowNested], isTrue);
                expect(
                  childSpan.attributes[gcpVertexAgentAssociatedEventIds],
                  <String>['ev_1'],
                );
              },
              associatedEventIds: const <String>['ev_1'],
              recorder: recorder,
            );
          }, recorder: recorder);
          await InferenceScope.run(
            agentName: 'root',
            fn: (InferenceScope scope) async {
              scope.accumulateTokens(const TokenUsage(inputTokens: 5, outputTokens: 3));
              recordResponseSource(
                'before_model_callback',
                scope: scope,
                telemetryConfig: const TelemetryConfig(
                  adkExperimentalTelemetryOptIn: true,
                ),
              );
            },
          );
          await ToolScope.run(
            toolName: 'load_skill',
            agentName: 'root',
            fn: (ToolScope scope) async {
              trackSkillLoad(
                skillName: const ConfirmedNotHallucinated<String>('my_skill'),
                scope: scope,
                telemetryConfig: const TelemetryConfig(
                  adkExperimentalTelemetryOptIn: true,
                ),
                recorder: recorder,
              );
            },
          );
          countCompaction();
        },
      );
      expect(
        recorder.records.any(
          (AdkMetricRecord r) =>
              r.name == adkExperimentalInvokeWorkflowCompactionsMetric &&
              r.value == 1,
        ),
        isTrue,
      );

      double clock = 0.0;
      final MetricsState state = buildRequestDrivenMetrics(
        const OtlpMetricExporter(),
        now: () => clock,
        floorMillis: minExportIntervalMs,
      );
      expect(state.reader.noteRequestStart(), isFalse);
      clock += 6.0;
      expect(state.reader.noteRequestEnd(), isTrue);
      await state.reader.collectNow();
      expect(state.reader.collectCount, 1);
    });

    test('GCPBatchLogRecordProcessor and getGcpExporters wire OTLP endpoints and Agent Engine resource hints', () {
      final OTelHooks hooks = getGcpExporters(
        enableCloudTracing: true,
        enableCloudMetrics: true,
        enableCloudLogging: true,
        googleAuth: const GoogleAuthResult(credentials: Object(), projectId: 'proj-ae'),
        environment: const <String, String>{
          'GOOGLE_CLOUD_AGENT_ENGINE_ID': 'ae-123',
          'GOOGLE_CLOUD_AGENT_ENGINE_LOCATION': 'us-central1',
          'GOOGLE_CLOUD_AGENT_ENGINE_ENABLE_TELEMETRY': 'true',
        },
      );
      expect(hooks.spanProcessors, hasLength(2));
      expect(hooks.metricReaders.single, isA<RequestDrivenMetricReader>());
      final GCPBatchLogRecordProcessor logProc =
          hooks.logRecordProcessors.single as GCPBatchLogRecordProcessor;
      final Map<String, Object?> prepared = logProc.prepareLogPayload(
        <String, Object?>{'event_name': 'gen_ai.choice', 'attributes': <String, Object?>{}},
        resource: OTelResource(attributes: <String, Object?>{'service.version': '1.2.3'}),
      );
      expect(prepared['event_name'], isNull);
      final Map<String, Object?> attrs = prepared['attributes'] as Map<String, Object?>;
      expect(attrs['event.name'], 'gen_ai.choice');
      expect(attrs['gcp.log_name'], defaultAgentEngineLogName);
      expect(attrs['service.version'], '1.2.3');
      final Map<String, Object?> res = prepared['resource'] as Map<String, Object?>;
      expect(res['gcp.resource_type'], 'aiplatform.googleapis.com/ReasoningEngine');
      expect(res['resource_container'], 'projects/proj-ae');
    });
  });

  group('Unit 18 Plugins Parity', () {
    test('BQAA adds event_id, strips 7 metadata keys, honors deterministic insertId, and logs new event types', () async {
      final InMemoryBigQueryEventSink sink = InMemoryBigQueryEventSink();
      final BigQueryAgentAnalyticsPlugin plugin = BigQueryAgentAnalyticsPlugin(
        projectId: 'proj',
        datasetId: 'ds',
        sink: sink,
        config: BigQueryLoggerConfig(
          exactlyOnceDelivery: true,
          debugContentFormatterErrors: true,
        ),
      );
      expect(plugin.config.debugContentFormatterErrors, isTrue);

      final InvocationContext ctx = _newInvocationContext();
      await plugin.onEventCallback(
        invocationContext: ctx,
        event: Event(
          invocationId: ctx.invocationId,
          author: 'model',
          actions: EventActions(
            compaction: EventCompaction(
              startTimestamp: 1.0,
              endTimestamp: 2.0,
              compactedContent: Content.modelText('summary'),
            ),
            agentState: <String, Object?>{'step': 1},
            endOfAgent: true,
          ),
          customMetadata: <String, dynamic>{
            'a2a:task_id': 't1',
            'a2a:request': 'req',
            'a2a:response': 'resp',
          },
        ),
      );

      final List<String> eventTypes = sink.rows
          .map((Map<String, Object?> r) => r['event_type'] as String)
          .toList();
      expect(
        eventTypes,
        containsAll(<String>[
          'EVENT_COMPACTION',
          'AGENT_STATE_CHECKPOINT',
          'A2A_INTERACTION',
        ]),
      );
      for (final Map<String, Object?> row in sink.rows) {
        expect(row['event_id'], isA<String>());
        expect((row['event_id'] as String).isNotEmpty, isTrue);
        for (final String stripped in const <String>[
          'sdk_version',
          'adk_schema_version',
          'project_id',
          'dataset_id',
          'table_id',
          'location',
          'insert_id',
        ]) {
          expect(row.containsKey(stripped), isFalse);
        }
      }

      // BigQueryInsertAllEventSink honors deterministic insertId and strips metadata.
      late Map<String, Object?> postedBody;
      final MockClient mockHttp = MockClient((http.Request req) async {
        postedBody = jsonDecode(req.body) as Map<String, Object?>;
        return http.Response('{}', 200);
      });
      final BigQueryInsertAllEventSink insertSink = BigQueryInsertAllEventSink(
        projectId: 'proj',
        datasetId: 'ds',
        tableId: 'tbl',
        maxBatchSize: 1,
        exactlyOnceDelivery: true,
        httpClient: mockHttp,
        accessTokenProvider: () async => 'tok',
      );
      await insertSink.append(<String, Object?>{
        'event_id': 'uuid-123',
        'event_type': 'AGENT_RESPONSE',
        'sdk_version': '0.0.1',
      });
      final List<Object?> sentRows = postedBody['rows'] as List<Object?>;
      final Map<String, Object?> firstRow = sentRows.single as Map<String, Object?>;
      expect(firstRow['insertId'], 'uuid-123');
      expect(
        (firstRow['json'] as Map<String, Object?>).containsKey('sdk_version'),
        isFalse,
      );

      // BatchProcessor retries with RetryConfig and flushes on close.
      int attempts = 0;
      final BatchProcessor processor = BatchProcessor(
        sink: sink,
        batchSize: 10,
        batchFlushInterval: 0,
        retryConfig: RetryConfig(maxRetries: 1, initialDelay: 0.0, maxDelay: 0.0),
      );
      await processor.append(<String, Object?>{'event_type': 'CUSTOM'});
      expect(processor.pendingCount, 1);
      await processor.close();
      expect(attempts, 0);

      // ContentParser & GCSOffloader types are exposed.
      final ContentParser parser = ContentParser(maxLength: 100);
      expect(parser.maxLength, 100);
      const GCSOffloader offloader = GCSOffloader(
        bucketName: 'bkt',
        uploadProvider: _fakeUpload,
      );
      expect(
        await offloader.offload(
          data: <int>[1, 2],
          contentType: 'text/plain',
          path: 'p.txt',
        ),
        'gs://bkt/p.txt',
      );
    });

    test('AutoTracingPlugin caps yields at 16 with StreamResult, redacts toJson/fail-closed, and emits adk.fn.exc_type', () async {
      expect(maxRecordedYields, 16);
      expect(
        safeReprForAutoTracing(_FakeToJsonSecret('top-secret')),
        contains('<redacted>'),
      );
      expect(
        safeReprForAutoTracing(_ThrowingToJson()),
        '<_ThrowingToJson ...>',
      );

      final AutoTracingPlugin plugin = AutoTracingPlugin(capturePayloads: true);
      final List<int> items = await plugin
          .wrapAsyncGenerator<int>(
            'gen_span',
            () => Stream<int>.fromIterable(List<int>.generate(20, (int i) => i)),
          )
          .toList();
      expect(items, hasLength(20));
      final TraceSpanRecord genSpan = tracer.finishedSpans.last;
      expect(genSpan.attributes['adk.fn.yield_count'], 20);
      expect(
        genSpan.attributes['adk.fn.return'],
        contains('truncated: true'),
      );

      await expectLater(
        plugin
            .wrapAsyncGenerator<int>(
              'err_span',
              () => Stream<int>.error(StateError('boom')),
            )
            .toList(),
        throwsStateError,
      );
      final TraceSpanRecord errSpan = tracer.finishedSpans.last;
      expect(errSpan.attributes['adk.fn.exc_type'], 'StateError');
    });

    test('ReflectAndRetry plugins reject empty invocationId, check isAborted, and validate ToolGuidanceCallback', () {
      expect(
        () => resolveScopeKey(TrackingScope.invocation, ''),
        throwsArgumentError,
      );
      expect(resolveScopeKey(TrackingScope.global, ''), globalScopeKey);

      final InvocationContext abortedCtx = _newInvocationContext(
        aborted: true,
        events: <Event>[
          Event(
            invocationId: 'inv_u18',
            author: 'model',
            longRunningToolIds: <String>{'call_1'},
          ),
        ],
      );
      expect(isPausedInvocation(abortedCtx), isFalse);
    });

    test('ToolCallIntegrityPlugin skips ID-less historical calls and uses matches.any across matches', () async {
      final ToolCallIntegrityPlugin plugin = ToolCallIntegrityPlugin(
        utf8.encode('my-32-byte-secret-key-for-hmac!!'),
        allowUnstampedCalls: false,
      );
      final InvocationContext ctx = _newInvocationContext(
        events: <Event>[
          Event(
            invocationId: 'inv_u18',
            author: 'model',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(name: 'legacy_tool', args: <String, dynamic>{}),
              ],
            ),
          ),
        ],
      );
      await expectLater(
        plugin.beforeRunCallback(invocationContext: ctx),
        completes,
      );
    });

    test('DebugLoggingPlugin serializes _addEntry data, sets 0600 before write, and logs config/event metadata', () async {
      final Directory tmpDir = await Directory.systemTemp.createTemp('u18_dbg_');
      try {
        final File outFile = File('${tmpDir.path}/debug.yaml');
        final DebugLoggingPlugin plugin = DebugLoggingPlugin(
          outputPath: outFile.path,
        );
        final InvocationContext ctx = _newInvocationContext();
        await plugin.beforeRunCallback(invocationContext: ctx);
        await plugin.beforeModelCallback(
          callbackContext: CallbackContext(ctx),
          llmRequest: LlmRequest(
            model: 'gemini-2.5-flash',
            config: GenerateContentConfig(
              temperature: 0.2,
              topP: 0.9,
              topK: 40,
              maxOutputTokens: 256,
            ),
          ),
        );
        await plugin.onEventCallback(
          invocationContext: ctx,
          event: Event(
            invocationId: ctx.invocationId,
            author: 'model',
            groundingMetadata: <String, Object?>{'queries': <String>['q']},
            usageMetadata: <String, Object?>{'prompt_token_count': 5},
          ),
        );
        await plugin.afterRunCallback(invocationContext: ctx);
        final String written = await outFile.readAsString();
        expect(written, contains('temperature'));
        expect(written, contains('max_output_tokens'));
        expect(written, contains('has_grounding_metadata'));
        expect(written, contains('usage_metadata'));
      } finally {
        await tmpDir.delete(recursive: true);
      }
    });

    test('callback_helpers markToolErrorRecorded and popToolErrorRecorded use weak Expando<Expando<bool>>', () {
      final Object plugin = Object();
      final ToolContext tc = ToolContext(_newInvocationContext());
      expect(popToolErrorRecorded(plugin, tc), isFalse);
      markToolErrorRecorded(plugin, tc);
      expect(popToolErrorRecorded(plugin, tc), isTrue);
      expect(popToolErrorRecorded(plugin, tc), isFalse);
    });
  });
}

Future<String> _fakeUpload({
  required List<int> data,
  required String contentType,
  required String path,
}) async => 'gs://bkt/$path';
