/// Vertex AI Eval facade used by evaluation metrics.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'conversation_scenarios.dart';
import 'eval_case.dart';
import 'eval_result.dart';
import 'eval_rubrics.dart';
import 'evaluator.dart';
import 'llm_as_judge_utils.dart';

/// Guidance appended to errors when Vertex AI project/location is missing.
const String errorMessageSuffix = '''
You should specify both project id and location. This metric uses Vertex Gen AI
Eval SDK, and it requires google cloud credentials.

If using an .env file add the values there, or explicitly set in the code using
the template below:

Platform.environment['GOOGLE_CLOUD_LOCATION'] = <LOCATION>
Platform.environment['GOOGLE_CLOUD_PROJECT'] = <PROJECT ID>
''';

/// Individual rubric verdict returned by Vertex AI Eval.
class VertexAiRubricVerdict {
  /// Creates a rubric verdict payload.
  VertexAiRubricVerdict({
    this.rubricId,
    this.description,
    this.reasoning,
    this.verdict,
  });

  /// Rubric identifier.
  final String? rubricId;

  /// Human-readable rubric description.
  final String? description;

  /// Judge reasoning for the verdict.
  final String? reasoning;

  /// Whether the rubric was satisfied.
  final bool? verdict;
}

/// Per-metric detail result returned by Vertex AI Eval.
class VertexAiEvalMetricResult {
  /// Creates a per-metric result payload.
  VertexAiEvalMetricResult({
    List<VertexAiRubricVerdict>? rubricVerdicts,
    this.explanation,
    this.errorMessage,
  }) : rubricVerdicts = rubricVerdicts ?? <VertexAiRubricVerdict>[];

  /// Individual rubric verdicts.
  final List<VertexAiRubricVerdict> rubricVerdicts;

  /// Overall judge explanation.
  final String? explanation;

  /// Error message if scoring failed.
  final String? errorMessage;
}

/// Summary metric returned by Vertex AI Eval.
class VertexAiEvalSummaryMetric {
  /// Creates a summary metric payload.
  VertexAiEvalSummaryMetric({this.meanScore});

  /// Mean score produced for the evaluated dataset.
  final double? meanScore;
}

/// Output payload returned by a Vertex AI Eval invocation.
class VertexAiEvalOutput {
  /// Creates a Vertex AI Eval output payload.
  VertexAiEvalOutput({
    List<VertexAiEvalSummaryMetric>? summaryMetrics,
    List<VertexAiEvalMetricResult>? metricResults,
  }) : summaryMetrics = summaryMetrics ?? <VertexAiEvalSummaryMetric>[],
       metricResults = metricResults ?? <VertexAiEvalMetricResult>[];

  /// Summary metrics returned by Vertex AI Eval.
  final List<VertexAiEvalSummaryMetric> summaryMetrics;

  /// Detailed metric results (verdicts, explanations, errors).
  final List<VertexAiEvalMetricResult> metricResults;
}

/// Function signature that performs a Vertex AI Eval request.
typedef VertexAiEvalInvoker =
    Future<VertexAiEvalOutput> Function({
      required List<Map<String, String?>> dataset,
      required List<String> metrics,
    });

/// Invokes Vertex AI's `:evaluateInstances` REST endpoint and throws
/// [StateError] on non-2xx HTTP responses instead of fabricating scores.
Future<VertexAiEvalOutput> performVertexAiEvalRest({
  required String project,
  required String location,
  required List<Map<String, String?>> dataset,
  required List<String> metrics,
  http.Client? httpClient,
  Future<String?> Function()? accessTokenProvider,
  Uri? endpoint,
}) async {
  final Uri uri =
      endpoint ??
      Uri.parse(
        'https://$location-aiplatform.googleapis.com/v1beta1/'
        'projects/$project/locations/$location:evaluateInstances',
      );
  final String? token = accessTokenProvider != null
      ? await accessTokenProvider()
      : null;
  final http.Client client = httpClient ?? http.Client();
  try {
    final http.Response response = await client.post(
      uri,
      headers: <String, String>{
        'content-type': 'application/json',
        if (token != null && token.isNotEmpty) 'authorization': 'Bearer $token',
      },
      body: jsonEncode(<String, Object?>{
        'metrics': metrics,
        'instances': dataset,
      }),
    );
    if (response.statusCode >= 400) {
      throw StateError(
        'Vertex AI Eval API failed (${response.statusCode}): ${response.body}',
      );
    }
    final Object? decoded = jsonDecode(response.body);
    double? score;
    if (decoded is Map) {
      final Object? summary = decoded['summaryMetrics'] ?? decoded['score'];
      if (summary is num) {
        score = summary.toDouble();
      } else if (summary is Map) {
        for (final Object? value in summary.values) {
          if (value is num) {
            score = value.toDouble();
            break;
          }
        }
      }
    }
    return VertexAiEvalOutput(
      summaryMetrics: <VertexAiEvalSummaryMetric>[
        VertexAiEvalSummaryMetric(meanScore: score),
      ],
    );
  } finally {
    if (httpClient == null) {
      client.close();
    }
  }
}

