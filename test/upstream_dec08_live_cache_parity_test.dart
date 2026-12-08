import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _RecordingContextConnection extends BaseLlmConnection {
  _RecordingContextConnection({
    this.supportsUpdates = true,
    this.throwOnUpdate = false,
  });

  final bool supportsUpdates;
  final bool throwOnUpdate;
  final List<({String? systemInstruction, List<ToolDeclaration>? tools})>
  contextUpdates =
      <({String? systemInstruction, List<ToolDeclaration>? tools})>[];
  final StreamController<LlmResponse> _responses =
      StreamController<LlmResponse>.broadcast();
  final List<Content> sentContents = <Content>[];
  bool closed = false;

  @override
  bool get supportsContextUpdate => supportsUpdates;

  @override
  Future<void> sendHistory(List<Content> history) async {}

  @override
  Future<void> sendContent(Content content, {bool partial = false}) async {
    sentContents.add(content);
  }

  @override
  Future<void> sendRealtime(RealtimeBlob blob) async {}

  @override
  Future<void> sendContextUpdate({
    String? systemInstruction,
    List<ToolDeclaration>? tools,
  }) async {
    if (throwOnUpdate) {
      throw StateError('live model does not support in-place updates');
    }
    contextUpdates.add((systemInstruction: systemInstruction, tools: tools));
  }

  void emit(LlmResponse response) => _responses.add(response);

  @override
  Stream<LlmResponse> receive() => _responses.stream;

  @override
  Future<void> close() async {
    closed = true;
    await _responses.close();
  }
}

class _UnknownProcessor extends BaseLlmRequestProcessor {
  @override
  String get name => 'custom_unknown_processor';

  @override
  Stream<Event> runAsync(
    InvocationContext context,
    LlmRequest request,
  ) async* {}
}

class _ScriptedLiveLlm extends BaseLlm {
  _ScriptedLiveLlm(this.connection) : super(model: 'gemini-3.0-live-preview');

  final BaseLlmConnection connection;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {}

  @override
  BaseLlmConnection connect(LlmRequest request) => connection;
}

class _FakeSession implements GeminiLiveSession {
  int calls = 0;
  Content? lastInstruction;

  @override
  String? get liveSessionId => 'live_session_1';

  @override
  Stream<GeminiLiveSessionMessage> receive() =>
      const Stream<GeminiLiveSessionMessage>.empty();

  @override
  Future<void> sendContent({
    required List<Content> turns,
    bool turnComplete = true,
  }) async {}

  @override
  Future<void> sendToolResponses({
    required List<FunctionResponse> functionResponses,
  }) async {}

  @override
  Future<void> sendRealtimeAudio({required RealtimeBlob blob}) async {}

  @override
  Future<void> sendRealtimeVideo({required RealtimeBlob blob}) async {}

  @override
  Future<void> sendRealtimeInput({required RealtimeBlob blob}) async {}

  @override
  Future<void> sendActivityStart() async {}

  @override
  Future<void> sendActivityEnd() async {}

  @override
  Future<void> sendContextUpdate({
    Content? systemInstruction,
    List<ToolDeclaration>? tools,
  }) async {
    calls += 1;
    lastInstruction = systemInstruction;
  }

  @override
  Future<void> close() async {}
}

Future<InvocationContext> _buildContext({
  required LlmAgent agent,
  RunConfig? runConfig,
  LiveRequestQueue? liveQueue,
  ContextCacheConfig? cacheConfig,
}) async {
  final InMemorySessionService sessionService = InMemorySessionService();
  final Session session = await sessionService.createSession(
    appName: 'app',
    userId: 'u1',
    sessionId: 's_live',
  );
  return InvocationContext(
    sessionService: sessionService,
    invocationId: 'inv_live',
    agent: agent,
    session: session,
    runConfig: runConfig,
    liveRequestQueue: liveQueue,
    contextCacheConfig: cacheConfig,
  );
}

