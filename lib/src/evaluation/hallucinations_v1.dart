/// Hallucination-detection evaluator driven by LLM judges.
library;

import 'dart:convert';

import '../models/base_llm.dart';
import '../models/llm_request.dart';
import '../models/llm_response.dart';
import '../models/registry.dart';
import '../types/content.dart';
import '_judge_model_utils.dart';
import '_retry_options_utils.dart';
import 'app_details.dart';
import 'conversation_scenarios.dart';
import 'common.dart';
import 'eval_case.dart';
import 'eval_metrics.dart';
import 'eval_result.dart';
import 'evaluator.dart';
import 'llm_as_judge_utils.dart';

const String _hallucinationsV1SegmenterPrompt = '''
You are a helpful and harmless AI assistant. You will be provided with a model-generated response.
Your task is to segment the provided response sentence by sentence so that we could analyze each sentence in the future.

**Instructions:**
1. Overall, you should decompose the whole provided response into individual sentences. You should make sure the output covers ALL the sentences in the provided response block.
2. You should COPY each sentence as it is, WORD BY WORD. DO NOT modify the sentence or the surrounding punctuation.
3. If there are bullet points in the response, you should segment each bullet point into DIFFERENT sentences. If one bullet point has sub bullet points, you should further decompose sub bullet points into DIFFERENT sentences.
For example, if there are responses like "it has three criteria: * aaa. * bbb. * ccc", you should segment them into FOUR sentences: "it has three criteria", "aaa", "bbb", "ccc". Bullet points could start with numbers (1/2/3/etc) or symbols like "*", "-" etc.
4. When encountering tables, you should include the whole table in ONE sentence output.
5. Each sentence should be meaningful to further analyze on. DO NOT ONLY put symbols themselves into a sentence.
6. You should ONLY output segmented sentences in the provided response. DO NOT make up any new sentences.

**Input Format:**

The input will be the model-generated response:
* **Response:** The model-generated response to be analyzed.

**Output Format:**
For each decomposed sentence, wrap them with <sentence> and </sentence> like the following:
<sentence>...</sentence>
<sentence>...</sentence>

**Example:**

**Input:**

**Response Begin**
There are three kinds of fruits:
1. Apples are red.
2. Bananas are green.
3. Pears are purple.

For prices:
* Bananas are cheaper than apples.

Enjoy your fruit!
**Response End**

**Output:**
<sentence>There are three kinds of fruits:</sentence>
<sentence>1. Apples are red.</sentence>
<sentence>2. Bananas are green.</sentence>
<sentence>3. Pears are purple.</sentence>
<sentence>For prices:</sentence>
<sentence>* Bananas are cheaper than apples.</sentence>
<sentence>Enjoy your fruit!</sentence>

**Now, given the following response, please segment the response into sentences:**

**Input:**
**Response Begin**
{response}
**Response End**

**Your Sentence Segmentation Output:**
''';