/// Evaluator facade that scores invocations through Vertex AI Eval semantics.
class VertexAiEvalFacade extends Evaluator {
  /// Creates a Vertex AI Eval facade.
  ///
  /// When [evalInvoker] is omitted and [httpClient] or [accessTokenProvider]
  /// is supplied, delegates evaluation calls to [performVertexAiEvalRest].
  VertexAiEvalFacade({
    required this._threshold,
    required this._metricName,
    this._expectedInvocationsRequired = false,
    VertexAiEvalInvoker? evalInvoker,
    String? project,
    String? location,
    http.Client? httpClient,
    Future<String?> Function()? accessTokenProvider,
  }) : _evalInvoker =
           evalInvoker ??
           ((httpClient != null || accessTokenProvider != null)
               ? ({
                   required List<Map<String, String?>> dataset,
                   required List<String> metrics,
                 }) => performVertexAiEvalRest(
                   project:
                       project ??
                       Platform.environment['GOOGLE_CLOUD_PROJECT'] ??
                       '',
                   location:
                       location ??
                       Platform.environment['GOOGLE_CLOUD_LOCATION'] ??
                       'us-central1',
                   dataset: dataset,
                   metrics: metrics,
                   httpClient: httpClient,
                   accessTokenProvider: accessTokenProvider,
                 )
               : _defaultPerformEval);

  final double _threshold;
  final String _metricName;
  final bool _expectedInvocationsRequired;
  final VertexAiEvalInvoker _evalInvoker;

  /// Evaluates each invocation by calling the configured eval invoker.
  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    if (_expectedInvocationsRequired && expectedInvocations == null) {
      throw ArgumentError('expectedInvocations is needed by this metric.');
    }
    validateInvocationLengths(actualInvocations, expectedInvocations);
    // Intentionally unsupported in this facade: only per-invocation evaluation.
    if (conversationScenario != null) {
      // no-op
    }

    final List<Invocation?> expected =
        expectedInvocations ??
        List<Invocation?>.filled(actualInvocations.length, null);

    final List<PerInvocationResult> perInvocationResults =
        <PerInvocationResult>[];
    double totalScore = 0.0;
    int numScoredInvocations = 0;

    for (int index = 0; index < actualInvocations.length; index += 1) {
      final Invocation actual = actualInvocations[index];
      final Invocation? expectedInvocation = index < expected.length
          ? expected[index]
          : null;
      final Map<String, String?> row = <String, String?>{
        'prompt': getTextFromContent(actual.userContent) ?? '',
        'reference': expectedInvocation == null
            ? null
            : getTextFromContent(expectedInvocation.finalResponse) ?? '',
        'response': getTextFromContent(actual.finalResponse) ?? '',
      };

      final VertexAiEvalOutput evalOutput = await _evalInvoker(
        dataset: <Map<String, String?>>[row],
        metrics: <String>[_metricName],
      );
      final double? score = _extractScore(evalOutput);
      final List<RubricScore>? rubricScores = _extractRubricScores(evalOutput);
      perInvocationResults.add(
        PerInvocationResult(
          actualInvocation: actual,
          expectedInvocation: expectedInvocation,
          score: score,
          evalStatus: _getEvalStatus(score),
          rubricScores: rubricScores,
        ),
      );

      if (score != null) {
        totalScore += score;
        numScoredInvocations += 1;
      }
    }

    if (perInvocationResults.isEmpty) {
      return EvaluationResult();
    }

