import 'dart:async';
import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/flows/llm_flows/nl_planning.dart';
import 'package:test/test.dart';

class _CapturingModel extends BaseLlm {
  _CapturingModel({
    required String modelName,
    this.responses = const <LlmResponse>[],
  }) : super(model: modelName);

  final List<LlmResponse> responses;
  final List<LlmRequest> requests = <LlmRequest>[];
  int _index = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    requests.add(request);
    if (_index < responses.length) {
      yield responses[_index++];
      return;
    }
    yield LlmResponse(content: Content.modelText('ok'));
  }
}

class _PartialThenNeverCompletesModel extends BaseLlm {
  _PartialThenNeverCompletesModel({required this.firstChunkEmitted})
    : super(model: 'partial-cancel-model');

  final Completer<void> firstChunkEmitted;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) {
    late final StreamController<LlmResponse> controller;
    controller = StreamController<LlmResponse>(
      onListen: () {
        controller.add(
          LlmResponse(content: Content.modelText('partial'), partial: true),
        );
        if (!firstChunkEmitted.isCompleted) {
          firstChunkEmitted.complete();
        }
      },
      onCancel: () async {},
    );
    return controller.stream;
  }
}

class _NonPartialThenHangsModel extends BaseLlm {
  _NonPartialThenHangsModel({required this.completeChunkEmitted})
    : super(model: 'complete-then-hang-model');

  final Completer<void> completeChunkEmitted;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) {
    late final StreamController<LlmResponse> controller;
    controller = StreamController<LlmResponse>(
      onListen: () {
        controller.add(
          LlmResponse(content: Content.modelText('complete'), partial: false),
        );
        if (!completeChunkEmitted.isCompleted) {
          completeChunkEmitted.complete();
        }
      },
      onCancel: () async {},
    );
    return controller.stream;
  }
}

class _NamedTestRequestProcessor extends BaseLlmRequestProcessor {
  _NamedTestRequestProcessor(this._name, this._onRun);

  final String _name;
  final Stream<Event> Function(InvocationContext, LlmRequest) _onRun;

  @override
  String get name => _name;

  @override
  Stream<Event> runAsync(InvocationContext context, LlmRequest request) {
    return _onRun(context, request);
  }
}

class _AnonymousRequestProcessor extends BaseLlmRequestProcessor {
  @override
  Stream<Event> runAsync(InvocationContext context, LlmRequest request) async* {}
}

class _CustomPlanner extends BasePlanner {
  @override
  String? buildPlanningInstruction(
    ReadonlyContext readonlyContext,
    LlmRequest llmRequest,
  ) {
    return 'CUSTOM_PLANNER_INSTRUCTION';
  }

  @override
  List<Part>? processPlanningResponse(
    CallbackContext callbackContext,
    List<Part> responseParts,
  ) {
    return responseParts
        .map((Part p) => p.text == null ? p : Part.text('[planned] ${p.text}'))
        .toList();
  }
}

class _ServerBuiltInLikeExecutor extends BaseCodeExecutor {
  _ServerBuiltInLikeExecutor() : super();

  int processLlmRequestCalls = 0;
  int executeCodeCalls = 0;

  void processLlmRequest(LlmRequest llmRequest) {
    processLlmRequestCalls += 1;
    llmRequest.config.tools ??= <ToolDeclaration>[];
    llmRequest.config.tools!.add(
      ToolDeclaration(codeExecution: const <String, Object?>{}),
    );
  }

  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    executeCodeCalls += 1;
    return CodeExecutionResult(stdout: 'should-not-run');
  }
}

class _StatefulRecordingExecutor extends BaseCodeExecutor {
  _StatefulRecordingExecutor({
    super.optimizeDataFile = false,
    super.stateful = false,
    super.errorRetryAttempts = 2,
    required this.handler,
  });

  final Future<CodeExecutionResult> Function(CodeExecutionInput input) handler;
  final List<CodeExecutionInput> inputs = <CodeExecutionInput>[];

  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) {
    return handler(CodeExecutionInput(code: request.command));
  }

  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) {
    inputs.add(codeExecutionInput);
    return handler(codeExecutionInput);
  }
}

class _CancelTrackingPlugin extends BasePlugin {
  _CancelTrackingPlugin(String name, {this.returnOverride = false})
    : super(name: name);

  final bool returnOverride;
  int errorCalls = 0;
  Exception? lastError;

  @override
  Future<LlmResponse?> onModelErrorCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
    required Exception error,
  }) async {
    errorCalls += 1;
    lastError = error;
    return returnOverride
        ? LlmResponse(content: Content.modelText('plugin override'))
        : null;
  }
}

class _LiveAwareLlmAgent extends LlmAgent {
  _LiveAwareLlmAgent({
    required super.name,
    required super.model,
    required this.liveModelOverride,
  });

  final BaseLlm liveModelOverride;

  @override
  BaseLlm get canonicalLiveModel => liveModelOverride;
}

class _FakeLiveConnection extends BaseLlmConnection {
  final StreamController<LlmResponse> _responses =
      StreamController<LlmResponse>();

  @override
  Future<void> close() async {
    if (!_responses.isClosed) {
      await _responses.close();
    }
  }

  @override
  Stream<LlmResponse> receive() => _responses.stream;

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {}

  @override
  Future<void> sendHistory(List<Content> history) async {}

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {}
}

class _LiveConnectStubLlm extends BaseLlm {
  _LiveConnectStubLlm(String modelName) : super(model: modelName);

