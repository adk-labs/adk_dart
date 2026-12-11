import 'dart:async';
import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _BlockingModelArmorClient implements ModelArmorClient {
  int calls = 0;

  @override
  Future<ModelArmorSanitizationResult> sanitizeUserPrompt({
    required String templateName,
    required String text,
  }) async {
    calls += 1;
    return const ModelArmorSanitizationResult(
      filterMatchState: ModelArmorFilterMatchState.noMatchFound,
    );
  }

  @override
  Future<ModelArmorSanitizationResult> sanitizeModelResponse({
    required String templateName,
    required String text,
  }) async {
    calls += 1;
    return ModelArmorSanitizationResult(
      filterMatchState: text.contains('BLOCKME')
          ? ModelArmorFilterMatchState.matchFound
          : ModelArmorFilterMatchState.noMatchFound,
    );
  }
}

InvocationContext _buildInvocationContext({String invocationId = 'inv_1'}) {
  final BaseAgent agent = LlmAgent(name: 'agent', model: 'gemini-2.5-flash');
  return InvocationContext(
    sessionService: InMemorySessionService(),
    invocationId: invocationId,
    agent: agent,
    session: Session(id: 'sess_1', appName: 'app', userId: 'user_1'),
  );
}

void main() {
  group('Dec 11 Unit 4 parity (Plugins)', () {
    test('LoggingPlugin validates and applies maxContentLength and maxArgsLength', () async {
      expect(
        () => LoggingPlugin(maxContentLength: -1),
        throwsArgumentError,
      );
      expect(
        () => LoggingPlugin(maxArgsLength: -2),
        throwsArgumentError,
      );

      final List<String> customLines = <String>[];
      final LoggingPlugin customPlugin = LoggingPlugin(
        maxContentLength: 5,
        maxArgsLength: 6,
      );
      final List<String> unlimitedLines = <String>[];
      final LoggingPlugin unlimitedPlugin = LoggingPlugin(
        maxContentLength: null,
        maxArgsLength: null,
      );

      final InvocationContext ctx = _buildInvocationContext();
      final CallbackContext cbCtx = Context(ctx);
      final LlmRequest req = LlmRequest(
        model: 'gemini-2.5-flash',
        config: GenerateContentConfig(systemInstruction: '1234567890'),
      );

      await runZoned(
        () => customPlugin.beforeModelCallback(
          callbackContext: cbCtx,
          llmRequest: req,
        ),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, String line) => customLines.add(line),
        ),
      );
      expect(
        customLines.any((String l) => l.contains("System Instruction: '12345...'")),
        isTrue,
      );

      await runZoned(
        () => unlimitedPlugin.beforeModelCallback(
          callbackContext: cbCtx,
          llmRequest: req,
        ),
        zoneSpecification: ZoneSpecification(
          print: (_, _, _, String line) => unlimitedLines.add(line),
        ),
      );
      expect(
        unlimitedLines.any((String l) => l.contains("System Instruction: '1234567890'")),
        isTrue,
      );
    });

    test('ModelArmorPlugin strips visible text and grounding on partial SSE chunks', () async {
      final _BlockingModelArmorClient client = _BlockingModelArmorClient();
      final ModelArmorPlugin plugin = ModelArmorPlugin(
        config: ModelArmorConfig(
          responseTemplateName: 'projects/p/locations/l/templates/t',
        ),
        client: client,
      );
      final CallbackContext cbCtx = Context(_buildInvocationContext());

      final LlmResponse partial = LlmResponse(
        partial: true,
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.text('thought text', thought: true),
            Part.text('BLOCK'),
          ],
        ),
        groundingMetadata: <String, Object?>{'webSearchQueries': <String>['q']},
      );
      final LlmResponse? partialOut = await plugin.afterModelCallback(
        callbackContext: cbCtx,
        llmResponse: partial,
      );
      expect(client.calls, 0);
      expect(partialOut, isNotNull);
      expect(partialOut!.groundingMetadata, isNull);
      expect(partialOut.content?.parts, hasLength(1));
      expect(partialOut.content?.parts.first.thought, isTrue);

      final LlmResponse finalResp = LlmResponse(
        partial: false,
        content: Content.modelText('BLOCKME'),
      );
      final LlmResponse? blocked = await plugin.afterModelCallback(
        callbackContext: cbCtx,
        llmResponse: finalResp,
      );
      expect(client.calls, 1);
      expect(blocked?.customMetadata?['model_armor_blocked'], isTrue);
    });

    test('BigQueryAgentAnalyticsPlugin stages LLM_REQUEST and captures later mutations', () async {
      final InMemoryBigQueryEventSink sink = InMemoryBigQueryEventSink();
      final BigQueryAgentAnalyticsPlugin plugin = BigQueryAgentAnalyticsPlugin(
        projectId: 'project',
        datasetId: 'dataset',
        sink: sink,
      );
      final CallbackContext cbCtx = Context(
        _buildInvocationContext(invocationId: 'inv_bq_stage'),
      );
      final LlmRequest req = LlmRequest(
        model: 'gemini-2.5-flash',
        contents: <Content>[Content.userText('hello')],
        config: GenerateContentConfig(systemInstruction: 'initial'),
      );

      await plugin.beforeModelCallback(callbackContext: cbCtx, llmRequest: req);
      expect(sink.rows, isEmpty);

      req.config.systemInstruction = 'mutated_instruction';
      req.config.cachedContent = 'cachedContents/abc';
      req.config.labels['env'] = 'prod';

      await plugin.afterModelCallback(
        callbackContext: cbCtx,
        llmResponse: LlmResponse(
          content: Content.modelText('world'),
          turnComplete: true,
        ),
      );

      expect(sink.rows, hasLength(2));
      expect(sink.rows[0]['event_type'], 'LLM_REQUEST');
      expect(sink.rows[1]['event_type'], 'LLM_RESPONSE');
      final Map<String, Object?> attrs =
          jsonDecode(sink.rows[0]['attributes'] as String)
              as Map<String, Object?>;
      expect(attrs['cached_content'], 'cachedContents/abc');
      expect((attrs['labels'] as Map)['env'], 'prod');

      await plugin.flush();
      expect(sink.rows, hasLength(2));
    });
  });
}