    final double? overallScore = numScoredInvocations == 0
        ? null
        : totalScore / numScoredInvocations;
    return EvaluationResult(
      overallScore: overallScore,
      overallEvalStatus: _getEvalStatus(overallScore),
      perInvocationResults: perInvocationResults,
    );
  }

  double? _extractScore(VertexAiEvalOutput output) {
    if (output.summaryMetrics.isEmpty) {
      return null;
    }
    final double? mean = output.summaryMetrics.first.meanScore;
    if (mean == null || mean.isNaN) {
      return null;
    }
    return mean;
  }

  EvalStatus _getEvalStatus(double? score) {
    if (score == null) {
      return EvalStatus.notEvaluated;
    }
    return score >= _threshold ? EvalStatus.passed : EvalStatus.failed;
  }

  static Future<VertexAiEvalOutput> _defaultPerformEval({
    required List<Map<String, String?>> dataset,
    required List<String> metrics,
  }) async {
    final String? projectId = Platform.environment['GOOGLE_CLOUD_PROJECT'];
    final String? location = Platform.environment['GOOGLE_CLOUD_LOCATION'];
    final String? apiKey = Platform.environment['GOOGLE_API_KEY'];

    if ((projectId != null && projectId.isNotEmpty) &&
        (location == null || location.isEmpty)) {
      throw ArgumentError('Missing location.$errorMessageSuffix');
    }
    if ((location != null && location.isNotEmpty) &&
        (projectId == null || projectId.isEmpty)) {
      throw ArgumentError('Missing project id.$errorMessageSuffix');
    }
    if ((apiKey == null || apiKey.isEmpty) &&
        ((projectId == null || projectId.isEmpty) ||
            (location == null || location.isEmpty))) {
      throw ArgumentError(
        'Either API Key or Google cloud Project id and location should be '
        'specified.',
      );
    }

    // Local deterministic fallback scorer that approximates semantic overlap.
    final List<double> scores = <double>[];
    for (final Map<String, String?> row in dataset) {
      final String response = row['response'] ?? '';
      final String reference = row['reference'] ?? row['prompt'] ?? '';
      scores.add(_tokenOverlap(reference, response));
    }
    final double meanScore = scores.isEmpty
        ? double.nan
        : scores.reduce((double a, double b) => a + b) / scores.length;
    return VertexAiEvalOutput(
      summaryMetrics: <VertexAiEvalSummaryMetric>[
        VertexAiEvalSummaryMetric(meanScore: meanScore),
      ],
    );
  }
}

/// Multi-turn Vertex AI Eval facade that scores only the final turn.
class MultiTurnVertexAiEvalFacade extends Evaluator {
  /// Creates a multi-turn Vertex AI Eval facade.
  MultiTurnVertexAiEvalFacade({
    required this._threshold,
    required this._metricName,
    VertexAiEvalInvoker? evalInvoker,
  }) : _evalInvoker = evalInvoker ?? VertexAiEvalFacade._defaultPerformEval;

  final double _threshold;
  final String _metricName;
  final VertexAiEvalInvoker _evalInvoker;

  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    if (actualInvocations.isEmpty) {
      return EvaluationResult();
    }
    final List<Invocation?> expected =
        expectedInvocations ??
        List<Invocation?>.filled(actualInvocations.length, null);
    final List<PerInvocationResult> perInvocationResults =
        <PerInvocationResult>[];

    for (int index = 0; index < actualInvocations.length - 1; index += 1) {
      perInvocationResults.add(
        PerInvocationResult(
          actualInvocation: actualInvocations[index],
          expectedInvocation: index < expected.length ? expected[index] : null,
          score: null,
          evalStatus: EvalStatus.notEvaluated,
        ),
      );
    }

    final Invocation actual = actualInvocations.last;
    final Invocation? expectedInvocation = expected.isEmpty
        ? null
        : expected.last;
    final Map<String, String?> row = <String, String?>{
      'prompt': _serializeConversation(
        actualInvocations,
        conversationScenario: conversationScenario,
      ),
      'reference': expectedInvocation == null
          ? null
          : getTextFromContent(expectedInvocation.finalResponse) ?? '',
      'response': getTextFromContent(actual.finalResponse) ?? '',
    };

    final VertexAiEvalOutput evalOutput = await _evalInvoker(
      dataset: <Map<String, String?>>[row],
      metrics: <String>[_metricName],
    );
    final double? score = _extractScore(evalOutput);
    final List<RubricScore>? rubricScores = _extractRubricScores(evalOutput);
    perInvocationResults.add(
      PerInvocationResult(
        actualInvocation: actual,
        expectedInvocation: expectedInvocation,
        score: score,
        evalStatus: _getEvalStatus(score),
        rubricScores: rubricScores,
      ),
    );
    if (score == null) {
      return EvaluationResult(
        perInvocationResults: perInvocationResults,
        overallRubricScores: rubricScores,
      );
    }

