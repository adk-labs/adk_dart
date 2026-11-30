import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _TestToolPlugin extends BasePlugin {
  _TestToolPlugin({
    this.onErrorResult,
    this.afterResult,
  }) : super(name: 'test_tool_plugin');

  final Map<String, dynamic>? onErrorResult;
  final Map<String, dynamic>? afterResult;

  @override
  Future<Map<String, dynamic>?> beforeToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
  }) async => null;

  @override
  Future<Map<String, dynamic>?> onToolErrorCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Exception error,
  }) async => onErrorResult;

  @override
  Future<Map<String, dynamic>?> afterToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Map<String, dynamic> result,
  }) async => afterResult;
}

class _ThrowingArtifactService extends BaseArtifactService {
  @override
  Future<int> saveArtifact({
    required String appName,
    required String userId,
    String? sessionId,
    required String filename,
    required Part artifact,
    Map<String, Object?>? customMetadata,
  }) async {
    throw StateError('artifact write failed');
  }

  @override
  Future<Part?> loadArtifact({
    required String appName,
    required String userId,
    String? sessionId,
    required String filename,
    int? version,
  }) async => null;

  @override
  Future<List<String>> listArtifactKeys({
    required String appName,
    required String userId,
    String? sessionId,
  }) async => <String>[];

  @override
  Future<void> deleteArtifact({
    required String appName,
    required String userId,
    String? sessionId,
    required String filename,
  }) async {}

  @override
  Future<List<int>> listVersions({
    required String appName,
    required String userId,
    String? sessionId,
    required String filename,
  }) async => <int>[];

  @override
  Future<List<ArtifactVersion>> listArtifactVersions({
    required String appName,
    required String userId,
    String? sessionId,
    required String filename,
  }) async => <ArtifactVersion>[];

  @override
  Future<ArtifactVersion?> getArtifactVersion({
    required String appName,
    required String userId,
    String? sessionId,
    required String filename,
    int? version,
  }) async => null;
}

class _SlowArtifactService extends InMemoryArtifactService {
  final Completer<void> gate = Completer<void>();

  @override
  Future<int> saveArtifact({
    required String appName,
    required String userId,
    String? sessionId,
    required String filename,
    required Part artifact,
    Map<String, Object?>? customMetadata,
  }) async {
    await gate.future;
    return super.saveArtifact(
      appName: appName,
      userId: userId,
      sessionId: sessionId,
      filename: filename,
      artifact: artifact,
      customMetadata: customMetadata,
    );
  }
}

class _RecordingLiveConnection extends BaseLlmConnection {
  final List<(Content, bool)> sentContents = <(Content, bool)>[];
  final List<RealtimeBlob> sentRealtime = <RealtimeBlob>[];
  final StreamController<LlmResponse> _responses =
      StreamController<LlmResponse>();

  @override
  Future<void> sendHistory(List<Content> history) async {}

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {
    sentContents.add((content, partial));
  }

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {
    sentRealtime.add(blob);
  }

  @override
  Stream<LlmResponse> receive() => _responses.stream;

  @override
  Future<void> close() async {
    if (!_responses.isClosed) {
      await _responses.close();
    }
  }
}

class _RecordingLiveLlm extends BaseLlm {
  _RecordingLiveLlm(this.connection) : super(model: 'recording-live');

  final _RecordingLiveConnection connection;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('hello'));
  }

  @override
  BaseLlmConnection connect(LlmRequest request) => connection;
}

class _OutOfBandLiveAgent extends BaseAgent {
  _OutOfBandLiveAgent({required super.name});

  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {
    context.enqueueLiveEvent(
      Event(
        invocationId: context.invocationId,
        author: name,
        content: Content.modelText('out-of-band'),
      ),
    );
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText('primary'),
    );
  }

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}
}

class _LowerIsBetterMetricEvaluator extends Evaluator {
  _LowerIsBetterMetricEvaluator({required this.threshold});