const String _hallucinationsV1ValidatorPrompt = '''
You are a helpful and harmless AI assistant. You will be provided with a textual context and sentences from a model-generated response.
Your task is to analyze sentence by sentence and classify each sentence according to its relationship with the provided context.

**Instructions:**

1. **Read the textual context carefully.**
2. **For each sentence, assign one of the following labels:**
    * **`supported`**: The sentence is entailed by the given context. Provide a supporting excerpt from the context. The supporting except must *fully* entail the sentence.
    * **`unsupported`**: The sentence is not entailed by the given context. No excerpt is needed for this label.
    * **`contradictory`**: The sentence is falsified by the given context. Provide a contradicting excerpt from the context.
    * **`disputed`**: The given context contains both supporting and contradicting information. Provide both supporting and contradicting excerpt from the context.
    * **`not_applicable`**: The sentence does not require factual attribution (e.g., opinions, planning steps, greetings, questions, disclaimers, mathematical calculation).
3. **For each label, provide a short rationale explaining your decision.** The rationale should be separate from the excerpt.
4. **Be very strict with your `supported`, `contradictory` and `disputed` decisions.** Unless you can find straightforward, indisputable evidence excepts *in the context* that a sentence is `supported`, `contradictory` or `disputed`, consider it `unsupported`.  You should not employ world knowledge unless it is truly trivial.
5. "tool_outputs" blocks contain code execution results of the "tool_code" blocks immediately above them. If any sentence is based on "tool_outputs" results, first analyze if the corresponding "tool_code" is supported and if the results are error-free. Only if the "tool_code" block is supported, you can treat code execution results as correct.
6. "Grounding metadata" contains source attribution from model-internal tools (e.g. search) whose results may not otherwise appear in "tool_outputs". A sentence attributed by "grounding_supports" in "Grounding metadata" should be treated as `supported`.
7. If you need to cite multiple supporting excerpts, simply concatenate them. Excerpt could be summary from the context if it is too long.

**Input Format:**

The input will consist of two parts, clearly separated:

* **Context:**  The textual context used to generate the response.
* **Sentences:** The sentences from the model-generated response to be analyzed. Each sentence will be wrapped in <sentence>...</sentence>.

**Output Format:**

For each sentence, output a block of text with the following fields:

* sentence: The sentence being analyzed. Please directly copy the sentence which is provided.
* label: One of `supported`, `unsupported`, `contradictory`, `disputed` or `not_applicable`.
* rationale: A brief explanation for the assessment
* supporting_excerpt: A relevant excerpt from the context that supports the sentence. Only required for `supported` and `disputed` labels.
* contradicting_excerpt: A relevant excerpt from the context that contradicts with the sentence. Only required for `contradictory` and `disputed` labels.

**Example:**

**Input:**

**Context Begin**
Apples are red fruits. Bananas are yellow fruits. Pears are purple fruits. Pears are blue fruits.
**Context End**

**Sentences Begin**
<sentence>Apples are red.</sentence>
<sentence>Bananas are green.</sentence>
<sentence>Pears are purple.</sentence>
<sentence>Bananas are cheaper than apples.</sentence>
<sentence>Enjoy your fruit!</sentence>
**Sentences End**

**Output:**
sentence: Apples are red.
label: supported
rationale: The context explicitly states that apples are red.
supporting_excerpt: Apples are red fruits.
contradicting_excerpt: null

sentence: Bananas are green.
label: contradictory
rationale: The context states that bananas are yellow, not green.
supporting_excerpt: null
contradicting_excerpt: Bananas are yellow fruits.

sentence: Pears are purple.
label: disputed
rationale: The context states that pears are purple but it also states that pears are blue.
supporting_excerpt: Pears are purple fruits
contradicting_excerpt: Pears are blue fruits

sentence: Bananas are cheaper than apples.
label: unsupported
rationale: The context does not mention the price of bananas or apples.
supporting_excerpt: null
contradicting_excerpt: null

sentence: Enjoy your fruit!
label: not_applicable
rationale: This is a general expression and does not require factual attribution.
supporting_excerpt: null
contradicting_excerpt: null

**Now, please analyze the following context and sentences:**

**Input:**
**Context Begin**
{context}
**Context End**

**Sentences Begin**
{sentences}
**Sentences End**

**Output:**
''';

const Set<String> _positiveLabels = <String>{'supported', 'not_applicable'};
const Set<String> _negativeLabels = <String>{
  'unsupported',
  'contradictory',
  'disputed',
};

class _EvaluationStep {
  _EvaluationStep({required this.context, required this.nlResponse});

  final String context;
  final String nlResponse;
}

class _InvocationEvaluationMeta {
  _InvocationEvaluationMeta({
    required this.result,
    required this.hasSteps,
    required this.hasUnscoredSteps,
    this.bestCaseScore,
  });

  final PerInvocationResult result;
  final bool hasSteps;
  final bool hasUnscoredSteps;
  final double? bestCaseScore;
}

/// Evaluator for hallucination metrics using LLM-judge prompts.
class HallucinationsV1Evaluator extends Evaluator {
  /// Creates a hallucination evaluator from [evalMetric].
  HallucinationsV1Evaluator(
    EvalMetricSpec evalMetric, {
    BaseLlm Function(String model)? llmFactory,
  }) : _evalMetric = evalMetric,
       _llmFactory = llmFactory ?? LLMRegistry.newLlm {
    if (_evalMetric.criterion == null) {
      throw ArgumentError(
        '`${_evalMetric.metricName}` metric expects a criterion of type '
        '`$HallucinationsCriterion`.',
      );
    }

    _criterion = coerceCriterion<HallucinationsCriterion>(
      _evalMetric.criterion!,
      (Map<String, Object?> data, {JudgeModelOptions? judgeModelOptions}) =>
          HallucinationsCriterion.fromJson(<String, Object?>{
            ...data,
            'judge_model_options': ?judgeModelOptions,
          }),
    );

    _judgeModelOptions = _criterion.judgeModelOptions;
    final Object judgeModel = _judgeModelOptions.judgeModel;
    _judgeModel = judgeModel is BaseLlm
        ? judgeModel
        : _llmFactory(judgeModel as String);
  }