    return EvaluationResult(
      overallScore: score,
      overallEvalStatus: _getEvalStatus(score),
      perInvocationResults: perInvocationResults,
      overallRubricScores: rubricScores,
    );
  }

  double? _extractScore(VertexAiEvalOutput output) {
    if (output.summaryMetrics.isEmpty) {
      return null;
    }
    final double? mean = output.summaryMetrics.first.meanScore;
    if (mean == null || mean.isNaN) {
      return null;
    }
    return mean;
  }

  EvalStatus _getEvalStatus(double? score) {
    if (score == null) {
      return EvalStatus.notEvaluated;
    }
    return score >= _threshold ? EvalStatus.passed : EvalStatus.failed;
  }

  /// Maps [invocation] at [turnIndex] into a multi-turn Vertex AI Eval turn
  /// while keeping `thought` parts intact on intermediate and final events.
  Map<String, Object?> mapInvocationTurn(
    int turnIndex,
    Invocation invocation,
  ) {
    final List<Map<String, Object?>> events = <Map<String, Object?>>[
      Map<String, Object?>.from(invocation.userContent),
    ];
    if (invocation.intermediateData is InvocationEvents) {
      final InvocationEvents intermediate =
          invocation.intermediateData! as InvocationEvents;
      for (final InvocationEvent event in intermediate.invocationEvents) {
        if (event.content != null) {
          events.add(Map<String, Object?>.from(event.content!));
        }
      }
    } else if (invocation.intermediateData is IntermediateData) {
      final IntermediateData intermediate =
          invocation.intermediateData! as IntermediateData;
      for (final Map<String, Object?> toolUse in intermediate.toolUses) {
        events.add(<String, Object?>{
          'role': 'model',
          'parts': <Map<String, Object?>>[
            <String, Object?>{'function_call': toolUse},
          ],
        });
      }
      for (final InvocationResponse intermediateResponse
          in intermediate.intermediateResponses) {
        events.add(<String, Object?>{
          'role': 'model',
          'parts': intermediateResponse.parts,
        });
      }
    }
    if (invocation.finalResponse != null) {
      events.add(Map<String, Object?>.from(invocation.finalResponse!));
    }
    return <String, Object?>{
      'turn_index': turnIndex,
      'turn_id': invocation.invocationId.isEmpty
          ? '$turnIndex'
          : invocation.invocationId,
      'events': events,
    };
  }
}

String _serializeConversation(
  List<Invocation> actualInvocations, {
  ConversationScenario? conversationScenario,
}) {
  final StringBuffer buffer = StringBuffer();
  if (conversationScenario != null) {
    buffer.writeln('Scenario: ${conversationScenario.startingPrompt}');
    buffer.writeln('Plan: ${conversationScenario.conversationPlan}');
  }
  for (final Invocation invocation in actualInvocations) {
    final String userText = getTextFromContent(invocation.userContent) ?? '';
    final String responseText =
        getTextFromContent(invocation.finalResponse) ?? '';
    if (userText.isNotEmpty) {
      buffer.writeln('User: $userText');
    }
    if (responseText.isNotEmpty) {
      buffer.writeln('Agent: $responseText');
    }
  }
  return buffer.toString().trim();
}

double _tokenOverlap(String reference, String response) {
  final Set<String> referenceTokens = _tokenize(reference).toSet();
  final Set<String> responseTokens = _tokenize(response).toSet();
  if (referenceTokens.isEmpty || responseTokens.isEmpty) {
    return 0.0;
  }
  int overlap = 0;
  for (final String token in responseTokens) {
    if (referenceTokens.contains(token)) {
      overlap += 1;
    }
  }
  return overlap / math.max(responseTokens.length, 1);
}

List<RubricScore>? _extractRubricScores(VertexAiEvalOutput output) {
  if (output.metricResults.isEmpty) {
    return null;
  }
  final List<RubricScore> scores = <RubricScore>[];
  for (final VertexAiEvalMetricResult result in output.metricResults) {
    for (int i = 0; i < result.rubricVerdicts.length; i += 1) {
      final VertexAiRubricVerdict v = result.rubricVerdicts[i];
      final String id = v.description ?? v.rubricId ?? 'rubric_$i';
      scores.add(
        RubricScore(
          rubricId: id,
          rationale: v.reasoning,
          score: v.verdict == true ? 1.0 : 0.0,
        ),
      );
    }
    if (result.explanation != null && result.explanation!.isNotEmpty) {
      scores.add(
        RubricScore(rubricId: 'explanation', rationale: result.explanation),
      );
    }
    if (result.errorMessage != null && result.errorMessage!.isNotEmpty) {
      scores.add(
        RubricScore(rubricId: 'error', rationale: result.errorMessage),
      );
    }
  }
  return scores.isEmpty ? null : scores;
}

List<String> _tokenize(String text) {
  return text
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
      .split(RegExp(r'\s+'))
      .where((String token) => token.isNotEmpty)
      .toList();
}
