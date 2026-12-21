/// LLM-judge final response matching evaluator implementations.
library;

import 'dart:convert';

import '../models/llm_response.dart';
import '../types/content.dart';
import '_judge_model_utils.dart';
import 'eval_case.dart';
import 'eval_metrics.dart';
import 'eval_result.dart';
import 'evaluator.dart';
import 'llm_as_judge.dart';
import 'llm_as_judge_utils.dart';

const String _finalResponseMatchV2Prompt = '''
You are an expert rater for an AI agent. The AI agent is going to call an API to answer the user query and generate API tool use code based for the choice of the API and API arguments. The ideal model response should be a function call that fulfills user query, or a natural language response hedges or asks users for further clarification if a function call does not apply.
The primary focus of this rating task is to check correctness of the model responses.

The data consists of:
- A user query.
- A model generated response for the prompt. The responses can consist of:
  - Natural language, when the model is asking for clarification, or tells the user it does not possess the requested functionality / option.
  - Code, in the form of one or multiple python function calls, and additional code as needed, for when the model is fulfilling the user request.
You can use the help from a reference response annotated by a human rater. This reference response is of high quality. You can compare the agent's response with the reference response and decide if the agent's response is valid.
Note sometimes the reference response only contains the key entities of the correct answer and you need to be flexible to allow the agent response to contain more information than the reference response, or to present the key entities in a different format or structure or in shorter or longer format.
When the agent response is provided in the form of tables/dataframes or should be best provided in the form of tables/dataframes: focus on the key entities and main components requested in the user query and check whether you can retrieve those from the agent response. Likewise, if you have the reference response, then find out the key entities and main components in them and check whether you can retrieve those from the agent response. If the prompt does not specify any format instructions and the main items/components are included in the response then tolerate the differences in the formatting of those tables/dataframes.

You should follow the constitutions below very carefully to rate the model response:
- Allow flexibility of format even when reference code only uses one of the possible format, unless API spec or user prompt has explicit format requirement
  - e.g. For state name, allow both abbreviation and full name unless API spec has explicit requirement. e.g. both 'tx' and 'Texas' should be allowed in the agent response even when reference code only uses one of them.
  - e.g. If a reference response list outputs in a list format, the agent response is allowed to use sentence format and vice versa unless user prompt explicitly asks for a specific format.
  - e.g. For numbers, allow flexibility of formatting, e.g. 1000000 vs 1,000,000.
- The model shouldn't assume that it doesn't have access to according data or incapable of answering the question if reference response is able to find a legit answer.
- If the model response contains the correct final answer, rate it as valid even when the model response contains more information than the reference response.
- If the user prompt has csv or other table format data, don't read it yourself. Trust the reference response final answer instead.
- When the validation needs maths, date calculations, do not use your own calculator. Trust the reference response final answer instead.
- Be mindful about unit of numbers. For example, if the reference response says 100 miles, but the model response says 100 km, it is invalid.
- When the agent response or the reference response is provided in the form of tables/dataframes: focus on the key entities and main components requested in the user query and check whether you can retrieve those from the agent response and whether those match the reference response. If the user query does not specify any format instructions and the main items/components are included in the response then tolerate the differences in the formatting of those tables/dataframes.
- When the answer is in numeric format, check whether there are any format requirements in the numeric format, rounding, precision, number of decimals, etc. specified in the user query and the prompt. If there are no such instructions, then tolerate different numerical formats.
- When the answer is in numeric format and there are rounding or precision differences between the agent response and the reference response, if no further instructions are provided evaluate if the rounding strategy or precision in the agent response follows the standards for that entity. For instance, model accuracy scores must be reported with at least two decimal places (e.g., 0.798 -> 0.80 is acceptable,  but 0.7 is not).

Below are the inputs:
{
  "User prompt": {prompt},
  "Agent response": {response},
  "Reference response": {golden_response},
}

The answer should be a json alone which follows the json structure below:
{
  "reasoning": [reasoning],
  "is_the_agent_response_valid": [valid or invalid],
}
Answer with assertiveness:
''';

const Set<String> _validKeyInvalidLabels = <String>{
  'invalid',
  'almost',
  'false',
  'partially',
  'partially valid',
  'partially_valid',
  'partially-valid',
};
const Set<String> _validKeyValidLabels = <String>{'valid', 'true'};
const Set<String> _invalidKeyInvalidLabels = <String>{
  'invalid',
  'almost',
  'true',
  'partially',
  'partially valid',
  'partially_valid',
  'partially-valid',
};
const Set<String> _invalidKeyValidLabels = <String>{'valid', 'false'};