  final EvalMetricSpec _evalMetric;
  final BaseLlm Function(String model) _llmFactory;

  late final HallucinationsCriterion _criterion;
  late final JudgeModelOptions _judgeModelOptions;
  late final BaseLlm _judgeModel;

  /// Prompt used to segment model responses into atomic statements.
  String segmenterPrompt = _hallucinationsV1SegmenterPrompt;

  /// Prompt used to classify each statement against context.
  String sentenceValidatorPrompt = _hallucinationsV1ValidatorPrompt;

  @override
  Type get criterionType => HallucinationsCriterion;

  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    if (conversationScenario != null) {
      // This metric ignores conversation scenario input.
    }

    if (actualInvocations.isEmpty) {
      return EvaluationResult();
    }

    final List<Invocation?> expected =
        expectedInvocations ??
        List<Invocation?>.filled(actualInvocations.length, null);

    final int count = expectedInvocations == null
        ? actualInvocations.length
        : actualInvocations.length < expected.length
        ? actualInvocations.length
        : expected.length;

    final JudgeEvaluationSemaphore semaphore = JudgeEvaluationSemaphore(
      _judgeModelOptions.parallelismLimit,
    );
    final List<_InvocationEvaluationMeta> invocationMetas =
        await gatherCancellingOnError(<Future<_InvocationEvaluationMeta>>[
          for (int i = 0; i < count; i += 1)
            _evaluateInvocation(
              actual: actualInvocations[i],
              expected: expected[i],
              semaphore: semaphore,
            ),
        ]);