  final double threshold;

  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    const double score = 0.2;
    return EvaluationResult(
      overallScore: score,
      overallEvalStatus: score <= threshold
          ? EvalStatus.passed
          : EvalStatus.failed,
      perInvocationResults: <PerInvocationResult>[
        for (int i = 0; i < actualInvocations.length; i++)
          PerInvocationResult(
            actualInvocation: actualInvocations[i],
            expectedInvocation:
                expectedInvocations != null && i < expectedInvocations.length
                ? expectedInvocations[i]
                : null,
            score: score,
            evalStatus: score <= threshold
                ? EvalStatus.passed
                : EvalStatus.failed,
          ),
      ],
    );
  }
}

void main() {
  group('Unit 19 Workflow parity', () {
    test('ToolNode defaults rerunOnResume to true and wraps scalar input', () async {
      final FunctionTool singleArgTool = FunctionTool(
        name: 'echo_scalar',
        description: 'Echoes a single scalar parameter',
        declaration: FunctionDeclaration(
          name: 'echo_scalar',
          parameters: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'query': <String, dynamic>{'type': 'string'},
            },
          },
        ),
        func: ({required String query}) => <String, Object?>{'echo': query},
      );
      final ToolNode directNode = ToolNode(tool: singleArgTool);
      final BaseNode builtNode = buildNode(singleArgTool);

      expect(directNode.rerunOnResume, isTrue);
      expect(builtNode.rerunOnResume, isTrue);

      final Workflow wf = Workflow(
        name: 'scalar_wf',
        nodes: <BaseNode>[directNode],
        edges: <Edge>[Edge(fromNode: START, toNode: directNode)],
      );
      final WorkflowResult result = await wf.runWorkflow(input: 'hello world');
      expect(result.outputs['echo_scalar'], <String, Object?>{
        'echo': 'hello world',
      });
    });

    test('ToolNode runs plugin callbacks and clears pending HITL on error', () async {
      final FunctionTool failingTool = FunctionTool(
        name: 'failing_tool',
        description: 'Requests confirmation then throws',
        func: (ToolContext toolContext) {
          toolContext.requestConfirmation(hint: 'confirm?');
          throw StateError('boom');
        },
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final InvocationContext ic = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv_tool_err',
        agent: LlmAgent(name: 'a'),
        session: session,
        pluginManager: PluginManager(
          plugins: <BasePlugin>[
            _TestToolPlugin(
              onErrorResult: <String, dynamic>{'recovered': true},
              afterResult: <String, dynamic>{'recovered': true, 'after': true},
            ),
          ],
        ),
      );

      final Workflow wf = Workflow(
        name: 'err_wf',
        nodes: <BaseNode>[ToolNode(tool: failingTool)],
        edges: <Edge>[Edge(fromNode: START, toNode: 'failing_tool')],
      );
      final List<Event> events = await wf.runAsync(ic).toList();
      expect(events, isNotEmpty);
      expect(
        events.every(
          (Event e) => e.actions.requestedToolConfirmations.isEmpty,
        ),
        isTrue,
      );
      expect(
        jsonDecode(events.last.content!.parts.first.text!),
        <String, dynamic>{
          'recovered': true,
          'after': true,
        },
      );
    });

    test('ToolNode confirmation gate pauses with RequestInput and resumes', () async {
      final FunctionTool guardedTool = FunctionTool(
        name: 'guarded_tool',
        description: 'Requires confirmation',
        requireConfirmation: true,
        declaration: FunctionDeclaration(
          name: 'guarded_tool',
          parameters: <String, dynamic>{
            'type': 'object',
            'properties': <String, dynamic>{
              'target': <String, dynamic>{'type': 'string'},
            },
          },
        ),
        func: ({required String target}) =>
            <String, Object?>{'deleted': target},
      );

      final FunctionNode prepare = node(
        (WorkflowContext _, Object? _) => <String, Object?>{'target': 'file.txt'},
        name: 'prepare',
      );
      final Workflow wf = Workflow(
        name: 'confirm_wf',
        nodes: <BaseNode>[prepare, ToolNode(tool: guardedTool)],
        edges: <Edge>[
          Edge(fromNode: START, toNode: prepare),
          Edge(fromNode: prepare, toNode: 'guarded_tool'),
        ],
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Runner runner = Runner(
        agent: wf,
        appName: 'app',
        sessionService: sessionService,
      );

      final List<Event> initialEvents = await runner
          .runAsync(
            userId: 'u1',
            sessionId: session.id,
            newMessage: Content.userText(jsonEncode(<String, Object?>{'target': 'file.txt'})),
          )
          .toList();
      final List<FunctionCall> calls = initialEvents
          .expand((Event e) => e.getFunctionCalls())
          .where((FunctionCall c) => c.name == requestInputFunctionCallName)
          .toList();
      expect(calls, hasLength(1));
      final String interruptId = calls.single.id!;
      expect(interruptId, startsWith('wf_tool_confirmation:'));

      final List<Event> resumedEvents = await runner
          .runAsync(
            userId: 'u1',
            sessionId: session.id,
            newMessage: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: requestInputFunctionCallName,
                  id: interruptId,
                  response: <String, Object?>{'confirmed': true},
                ),
              ],
            ),
          )
          .toList();
      expect(
        resumedEvents.any(
          (Event e) =>
              e.content?.parts.firstOrNull?.text?.contains('file.txt') == true,
        ),
        isTrue,
      );
    });

    test('ToolNode auth request returns wf_auth Event', () async {
      final FunctionTool authTool = FunctionTool(
        name: 'auth_tool',
        description: 'Requests credential',
        func: (ToolContext toolContext) {
          toolContext.requestCredential(
            AuthConfig(
              authScheme: 'apiKey',
              rawAuthCredential: AuthCredential(
                authType: AuthCredentialType.apiKey,
                apiKey: 'placeholder',
              ),
            ),
          );
          return null;
        },
      );

      final Workflow wf = Workflow(
        name: 'auth_wf',
        nodes: <BaseNode>[ToolNode(tool: authTool)],
        edges: <Edge>[Edge(fromNode: START, toNode: 'auth_tool')],
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final InvocationContext ic = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv_auth',
        agent: wf,
        session: session,
      );

      final List<Event> events = await wf.runAsync(ic).toList();
      final Event authEvent = events.firstWhere(
        (Event e) => e.getFunctionCalls().any(
          (FunctionCall c) => c.name == requestEucFunctionCallName,
        ),
      );
      expect(authEvent.longRunningToolIds, isNotEmpty);
      expect(authEvent.longRunningToolIds!.first, startsWith('wf_auth:'));
    });

    test('ParallelWorker decodes Content JSON list and validates configuration', () async {
      expect(
        () => ParallelWorker(node: START),
        throwsA(isA<WorkflowConfigurationError>()),
      );
      expect(
        () => ParallelWorker(
          node: (WorkflowContext _, Object? input) => input,
          maxParallelWorkers: 0,
        ),
        throwsA(isA<WorkflowConfigurationError>()),
      );

      final ParallelWorker worker = ParallelWorker(
        node: node(
          (WorkflowContext _, Object? item) => 'item:$item',
          name: 'worker_item',
        ),
      );
      final Workflow wf = Workflow(
        name: 'pw_wf',
        nodes: <BaseNode>[worker],
        edges: <Edge>[Edge(fromNode: START, toNode: worker)],
      );
      final WorkflowResult result = await wf.runWorkflow(
        input: Content.userText('["a", "b"]'),
      );
      expect(result.outputs['worker_item'], <Object?>['item:a', 'item:b']);
    });

    test('Graph validation throws GraphValidationError for duplicates, incoming START, and unconditional cycles', () {
      final FunctionNode a = node((WorkflowContext _, Object? _) => 'a', name: 'A');
      final FunctionNode aDup = node((WorkflowContext _, Object? _) => 'a2', name: 'A');
      final FunctionNode b = node((WorkflowContext _, Object? _) => 'b', name: 'B');

      expect(
        () => Workflow(
          name: 'dup_nodes',
          nodes: <BaseNode>[a, aDup],
          edges: <Edge>[Edge(fromNode: START, toNode: a)],
        ),
        throwsA(isA<GraphValidationError>()),
      );

      expect(
        () => Workflow(
          name: 'incoming_start',
          nodes: <BaseNode>[a],
          edges: <Edge>[
            Edge(fromNode: START, toNode: a),
            Edge(fromNode: a, toNode: START),
          ],
        ),
        throwsA(isA<GraphValidationError>()),
      );

      expect(
        () => Workflow(
          name: 'cycle_wf',
          nodes: <BaseNode>[a, b],
          edges: <Edge>[
            Edge(fromNode: START, toNode: a),
            Edge(fromNode: a, toNode: b),
            Edge(fromNode: b, toNode: a),
          ],
        ),
        throwsA(isA<GraphValidationError>()),
      );
    });

    test('WorkflowContext.runNode applies overrideIsolationScope and DynamicNodeFailError surfaces metadata', () async {
      String? observedScope;
      final FunctionNode child = node(
        (WorkflowContext ctx, Object? _) {
          observedScope = ctx.invocationContext?.isolationScope;
          return 'ok';
        },
        name: 'child',
      );
      final FunctionNode parent = node(
        (WorkflowContext ctx, Object? _) async {
          return ctx.runNode(child, overrideIsolationScope: 'scope-123');
        },
        name: 'parent',
        rerunOnResume: true,
      );

      final Workflow wf = Workflow(
        name: 'scope_wf',
        nodes: <BaseNode>[parent],
        edges: <Edge>[Edge(fromNode: START, toNode: parent)],
      );
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      await wf.runAsync(
        InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv_scope',
          agent: wf,
          session: session,
        ),
      ).toList();
      expect(observedScope, 'scope-123');

      final DynamicNodeFailError err = DynamicNodeFailError(
        message: 'failed',
        error: StateError('bad'),
        errorNodePath: 'wf@1/child@1',
        statusCode: 503,
        details: 'upstream unavailable',
      );
      expect(err.errorNodePath, 'wf@1/child@1');
      expect(err.statusCode, 503);
      expect(err.details, 'upstream unavailable');
    });
  });

  group('Unit 19 Live & Streaming parity', () {
    test('RealtimeCacheManager skips video/*, uses startTimestampMs, clears before save, and catches errors', () async {
      final RealtimeCacheManager manager = RealtimeCacheManager();
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );

      final _SlowArtifactService slowArtifacts = _SlowArtifactService();
      final InvocationContext ctx = InvocationContext(
        sessionService: sessionService,
        artifactService: slowArtifacts,
        invocationId: 'inv_cache',
        agent: LlmAgent(name: 'live'),
        session: session,
      );

      manager.cacheRealtimeBlob(
        ctx,
        InlineData(mimeType: 'video/mp4', data: <int>[1, 2, 3]),
      );
      expect(manager.getCacheStats(ctx)['input_visual_frames'], 0);

      manager.cacheRealtimeBlob(
        ctx,
        InlineData(mimeType: 'image/png', data: <int>[4, 5]),
      );
      expect(manager.getCacheStats(ctx)['input_visual_frames'], 1);

      final Future<List<Event>> flushFuture = manager.flushCaches(ctx);
      // Cache must be cleared synchronously before saveArtifact completes.
      expect(manager.getCacheStats(ctx)['input_visual_frames'], 0);
      slowArtifacts.gate.complete();
      final List<Event> flushed = await flushFuture;
      expect(flushed, hasLength(1));
      final String uri = flushed.single.content!.parts.single.fileData!.fileUri;
      expect(uri, isNot(contains('null')));

      // Error handling returns null instead of throwing.
      final InvocationContext errCtx = InvocationContext(
        sessionService: sessionService,
        artifactService: _ThrowingArtifactService(),
        invocationId: 'inv_cache_err',
        agent: LlmAgent(name: 'live'),
        session: session,
      );
      manager.cacheRealtimeBlob(
        errCtx,
        InlineData(mimeType: 'image/png', data: <int>[1]),
      );
      final List<Event> errFlushed = await manager.flushCaches(errCtx);
      expect(errFlushed, isEmpty);
    });

    test('BaseLlmFlow & LiveRequestQueue handle stateDelta on close, audioStreamEnd, partial, and saveLiveBlob=false', () async {
      final _RecordingLiveConnection connection = _RecordingLiveConnection();
      final _RecordingLiveLlm model = _RecordingLiveLlm(connection);
      final LlmAgent agent = LlmAgent(name: 'live_agent', model: model);
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );

      final LiveRequestQueue queue = LiveRequestQueue()
        ..sendRealtime(RealtimeBlob(mimeType: 'audio/pcm', data: <int>[1, 2, 3]))
        ..sendAudioStreamEnd()
        ..sendContent(Content.userText('chunk'), partial: true)
        ..send(
          LiveRequest(
            close: true,
            stateDelta: <String, Object?>{'closed_with_delta': 'yes'},
          ),
        );

      final InvocationContext ctx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv_live_flow',
        agent: agent,
        session: session,
        liveRequestQueue: queue,
        runConfig: RunConfig(saveLiveBlob: false),
      );

      await BaseLlmFlow().runLive(ctx).toList();

      // No audio cached when saveLiveBlob != true.
      expect(ctx.inputRealtimeCache, isNull);
      // audioStreamEnd forwarded as realtime blob.
      expect(
        connection.sentRealtime.any(
          (RealtimeBlob b) => b.mimeType == 'application/vnd.adk.audio_stream_end',
        ),
        isTrue,
      );
      // partial: true forwarded to sendContent and skipped _appendLiveUserContent.
      expect(connection.sentContents, hasLength(1));
      expect(connection.sentContents.single.$2, isTrue);
      expect(
        session.events.where((Event e) => e.content != null),
        isEmpty,
      );
      // stateDelta applied on close.
      expect(session.state['closed_with_delta'], 'yes');
    });

    test('InvocationContext backs activeStreamingTools and activeNonBlockingToolTasks with MapBase views and Runner.runLive merges out-of-band events', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final InvocationContext ctx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv_views',
        agent: LlmAgent(name: 'a'),
        session: session,
      );

      final LiveRequestQueue q = LiveRequestQueue();
      ctx.activeStreamingTools = <String, ActiveStreamingTool>{
        's1': ActiveStreamingTool(stream: q),
      };
      expect(ctx.activeStreamingTools, isA<ActiveStreamingToolsView>());
      expect(ctx.activeBackgroundTools.containsKey('s1'), isTrue);

      final Completer<void> c = Completer<void>();
      ctx.activeNonBlockingToolTasks = <String, Future<void>>{
        't1': c.future,
      };
      expect(
        ctx.activeNonBlockingToolTasks,
        isA<ActiveNonBlockingToolTasksView>(),
      );
      expect(ctx.activeBackgroundTools.containsKey('t1'), isTrue);

      final Runner runner = Runner(
        appName: 'app',
        agent: _OutOfBandLiveAgent(name: 'oob_agent'),
        sessionService: sessionService,
      );
      final List<Event> events = await runner
          .runLive(
            liveRequestQueue: LiveRequestQueue()..close(),
            session: session,
          )
          .toList();
      final List<String?> texts = events
          .map((Event e) => e.content?.parts.firstOrNull?.text)
          .toList();
      expect(texts, containsAll(<String>['out-of-band', 'primary']));
    });
  });

  group('Unit 19 Evaluation parity', () {
    test('AgentEvaluator.evaluateEvalSet rejects empty evalCases, infers lower-is-better polarity, and writes CSV', () async {
      final LlmAgent agent = LlmAgent(
        name: 'eval_agent',
        model: _RecordingLiveLlm(_RecordingLiveConnection()),
      );

      await expectLater(
        () => AgentEvaluator.evaluateEvalSet(
          rootAgent: agent,
          evalSet: EvalSet(evalSetId: 'empty', evalCases: <EvalCase>[]),
        ),
        throwsArgumentError,
      );

      final Directory tempDir = await Directory.systemTemp.createTemp(
        'unit19_eval_',
      );
      addTearDown(() async {
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      final String csvPath = '${tempDir.path}/nested/results.csv';

      final MetricEvaluatorRegistry registry = MetricEvaluatorRegistry();
      const String metricName = 'custom_lower_better';
      registry.registerEvaluator(
        metricInfo: MetricInfo(
          metricName: metricName,
          description: 'Lower is better test metric',
          metricValueInfo: MetricValueInfo(
            interval: Interval(minValue: 0.0, maxValue: 1.0),
          ),
        ),
        evaluatorFactory: (EvalMetricSpec spec) =>
            _LowerIsBetterMetricEvaluator(threshold: spec.threshold ?? 0.5),
      );

      final EvalSet evalSet = EvalSet(
        evalSetId: 'set_1',
        evalCases: <EvalCase>[
          EvalCase(
            evalId: 'case_1',
            conversation: <Invocation>[
              Invocation(
                userContent: <String, Object?>{
                  'role': 'user',
                  'parts': <Object?>[
                    <String, Object?>{'text': 'hi, "world"'},
                  ],
                },
                finalResponse: <String, Object?>{
                  'role': 'model',
                  'parts': <Object?>[
                    <String, Object?>{'text': 'hello'},
                  ],
                },
              ),
            ],
          ),
        ],
      );

      final List<AgentEvalCaseSummary> summaries =
          await AgentEvaluator.evaluateEvalSet(
            rootAgent: agent,
            evalSet: evalSet,
            evalConfig: EvalConfig(
              criteria: <String, Object?>{metricName: 0.5},
            ),
            metricRegistry: registry,
            outputFile: csvPath,
          );

      expect(summaries, hasLength(1));
      final AgentMetricAggregate customMetric = summaries.single.metrics
          .firstWhere((AgentMetricAggregate m) => m.metricName == metricName);
      expect(
        customMetric.evalStatus,
        EvalStatus.passed,
        reason:
            'metrics=${summaries.single.metrics.map((m) => '${m.metricName}:${m.evalStatus}').toList()}',
      );
      expect(customMetric.passed, isTrue);

      final File csvFile = File(csvPath);
      expect(csvFile.existsSync(), isTrue);
      final String csvContent = csvFile.readAsStringSync();
      expect(csvContent, contains('eval_set_id,eval_id,metric_name'));
      expect(csvContent, contains('set_1,case_1,$metricName'));
      expect(csvContent, contains('"hi, ""world"""'));
    });

    test('LlmAudioUserSimulatorConfig & UserSimulatorProvider audio wrapping parity', () {
      final BaseUserSimulatorConfig base = BaseUserSimulatorConfig(
        values: <String, Object?>{
          'type': 'llm_audio',
          'model': 'gemini-2.5-pro',
          'model_configuration': <String, Object?>{'temperature': 0.25},
          'audio_model': 'cloud_tts',
          'audio_model_configuration': <String, Object?>{
            'speech_config': <String, Object?>{'language_code': 'ko-KR'},
          },
          'max_allowed_invocations': 7,
          'include_function_calls': true,
        },
      );

      final LlmAudioUserSimulatorConfig decoded =
          LlmAudioUserSimulatorConfig.fromBase(base);
      expect(decoded.model, 'gemini-2.5-pro');
      expect(decoded.modelConfiguration.temperature, 0.25);
      expect(
        (decoded.audioModelConfiguration.speechConfig as Map)['language_code'],
        'ko-KR',
      );
      expect(decoded.maxAllowedInvocations, 7);
      expect(decoded.includeFunctionCalls, isTrue);

      final Map<String, Object?> json = decoded.toJson();
      expect(json['type'], 'llm_audio');
      expect(json['model'], 'gemini-2.5-pro');
      expect(json['max_allowed_invocations'], 7);

      final LlmAudioUserSimulator sim = LlmAudioUserSimulator(
        config: base,
        conversationScenario: ConversationScenario(
          startingPrompt: 'Start',
          conversationPlan: 'Plan',
        ),
      );
      expect(sim.config.model, 'gemini-2.5-pro');

      final UserSimulatorProvider provider = UserSimulatorProvider(
        userSimulatorConfig: base,
      );
      final UserSimulator provided = provider.provide(
        EvalCase(
          evalId: 'static_audio',
          conversation: <Invocation>[
            Invocation(
              userContent: <String, Object?>{
                'role': 'user',
                'parts': <Object?>[
                  <String, Object?>{'text': 'hi'},
                ],
              },
            ),
          ],
        ),
      );
      expect(provided, isA<LlmAudioUserSimulator>());
    });
  });
}
