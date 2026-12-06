import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _NoopEnv extends BaseEnvironment {
  @override
  Future<EnvironmentExecutionResult> execute(
    String command, {
    Duration? timeout,
    Context? ctx,
  }) async => const EnvironmentExecutionResult(exitCode: 0);

  @override
  Future<List<int>> readFile(Object path, {Context? ctx}) async => <int>[];

  @override
  Future<void> writeFile(
    Object path,
    Object content, {
    Context? ctx,
  }) async {}
}

class _FakeModel extends BaseLlm {
  _FakeModel(String model) : super(model: model);

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {}
}

class _RecordingLiveSession extends GeminiLiveSession {
  final List<RealtimeBlob> sentRealtimeInputs = <RealtimeBlob>[];
  final List<RealtimeBlob> sentRealtimeAudio = <RealtimeBlob>[];
  final List<RealtimeBlob> sentRealtimeVideo = <RealtimeBlob>[];
  int contextUpdates = 0;

  @override
  Future<void> sendContent({
    required List<Content> turns,
    required bool turnComplete,
  }) async {}

  @override
  Future<void> sendToolResponses({
    required List<FunctionResponse> functionResponses,
  }) async {}

  @override
  Future<void> sendRealtimeInput({required RealtimeBlob blob}) async {
    sentRealtimeInputs.add(blob);
  }

  @override
  Future<void> sendRealtimeAudio({required RealtimeBlob blob}) async {
    sentRealtimeAudio.add(blob);
  }

  @override
  Future<void> sendRealtimeVideo({required RealtimeBlob blob}) async {
    sentRealtimeVideo.add(blob);
  }

  @override
  Future<void> sendContextUpdate({
    Content? systemInstruction,
    List<ToolDeclaration>? tools,
  }) async {
    contextUpdates += 1;
  }

  @override
  Stream<GeminiLiveSessionMessage> receive() async* {}

  @override
  Future<void> close() async {}
}

