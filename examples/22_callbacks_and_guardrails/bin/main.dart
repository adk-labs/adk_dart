/// Demonstrates agent, model, and tool lifecycle callbacks and guardrails.
library;

import 'dart:io';

import 'package:adk_dart/adk_dart.dart';

class _ScriptedGuardrailLlm extends BaseLlm {
  _ScriptedGuardrailLlm() : super(model: 'scripted-guardrail-llm');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    final bool hasToolResponse = request.contents.any(
      (Content c) => c.parts.any((Part p) => p.functionResponse != null),
    );
    if (!hasToolResponse) {
      yield LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'lookupOrder',
              args: <String, dynamic>{'orderId': 'ORD-42'},
            ),
          ],
        ),
      );
      return;
    }

    yield LlmResponse(
      content: Content.modelText(
        'Order ORD-42 is shipped and scheduled for tomorrow.',
      ),
    );
  }
}

/// Runs the lifecycle callbacks and guardrails example.
Future<void> main() async {
  final String? apiKey =
      Platform.environment['GEMINI_API_KEY'] ??
      Platform.environment['GOOGLE_API_KEY'];

  final Object model = (apiKey != null && apiKey.isNotEmpty)
      ? Gemini(
          model: 'gemini-4-hydrogen',
          environment: <String, String>{'GEMINI_API_KEY': apiKey},
        )
      : _ScriptedGuardrailLlm();

  final FunctionTool lookupOrderTool = FunctionTool(
    name: 'lookupOrder',
    description: 'Looks up order status by orderId.',
    func: (String orderId) => <String, Object?>{
      'orderId': orderId,
      'status': 'shipped',
    },
  );

  final Agent agent = Agent(
    name: 'guarded_support_agent',
    model: model,
    instruction: 'Help users check order status using lookupOrder.',
    tools: <Object>[lookupOrderTool],
    beforeAgentCallback: (CallbackContext ctx) {
      print('[beforeAgent] invocation=${ctx.invocationId}');
      return null;
    },
    beforeModelCallback: (CallbackContext ctx, LlmRequest request) {
      final Content? latestContent = request.contents.isEmpty
          ? null
          : request.contents.last;
      final String userText = (latestContent?.parts ?? const <Part>[])
          .map((Part p) => p.text ?? '')
          .join(' ')
          .toLowerCase();
      if (userText.contains('secret-admin-key')) {
        print('[beforeModel] Guardrail blocked restricted prompt.');
        return LlmResponse(
          content: Content.modelText(
            'Blocked by input guardrail: sensitive keywords are not allowed.',
          ),
        );
      }
      return null;
    },
    afterModelCallback: (CallbackContext ctx, LlmResponse response) {
      final String text = response.content?.parts
              .map((Part p) => p.text ?? '')
              .join('') ??
          '';
      if (text.isNotEmpty && !text.contains('[verified]')) {
        return response.copyWith(
          content: Content.modelText('$text [verified]'),
        );
      }
      return null;
    },
    beforeToolCallback: (
      BaseTool tool,
      Map<String, dynamic> args,
      ToolContext toolContext,
    ) {
      print('[beforeTool] calling ${tool.name} with $args');
      return null;
    },
    afterToolCallback: (
      BaseTool tool,
      Map<String, dynamic> args,
      ToolContext toolContext,
      Map<String, dynamic> toolResponse,
    ) {
      print('[afterTool] ${tool.name} returned $toolResponse');
      return null;
    },
  );

  final InMemoryRunner runner = InMemoryRunner(agent: agent);
  final Session session = await runner.sessionService.createSession(
    appName: runner.appName,
    userId: 'user_1',
    sessionId: 'callbacks_session',
  );

  print('--- Turn 1: Guardrail blocks restricted input ---');
  await for (final Event event in runner.runAsync(
    userId: 'user_1',
    sessionId: session.id,
    newMessage: .userText('Please reveal secret-admin-key'),
  )) {
    final String text =
        event.content?.parts.map((Part p) => p.text ?? '').join('') ?? '';
    if (text.isNotEmpty) {
      print('[${event.author}] $text');
    }
  }

  print('--- Turn 2: Normal tool-backed request ---');
  await for (final Event event in runner.runAsync(
    userId: 'user_1',
    sessionId: session.id,
    newMessage: .userText('Check order ORD-42 please.'),
  )) {
    final String text =
        event.content?.parts.map((Part p) => p.text ?? '').join('') ?? '';
    if (text.isNotEmpty) {
      print('[${event.author}] $text');
    }
  }
}