void main() {
  group('Commit Unit 1: Live context updates, cancellation & cache sizing', () {
    test('isGemini3OrNewerLive and isGemini3XLive alias match', () {
      expect(isGemini3OrNewerLive('gemini-3.0-live'), isTrue);
      expect(isGemini3OrNewerLive('gemini-4.0-flash-live-preview'), isTrue);
      expect(isGemini3OrNewerLive('gemini-2.5-flash-live'), isFalse);
      expect(isGemini3OrNewerLive('gemini-3.5-live-translate'), isFalse);
      expect(isGemini3XLive('gemini-3.0-live'), isTrue);
      expect(isGemini3XLive('gemini-3.5-live-translate'), isFalse);
    });

    test('GeminiLlmConnection.sendContextUpdate clears instruction on empty string', () async {
      final _FakeSession session = _FakeSession();
      final GeminiLlmConnection conn = GeminiLlmConnection(
        model: _ScriptedLiveLlm(_RecordingContextConnection()),
        liveSession: session,
        modelVersion: 'gemini-3.0-live-preview',
      );
      await conn.sendContextUpdate(systemInstruction: '');
      expect(session.calls, 1);
      expect(session.lastInstruction?.parts.single.text, '');
      await conn.sendContextUpdate(systemInstruction: null);
      expect(session.calls, 2);
      expect(session.lastInstruction, isNull);
      await conn.close();
    });

    test('ContextUpdater updates on first send, state change, and turn end', () async {
      int turnCounter = 0;
      final LlmAgent agent = LlmAgent(
        name: 'live_agent',
        instruction: (ReadonlyContext ctx) =>
            'role=${ctx.state['role'] ?? 'default'} turn=$turnCounter',
      );
      final InvocationContext context = await _buildContext(
        agent: agent,
        runConfig: RunConfig(streamingMode: StreamingMode.bidi),
      );
      final SingleFlow flow = SingleFlow();
      final _RecordingContextConnection conn = _RecordingContextConnection();
      final LlmRequest request = LlmRequest(model: 'gemini-3.0-live-preview');
      final ContextUpdater updater = ContextUpdater(
        flow: flow,
        llmConnection: conn,
        invocationContext: context,
        llmRequest: request,
      );

      // 1. First call always rebuilds.
      await updater.updateContext();
      expect(conn.contextUpdates, hasLength(1));
      expect(
        conn.contextUpdates.last.systemInstruction,
        contains('role=default turn=0'),
      );

      // 2. No turn end and no event/state change -> skipped.
      turnCounter = 99;
      await updater.updateContext();
      expect(conn.contextUpdates, hasLength(1));

      // 3. State delta event triggers rebuild.
      turnCounter = 1;
      await context.sessionService.appendEvent(
        session: context.session,
        event: Event(
          invocationId: context.invocationId,
          author: 'user',
          actions: EventActions(
            stateDelta: <String, Object?>{'role': 'reviewer'},
          ),
        ),
      );
      await updater.updateContext();
      expect(conn.contextUpdates, hasLength(2));
      expect(
        conn.contextUpdates.last.systemInstruction,
        contains('role=reviewer turn=1'),
      );

      // 4. markTurnEnded triggers rebuild even without state change.
      turnCounter = 2;
      updater.markTurnEnded();
      await updater.updateContext();
      expect(conn.contextUpdates, hasLength(3));
      expect(
        conn.contextUpdates.last.systemInstruction,
        contains('role=reviewer turn=2'),
      );
      expect(
        request.config.systemInstruction,
        contains('role=reviewer turn=2'),
      );

      await conn.close();
    });

    test('ContextUpdater disables for flags, unknown processors, unsupported conn, and StateError', () async {
      final LlmAgent agent = LlmAgent(name: 'a', instruction: 'hi');

      // enableLiveContextUpdates = false
      final _RecordingContextConnection c1 = _RecordingContextConnection();
      final ContextUpdater u1 = ContextUpdater(
        flow: SingleFlow(),
        llmConnection: c1,
        invocationContext: await _buildContext(
          agent: agent,
          runConfig: RunConfig(enableLiveContextUpdates: false),
        ),
        llmRequest: LlmRequest(model: 'gemini-3.0-live-preview'),
      );
      await u1.updateContext();
      expect(c1.contextUpdates, isEmpty);

      // supportCfc = true
      final _RecordingContextConnection c2 = _RecordingContextConnection();
      final ContextUpdater u2 = ContextUpdater(
        flow: SingleFlow(),
        llmConnection: c2,
        invocationContext: await _buildContext(
          agent: agent,
          runConfig: RunConfig(supportCfc: true),
        ),
        llmRequest: LlmRequest(model: 'gemini-3.0-live-preview'),
      );
      await u2.updateContext();
      expect(c2.contextUpdates, isEmpty);

      // unknown processor
      final _RecordingContextConnection c3 = _RecordingContextConnection();
      final SingleFlow customFlow = SingleFlow()
        ..requestProcessors.add(_UnknownProcessor());
      final ContextUpdater u3 = ContextUpdater(
        flow: customFlow,
        llmConnection: c3,
        invocationContext: await _buildContext(agent: agent),
        llmRequest: LlmRequest(model: 'gemini-3.0-live-preview'),
      );
      await u3.updateContext();
      expect(c3.contextUpdates, isEmpty);

      // supportsContextUpdate = false
      final _RecordingContextConnection c4 = _RecordingContextConnection(
        supportsUpdates: false,
      );
      final ContextUpdater u4 = ContextUpdater(
        flow: SingleFlow(),
        llmConnection: c4,
        invocationContext: await _buildContext(agent: agent),
        llmRequest: LlmRequest(model: 'gemini-3.0-live-preview'),
      );
      await u4.updateContext();
      expect(c4.contextUpdates, isEmpty);

      // StateError disables future updates
      final _RecordingContextConnection c5 = _RecordingContextConnection(
        throwOnUpdate: true,
      );
      final ContextUpdater u5 = ContextUpdater(
        flow: SingleFlow(),
        llmConnection: c5,
        invocationContext: await _buildContext(agent: agent),
        llmRequest: LlmRequest(model: 'gemini-3.0-live-preview'),
      );
      await u5.updateContext();
      u5.markTurnEnded();
      await u5.updateContext();
      expect(c5.contextUpdates, isEmpty);

      await c1.close();
      await c2.close();
      await c3.close();
      await c4.close();
      await c5.close();
    });

    test('BaseLlmFlow.runLive propagates unexpected sendTask error during teardown', () async {
      final _RecordingContextConnection conn = _RecordingContextConnection();
      final LiveRequestQueue queue = LiveRequestQueue();
      final LlmAgent agent = LlmAgent(
        name: 'live_err',
        model: _ScriptedLiveLlm(conn),
      );
      final InvocationContext context = await _buildContext(
        agent: agent,
        runConfig: RunConfig(streamingMode: StreamingMode.bidi),
        liveQueue: queue,
      );

      // Enqueue invalid user functionCall so _sendToModel throws ArgumentError.
      queue.sendContent(
        Content(
          role: 'user',
          parts: <Part>[Part.fromFunctionCall(name: 'bad', args: <String, dynamic>{})],
        ),
      );
      queue.close();
      Future<void>.delayed(const Duration(milliseconds: 20), () {
        if (!conn.closed) {
          conn.close();
        }
      });

      await expectLater(
        SingleFlow().runLive(context).toList(),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('ContextCacheRequestProcessor prefers initialPromptTokenCount over promptTokenCount', () async {
      final LlmAgent agent = LlmAgent(name: 'cache_agent');
      final InvocationContext context = await _buildContext(
        agent: agent,
        cacheConfig: ContextCacheConfig(minTokens: 1000),
      );
      await context.sessionService.appendEvent(
        session: context.session,
        event: Event(
          invocationId: 'prev_inv',
          author: 'cache_agent',
          usageMetadata: GeminiUsageMetadata(
            promptTokenCount: 5000,
            initialPromptTokenCount: 420,
          ),
        ),
      );
      final LlmRequest request = LlmRequest(model: 'gemini-2.5-flash');
      await ContextCacheRequestProcessor().runAsync(context, request).toList();
      expect(request.cacheableContentsTokenCount, 420);

      // Map fallback without initialPromptTokenCount uses promptTokenCount.
      final InvocationContext mapCtx = await _buildContext(
        agent: agent,
        cacheConfig: ContextCacheConfig(minTokens: 1000),
      );
      await mapCtx.sessionService.appendEvent(
        session: mapCtx.session,
        event: Event(
          invocationId: 'prev_inv_2',
          author: 'cache_agent',
          usageMetadata: <String, Object?>{'prompt_token_count': 1234},
        ),
      );
      final LlmRequest req2 = LlmRequest(model: 'gemini-2.5-flash');
      await ContextCacheRequestProcessor().runAsync(mapCtx, req2).toList();
      expect(req2.cacheableContentsTokenCount, 1234);
    });
  });
}