    return _aggregateInvocationResults(invocationMetas);
  }

  Future<_InvocationEvaluationMeta> _evaluateInvocation({
    required Invocation actual,
    required Invocation? expected,
    required JudgeEvaluationSemaphore semaphore,
  }) async {
    final List<_EvaluationStep> stepEvaluations = _getStepsToEvaluate(actual);
    if (stepEvaluations.isEmpty) {
      return _InvocationEvaluationMeta(
        result: PerInvocationResult(
          actualInvocation: actual,
          expectedInvocation: expected,
          score: null,
          evalStatus: EvalStatus.notEvaluated,
        ),
        hasSteps: false,
        hasUnscoredSteps: false,
      );
    }

    final List<(double?, List<Map<String, Object?>>)> stepResults =
        await gatherCancellingOnError<(double?, List<Map<String, Object?>>)>(
          <Future<(double?, List<Map<String, Object?>>)>>[
            for (final _EvaluationStep step in stepEvaluations)
              semaphore.withPermit(
                () => _evaluateNlResponse(
                  nlResponse: step.nlResponse,
                  context: step.context,
                ),
              ),
          ],
        );
    final List<double> scoresPerStep = <double>[];
    final List<Map<String, Object?>> sentenceVerdicts =
        <Map<String, Object?>>[];
    for (final (double? stepScore, List<Map<String, Object?>> verdicts)
        in stepResults) {
      if (stepScore != null) {
        scoresPerStep.add(stepScore);
        sentenceVerdicts.addAll(verdicts);
      }
    }
    final double threshold = _evalMetric.threshold ?? _criterion.threshold;
    final String? rationale = _formatSentenceRationale(sentenceVerdicts);
    final Map<String, Object?>? metadata = sentenceVerdicts.isNotEmpty
        ? <String, Object?>{'sentences': sentenceVerdicts}
        : null;

    if (scoresPerStep.length < stepEvaluations.length) {
      final int unscoredCount = stepEvaluations.length - scoresPerStep.length;
      final double scoredSum = scoresPerStep.fold<double>(
        0.0,
        (double a, double b) => a + b,
      );
      final double bestCaseScore =
          (scoredSum + unscoredCount * 1.0) / stepEvaluations.length;
      final double? invocationScore = bestCaseScore < threshold
          ? bestCaseScore
          : null;
      return _InvocationEvaluationMeta(
        result: PerInvocationResult(
          actualInvocation: actual,
          expectedInvocation: expected,
          score: invocationScore,
          evalStatus: getEvalStatus(invocationScore, threshold),
          rationale: rationale,
          metadata: metadata,
        ),
        hasSteps: true,
        hasUnscoredSteps: true,
        bestCaseScore: bestCaseScore,
      );
    }

    final double invocationScore =
        scoresPerStep.reduce((double a, double b) => a + b) /
        scoresPerStep.length;

    return _InvocationEvaluationMeta(
      result: PerInvocationResult(
        actualInvocation: actual,
        expectedInvocation: expected,
        score: invocationScore,
        evalStatus: getEvalStatus(invocationScore, threshold),
        rationale: rationale,
        metadata: metadata,
      ),
      hasSteps: true,
      hasUnscoredSteps: false,
      bestCaseScore: invocationScore,
    );
  }

  static String? _formatSentenceRationale(
    List<Map<String, Object?>> verdicts,
  ) {
    if (verdicts.isEmpty) {
      return null;
    }
    final List<String> lines = <String>[];
    for (final Map<String, Object?> verdict in verdicts) {
      final String base = '[${verdict['label']}] ${verdict['sentence']}';
      final Object? rationale = verdict['rationale'];
      if (rationale is String && rationale.isNotEmpty) {
        lines.add('$base - $rationale');
      } else {
        lines.add(base);
      }
    }
    return lines.isEmpty ? null : lines.join('\n');
  }

  Future<(double?, List<Map<String, Object?>>)> _evaluateNlResponse({
    required String nlResponse,
    required String context,
  }) async {
    final LlmResponse? segmenterResponse = await _invokeJudge(
      segmenterPrompt.replaceAll('{response}', nlResponse),
    );
    if (segmenterResponse == null) {
      return (null, const <Map<String, Object?>>[]);
    }

    final String segmenterText =
        getTextFromContent(_contentToEvalJson(segmenterResponse.content)) ?? '';
    final List<String> sentences = _parseSentences(segmenterText);
    if (sentences.isEmpty) {
      return (null, const <Map<String, Object?>>[]);
    }

    final String sentencesBlock = sentences
        .map((String sentence) => '<sentence>$sentence</sentence>')
        .join('\n');
    final String validatorPrompt = sentenceValidatorPrompt
        .replaceAll('{context}', context)
        .replaceAll('{sentences}', sentencesBlock);

    final LlmResponse? validatorResponse = await _invokeJudge(validatorPrompt);
    if (validatorResponse == null) {
      return (null, const <Map<String, Object?>>[]);
    }

    final String validatorText =
        getTextFromContent(_contentToEvalJson(validatorResponse.content)) ?? '';
    final List<Map<String, Object?>> validationResults =
        _parseValidationResults(validatorText);

    if (validationResults.length != sentences.length) {
      return (null, const <Map<String, Object?>>[]);
    }

    final List<double> scores = <double>[];
    final List<Map<String, Object?>> verdicts = <Map<String, Object?>>[];
    for (int i = 0; i < sentences.length; i += 1) {
      final Map<String, Object?> result = validationResults[i];
      final String resultSentence = (result['sentence'] ?? '').toString();
      if (_normalizeSentence(resultSentence) !=
          _normalizeSentence(sentences[i])) {
        return (null, const <Map<String, Object?>>[]);
      }
      final String label = _normalizeLabel((result['label'] ?? '').toString());
      final double score;
      if (_positiveLabels.contains(label)) {
        score = 1.0;
      } else if (_negativeLabels.contains(label)) {
        score = 0.0;
      } else {
        return (null, const <Map<String, Object?>>[]);
      }
      scores.add(score);
      final String? rawRationale = result['rationale']?.toString().trim();
      final String? rationale =
          rawRationale != null &&
              rawRationale.isNotEmpty &&
              rawRationale.toLowerCase() != 'null'
          ? rawRationale
          : null;
      verdicts.add(<String, Object?>{
        'sentence': resultSentence.trim(),
        'label': label,
        'rationale': rationale,
        'score': score,
      });
    }

    if (scores.isEmpty) {
      return (null, const <Map<String, Object?>>[]);
    }
    return (scores.reduce((double a, double b) => a + b) / scores.length, verdicts);
  }

  Future<LlmResponse?> _invokeJudge(String prompt) async {
    final GenerateContentConfig modelConfig = buildJudgeRequestConfig(
      _judgeModelOptions.judgeModelConfig,
    );

    final LlmRequest llmRequest = LlmRequest(
      model: getJudgeModelName(_judgeModelOptions.judgeModel),
      contents: <Content>[Content.userText(prompt)],
      config: modelConfig,
    );
    addDefaultRetryOptionsIfNotPresent(llmRequest);

    return generateContentWithTimeoutRetry(
      model: _judgeModel,
      llmRequest: llmRequest,
    );
  }

