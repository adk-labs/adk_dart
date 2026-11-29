/// Weather assistant agent and custom evaluation metrics for the
/// `20_agent_evaluation_suite` example.
library;

import 'package:adk_dart/adk_dart.dart';

/// Custom metric function registry key referenced by `evals/test_config.json`.
const String noApologyMetricPath = 'weather_eval.no_apology_response';

/// Returns mock weather forecast data for [city].
Map<String, Object?> getWeather({required String city}) {
  final String normalized = city.trim().toLowerCase();
  return switch (normalized) {
    'seoul' => <String, Object?>{
      'city': 'Seoul',
      'forecast': 'Sunny, 22°C',
    },
    'tokyo' => <String, Object?>{
      'city': 'Tokyo',
      'forecast': 'Rainy, 17°C',
    },
    'busan' => <String, Object?>{
      'city': 'Busan',
      'forecast': 'Cloudy, 19°C',
    },
    _ => <String, Object?>{'city': city, 'forecast': 'Unknown'},
  };
}

/// Deterministic offline LLM for reproducible CI/CD evaluation without API keys.
class DeterministicWeatherLlm extends BaseLlm {
  /// Creates a deterministic weather LLM.
  DeterministicWeatherLlm({super.model = 'deterministic-weather-llm'});

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    // 1. If a `get_weather` tool response is already in history, produce final answer.
    for (final Content content in request.contents.reversed) {
      for (final Part part in content.parts) {
        final FunctionResponse? fnResponse = part.functionResponse;
        if (fnResponse != null && fnResponse.name == 'get_weather') {
          final Map<String, dynamic> responseMap = fnResponse.response;
          final String city = '${responseMap['city'] ?? 'Unknown'}';
          final String forecast = '${responseMap['forecast'] ?? 'Unknown'}';
          yield LlmResponse(
            content: Content.modelText(
              'The current weather in $city is $forecast.',
            ),
            usageMetadata: <String, Object?>{
              'prompt_token_count': 42,
              'candidates_token_count': 14,
              'total_token_count': 56,
            },
          );
          return;
        }
      }
    }

    // 2. Otherwise inspect the latest user message and decide whether to call `get_weather`.
    final String latestUserText = _extractLatestUserText(request.contents);
    final String lower = latestUserText.toLowerCase();
    final String? matchedCity = switch (lower) {
      _ when lower.contains('seoul') => 'Seoul',
      _ when lower.contains('tokyo') => 'Tokyo',
      _ when lower.contains('busan') => 'Busan',
      _ => null,
    };

    if (matchedCity != null) {
      yield LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'get_weather',
              args: <String, dynamic>{'city': matchedCity},
            ),
          ],
        ),
        usageMetadata: <String, Object?>{
          'prompt_token_count': 28,
          'candidates_token_count': 10,
          'total_token_count': 38,
        },
      );
      return;
    }

    // 3. Fallback greeting when no city is mentioned.
    yield LlmResponse(
      content: Content.modelText(
        'Hello! I am the Weather Assistant. Ask me about the weather in any city.',
      ),
      usageMetadata: <String, Object?>{
        'prompt_token_count': 20,
        'candidates_token_count': 16,
        'total_token_count': 36,
      },
    );
  }
}

String _extractLatestUserText(List<Content> contents) {
  for (final Content content in contents.reversed) {
    if (content.role == 'user') {
      final String text = content.parts
          .map((Part p) => p.text ?? '')
          .where((String t) => t.isNotEmpty)
          .join(' ');
      if (text.isNotEmpty) {
        return text;
      }
    }
  }
  return '';
}

/// Builds the Weather Assistant [Agent] configured with `get_weather`.
Agent buildWeatherAssistantAgent({Object? model}) {
  return Agent(
    name: 'weather_assistant',
    model: model ?? DeterministicWeatherLlm(),
    instruction:
        'You are the Weather Assistant. When the user asks about the weather '
        'in a city, call get_weather and reply concisely with the forecast. '
        'For general greetings, introduce yourself politely.',
    tools: <Object>[
      FunctionTool(
        name: 'get_weather',
        description: 'Get the current weather forecast for a given city.',
        func: getWeather,
        declaration: FunctionDeclaration(
          name: 'get_weather',
          description: 'Get the current weather forecast for a given city.',
          parameters: <String, Object?>{
            'type': 'OBJECT',
            'properties': <String, Object?>{
              'city': <String, Object?>{
                'type': 'STRING',
                'description': 'City name such as Seoul, Tokyo, or Busan.',
              },
            },
            'required': <String>['city'],
          },
        ),
      ),
    ],
  );
}

/// Custom metric that scores 1.0 when the response avoids apologies/refusals,
/// or 0.0 when it contains "sorry" or "cannot".
EvaluationResult noApologyResponseMetric(
  EvalMetricSpec evalMetric,
  List<Invocation> actualInvocations,
  List<Invocation>? expectedInvocations,
  ConversationScenario? conversationScenario,
) {
  if (actualInvocations.isEmpty) {
    return EvaluationResult(
      overallScore: 0.0,
      overallEvalStatus: EvalStatus.failed,
      perInvocationResults: const <PerInvocationResult>[],
    );
  }

  final List<PerInvocationResult> perInvocationResults =
      <PerInvocationResult>[];
  double totalScore = 0.0;

  for (int i = 0; i < actualInvocations.length; i += 1) {
    final Invocation actual = actualInvocations[i];
    final Invocation? expected =
        (expectedInvocations != null && i < expectedInvocations.length)
        ? expectedInvocations[i]
        : null;
    final String text = (getTextFromContent(actual.finalResponse) ?? '')
        .toLowerCase();
    final bool hasApology = text.contains('sorry') || text.contains('cannot');
    final double score = hasApology ? 0.0 : 1.0;
    totalScore += score;
    perInvocationResults.add(
      PerInvocationResult(
        actualInvocation: actual,
        expectedInvocation: expected,
        score: score,
        evalStatus: score >= 1.0 ? EvalStatus.passed : EvalStatus.failed,
      ),
    );
  }

  final double overallScore = totalScore / actualInvocations.length;
  return EvaluationResult(
    overallScore: overallScore,
    overallEvalStatus: overallScore >= 1.0
        ? EvalStatus.passed
        : EvalStatus.failed,
    perInvocationResults: perInvocationResults,
  );
}

/// Registers custom metrics used by `evals/test_config.json`.
void registerWeatherEvalCustomMetrics() {
  registerCustomMetricFunction(noApologyMetricPath, noApologyResponseMetric);
}