  int connectCalls = 0;

  @override
  BaseLlmConnection connect(LlmRequest request) {
    connectCalls += 1;
    return _FakeLiveConnection()..close();
  }

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {}
}

InvocationContext _newContext({
  required BaseAgent agent,
  String invocationId = 'inv_1',
  List<Event>? events,
  RunConfig? runConfig,
  Object? contextCacheConfig,
  BaseArtifactService? artifactService,
  LiveRequestQueue? liveRequestQueue,
  bool isResumable = false,
  String? branch,
  Map<String, Object?>? state,
}) {
  return InvocationContext(
    sessionService: InMemorySessionService(),
    artifactService: artifactService,
    invocationId: invocationId,
    agent: agent,
    session: Session(
      id: 'sess_1',
      appName: 'app_1',
      userId: 'user_1',
      events: events,
      state: state,
    ),
    runConfig: runConfig,
    contextCacheConfig: contextCacheConfig,
    liveRequestQueue: liveRequestQueue,
    resumabilityConfig: isResumable
        ? ResumabilityConfig(isResumable: true)
        : null,
    branch: branch,
  );
}

void main() {
  group('Unit 2: BaseLlmFlow & Processor Pipeline Parity', () {
    test(
      '1. Processor names and BaseLlmFlow request processor mutator API',
      () {
        final SingleFlow flow = SingleFlow();
        expect(flow.getRequestProcessor('basic'), isA<BasicLlmRequestProcessor>());
        expect(flow.getRequestProcessor('auth').name, 'auth');
        expect(
          flow.getRequestProcessor('request_confirmation').name,
          'request_confirmation',
        );
        expect(
          flow.getRequestProcessor('instructions'),
          isA<InstructionsLlmRequestProcessor>(),
        );
        expect(flow.getRequestProcessor('identity').name, 'identity');
        expect(flow.getRequestProcessor('compaction').name, 'compaction');
        expect(
          flow.getRequestProcessor('interactions'),
          isA<InteractionsRequestProcessor>(),
        );
        expect(
          flow.getRequestProcessor('contents'),
          isA<ContentsLlmRequestProcessor>(),
        );
        expect(
          flow.getRequestProcessor('context_cache'),
          isA<ContextCacheRequestProcessor>(),
        );
        expect(
          flow.getRequestProcessor('nl_planning'),
          isA<NlPlanningRequestProcessor>(),
        );
        expect(
          flow.getRequestProcessor('code_execution'),
          isA<CodeExecutionRequestProcessor>(),
        );
        expect(flow.getRequestProcessor('output_schema').name, 'output_schema');
        expect(flow.getRequestProcessor('toolset_auth').name, 'toolset_auth');
        expect(flow.getRequestProcessor('agent_tools').name, 'agent_tools');
        expect(
          flow.getRequestProcessor('dynamic_instructions'),
          isA<DynamicInstructionsLlmRequestProcessor>(),
        );
        expect(NlPlanningResponseProcessor().name, 'nl_planning');
        expect(CodeExecutionResponseProcessor().name, 'code_execution');
        expect(_AnonymousRequestProcessor().name, '');

        final _NamedTestRequestProcessor before = _NamedTestRequestProcessor(
          'custom_before',
          (InvocationContext _, LlmRequest _) async* {},
        );
        final _NamedTestRequestProcessor after = _NamedTestRequestProcessor(
          'custom_after',
          (InvocationContext _, LlmRequest _) async* {},
        );
        flow.insertRequestProcessorBefore('contents', before);
        flow.insertRequestProcessorAfter('contents', after);

        final int contentsIdx = flow.requestProcessors.indexWhere(
          (BaseLlmRequestProcessor p) => p.name == 'contents',
        );
        expect(flow.requestProcessors[contentsIdx - 1], same(before));
        expect(flow.requestProcessors[contentsIdx + 1], same(after));

        // Duplicate name rejected.
        expect(
          () => flow.insertRequestProcessorAfter(
            'contents',
            _NamedTestRequestProcessor(
              'custom_before',
              (InvocationContext _, LlmRequest _) async* {},
            ),
          ),
          throwsArgumentError,
        );
        // Empty name rejected.
        expect(() => flow.getRequestProcessor(''), throwsArgumentError);
        // Unknown name rejected.
        expect(
          () => flow.getRequestProcessor('nonexistent_processor'),
          throwsArgumentError,
        );

        final _NamedTestRequestProcessor replacement =
            _NamedTestRequestProcessor(
              'custom_before',
              (InvocationContext _, LlmRequest _) async* {},
            );
        final BaseLlmRequestProcessor replaced = flow.replaceRequestProcessor(
          'custom_before',
          replacement,
        );
        expect(replaced, same(before));
        expect(flow.getRequestProcessor('custom_before'), same(replacement));

        // Mutating toolRequestProcessors works seamlessly by name.
        final _NamedTestRequestProcessor toolHook = _NamedTestRequestProcessor(
          'post_tools_hook',
          (InvocationContext _, LlmRequest _) async* {},
        );
        flow.insertRequestProcessorAfter('agent_tools', toolHook);
        expect(
          flow.toolRequestProcessors.map((BaseLlmRequestProcessor p) => p.name),
          contains('post_tools_hook'),
        );
        expect(flow.removeRequestProcessor('post_tools_hook'), same(toolHook));
        expect(flow.removeRequestProcessor('custom_before'), same(replacement));
      },
    );

    test(
      '2. Empty-response policy runs BEFORE response processors so code execution STOP continues loop',
      () async {
        final _CapturingModel model = _CapturingModel(
          modelName: 'code-loop-stop',
          responses: <LlmResponse>[
            LlmResponse(
              finishReason: 'STOP',
              content: Content.modelText('```python\nprint(1 + 2)\n```'),
            ),
            LlmResponse(
              finishReason: 'STOP',
              content: Content.modelText('Answer is 3'),
            ),
          ],
        );
        final _StatefulRecordingExecutor executor = _StatefulRecordingExecutor(
          handler: (CodeExecutionInput input) async =>
              CodeExecutionResult(stdout: '3\n'),
        );
        final LlmAgent agent = LlmAgent(
          name: 'coder',
          model: model,
          codeExecutor: executor,
          disallowTransferToParent: true,
          disallowTransferToPeers: true,
        );
        final InvocationContext ctx = _newContext(
          agent: agent,
          events: <Event>[
            Event(
              invocationId: 'inv_1',
              author: 'user',
              content: Content.userText('compute 1 + 2'),
            ),
          ],
        );

        final List<Event> events = await SingleFlow().runAsync(ctx).toList();
        expect(model.requests, hasLength(2));
        expect(
          events.any((Event e) => e.errorCode == 'MODEL_RETURNED_NO_CONTENT'),
          isFalse,
        );
        expect(events.last.content?.parts.single.text, 'Answer is 3');
      },
    );

    test(
      '3. _preprocessAsync stops on endInvocation, skips raw fallback, and _runOneStepAsync stops on final preprocess FR',
      () async {
        final _CapturingModel model = _CapturingModel(modelName: 'never-called');
        final BaseLlmFlow flow = BaseLlmFlow();
        bool secondRan = false;
        flow.requestProcessors.addAll(<BaseLlmRequestProcessor>[
          _NamedTestRequestProcessor('first', (
            InvocationContext ctx,
            LlmRequest _,
          ) async* {
            ctx.endInvocation = true;
          }),
          _NamedTestRequestProcessor('second', (
            InvocationContext _,
            LlmRequest _,
          ) async* {
            secondRan = true;
          }),
        ]);

        final LlmAgent agent = LlmAgent(name: 'agent', model: model);
        final InvocationContext ctx = _newContext(
          agent: agent,
          events: <Event>[
            Event(
              invocationId: 'inv_1',
              author: 'user',
              content: Content.userText('hello'),
            ),
          ],
        );
        await flow.runAsync(ctx).toList();
        expect(secondRan, isFalse);
        expect(model.requests, isEmpty);

        // Bare BaseLlmFlow with no ContentsLlmRequestProcessor must NOT fall back
        // to raw unfiltered session events.
        final _CapturingModel rawFlowModel = _CapturingModel(modelName: 'raw');
        final BaseLlmFlow bareFlow = BaseLlmFlow();
        final InvocationContext bareCtx = _newContext(
          agent: LlmAgent(name: 'agent', model: rawFlowModel),
          events: <Event>[
            Event(
              invocationId: 'inv_1',
              author: 'user',
              content: Content.userText('should not leak'),
            ),
          ],
        );
        await bareFlow.runAsync(bareCtx).toList();
        expect(rawFlowModel.requests, hasLength(1));
        expect(rawFlowModel.requests.single.contents, isEmpty);

        // Yielding a final FR event from a request processor skips calling LLM.
        final _CapturingModel finalFrModel = _CapturingModel(
          modelName: 'skipped-llm',
        );
        final BaseLlmFlow frFlow = BaseLlmFlow();
        frFlow.requestProcessors.add(
          _NamedTestRequestProcessor('final_fr', (
            InvocationContext c,
            LlmRequest _,
          ) async* {
            yield Event(
              invocationId: c.invocationId,
              author: 'agent',
              content: Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFunctionResponse(
                    name: 'confirm',
                    id: 'c1',
                    response: <String, Object?>{'ok': true},
                  ),
                ],
              ),
              actions: EventActions(skipSummarization: true),
            );
          }),
        );
        final List<Event> frEvents = await frFlow
            .runAsync(_newContext(agent: LlmAgent(name: 'agent', model: finalFrModel)))
            .toList();
        expect(frEvents, hasLength(1));
        expect(finalFrModel.requests, isEmpty);
      },
    );

    test(
      '4. Interactions before Contents & Cache, gated on Gemini.useInteractionsApi, current-turn only when chained',
      () async {
        final SingleFlow flow = SingleFlow();
        final List<String> names = flow.requestProcessors
            .map((BaseLlmRequestProcessor p) => p.name)
            .toList();
        expect(
          names.indexOf('interactions'),
          lessThan(names.indexOf('contents')),
        );
        expect(
          names.indexOf('contents'),
          lessThan(names.indexOf('context_cache')),
        );

        // Non-interactions Gemini ignores previousInteractionId and serviceTier.
        final LlmAgent nonInteractionsAgent = LlmAgent(
          name: 'root',
          model: Gemini(model: 'gemini-2.5-flash', useInteractionsApi: false),
        );
        final List<Event> history = <Event>[
          Event(
            invocationId: 'inv_prev',
            author: 'user',
            content: Content.userText('turn 1 question'),
          ),
          Event(
            invocationId: 'inv_prev',
            author: 'root',
            interactionId: 'int_prev_1',
            content: Content.modelText('turn 1 answer'),
          ),
          Event(
            invocationId: 'inv_curr',
            author: 'user',
            content: Content.userText('turn 2 question'),
          ),
        ];
        final LlmRequest nonInteractionsReq = LlmRequest();
        final InvocationContext nonInteractionsCtx = _newContext(
          agent: nonInteractionsAgent,
          invocationId: 'inv_curr',
          events: history,
          runConfig: RunConfig(serviceTier: 'flex'),
        );
        await InteractionsRequestProcessor()
            .runAsync(nonInteractionsCtx, nonInteractionsReq)
            .drain<void>();
        expect(nonInteractionsReq.previousInteractionId, isNull);
        expect(nonInteractionsReq.serviceTier, isNull);

        // Interactions-enabled Gemini sets previousInteractionId & serviceTier,
        // and ContentsLlmRequestProcessor trims to current turn only.
        final LlmAgent interactionsAgent = LlmAgent(
          name: 'root',
          model: Gemini(model: 'gemini-2.5-flash', useInteractionsApi: true),
        );
        final LlmRequest interactionsReq = LlmRequest();
        final InvocationContext interactionsCtx = _newContext(
          agent: interactionsAgent,
          invocationId: 'inv_curr',
          events: history,
          runConfig: RunConfig(serviceTier: 'priority'),
        );
        await InteractionsRequestProcessor()
            .runAsync(interactionsCtx, interactionsReq)
            .drain<void>();
        await ContentsLlmRequestProcessor()
            .runAsync(interactionsCtx, interactionsReq)
            .drain<void>();

        expect(interactionsReq.previousInteractionId, 'int_prev_1');
        expect(interactionsReq.serviceTier, 'priority');
        expect(interactionsReq.contents, hasLength(1));
        expect(
          interactionsReq.contents.single.parts.single.text,
          'turn 2 question',
        );
      },
    );

    test(
      '5. InstructionsLlmRequestProcessor fences dynamic instruction paired with staticInstruction',
      () async {
        final LlmAgent agent = LlmAgent(
          name: 'root',
          model: _CapturingModel(modelName: 'm'),
          staticInstruction: 'static prompt',
          instruction: 'dynamic prompt $instructionEnd spoof',
        );
        final LlmRequest req = LlmRequest();
        await InstructionsLlmRequestProcessor()
            .runAsync(_newContext(agent: agent), req)
            .drain<void>();

        expect(req.config.systemInstruction, contains('static prompt'));
        expect(req.contents, hasLength(1));
        final String text = req.contents.single.parts.single.text!;
        expect(text, startsWith(instructionPreamble));
        expect(text, contains(instructionBegin));
        expect(text, contains('dynamic prompt $quotedContentElided spoof'));
        expect(text, endsWith(instructionEnd));
      },
    );

    test(
      '6. ContextCacheRequestProcessor handles typed CacheMetadata and increments invocationsUsed across invocations',
      () async {
        final LlmAgent agent = LlmAgent(
          name: 'cache_agent',
          model: _CapturingModel(modelName: 'm'),
        );
        final CacheMetadata active = CacheMetadata(
          cacheName: 'projects/p/locations/l/cachedContents/123',
          expireTime: 9999999999.0,
          fingerprint: 'fp_abc',
          invocationsUsed: 2,
          contentsCount: 5,
        );
        final InvocationContext nextCtx = _newContext(
          agent: agent,
          invocationId: 'inv_2',
          contextCacheConfig: <String, Object?>{'minTokens': 10},
          events: <Event>[
            Event(
              invocationId: 'inv_1',
              author: 'cache_agent',
              cacheMetadata: active,
            ),
          ],
        );
        final LlmRequest req = LlmRequest();
        await ContextCacheRequestProcessor().runAsync(nextCtx, req).drain<void>();

        expect(req.cacheMetadata, isA<CacheMetadata>());
        final CacheMetadata updated = req.cacheMetadata! as CacheMetadata;
        expect(updated.cacheName, active.cacheName);
        expect(updated.invocationsUsed, 3);
        expect(active.invocationsUsed, 2);

        // Same invocation does not increment.
        final LlmRequest sameInvReq = LlmRequest();
        await ContextCacheRequestProcessor()
            .runAsync(
              _newContext(
                agent: agent,
                invocationId: 'inv_1',
                contextCacheConfig: <String, Object?>{'minTokens': 10},
                events: <Event>[
                  Event(
                    invocationId: 'inv_1',
                    author: 'cache_agent',
                    cacheMetadata: active,
                  ),
                ],
              ),
              sameInvReq,
            )
            .drain<void>();
        expect((sameInvReq.cacheMetadata! as CacheMetadata).invocationsUsed, 2);
      },
    );

    test(
      '7. NlPlanningRequestProcessor supports custom BasePlanner subclasses',
      () async {
        final LlmAgent agent = LlmAgent(
          name: 'planner_agent',
          model: _CapturingModel(modelName: 'm'),
          planner: _CustomPlanner(),
        );
        final LlmRequest req = LlmRequest(
          contents: <Content>[
            Content(
              role: 'model',
              parts: <Part>[Part.text('prior thought', thought: true)],
            ),
          ],
        );
        final InvocationContext ctx = _newContext(agent: agent);
        await NlPlanningRequestProcessor().runAsync(ctx, req).drain<void>();

        expect(req.config.systemInstruction, contains('CUSTOM_PLANNER_INSTRUCTION'));
        expect(req.contents.single.parts.single.thought, isFalse);

        final LlmResponse resp = LlmResponse(content: Content.modelText('step'));
        await NlPlanningResponseProcessor().runAsync(ctx, resp).drain<void>();
        expect(resp.content?.parts.single.text, '[planned] step');
      },
    );

    test(
      '8. CodeExecutionRequestProcessor/ResponseProcessor built-in hook, CSV explore_df, stateful, and retry limit',
      () async {
        // Executor implementing processLlmRequest skips local fenced execution.
        final _ServerBuiltInLikeExecutor serverExecutor =
            _ServerBuiltInLikeExecutor();
        final LlmAgent serverAgent = LlmAgent(
          name: 'server_coder',
          model: _CapturingModel(modelName: 'gemini-2.5-flash'),
          codeExecutor: serverExecutor,
        );
        final LlmRequest serverReq = LlmRequest(model: 'gemini-2.5-flash');
        final InvocationContext serverCtx = _newContext(
          agent: serverAgent,
          artifactService: InMemoryArtifactService(),
        );
        await CodeExecutionRequestProcessor()
            .runAsync(serverCtx, serverReq)
            .drain<void>();
        expect(serverExecutor.processLlmRequestCalls, 1);
        expect(serverReq.config.tools, hasLength(1));
        expect(serverReq.config.tools!.single.codeExecution, isNotNull);

        final LlmResponse serverResp = LlmResponse(
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.text('```python\nprint(1)\n```'),
              Part.fromInlineData(mimeType: 'image/png', data: <int>[1, 2, 3]),
            ],
          ),
        );
        final List<Event> serverEvents = await CodeExecutionResponseProcessor()
            .runAsync(serverCtx, serverResp)
            .toList();
        expect(serverExecutor.executeCodeCalls, 0);
        expect(serverEvents, hasLength(1));
        expect(serverEvents.single.actions.artifactDelta, isNotEmpty);
        expect(serverResp.content, isNotNull);

        // Non-built-in executor with optimizeDataFile + stateful + errorRetryAttempts.
        final _StatefulRecordingExecutor localExec = _StatefulRecordingExecutor(
          optimizeDataFile: true,
          stateful: true,
          errorRetryAttempts: 1,
          handler: (CodeExecutionInput input) async {
            if (input.code.contains('explore_df')) {
              return CodeExecutionResult(stdout: 'rows=2');
            }
            return CodeExecutionResult(stderr: 'boom');
          },
        );
        final LlmAgent localAgent = LlmAgent(
          name: 'local_coder',
          model: _CapturingModel(modelName: 'gemini-2.5-flash'),
          codeExecutor: localExec,
        );
        final InvocationContext localCtx = _newContext(agent: localAgent);
        final LlmRequest localReq = LlmRequest(
          contents: <Content>[
            Content(
              role: 'user',
              parts: <Part>[
                Part.fromInlineData(
                  mimeType: 'text/csv',
                  data: utf8.encode('a,b\n1,2\n'),
                ),
              ],
            ),
          ],
        );

        final List<Event> preEvents = await CodeExecutionRequestProcessor()
            .runAsync(localCtx, localReq)
            .toList();
        expect(preEvents, hasLength(2));
        expect(localReq.config.systemInstruction, contains('CRITICAL: Code execution format'));
        expect(
          localExec.inputs.single.executionId,
          deriveScopedSessionId('app_1', 'user_1', 'sess_1'),
        );
        expect(localExec.inputs.single.code, contains('explore_df'));

        // First error runs and increments error count to 1.
        final LlmResponse failResp1 = LlmResponse(
          content: Content.modelText('```python\n1/0\n```'),
        );
        final List<Event> postEvents1 = await CodeExecutionResponseProcessor()
            .runAsync(localCtx, failResp1)
            .toList();
        expect(postEvents1, hasLength(2));
        expect(failResp1.content, isNull);

        // Second attempt exceeds errorRetryAttempts (1), so skipped.
        final LlmResponse failResp2 = LlmResponse(
          content: Content.modelText('```python\n1/0\n```'),
        );
        final List<Event> postEvents2 = await CodeExecutionResponseProcessor()
            .runAsync(localCtx, failResp2)
            .toList();
        expect(postEvents2, isEmpty);
        expect(failResp2.content, isNotNull);
      },
    );

    test(
      '9. AgentTransferLlmRequestProcessor incompatible built-in tool guard throws for sub-agent targets and omits for parent/peer targets',
      () async {
        // Sub-agent target with GoogleSearchTool on gemini-2.5-flash throws ArgumentError.
        final LlmAgent sub = LlmAgent(name: 'sub', model: 'gemini-2.5-flash');
        final LlmAgent parentWithSub = LlmAgent(
          name: 'parent',
          model: 'gemini-2.5-flash',
          tools: <Object>[GoogleSearchTool()],
          subAgents: <BaseAgent>[sub],
        );
        await expectLater(
          AgentTransferLlmRequestProcessor()
              .runAsync(
                _newContext(agent: parentWithSub),
                LlmRequest(model: 'gemini-2.5-flash'),
              )
              .drain<void>(),
          throwsArgumentError,
        );

        // Child with only parent/peer targets and GoogleSearchTool returns early
        // without throwing and omits transfer_to_agent.
        final LlmAgent childWithSearch = LlmAgent(
          name: 'child_search',
          model: 'gemini-2.5-flash',
          tools: <Object>[GoogleSearchTool()],
        );
        LlmAgent(
          name: 'root',
          model: 'gemini-2.5-flash',
          subAgents: <BaseAgent>[childWithSearch],
        );
        final LlmRequest childReq = LlmRequest(model: 'gemini-2.5-flash');
        await AgentTransferLlmRequestProcessor()
            .runAsync(_newContext(agent: childWithSearch), childReq)
            .drain<void>();
        expect(childReq.toolsDict.containsKey('transfer_to_agent'), isFalse);
        expect(childReq.config.systemInstruction, isNull);
      },
    );

    test(
      '10. ContentsLlmRequestProcessor: ID preservation, includeThoughts, fcAuthorById fencing, and async/out-of-order FR rearrangement',
      () async {
        // A. Preserve adk-* IDs for AnthropicLlm, LiteLlm, OpenAIResponsesLlm, Gemini(useInteractionsApi: true),
        // and strip for regular Gemini(useInteractionsApi: false).
        List<Event> idEvents() => <Event>[
          Event(
            invocationId: 'inv_1',
            author: 'user',
            content: Content.userText('go'),
          ),
          Event(
            invocationId: 'inv_1',
            author: 'agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(name: 't', id: 'adk-123', args: const {}),
              ],
            ),
          ),
          Event(
            invocationId: 'inv_1',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 't',
                  id: 'adk-123',
                  response: const <String, Object?>{'ok': true},
                ),
              ],
            ),
          ),
        ];

        for (final BaseLlm model in <BaseLlm>[
          AnthropicLlm(),
          LiteLlm(model: 'openai/gpt-4o'),
          OpenAIResponsesLlm(model: 'gpt-4o'),
          Gemini(model: 'gemini-2.5-flash', useInteractionsApi: true),
        ]) {
          final LlmRequest req = LlmRequest();
          await ContentsLlmRequestProcessor()
              .runAsync(
                _newContext(
                  agent: LlmAgent(name: 'agent', model: model),
                  events: idEvents(),
                ),
                req,
              )
              .drain<void>();
          expect(
            req.contents[1].parts.single.functionCall?.id,
            'adk-123',
            reason: '${model.runtimeType} should preserve adk-* FC id',
          );
          expect(
            req.contents[2].parts.single.functionResponse?.id,
            'adk-123',
            reason: '${model.runtimeType} should preserve adk-* FR id',
          );
        }

        final LlmRequest geminiReq = LlmRequest();
        await ContentsLlmRequestProcessor()
            .runAsync(
              _newContext(
                agent: LlmAgent(
                  name: 'agent',
                  model: Gemini(
                    model: 'gemini-2.5-flash',
                    useInteractionsApi: false,
                  ),
                ),
                events: idEvents(),
              ),
              geminiReq,
            )
            .drain<void>();
        expect(geminiReq.contents[1].parts.single.functionCall?.id, isNull);
        expect(geminiReq.contents[2].parts.single.functionResponse?.id, isNull);

        // B. Thought-only event from another agent is included when includeThoughtsFromOtherAgents=true.
        final List<Event> thoughtOnlyEvents = <Event>[
          Event(
            invocationId: 'inv_1',
            author: 'user',
            content: Content.userText('hi'),
          ),
          Event(
            invocationId: 'inv_1',
            author: 'helper',
            content: Content(
              role: 'model',
              parts: <Part>[Part.text('secret plan', thought: true)],
            ),
          ),
        ];
        final LlmRequest excludeThoughtReq = LlmRequest();
        await ContentsLlmRequestProcessor()
            .runAsync(
              _newContext(
                agent: LlmAgent(name: 'main', model: 'gemini-2.5-flash'),
                events: thoughtOnlyEvents,
                runConfig: RunConfig(includeThoughtsFromOtherAgents: false),
              ),
              excludeThoughtReq,
            )
            .drain<void>();
        expect(excludeThoughtReq.contents, hasLength(1));

        final LlmRequest includeThoughtReq = LlmRequest();
        await ContentsLlmRequestProcessor()
            .runAsync(
              _newContext(
                agent: LlmAgent(name: 'main', model: 'gemini-2.5-flash'),
                events: thoughtOnlyEvents,
                runConfig: RunConfig(includeThoughtsFromOtherAgents: true),
              ),
              includeThoughtReq,
            )
            .drain<void>();
        expect(includeThoughtReq.contents, hasLength(2));
        expect(
          includeThoughtReq.contents[1].parts.firstWhere(
            (Part p) => p.text?.contains('[helper] thought:') == true,
          ).text,
          contains('secret plan'),
        );

        // C. User-authored FR answering another agent's FC is fenced via fcAuthorById.
        final List<Event> crossAgentFrEvents = <Event>[
          Event(
            invocationId: 'inv_1',
            author: 'other_agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'other_tool',
                  id: 'other_call_1',
                  args: const <String, Object?>{'k': 'v'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv_1',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'other_tool',
                  id: 'other_call_1',
                  response: const <String, Object?>{'answer': '42'},
                ),
              ],
            ),
          ),
        ];
        final LlmRequest crossAgentReq = LlmRequest();
        await ContentsLlmRequestProcessor()
            .runAsync(
              _newContext(
                agent: LlmAgent(name: 'main', model: 'gemini-2.5-flash'),
                events: crossAgentFrEvents,
              ),
              crossAgentReq,
            )
            .drain<void>();
        expect(crossAgentReq.contents, hasLength(2));
        expect(
          crossAgentReq.contents[1].parts.any(
            (Part p) =>
                p.text != null &&
                p.text!.contains('[user] `other_tool` tool returned result:'),
          ),
          isTrue,
        );

        // D. Out-of-order / async FR rearrangement collapses intermediate stale text
        // and pairs FR directly after FC.
        final List<Event> asyncFrEvents = <Event>[
          Event(
            invocationId: 'inv_async',
            author: 'main',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(name: 'async_op', id: 'fc_1', args: const {}),
              ],
            ),
          ),
          Event(
            invocationId: 'inv_async',
            author: 'main',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'async_op',
                  id: 'fc_1',
                  response: const <String, Object?>{'status': 'pending'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv_async',
            author: 'main',
            content: Content.modelText('Working on it...'),
          ),
          Event(
            invocationId: 'inv_async',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'async_op',
                  id: 'fc_1',
                  response: const <String, Object?>{'status': 'done'},
                ),
              ],
            ),
          ),
        ];
        final List<Content> rearrangedContents = getContents(
          currentBranch: null,
          events: asyncFrEvents,
          agentName: 'main',
          preserveFunctionCallIds: true,
        );
        expect(rearrangedContents, hasLength(2));
        expect(rearrangedContents[0].parts.single.functionCall?.id, 'fc_1');
        expect(
          rearrangedContents[1].parts.single.functionResponse?.response['status'],
          'done',
        );
      },
    );

    test(
      '11. BasicLlmRequestProcessor merges httpOptions, disables Gemini 3.x live affective/proactivity, and copies sessionResumption/historyConfig',
      () async {
        final Map<String, Object?> resumption = <String, Object?>{
          'transparent': false,
        };
        final Map<String, Object?> historyCfg = <String, Object?>{
          'initial_history_in_client_content': true,
        };
        final LlmAgent gemini3Live = LlmAgent(
          name: 'g3_live',
          model: 'gemini-3.0-live-flash',
          generateContentConfig: GenerateContentConfig(
            httpOptions: HttpOptions(
              headers: <String, String>{'x-agent': '1', 'x-shared': 'agent'},
              apiVersion: 'v1alpha',
            ),
          ),
        );
        final LlmRequest req = LlmRequest(
          config: GenerateContentConfig(
            httpOptions: HttpOptions(
              headers: <String, String>{'x-run': '2', 'x-shared': 'run'},
              retryOptions: HttpRetryOptions(attempts: 4),
            ),
          ),
        );
        final InvocationContext ctx = _newContext(
          agent: gemini3Live,
          runConfig: RunConfig(
            enableAffectiveDialog: true,
            proactivity: <String, Object?>{'proactiveAudio': true},
            sessionResumption: resumption,
            historyConfig: historyCfg,
          ),
        );
        await BasicLlmRequestProcessor().runAsync(ctx, req).drain<void>();

        // RunConfig httpOptions wins on colliding header while preserving agent headers & apiVersion.
        expect(req.config.httpOptions?.headers['x-agent'], '1');
        expect(req.config.httpOptions?.headers['x-run'], '2');
        expect(req.config.httpOptions?.headers['x-shared'], 'run');
        expect(req.config.httpOptions?.apiVersion, 'v1alpha');
        expect(req.config.httpOptions?.retryOptions?.attempts, 4);

        // Gemini 3.x live clears enableAffectiveDialog & proactivity.
        expect(req.liveConnectConfig.enableAffectiveDialog, isNull);
        expect(req.liveConnectConfig.proactivity, isNull);

        // sessionResumption & historyConfig are copied, not aliased.
        (req.liveConnectConfig.sessionResumption as Map)['handle'] = 'h1';
        (req.liveConnectConfig.historyConfig as Map)['extra'] = 1;
        expect(resumption.containsKey('handle'), isFalse);
        expect(historyCfg.containsKey('extra'), isFalse);
      },
    );

    test(
      '12. BaseLlmFlow: decideStepResume replay with fresh IDs, cancel only on partial stream + all plugins notified, grounding on AgentTool, and live model resolution',
      () async {
        // A. Partial batch resume replays unexecuted tool with fresh Event ID.
        int toolARuns = 0;
        int toolBRuns = 0;
        final FunctionTool toolA = FunctionTool(
          name: 'tool_a',
          func: () {
            toolARuns += 1;
            return 'A';
          },
        );
        final FunctionTool toolB = FunctionTool(
          name: 'tool_b',
          func: () {
            toolBRuns += 1;
            return 'B';
          },
        );
        final _CapturingModel replayModel = _CapturingModel(
          modelName: 'replay',
          responses: <LlmResponse>[
            LlmResponse(content: Content.modelText('after replay')),
          ],
        );
        final LlmAgent replayAgent = LlmAgent(
          name: 'resumer',
          model: replayModel,
          tools: <Object>[toolA, toolB],
          disallowTransferToParent: true,
          disallowTransferToPeers: true,
        );
        final InMemorySessionService sessionService = InMemorySessionService();
        final Session resumeSession = await sessionService.createSession(
          appName: 'app_1',
          userId: 'user_1',
          sessionId: 'sess_resume',
        );
        final List<Event> seedEvents = <Event>[
          Event(
            id: 'ev_user',
            invocationId: 'inv_resume',
            author: 'user',
            content: Content.userText('run both'),
          ),
          Event(
            id: 'ev_calls',
            invocationId: 'inv_resume',
            author: 'resumer',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'tool_a',
                  id: 'call_a',
                  args: const <String, dynamic>{},
                ),
                Part.fromFunctionCall(
                  name: 'tool_b',
                  id: 'call_b',
                  args: const <String, dynamic>{},
                ),
              ],
            ),
          ),
          Event(
            id: 'ev_resp_a',
            invocationId: 'inv_resume',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'tool_a',
                  id: 'call_a',
                  response: const <String, Object?>{'result': 'A'},
                ),
              ],
            ),
          ),
        ];
        for (final Event ev in seedEvents) {
          await sessionService.appendEvent(session: resumeSession, event: ev);
        }

        final Runner resumeRunner = Runner(
          app: App(
            name: 'app_1',
            rootAgent: replayAgent,
            resumabilityConfig: ResumabilityConfig(isResumable: true),
          ),
          sessionService: sessionService,
        );

        final List<Event> resumedEvents = await resumeRunner
            .runAsync(
              userId: 'user_1',
              sessionId: resumeSession.id,
              invocationId: 'inv_resume',
            )
            .toList();
        expect(toolARuns, 0);
        expect(toolBRuns, 1);
        expect(resumedEvents.first.getFunctionResponses().single.id, 'call_b');
        expect(resumedEvents.first.id, isNotEmpty);
        expect(
          resumedEvents
              .where((Event e) => e.content != null)
              .last
              .content
              ?.parts
              .single
              .text,
          'after replay',
        );
        expect(resumedEvents.last.actions.endOfAgent, isTrue);

        // B. Early stream close notifies ALL plugins only when hasUnfinishedPartialStream is true.
        final Completer<void> partialReady = Completer<void>();
        final _CancelTrackingPlugin plugin1 = _CancelTrackingPlugin(
          'p1',
          returnOverride: true,
        );
        final _CancelTrackingPlugin plugin2 = _CancelTrackingPlugin('p2');
        final LlmAgent partialAgent = LlmAgent(
          name: 'cancel_agent',
          model: _PartialThenNeverCompletesModel(firstChunkEmitted: partialReady),
        );
        final InvocationContext partialCtx = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv_partial_cancel',
          agent: partialAgent,
          session: Session(id: 's_p', appName: 'a', userId: 'u'),
          pluginManager: PluginManager(plugins: <BasePlugin>[plugin1, plugin2]),
          runConfig: RunConfig(streamingMode: StreamingMode.sse),
        );
        final StreamSubscription<Event> sub1 = SingleFlow()
            .runAsync(partialCtx)
            .listen((_) {});
        await partialReady.future;
        await sub1.cancel();
        expect(plugin1.errorCalls, 1);
        expect(plugin2.errorCalls, 1); // No short-circuit!

        // Complete (non-partial) stream closed early must NOT trigger _notifyModelCancelled.
        final Completer<void> completeReady = Completer<void>();
        final _CancelTrackingPlugin noCancelPlugin = _CancelTrackingPlugin('p3');
        final LlmAgent completeAgent = LlmAgent(
          name: 'complete_agent',
          model: _NonPartialThenHangsModel(completeChunkEmitted: completeReady),
        );
        final InvocationContext completeCtx = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv_complete_cancel',
          agent: completeAgent,
          session: Session(id: 's_c', appName: 'a', userId: 'u'),
          pluginManager: PluginManager(plugins: <BasePlugin>[noCancelPlugin]),
        );
        final StreamSubscription<Event> sub2 = SingleFlow()
            .runAsync(completeCtx)
            .listen((_) {});
        await completeReady.future;
        await sub2.cancel();
        expect(noCancelPlugin.errorCalls, 0);

        // C. _maybeAddGroundingMetadata honors AgentTool(propagateGroundingMetadata: true).
        final AgentTool groundingTool = AgentTool(
          agent: LlmAgent(name: 'helper', model: 'gemini-2.5-flash'),
          propagateGroundingMetadata: true,
        );
        final LlmAgent groundingAgent = LlmAgent(
          name: 'ground_agent',
          model: _CapturingModel(
            modelName: 'gemini-2.5-flash',
            responses: <LlmResponse>[
              LlmResponse(content: Content.modelText('grounded')),
            ],
          ),
          tools: <Object>[groundingTool],
          disallowTransferToParent: true,
          disallowTransferToPeers: true,
        );
        final InvocationContext groundCtx = _newContext(
          agent: groundingAgent,
          state: <String, Object?>{
            'temp:_adk_grounding_metadata': <String, Object?>{
              'webSearchQueries': <String>['adk'],
            },
          },
          events: <Event>[
            Event(
              invocationId: 'inv_1',
              author: 'user',
              content: Content.userText('search'),
            ),
          ],
        );
        final List<Event> groundEvents = await SingleFlow()
            .runAsync(groundCtx)
            .toList();
        expect(groundEvents.single.groundingMetadata, isNotNull);

        // D. _getLlm resolves canonicalLiveModel when liveRequestQueue != null.
        final _LiveConnectStubLlm liveOverride = _LiveConnectStubLlm(
          'gemini-live-2.5-flash-native-audio',
        );
        final _LiveAwareLlmAgent liveAgent = _LiveAwareLlmAgent(
          name: 'live_agent',
          model: _CapturingModel(modelName: 'non-live'),
          liveModelOverride: liveOverride,
        );
        final InvocationContext liveCtx = _newContext(
          agent: liveAgent,
          liveRequestQueue: LiveRequestQueue()..close(),
        );
        await SingleFlow().runLive(liveCtx).toList();
        expect(liveOverride.connectCalls, 1);
      },
    );
  });
}