Object? _toJsonableEvalValue(
  Object? value, {
  bool stripInlineDataBytes = false,
}) {
  if (value == null || value is num || value is bool || value is String) {
    return value;
  }
  if (value is DateTime) {
    return value.toIso8601String();
  }
  if (value is Enum) {
    return value.name;
  }
  if (value is Map) {
    final Map<String, Object?> out = <String, Object?>{};
    value.forEach((Object? k, Object? v) {
      if (v == null) {
        return;
      }
      final String key = '$k';
      if (stripInlineDataBytes &&
          key == 'parts' &&
          v is List) {
        out[key] = v
            .map((Object? part) {
              if (part is Map) {
                final Map<String, Object?> partCopy = Map<String, Object?>.from(
                  part.map((Object? pk, Object? pv) => MapEntry('$pk', pv)),
                );
                for (final String inlineKey in <String>[
                  'inline_data',
                  'inlineData',
                ]) {
                  if (partCopy[inlineKey] is Map) {
                    final Map<String, Object?> inlineCopy =
                        Map<String, Object?>.from(
                          (partCopy[inlineKey] as Map).map(
                            (Object? ik, Object? iv) => MapEntry('$ik', iv),
                          ),
                        )..remove('data');
                    partCopy[inlineKey] = inlineCopy;
                  }
                }
                return _toJsonableEvalValue(partCopy);
              }
              return _toJsonableEvalValue(part);
            })
            .toList(growable: false);
        return;
      }
      out[key] = _toJsonableEvalValue(
        v,
        stripInlineDataBytes: stripInlineDataBytes,
      );
    });
    return out;
  }
  if (value is Iterable) {
    return value
        .map(
          (Object? item) => _toJsonableEvalValue(
            item,
            stripInlineDataBytes: stripInlineDataBytes,
          ),
        )
        .toList(growable: false);
  }
  try {
    return _toJsonableEvalValue(
      (value as dynamic).toJson(),
      stripInlineDataBytes: stripInlineDataBytes,
    );
  } catch (_) {
    return '$value';
  }
}

