import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/features/_feature_decorator.dart'
    as feature_decorator;
import 'package:test/test.dart';

void main() {
  group('features parity', () {
    setUp(() {
      resetFeatureRegistryForTest();
    });

    test('default/override/env precedence and warning-once behavior', () {
      final List<String> warnings = <String>[];
      setFeatureWarningEmitter(warnings.add);

      expect(isFeatureEnabled(FeatureName.elevenLabs), isTrue);
      expect(isFeatureEnabled(FeatureName.elevenLabs), isTrue);
      expect(warnings, hasLength(1));

      overrideFeatureEnabled(FeatureName.elevenLabs, false);
      expect(
        isFeatureEnabled(
          FeatureName.elevenLabs,
          environment: <String, String>{'ADK_ENABLE_ELEVEN_LABS': '1'},
        ),
        isFalse,
      );

      clearFeatureOverride(FeatureName.elevenLabs);
      expect(
        isFeatureEnabled(
          FeatureName.elevenLabs,
          environment: <String, String>{'ADK_DISABLE_ELEVEN_LABS': '1'},
        ),
        isFalse,
      );
    });

    test('temporary override restores original state', () {
      overrideFeatureEnabled(FeatureName.agentState, false);

      final bool inside = withTemporaryFeatureOverride(
        FeatureName.agentState,
        true,
        () => isFeatureEnabled(FeatureName.agentState),
      );
      expect(inside, isTrue);
      expect(isFeatureEnabled(FeatureName.agentState), isFalse);
    });

    test('decorator parity checks enabled state and stage mismatch', () {
      expect(
        () => feature_decorator.stable(FeatureName.elevenLabs),
        throwsArgumentError,
      );

      final feature_decorator.FeatureDecorator guard = feature_decorator
          .experimental(FeatureName.snakeCaseSkillName);

      expect(() => guard.run(() => 'x'), throwsA(isA<StateError>()));

      final String value = withTemporaryFeatureOverride(
        FeatureName.snakeCaseSkillName,
        true,
        () => guard.run(() => 'ok'),
      );
      expect(value, 'ok');
    });
  });

  group('platform thread parity', () {
    tearDown(() {
      setInternalThreadCreator(null);
    });

    test('createThread executes with positional and named arguments', () async {
      String result = '';
      final AdkThread thread = createThread(
        (String city, {required String zone}) {
          result = '$city-$zone';
        },
        args: <Object?>['Seoul'],
        namedArgs: <Symbol, Object?>{#zone: 'KST'},
      );

      thread.start();
      await thread.join();

      expect(result, 'Seoul-KST');
      expect(thread.isCompleted, isTrue);
    });

    test(
      'createThread delegates to internal implementation when present',
      () async {
        bool delegated = false;
        setInternalThreadCreator((
          Function target,
          List<Object?> args,
          Map<Symbol, Object?> namedArgs,
        ) {
          delegated = true;
          return AdkThread(target, args: args, namedArgs: namedArgs);
        });

        int value = 0;
        final AdkThread thread = createThread(
          (int next) => value = next,
          args: <Object?>[9],
        );
        await thread.join();

        expect(delegated, isTrue);
        expect(value, 9);
      },
    );
  });

  group('platform time/uuid parity', () {
    tearDown(() {
      resetIdProvider();
      resetTimeProvider();
    });

    test('providers drive runtime ids and timestamps', () async {
      final List<String> ids = <String>['evt-fixed', 'session-fixed'];
      setIdProvider(() => ids.removeAt(0));
      setTimeProvider(() => 123.456);

      final Event event = Event(invocationId: 'inv-fixed', author: 'tester');
      expect(event.id, 'evt_evt-fixed');
      expect(event.timestamp, 123.456);
      expect(
        getUtcNow(),
        DateTime.fromMicrosecondsSinceEpoch(123456000, isUtc: true),
      );

      final Session session = await InMemorySessionService().createSession(
        appName: 'app',
        userId: 'user',
      );
      expect(session.id, 'session_session-fixed');
      expect(session.lastUpdateTime, 123.456);
    });
  });

  group('telemetry setup/google cloud/sqlite parity', () {
    setUp(() {
      resetOtelProvidersForTest();
      resetGoogleAuthResolverForTest();
      resetOtelLoggerForTest();
      resetGenAiInstrumentationDetectorForTest();
      tracer.clear();
    });

    test('maybeSetOtelProviders collects processors and sets providers', () {
      maybeSetOtelProviders(
        otelHooksToSetup: <OTelHooks>[
          OTelHooks(
            spanProcessors: <SpanProcessor>[
              BatchSpanProcessor(OtlpSpanExporter()),
            ],
            metricReaders: <MetricReader>[
              PeriodicExportingMetricReader(const OtlpMetricExporter()),
            ],
            logRecordProcessors: <LogRecordProcessor>[
              BatchLogRecordProcessor(const OtlpLogExporter()),
            ],
          ),
        ],
        otelResource: OTelResource(
          attributes: <String, Object?>{'service.name': 'adk-test'},
        ),
      );

      expect(globalOtelProviders.tracerProvider, isNotNull);
      expect(globalOtelProviders.meterProvider, isNotNull);
      expect(globalOtelProviders.loggerProvider, isNotNull);
      expect(globalOtelProviders.eventLoggerProvider, isNotNull);
      expect(globalOtelProviders.tracerProvider!.spanProcessors, hasLength(1));
    });

    test('maybeSetOtelProviders does not override existing providers', () {
      maybeSetOtelProviders(
        otelHooksToSetup: <OTelHooks>[
          OTelHooks(
            spanProcessors: <SpanProcessor>[
              BatchSpanProcessor(OtlpSpanExporter(endpoint: 'first')),
            ],
          ),
        ],
      );
      final TracerProvider? first = globalOtelProviders.tracerProvider;

      maybeSetOtelProviders(
        otelHooksToSetup: <OTelHooks>[
          OTelHooks(
            spanProcessors: <SpanProcessor>[
              BatchSpanProcessor(OtlpSpanExporter(endpoint: 'second')),
            ],
          ),
        ],
      );

      expect(globalOtelProviders.tracerProvider, same(first));
      expect(first!.spanProcessors, hasLength(1));
      final BatchSpanProcessor processor =
          first.spanProcessors.single as BatchSpanProcessor;
      expect((processor.exporter as OtlpSpanExporter).endpoint, 'first');
    });

    test('OTLP env vars create generic exporters', () {
      final OTelHooks hooks = getOtelExporters(
        environment: <String, String>{otelExporterOtlpEndpoint: 'http://otel'},
      );

      expect(hooks.spanProcessors, hasLength(1));
      expect(hooks.metricReaders, hasLength(1));
      expect(hooks.logRecordProcessors, hasLength(1));
    });

    test('gcp exporters honor enable flags and custom log name', () {
      final OTelHooks disabled = getGcpExporters(
        enableCloudTracing: true,
        googleAuth: const GoogleAuthResult(
          credentials: Object(),
          projectId: '',
        ),
      );
      expect(disabled.spanProcessors, isEmpty);

      final OTelHooks enabled = getGcpExporters(
        enableCloudTracing: true,
        enableCloudMetrics: true,
        enableCloudLogging: true,
        googleAuth: const GoogleAuthResult(
          credentials: Object(),
          projectId: 'proj-1',
        ),
        environment: <String, String>{gcpLogNameEnvVariableName: 'custom-log'},
      );
      expect(enabled.spanProcessors, hasLength(1));
      expect(enabled.metricReaders, hasLength(1));
      expect(enabled.logRecordProcessors, hasLength(1));

      final GCPBatchLogRecordProcessor logProcessor =
          enabled.logRecordProcessors.single as GCPBatchLogRecordProcessor;
      final OtlpLogExporter exporter =
          logProcessor.exporter as OtlpLogExporter;
      expect(logProcessor.defaultLogName, 'custom-log');
      expect(exporter.endpoint, defaultTelemetryLogsEndpoint);
    });

    test('gcp trace endpoint honors mTLS environment selection', () {
      expect(
        resolveTelemetryTracesEndpoint(
          environment: <String, String>{
            'GOOGLE_API_USE_MTLS_ENDPOINT': 'never',
          },
          hasDefaultClientCertificate: true,
          useClientCertificate: true,
        ),
        defaultTelemetryTracesEndpoint,
      );
      expect(
        resolveTelemetryTracesEndpoint(
          environment: <String, String>{
            'GOOGLE_API_USE_MTLS_ENDPOINT': 'always',
          },
        ),
        defaultTelemetryTracesEndpoint,
      );
      expect(
        resolveTelemetryTracesEndpoint(
          environment: <String, String>{
            'GOOGLE_API_USE_MTLS_ENDPOINT': 'always',
          },
          useClientCertificate: true,
        ),
        defaultMtlsTelemetryTracesEndpoint,
      );
      expect(
        resolveTelemetryTracesEndpoint(
          environment: <String, String>{
            'GOOGLE_API_USE_MTLS_ENDPOINT': 'auto',
            'GOOGLE_API_USE_CLIENT_CERTIFICATE': 'true',
          },
          hasDefaultClientCertificate: true,
        ),
        defaultMtlsTelemetryTracesEndpoint,
      );
    });

    test('gcp resource merges project/env/detector attributes', () {
      final OTelResource resource = getGcpResource(
        projectId: 'proj-a',
        environment: <String, String>{
          otelServiceName: 'svc',
          otelResourceAttributes: 'k1=v1,k2=v2',
        },
        gcpResourceDetector: () => OTelResource(
          attributes: <String, Object?>{'cloud.zone': 'us-central1-a'},
        ),
      );

      expect(resource.attributes['gcp.project_id'], 'proj-a');
      expect(resource.attributes['service.name'], 'svc');
      expect(resource.attributes['k1'], 'v1');
      expect(resource.attributes['cloud.zone'], 'us-central1-a');
    });

    test('sqlite span exporter stores/reloads full trace by session', () {
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'adk_sqlite_',
      );
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final SqliteSpanExporter exporter = SqliteSpanExporter(
        dbPath: '${tempDir.path}/spans.db',
      );

      const SpanContext parentContext = SpanContext(
        traceId: 0x1,
        spanId: 0x10,
        isRemote: false,
        traceFlags: TraceFlags.sampled,
        traceState: TraceState(),
      );
      const SpanContext childContext = SpanContext(
        traceId: 0x1,
        spanId: 0x11,
        isRemote: false,
        traceFlags: TraceFlags.sampled,
        traceState: TraceState(),
      );

      final SpanExportResult exportResult = exporter.export(<ReadableSpan>[
        ReadableSpan(
          name: 'root',
          context: parentContext,
          attributes: <String, Object?>{
            'gcp.vertex.agent.session_id': 'sess-1',
          },
          startTimeUnixNano: 100,
          endTimeUnixNano: 200,
        ),
        ReadableSpan(
          name: 'child',
          context: childContext,
          parent: parentContext,
          attributes: <String, Object?>{},
          startTimeUnixNano: 110,
          endTimeUnixNano: 190,
        ),
      ]);
      expect(exportResult, SpanExportResult.success);

      final List<ReadableSpan> spans = exporter.getAllSpansForSession('sess-1');
      expect(spans.map((ReadableSpan span) => span.name).toList(), <String>[
        'root',
        'child',
      ]);
    });

    test('tracing helpers set tool/llm/send-data attributes', () {
      final _FakeSessionService sessionService = _FakeSessionService();
      final InvocationContext context = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-1',
        agent: _FakeAgent(),
        session: Session(id: 's-1', appName: 'app', userId: 'user'),
      );
      final TraceSpanRecord span = tracer.startAsCurrentSpan('root');

      final Event functionResponseEvent = Event(
        invocationId: 'inv-1',
        author: 'tool',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionResponse(
              name: 'clock',
              id: 'call-1',
              response: <String, Object?>{'time': '10:30'},
            ),
          ],
        ),
      );

      traceToolCall(
        _FakeTool(),
        <String, Object?>{'city': 'Seoul'},
        functionResponseEvent,
        span: span,
      );
      expect(span.attributes['gen_ai.tool_call.id'], 'call-1');

      traceMergedToolCalls('resp-1', functionResponseEvent, span: span);
      expect(span.attributes['gcp.vertex.agent.event_id'], 'resp-1');

      final LlmRequest request = LlmRequest(
        model: 'gemini-2.5-flash',
        contents: <Content>[Content.userText('hello')],
        config: GenerateContentConfig(
          topP: 0.8,
          maxOutputTokens: 128,
          thinkingConfig: <String, Object?>{'budget': 10},
        ),
      );
      final LlmResponse response = LlmResponse(
        finishReason: 'STOP',
        usageMetadata: <String, Object?>{
          'promptTokenCount': 3,
          'candidatesTokenCount': 7,
          'thoughtsTokenCount': 5,
          'systemInstructionTokens': 2,
        },
      );

      traceCallLlm(
        context,
        'evt-1',
        request,
        response,
        span: span,
        environment: const <String, String>{
          'ADK_TELEMETRY_SCHEMA_VERSION_OPT_IN': '1',
        },
      );
      expect(span.attributes['gcp.vertex.agent.event_id'], 'evt-1');
      expect(span.attributes['gen_ai.response.finish_reasons'], <String>[
        'stop',
      ]);
      expect(span.attributes['gen_ai.request.top_p'], 0.8);
      expect(span.attributes['gen_ai.request.max_tokens'], 128);
      expect(
        span.attributes['gen_ai.usage.experimental.reasoning_tokens_limit'],
        10,
      );
      expect(span.attributes['gen_ai.usage.output_tokens'], 12);
      expect(span.attributes['gen_ai.usage.reasoning.output_tokens'], 5);
      expect(
        span.attributes['gen_ai.usage.experimental.system_instruction_tokens'],
        2,
      );

      traceSendData(context, 'evt-2', <Content>[
        Content.userText('payload'),
      ], span: span);
      final String data = span.attributes['gcp.vertex.agent.data']! as String;
      expect(data, contains('payload'));

      traceSendData(
        context,
        'evt-3',
        <Content>[Content.userText('hidden')],
        span: span,
        environment: <String, String>{adkCaptureMessageContentInSpans: '0'},
      );
      expect(span.attributes['gcp.vertex.agent.data'], '{}');
    });

    test('traceToolCall records semantic error.type for tool failures', () {
      final TraceSpanRecord span = tracer.startAsCurrentSpan('root');

      traceToolCall(
        _FakeTool(),
        <String, Object?>{'city': 'Seoul'},
        null,
        span: span,
        error: ToolExecutionError(
          'tool timed out',
          type: ToolErrorType.requestTimeout,
        ),
      );

      expect(span.attributes['error.type'], 'REQUEST_TIMEOUT');

      final TraceSpanRecord responseErrorSpan = tracer.startAsCurrentSpan(
        'tool_response_error',
      );
      traceToolCall(
        _FakeTool(),
        <String, Object?>{'city': 'Seoul'},
        null,
        span: responseErrorSpan,
        errorType: 'TOOL_ERROR',
      );

      expect(responseErrorSpan.attributes['error.type'], 'TOOL_ERROR');

      final FunctionTool functionTool = FunctionTool(
        name: 'failing_function',
        func: () => <String, Object?>{'error': 'bad input'},
      );
      expect(
        functionTool.detectErrorInResponse(<String, Object?>{
          'error': 'bad input',
        }),
        'TOOL_ERROR',
      );
    });

    test(
      'agent invocation and inference span helpers match python telemetry path',
      () async {
        final _FakeSessionService sessionService = _FakeSessionService();
        final InvocationContext context = InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv-2',
          agent: _FakeAgent(),
          session: Session(id: 's-2', appName: 'app', userId: 'user-2'),
        );
        final Event modelResponseEvent = Event(
          invocationId: 'inv-2',
          author: 'model',
        );
        final LlmRequest request = LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[Content.userText('hello world')],
          config: GenerateContentConfig(
            systemInstruction: 'answer clearly',
            tools: <ToolDeclaration>[
              ToolDeclaration(
                functionDeclarations: <FunctionDeclaration>[
                  FunctionDeclaration(
                    name: 'clock',
                    description: 'returns time',
                    parameters: <String, dynamic>{
                      'type': 'object',
                      'properties': <String, dynamic>{},
                    },
                  ),
                ],
              ),
            ],
          ),
        );
        final LlmResponse response = LlmResponse(
          finishReason: 'STOP',
          content: Content.modelText('hi'),
          usageMetadata: <String, Object?>{
            'promptTokenCount': 2,
            'candidatesTokenCount': 4,
            'thoughtsTokenCount': 3,
          },
        );

        final TraceSpanRecord invocationSpan = tracer.startAsCurrentSpan(
          'invoke_agent',
        );
        traceAgentInvocation(invocationSpan, context.agent, context);
        expect(
          invocationSpan.attributes['gen_ai.operation.name'],
          'invoke_agent',
        );
        expect(invocationSpan.attributes['gen_ai.conversation.id'], 's-2');
        tracer.endCurrentSpan();

        final Map<String, String> env = <String, String>{
          'OTEL_SEMCONV_STABILITY_OPT_IN': 'gen_ai_latest_experimental',
          'OTEL_INSTRUMENTATION_GENAI_CAPTURE_MESSAGE_CONTENT':
              'SPAN_AND_EVENT',
        };
        await useInferenceSpan(request, context, modelResponseEvent, (
          GenerateContentSpan? span,
        ) async {
          expect(span, isNotNull);
          traceInferenceResult(span, response, environment: env);
        }, environment: env);

        final TraceSpanRecord inferenceSpan = tracer.finishedSpans.last;
        expect(inferenceSpan.name, contains('generate_content'));
        expect(
          inferenceSpan.attributes['gen_ai.operation.name'],
          'generate_content',
        );
        expect(inferenceSpan.attributes.containsKey('user.id'), isFalse);
        expect(
          inferenceSpan.attributes['gen_ai.input.messages'],
          isA<String>(),
        );
        expect(
          inferenceSpan.attributes['gen_ai.tool.definitions'],
          contains('"name":"clock"'),
        );

        final OTelLogRecord detailsEvent = otelLogger.records.singleWhere(
          (OTelLogRecord record) =>
              record.eventName == 'gen_ai.client.inference.operation.details',
        );
        expect(
          detailsEvent.attributes['gen_ai.response.finish_reasons'],
          <String>['stop'],
        );
        expect(detailsEvent.attributes['gen_ai.usage.output_tokens'], 7);
        expect(
          detailsEvent.attributes['gen_ai.usage.reasoning.output_tokens'],
          3,
        );
        expect(
          detailsEvent.attributes['gen_ai.output.messages'],
          isA<List<Map<String, Object?>>>(),
        );
        expect(detailsEvent.attributes['user.id'], 'user-2');
      },
    );

    test(
      'stable prompt logs include user.id only in user message logs',
      () async {
        final InvocationContext context = InvocationContext(
          sessionService: _FakeSessionService(),
          invocationId: 'inv-logs',
          agent: _FakeAgent(),
          session: Session(id: 's-logs', appName: 'app', userId: 'user-logs'),
        );
        final Event modelResponseEvent = Event(
          invocationId: 'inv-logs',
          author: 'model',
        );
        final LlmRequest request = LlmRequest(
          model: 'gemini-2.5-flash',
          contents: <Content>[Content.userText('hello')],
        );
        final Map<String, String> env = <String, String>{
          adkTelemetrySchemaVersionOptIn: '1',
          otelInstrumentationGenaiCaptureMessageContent: 'true',
        };

        await useInferenceSpan(request, context, modelResponseEvent, (
          GenerateContentSpan? span,
        ) async {
          expect(span?.span.attributes.containsKey('user.id'), isFalse);
        }, environment: env);

        final OTelLogRecord userMessage = otelLogger.records.singleWhere(
          (OTelLogRecord record) => record.eventName == 'gen_ai.user.message',
        );
        expect(userMessage.attributes['user.id'], 'user-logs');
      },
    );

    test(
      'external Gemini instrumentation gets event-only user attributes',
      () async {
        setGenAiInstrumentationDetectorForTest(() => true);
        final InvocationContext context = InvocationContext(
          sessionService: _FakeSessionService(),
          invocationId: 'inv-extra',
          agent: LlmAgent(name: 'gemini_agent', model: Gemini()),
          session: Session(id: 's-extra', appName: 'app', userId: 'user-extra'),
        );
        final Event modelResponseEvent = Event(
          invocationId: 'inv-extra',
          author: 'model',
        );
        final LlmRequest request = LlmRequest(model: 'gemini-2.5-flash');

        await useInferenceSpan(request, context, modelResponseEvent, (
          GenerateContentSpan? span,
        ) async {
          expect(span, isNull);
          expect(
            getCurrentGenerateContentExtraAttributes()?.containsKey('user.id'),
            isFalse,
          );
          expect(
            getCurrentGenerateContentEventOnlyExtraAttributes()?['user.id'],
            'user-extra',
          );
        });
      },
    );
  });
}

class _FakeAgent extends BaseAgent {
  _FakeAgent() : super(name: 'fake_agent', description: 'fake');

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}
}

class _FakeTool extends BaseTool {
  _FakeTool() : super(name: 'clock_tool', description: 'clock tool');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    return <String, Object?>{'ok': true};
  }
}

class _FakeSessionService extends BaseSessionService {
  @override
  Future<Session> createSession({
    required String appName,
    required String userId,
    Map<String, Object?>? state,
    String? sessionId,
  }) async {
    return Session(
      id: sessionId ?? 's',
      appName: appName,
      userId: userId,
      state: state,
    );
  }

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
  }) async {
    return null;
  }

  @override
  Future<ListSessionsResponse> listSessions({
    required String appName,
    String? userId,
  }) async {
    return ListSessionsResponse();
  }
}