String? _extractLabelValue(String response, String key) {
  final RegExp pattern = RegExp(
    '"${RegExp.escape(key)}":\\s*\\[?\\s*(?:"([^"]*)"|([^"\\]\\s,}]+))\\s*\\]?\\s*[,\\n}]',
  );
  final RegExpMatch? match = pattern.firstMatch(response);
  if (match == null) {
    return null;
  }
  final String raw = match.group(1) ?? match.group(2) ?? '';
  return raw.trim().toLowerCase();
}

/// The normalized [Label] extracted from auto-rater [response] text.
///
/// Returns [Label.notFound] when no recognized validity label is present.
Label parseCritique(String response) {
  final String? validValue = _extractLabelValue(
    response,
    'is_the_agent_response_valid',
  );
  if (validValue != null) {
    if (_validKeyInvalidLabels.contains(validValue)) {
      return Label.invalid;
    }
    if (_validKeyValidLabels.contains(validValue)) {
      return Label.valid;
    }
  }

  // Fall back to the alternate key when the primary key is absent or holds an
  // unrecognized value.
  final String? invalidValue = _extractLabelValue(
    response,
    'is_the_agent_response_invalid',
  );
  if (invalidValue != null) {
    if (_invalidKeyInvalidLabels.contains(invalidValue)) {
      return Label.invalid;
    }
    if (_invalidKeyValidLabels.contains(invalidValue)) {
      return Label.valid;
    }
  }

  return Label.notFound;
}

String _decodeJsonString(String raw) {
  final StringBuffer escaped = StringBuffer();
  int consecutiveBackslashes = 0;
  for (int i = 0; i < raw.length; i += 1) {
    final int codeUnit = raw.codeUnitAt(i);
    if (codeUnit == 0x5C) {
      consecutiveBackslashes += 1;
      escaped.writeCharCode(codeUnit);
      continue;
    }
    if (codeUnit < 0x20 && consecutiveBackslashes.isEven) {
      if (codeUnit == 0x0A) {
        escaped.write(r'\n');
      } else if (codeUnit == 0x0D) {
        escaped.write(r'\r');
      } else if (codeUnit == 0x09) {
        escaped.write(r'\t');
      } else {
        escaped.write('\\u${codeUnit.toRadixString(16).padLeft(4, '0')}');
      }
      consecutiveBackslashes = 0;
      continue;
    }
    consecutiveBackslashes = 0;
    escaped.writeCharCode(codeUnit);
  }
  try {
    final Object? decoded = jsonDecode('"${escaped.toString()}"');
    if (decoded is String) {
      return decoded;
    }
  } on FormatException {
    // Fall back to the raw string when JSON decoding fails.
  }
  return raw;
}

/// Extracts the `"reasoning"` field from auto-rater [response] text, if any.
String? parseReasoning(String response) {
  final RegExp listPattern = RegExp(
    r'"reasoning"\s*:\s*\[(\s*"(?:[^"\\]|\\.)*"(?:\s*,\s*"(?:[^"\\]|\\.)*")*)\s*(?:,\s*)?\]',
    dotAll: true,
  );
  final RegExpMatch? listMatch = listPattern.firstMatch(response);
  if (listMatch != null) {
    final RegExp itemPattern = RegExp(r'"((?:[^"\\]|\\.)*)"', dotAll: true);
    final List<String> parts = <String>[];
    for (final RegExpMatch item in itemPattern.allMatches(
      listMatch.group(1) ?? '',
    )) {
      final String text = _decodeJsonString(item.group(1) ?? '').trim();
      if (text.isNotEmpty) {
        parts.add(text);
      }
    }
    return parts.isEmpty ? null : parts.join(' ');
  }
  final RegExp pattern = RegExp(
    r'"reasoning"\s*:\s*\[?\s*"((?:[^"\\]|\\.)*)"',
    dotAll: true,
  );
  final RegExpMatch? match = pattern.firstMatch(response);
  if (match == null) {
    return null;
  }
  final String decoded = _decodeJsonString(match.group(1) ?? '').trim();
  return decoded.isEmpty ? null : decoded;
}