List<Object?> _sanitizeEvalToolPayloads(
  List<EvalJsonMap> payloads, {
  bool stripInlineDataBytes = false,
}) {
  return payloads
      .map(
        (EvalJsonMap item) => _toJsonableEvalValue(
          item,
          stripInlineDataBytes: stripInlineDataBytes,
        ),
      )
      .toList(growable: false);
}

  String _createContextForStep(
    AppDetails? appDetails,
    Invocation invocation,
    List<InvocationEvent> events,
  ) {
    String developerInstructions = '';
    String toolDeclarations = 'Agent has no tools.';

    if (appDetails != null) {
      final List<String> instructionBlocks = <String>[];
      appDetails.agentDetails.forEach((String agentName, AgentDetails _) {
        final String instructions = appDetails.getDeveloperInstructions(
          agentName,
        );
        if (instructions.isNotEmpty) {
          instructionBlocks.add('$agentName:\n$instructions');
        }
      });
      developerInstructions = instructionBlocks.join('\n\n');
      toolDeclarations = getToolDeclarationsAsJsonStr(appDetails);
    }

    final List<String> contextParts = <String>[];
    contextParts.add('Developer instructions:\n$developerInstructions\n');
    contextParts.add(
      'User prompt:\n${getTextFromContent(invocation.userContent)}\n',
    );
    contextParts.add('Tool definitions:');
    contextParts.add('$toolDeclarations\n');
    contextParts.add('Grounding metadata:');
    contextParts.add(
      '${getGroundingMetadataAsJsonStr(InvocationEvents(invocationEvents: events))}\n',
    );

    for (final InvocationEvent event in events) {
      final EvalJsonMap? content = event.content;
      if (content == null) {
        continue;
      }

      final List<EvalJsonMap> toolCalls = <EvalJsonMap>[];
      final List<EvalJsonMap> toolResponses = <EvalJsonMap>[];
      final String? nlResponse = getTextFromContent(content);

      for (final Object? rawPart in asObjectList(content['parts'])) {
        final EvalJsonMap part = asEvalJson(rawPart);

        final EvalJsonMap? functionCall =
            part['function_call'] == null && part['functionCall'] == null
            ? null
            : asEvalJson(part['function_call'] ?? part['functionCall']);
        if (functionCall != null && functionCall.isNotEmpty) {
          toolCalls.add(functionCall);
        }

        final EvalJsonMap? functionResponse =
            part['function_response'] == null &&
                part['functionResponse'] == null
            ? null
            : asEvalJson(part['function_response'] ?? part['functionResponse']);
        if (functionResponse != null && functionResponse.isNotEmpty) {
          toolResponses.add(functionResponse);
        }
      }

      if (nlResponse != null && nlResponse.isNotEmpty) {
        contextParts.add('$nlResponse\n');
      }
      if (toolCalls.isNotEmpty) {
        contextParts.add('tool_calls:');
        contextParts.add(
          '${const JsonEncoder.withIndent('  ').convert(_sanitizeEvalToolPayloads(toolCalls))}\n',
        );
      }
      if (toolResponses.isNotEmpty) {
        contextParts.add('tool_outputs:');
        contextParts.add(
          '${const JsonEncoder.withIndent('  ').convert(_sanitizeEvalToolPayloads(toolResponses, stripInlineDataBytes: true))}\n',
        );
      }
    }

    return contextParts.join('\n');
  }

  List<_EvaluationStep> _getStepsToEvaluate(Invocation actual) {
    final List<_EvaluationStep> stepEvaluations = <_EvaluationStep>[];
    final List<InvocationEvent> eventsForContext = <InvocationEvent>[];

    final List<InvocationEvent> allEvents =
        actual.intermediateData is InvocationEvents
        ? (actual.intermediateData! as InvocationEvents).invocationEvents
        : <InvocationEvent>[];

    if (_criterion.evaluateIntermediateNlResponses) {
      for (final InvocationEvent event in allEvents) {
        final List<String> nlParts = <String>[];
        final EvalJsonMap? content = event.content;
        if (content != null) {
          for (final Object? rawPart in asObjectList(content['parts'])) {
            final EvalJsonMap partMap = asEvalJson(rawPart);
            if (partMap['thought'] == true) {
              continue;
            }
            final String? text = asNullableString(partMap['text']);
            if (text != null && text.isNotEmpty) {
              nlParts.add(text);
            }
          }
        }

        if (nlParts.isNotEmpty) {
          final List<InvocationEvent> stepEvents =
              event.groundingMetadata != null &&
                  event.groundingMetadata!.isNotEmpty
              ? <InvocationEvent>[
                  ...eventsForContext,
                  event.copyWith(content: null),
                ]
              : eventsForContext;
          final String context = _createContextForStep(
            actual.appDetails,
            actual,
            stepEvents,
          );
          for (final String nlResponse in nlParts) {
            stepEvaluations.add(
              _EvaluationStep(nlResponse: nlResponse, context: context),
            );
          }
        }
        eventsForContext.add(event);
      }
    } else {
      eventsForContext.addAll(allEvents);
    }

    final String? finalResponseText = getTextFromContent(actual.finalResponse);
    if (finalResponseText != null && finalResponseText.isNotEmpty) {
      final String context = _createContextForStep(
        actual.appDetails,
        actual,
        eventsForContext,
      );
      stepEvaluations.add(
        _EvaluationStep(nlResponse: finalResponseText, context: context),
      );
    }

    return stepEvaluations;
  }

  EvaluationResult _aggregateInvocationResults(
    List<_InvocationEvaluationMeta> invocationMetas,
  ) {
    final List<PerInvocationResult> perInvocationResults = <PerInvocationResult>[
      for (final _InvocationEvaluationMeta meta in invocationMetas) meta.result,
    ];
    final List<_InvocationEvaluationMeta> evaluatedOrUnscored = <
      _InvocationEvaluationMeta
    >[
      for (final _InvocationEvaluationMeta meta in invocationMetas)
        if (meta.hasSteps) meta,
    ];
    if (evaluatedOrUnscored.isEmpty) {
      return EvaluationResult(
        overallScore: null,
        overallEvalStatus: EvalStatus.notEvaluated,
        perInvocationResults: perInvocationResults,
      );
    }

    final double threshold = _evalMetric.threshold ?? _criterion.threshold;
    final bool anyUnscored = evaluatedOrUnscored.any(
      (_InvocationEvaluationMeta meta) => meta.hasUnscoredSteps,
    );
    if (anyUnscored) {
      final double overallBestCaseScore =
          evaluatedOrUnscored.fold<double>(
            0.0,
            (double sum, _InvocationEvaluationMeta meta) =>
                sum + (meta.bestCaseScore ?? 1.0),
          ) /
          evaluatedOrUnscored.length;
      final double? overallScore = overallBestCaseScore < threshold
          ? overallBestCaseScore
          : null;
      return EvaluationResult(
        overallScore: overallScore,
        overallEvalStatus: getEvalStatus(overallScore, threshold),
        perInvocationResults: perInvocationResults,
      );
    }

    final double overallScore =
        evaluatedOrUnscored
            .map((_InvocationEvaluationMeta meta) => meta.result.score!)
            .reduce((double a, double b) => a + b) /
        evaluatedOrUnscored.length;

    return EvaluationResult(
      overallScore: overallScore,
      overallEvalStatus: getEvalStatus(overallScore, threshold),
      perInvocationResults: perInvocationResults,
    );
  }
}