void main() {
  group('d7a9a0a39: BaseEnvironment.release()', () {
    test('default release(ctx) is an idempotent no-op', () async {
      final _NoopEnv env = _NoopEnv();
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final Context ctx = Context(
        InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv-env-release',
          agent: LlmAgent(name: 'root', model: _FakeModel('gemini-2.5-flash')),
          session: session,
        ),
      );
      expect(env.scope, EnvironmentScope.shared);
      await env.release(ctx);
      await env.release(ctx);
    });
  });

  group('416c5e03f: Gemini 4+ Live & Live Translate handling', () {
    test('model_name_utils classifies Gemini 3+, Gemini 4+, and Live Translate', () {
      expect(isGemini3XLive('gemini-3.0-live'), isTrue);
      expect(isGemini3XLive('gemini-3.1-flash-live-preview'), isTrue);
      expect(isGemini3XLive('gemini-4-live'), isTrue);
      expect(isGemini3XLive('gemini-4.0-flash-live-preview'), isTrue);
      expect(isGemini3XLive('gemini-5-live'), isTrue);
      expect(isGemini3XLive('gemini-2.5-flash-live'), isFalse);
      expect(isGemini3XLive('gemini-3.5-live-translate'), isFalse);
      expect(isGemini3XLive('gemini-4-live-translate'), isFalse);

      expect(isGemini4OrNewerLive('gemini-4-live'), isTrue);
      expect(isGemini4OrNewerLive('gemini-4.0-live-preview'), isTrue);
      expect(isGemini4OrNewerLive('gemini-5-live'), isTrue);
      expect(isGemini4OrNewerLive('gemini-3.1-flash-live-preview'), isFalse);
      expect(isGemini4OrNewerLive('gemini-4-live-translate'), isFalse);

      expect(isGeminiLiveTranslate('gemini-3.5-live-translate'), isTrue);
      expect(isGeminiLiveTranslate('gemini-4-live-translate'), isTrue);
      expect(
        isGeminiLiveTranslate('models/gemini-4.1-live-translate-preview'),
        isTrue,
      );
      expect(isGeminiLiveTranslate('gemini-4-live'), isFalse);
    });

    test('BasicLlmRequestProcessor drops proactive_audio for Gemini 4+ Live while preserving other fields', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );

      Future<LlmRequest> runBasic(String modelName, Object? proactivity) async {
        final LlmAgent agent = LlmAgent(
          name: 'live_agent',
          model: _FakeModel(modelName),
        );
        final InvocationContext ctx = InvocationContext(
          sessionService: sessionService,
          invocationId: 'inv-live',
          agent: agent,
          session: session,
          runConfig: RunConfig(
            enableAffectiveDialog: true,
            proactivity: proactivity,
          ),
        );
        final LlmRequest req = LlmRequest(model: modelName);
        await BasicLlmRequestProcessor().runAsync(ctx, req).drain<void>();
        return req;
      }

      final LlmRequest g4Preserved = await runBasic(
        'gemini-4-live',
        <String, Object?>{'proactive_audio': true, 'proactive_text': true},
      );
      expect(g4Preserved.liveConnectConfig.enableAffectiveDialog, isNull);
      expect(
        g4Preserved.liveConnectConfig.proactivity,
        equals(<String, Object?>{'proactive_text': true}),
      );

      final LlmRequest g4Null = await runBasic(
        'gemini-4-live',
        <String, Object?>{'proactive_audio': true},
      );
      expect(g4Null.liveConnectConfig.proactivity, isNull);

      final LlmRequest g3Dropped = await runBasic(
        'gemini-3.1-flash-live-preview',
        <String, Object?>{'proactive_audio': true, 'proactive_text': true},
      );
      expect(g3Dropped.liveConnectConfig.enableAffectiveDialog, isNull);
      expect(g3Dropped.liveConnectConfig.proactivity, isNull);

      final LlmRequest g25 = await runBasic(
        'gemini-2.5-flash-live',
        <String, Object?>{'proactive_audio': true},
      );
      expect(g25.liveConnectConfig.enableAffectiveDialog, isTrue);
      expect(
        g25.liveConnectConfig.proactivity,
        equals(<String, Object?>{'proactive_audio': true}),
      );
    });

    test('GeminiLlmConnection uses Gemini 3+ Live and Live Translate realtime media paths for Gemini 4+', () async {
      final _RecordingLiveSession g4Session = _RecordingLiveSession();
      final GeminiLlmConnection g4Conn = GeminiLlmConnection(
        model: _FakeModel('gemini-4-live'),
        liveSession: g4Session,
        modelVersion: 'gemini-4-live',
      );
      await g4Conn.sendRealtime(
        RealtimeBlob(mimeType: 'audio/pcm', data: <int>[1, 2]),
      );
      await g4Conn.sendContextUpdate(systemInstruction: 'updated');
      expect(g4Session.sentRealtimeAudio, hasLength(1));
      expect(g4Session.sentRealtimeInputs, isEmpty);
      expect(g4Session.contextUpdates, 1);

      final _RecordingLiveSession translateSession = _RecordingLiveSession();
      final GeminiLlmConnection translateConn = GeminiLlmConnection(
        model: _FakeModel('gemini-4-live-translate'),
        liveSession: translateSession,
        modelVersion: 'gemini-4-live-translate',
      );
      await translateConn.sendRealtime(
        RealtimeBlob(mimeType: 'audio/pcm', data: <int>[3, 4]),
      );
      expect(translateSession.sentRealtimeAudio, hasLength(1));
      expect(translateSession.sentRealtimeInputs, isEmpty);
      await expectLater(
        () => translateConn.sendContextUpdate(systemInstruction: 'nope'),
        throwsStateError,
      );
    });
  });

  group('a14064c4b: Interactions streamed function_result call_id from step', () {
    test('pairs step.start call_id and fallback name with step.delta function_result', () {
      final InteractionsStreamState state = InteractionsStreamState();
      final List<Part> aggregated = <Part>[];

      final LlmResponse? startResp = convertInteractionEventToLlmResponse(
        <String, Object?>{
          'event_type': 'step.start',
          'index': 2,
          'step': <String, Object?>{
            'type': 'function_result',
            'call_id': 'call_abc_123',
            'name': 'get_weather',
          },
        },
        aggregated,
        interactionId: 'int-1',
        streamState: state,
      );
      expect(startResp, isNull);
      expect(state.functionResultStepsByIndex[2]?['call_id'], 'call_abc_123');

      final LlmResponse? deltaResp = convertInteractionEventToLlmResponse(
        <String, Object?>{
          'event_type': 'step.delta',
          'index': 2,
          'delta': <String, Object?>{
            'type': 'function_result',
            'result': <String, Object?>{'temp': 22},
          },
        },
        aggregated,
        interactionId: 'int-1',
        streamState: state,
      );
      expect(deltaResp, isNotNull);
      expect(deltaResp!.partial, isTrue);
      expect(deltaResp.turnComplete, isFalse);
      final FunctionResponse? fr =
          deltaResp.content?.parts.single.functionResponse;
      expect(fr, isNotNull);
      expect(fr!.id, 'call_abc_123');
      expect(fr.name, 'get_weather');
      expect(fr.response, equals(<String, Object?>{'temp': 22}));
      expect(state.parts.single.functionResponse?.id, 'call_abc_123');
    });

    test('falls back to legacy delta call_id when no step.start was recorded', () {
      final InteractionsStreamState state = InteractionsStreamState();
      final LlmResponse? deltaResp = convertInteractionEventToLlmResponse(
        <String, Object?>{
          'event_type': 'step.delta',
          'index': 0,
          'delta': <String, Object?>{
            'type': 'function_result',
            'call_id': 'legacy_call_9',
            'name': 'lookup',
            'result': 'ok',
          },
        },
        <Part>[],
        interactionId: 'int-2',
        streamState: state,
      );
      expect(deltaResp, isNotNull);
      final FunctionResponse? fr =
          deltaResp!.content?.parts.single.functionResponse;
      expect(fr?.id, 'legacy_call_9');
      expect(fr?.name, 'lookup');
      expect(fr?.response, equals(<String, Object?>{'result': 'ok'}));
    });
  });
}