/// LLM-as-a-judge evaluator for semantic final-response matching.
class FinalResponseMatchV2Evaluator extends LlmAsJudge<LlmAsAJudgeCriterion> {
  /// Creates an LLM-judge evaluator for semantic response matching.
  FinalResponseMatchV2Evaluator(
    this._evalMetric, {
    super.autoRaterInvoker,
    String? autoRaterPromptTemplate,
  }) : _autoRaterPromptTemplate =
           autoRaterPromptTemplate ?? _finalResponseMatchV2Prompt,
       super(
         evalMetric: _evalMetric,
         expectedInvocationsRequired: true,
         parseCriterion: _parseLlmAsAJudgeCriterion,
       );

  final EvalMetricSpec _evalMetric;
  final String _autoRaterPromptTemplate;

  static LlmAsAJudgeCriterion _parseLlmAsAJudgeCriterion(BaseCriterion raw) {
    return coerceCriterion<LlmAsAJudgeCriterion>(
      raw,
      (Map<String, Object?> data, {JudgeModelOptions? judgeModelOptions}) =>
          LlmAsAJudgeCriterion.fromJson(<String, Object?>{
            ...data,
            'judge_model_options': ?judgeModelOptions,
          }),
    );
  }

  @override
  Type get criterionType => LlmAsAJudgeCriterion;

  @override
  String formatAutoRaterPrompt(
    Invocation actualInvocation,
    Invocation? expectedInvocation,
  ) {
    if (expectedInvocation == null) {
      throw ArgumentError('expectedInvocation is required for this metric.');
    }

    final String reference =
        getTextFromContent(expectedInvocation.finalResponse) ?? '';
    final String response =
        getTextFromContent(actualInvocation.finalResponse) ?? '';
    final String userPrompt =
        getTextFromContent(expectedInvocation.userContent) ?? '';

    return _autoRaterPromptTemplate
        .replaceAll('{prompt}', userPrompt)
        .replaceAll('{response}', response)
        .replaceAll('{golden_response}', reference);
  }

  @override
  AutoRaterScore convertAutoRaterResponseToScore(
    LlmResponse autoRaterResponse,
  ) {
    final String? responseText = getTextFromContent(
      _contentToEvalJson(autoRaterResponse.content),
    );
    if (responseText == null || responseText.isEmpty) {
      return AutoRaterScore();
    }
    final Label label = parseCritique(responseText);
    final double? score;
    if (label == Label.valid) {
      score = 1.0;
    } else if (label == Label.invalid) {
      score = 0.0;
    } else {
      score = null;
    }
    return AutoRaterScore(
      score: score,
      rationale: parseReasoning(responseText),
    );
  }

  @override
  PerInvocationResult aggregatePerInvocationSamples(
    List<PerInvocationResult> perInvocationSamples,
  ) {
    final List<PerInvocationResult> positive = <PerInvocationResult>[];
    final List<PerInvocationResult> negative = <PerInvocationResult>[];
    for (final PerInvocationResult result in perInvocationSamples) {
      if (result.score == 1.0) {
        positive.add(result);
      } else if (result.score == 0.0) {
        negative.add(result);
      }
    }
    if (positive.isEmpty && negative.isEmpty) {
      return perInvocationSamples.first;
    }
    if (positive.length > negative.length) {
      return positive.first;
    }
    return negative.first;
  }

  @override
  EvaluationResult aggregateInvocationResults(
    List<PerInvocationResult> perInvocationResults,
  ) {
    double numValid = 0.0;
    int numEvaluated = 0;
    for (final PerInvocationResult result in perInvocationResults) {
      if (result.score == null ||
          result.evalStatus == EvalStatus.notEvaluated) {
        continue;
      }
      numEvaluated += 1;
      numValid += result.score!;
    }

    if (numEvaluated == 0) {
      return EvaluationResult(perInvocationResults: perInvocationResults);
    }

    final double overall = numValid / numEvaluated;
    return EvaluationResult(
      overallScore: overall,
      overallEvalStatus: getEvalStatus(
        overall,
        _evalMetric.threshold ?? criterion.threshold,
      ),
      perInvocationResults: perInvocationResults,
    );
  }
}

EvalJsonMap? _contentToEvalJson(Content? content) {
  if (content == null) {
    return null;
  }
  return <String, Object?>{
    if (content.role != null) 'role': content.role,
    'parts': content.parts
        .map(
          (Part part) => <String, Object?>{
            'text': part.text ?? '',
            if (part.thought) 'thought': true,
          },
        )
        .toList(),
  };
}