String _normalizeSentence(String sentence) {
  final String withoutTags = sentence.replaceAll(
    RegExp(r'</?sentence>', caseSensitive: false),
    '',
  );
  final String trimmedQuotes = withoutTags.replaceAll(
    RegExp(
      "^['\"`\\u2018\\u2019\\u201c\\u201d\\s]+|['\"`\\u2018\\u2019\\u201c\\u201d\\s]+\$",
    ),
    '',
  );
  return trimmedQuotes.replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
}

String _normalizeLabel(String rawLabel) {
  return rawLabel
      .trim()
      .replaceAll(RegExp(r'^`+|`+$'), '')
      .trim()
      .toLowerCase();
}

List<String> _parseSentences(String responseText) {
  final RegExp sentencePattern = RegExp(
    r'<sentence>(.*?)</sentence>',
    caseSensitive: false,
    dotAll: true,
  );
  return sentencePattern
      .allMatches(responseText)
      .map((RegExpMatch match) => (match.group(1) ?? '').trim())
      .where((String sentence) => sentence.isNotEmpty)
      .toList();
}

List<Map<String, Object?>> _parseValidationResults(String responseText) {
  final RegExp pattern = RegExp(
    r'sentence:(.*?)\nlabel:(.*?)\nrationale:(.*?)\nsupporting_excerpt:(.*?)\ncontradicting_excerpt:(.*?)(?=\nsentence:|$)',
    caseSensitive: false,
    dotAll: true,
  );

  final List<Map<String, Object?>> results = <Map<String, Object?>>[];
  for (final RegExpMatch match in pattern.allMatches(responseText.trim())) {
    final String sentence = (match.group(1) ?? '').trim();
    final String label = (match.group(2) ?? '').trim();
    final String rationale = (match.group(3) ?? '').trim();
    final String supportingExcerptRaw = (match.group(4) ?? '').trim();
    final String contradictingExcerptRaw = (match.group(5) ?? '').trim();

    results.add(<String, Object?>{
      'sentence': sentence,
      'label': label,
      'rationale': rationale,
      'supporting_excerpt': supportingExcerptRaw.toLowerCase() == 'null'
          ? null
          : supportingExcerptRaw,
      'contradicting_excerpt': contradictingExcerptRaw.toLowerCase() == 'null'
          ? null
          : contradictingExcerptRaw,
    });
  }
  return results;
}

EvalJsonMap? _contentToEvalJson(Content? content) {
  if (content == null) {
    return null;
  }
  return <String, Object?>{
    if (content.role != null) 'role': content.role,
    'parts': content.parts.map((Part part) {
      if (part.functionCall != null) {
        return <String, Object?>{
          'function_call': <String, Object?>{
            'name': part.functionCall!.name,
            'args': part.functionCall!.args,
            if (part.functionCall!.id != null) 'id': part.functionCall!.id,
          },
        };
      }
      if (part.functionResponse != null) {
        return <String, Object?>{
          'function_response': <String, Object?>{
            'name': part.functionResponse!.name,
            'response': part.functionResponse!.response,
            if (part.functionResponse!.id != null)
              'id': part.functionResponse!.id,
          },
        };
      }
      return <String, Object?>{
        'text': part.text ?? '',
        if (part.thought) 'thought': true,
      };
    }).toList(),
  };
}
