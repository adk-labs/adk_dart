/// ROUGE-based final response matching evaluators.
library;

import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'conversation_scenarios.dart';
import 'common.dart';
import 'eval_case.dart';
import 'eval_metrics.dart';
import 'eval_result.dart';
import 'evaluator.dart';

/// Evaluator that scores final responses with ROUGE-style matching.
class RougeEvaluator extends Evaluator {
  /// Creates a ROUGE evaluator using [_evalMetric].
  RougeEvaluator(this._evalMetric);

  final EvalMetricSpec _evalMetric;

  @override
  Future<EvaluationResult> evaluateInvocations({
    required List<Invocation> actualInvocations,
    List<Invocation>? expectedInvocations,
    ConversationScenario? conversationScenario,
  }) async {
    if (expectedInvocations == null) {
      throw ArgumentError('expectedInvocations is required for this metric.');
    }
    validateInvocationLengths(actualInvocations, expectedInvocations);
    final int count = actualInvocations.length;
    if (count == 0) {
      return EvaluationResult();
    }
    final double threshold = getMetricThreshold(_evalMetric);

    final List<PerInvocationResult> perInvocationResults =
        <PerInvocationResult>[];
    double totalScore = 0.0;
    for (int i = 0; i < count; i += 1) {
      final Invocation actual = actualInvocations[i];
      final Invocation expected = expectedInvocations[i];
      final String reference = _getTextFromContent(expected.finalResponse);
      final String response = _getTextFromContent(actual.finalResponse);
      final double score = _calculateRouge1FMeasure(
        candidate: response,
        reference: reference,
      );
        perInvocationResults.add(
        PerInvocationResult(
          actualInvocation: actual,
          expectedInvocation: expected,
          score: score,
          evalStatus: _getEvalStatus(score, threshold),
        ),
      );
      totalScore += score;
    }

    final double overallScore = totalScore / count;
    return EvaluationResult(
      overallScore: overallScore,
      overallEvalStatus: _getEvalStatus(overallScore, threshold),
      perInvocationResults: perInvocationResults,
    );
  }
}

String _getTextFromContent(EvalJsonMap? content) {
  if (content == null) {
    return '';
  }
  final List<Object?> parts = asObjectList(content['parts']);
  final List<String> texts = <String>[];
  for (final Object? part in parts) {
    final EvalJsonMap partMap = asEvalJson(part);
    if (partMap['thought'] == true) {
      continue;
    }
    final String? text = asNullableString(partMap['text']);
    if (text != null) {
      texts.add(text);
    }
  }
  return texts.join('\n');
}

EvalStatus _getEvalStatus(double score, double threshold) {
  return score >= threshold ? EvalStatus.passed : EvalStatus.failed;
}

double _calculateRouge1FMeasure({
  required String candidate,
  required String reference,
}) {
  final List<String> candidateTokens = _tokenize(candidate);
  final List<String> referenceTokens = _tokenize(reference);
  if (candidateTokens.isEmpty || referenceTokens.isEmpty) {
    return 0.0;
  }

  final Map<String, int> candidateCounts = _countTokens(candidateTokens);
  final Map<String, int> referenceCounts = _countTokens(referenceTokens);

  int overlap = 0;
  referenceCounts.forEach((String token, int refCount) {
    final int candCount = candidateCounts[token] ?? 0;
    overlap += candCount < refCount ? candCount : refCount;
  });

  final double precision = overlap / candidateTokens.length;
  final double recall = overlap / referenceTokens.length;
  if (precision + recall == 0) {
    return 0.0;
  }
  return 2 * precision * recall / (precision + recall);
}

final RegExp _combiningMarkPattern = RegExp(r'\p{M}', unicode: true);
final RegExp _wordCharPattern = RegExp(r'[\p{L}\p{N}\p{M}]', unicode: true);
final RegExp _asciiNonAlnumPattern = RegExp(r'[^a-z0-9]');
final RegExp _whitespacePattern = RegExp(r'\s+');

bool _isCjk(int code) {
  return (code >= 0x4E00 && code <= 0x9FFF) || // CJK Unified Ideographs
      (code >= 0x20000 && code <= 0x2A6DF) || // CJK Unified Ideographs Ext B
      (code >= 0x3040 && code <= 0x309F) || // Hiragana
      (code >= 0x30A0 && code <= 0x30FF) || // Katakana
      (code >= 0xAC00 && code <= 0xD7AF); // Hangul Syllables
}

bool _isNonSpacedScript(int code) {
  return (code >= 0x0E00 && code <= 0x0E7F) || // Thai
      (code >= 0x0E80 && code <= 0x0EFF) || // Lao
      (code >= 0x1780 && code <= 0x17FF) || // Khmer
      (code >= 0x1000 && code <= 0x109F); // Myanmar
}

bool _isVariationSelector(int code) {
  return (code >= 0xFE00 && code <= 0xFE0F) || // Variation Selectors
      (code >= 0xE0100 && code <= 0xE01EF); // Variation Selectors Supplement
}

bool _isCombiningMark(String char) => _combiningMarkPattern.hasMatch(char);

bool _isWordChar(int code, String char) {
  // Variation selectors are category Mn but only choose glyph presentation,
  // so they must not form or extend tokens on their own.
  if (_isVariationSelector(code)) {
    return false;
  }
  return _wordCharPattern.hasMatch(char);
}

bool _isAscii(String value) {
  for (final int unit in value.codeUnits) {
    if (unit > 0x7F) {
      return false;
    }
  }
  return true;
}

class _UnicodeAwareTokenizer {
  _UnicodeAwareTokenizer({this.useStemmer = true});

  final bool useStemmer;

  List<String> tokenize(String text) {
    final String normalized = unorm.nfkc(text).toLowerCase();
    final StringBuffer buffer = StringBuffer();
    int? lastRune;
    for (final int rune in normalized.runes) {
      if (_isVariationSelector(rune)) {
        continue;
      }
      final String char = String.fromCharCode(rune);
      if (!_isWordChar(rune, char)) {
        buffer.write(' ');
        lastRune = null;
      } else if (_isCombiningMark(char)) {
        // Combining mark (vowel/tone mark): attach directly to previous base
        // character. Drop orphaned marks (e.g. enclosing marks after symbols)
        // so distinct non-word symbols cannot match on a shared mark token.
        if (lastRune != null) {
          buffer.write(char);
        }
      } else if (_isCjk(rune)) {
        buffer.write(' ');
        buffer.write(char);
        buffer.write(' ');
        lastRune = null;
      } else if (_isNonSpacedScript(rune)) {
        // Base consonant: prepend a space to start a new grapheme cluster.
        buffer.write(' ');
        buffer.write(char);
        lastRune = rune;
      } else {
        if (lastRune != null && _isNonSpacedScript(lastRune)) {
          // A cluster only gets a space before it, so a letter or digit of
          // another script would otherwise join the cluster it follows.
          buffer.write(' ');
        }
        buffer.write(char);
        lastRune = rune;
      }
    }

    final List<String> words = buffer
        .toString()
        .split(_whitespacePattern)
        .where((String w) => w.isNotEmpty)
        .toList();
    final List<String> tokens = <String>[];
    for (final String word in words) {
      if (_isAscii(word)) {
        final List<String> asciiTokens = word
            .replaceAll(_asciiNonAlnumPattern, ' ')
            .split(_whitespacePattern)
            .where((String t) => t.isNotEmpty)
            .toList();
        for (final String token in asciiTokens) {
          tokens.add(useStemmer ? _porterStem(token) : token);
        }
      } else {
        tokens.add(word);
      }
    }
    return tokens;
  }
}

List<String> _tokenize(String value) {
  return _UnicodeAwareTokenizer(useStemmer: true).tokenize(value);
}

/// Standard Porter (1980) stemmer for lowercase ASCII words.
String _porterStem(String word) {
  if (word.length <= 2) {
    return word;
  }
  for (int i = 0; i < word.length; i += 1) {
    final int code = word.codeUnitAt(i);
    if (code < 0x61 || code > 0x7A) {
      return word;
    }
  }

  String stem = word;

  bool isConsonant(String s, int i) {
    final String ch = s[i];
    if (ch == 'a' || ch == 'e' || ch == 'i' || ch == 'o' || ch == 'u') {
      return false;
    }
    if (ch == 'y') {
      return i == 0 ? true : !isConsonant(s, i - 1);
    }
    return true;
  }

  int measure(String s) {
    int n = 0;
    int i = 0;
    final int len = s.length;
    while (i < len && isConsonant(s, i)) {
      i += 1;
    }
    while (i < len) {
      while (i < len && !isConsonant(s, i)) {
        i += 1;
      }
      if (i >= len) break;
      n += 1;
      while (i < len && isConsonant(s, i)) {
        i += 1;
      }
    }
    return n;
  }

  bool containsVowel(String s) {
    for (int i = 0; i < s.length; i += 1) {
      if (!isConsonant(s, i)) return true;
    }
    return false;
  }

  bool doubleConsonant(String s) {
    if (s.length < 2) return false;
    final int last = s.length - 1;
    return s[last] == s[last - 1] && isConsonant(s, last);
  }

  bool cvc(String s) {
    if (s.length < 3) return false;
    final int last = s.length - 1;
    if (!isConsonant(s, last) ||
        isConsonant(s, last - 1) ||
        !isConsonant(s, last - 2)) {
      return false;
    }
    final String ch = s[last];
    return ch != 'w' && ch != 'x' && ch != 'y';
  }

  // Step 1a
  if (stem.endsWith('sses')) {
    stem = stem.substring(0, stem.length - 2);
  } else if (stem.endsWith('ies')) {
    stem = stem.substring(0, stem.length - 2);
  } else if (!stem.endsWith('ss') && stem.endsWith('s')) {
    stem = stem.substring(0, stem.length - 1);
  }

  // Step 1b
  bool step1bExtra = false;
  if (stem.endsWith('eed')) {
    final String base = stem.substring(0, stem.length - 3);
    if (measure(base) > 0) {
      stem = stem.substring(0, stem.length - 1);
    }
  } else if (stem.endsWith('ed')) {
    final String base = stem.substring(0, stem.length - 2);
    if (containsVowel(base)) {
      stem = base;
      step1bExtra = true;
    }
  } else if (stem.endsWith('ing')) {
    final String base = stem.substring(0, stem.length - 3);
    if (containsVowel(base)) {
      stem = base;
      step1bExtra = true;
    }
  }

  if (step1bExtra) {
    if (stem.endsWith('at') || stem.endsWith('bl') || stem.endsWith('iz')) {
      stem = '${stem}e';
    } else if (doubleConsonant(stem) &&
        !stem.endsWith('l') &&
        !stem.endsWith('s') &&
        !stem.endsWith('z')) {
      stem = stem.substring(0, stem.length - 1);
    } else if (measure(stem) == 1 && cvc(stem)) {
      stem = '${stem}e';
    }
  }

  // Step 1c
  if (stem.endsWith('y')) {
    final String base = stem.substring(0, stem.length - 1);
    if (containsVowel(base)) {
      stem = '${base}i';
    }
  }

  // Step 2
  const List<(String, String)> step2Suffixes = <(String, String)>[
    ('ational', 'ate'),
    ('tional', 'tion'),
    ('enci', 'ence'),
    ('anci', 'ance'),
    ('izer', 'ize'),
    ('bli', 'ble'),
    ('alli', 'al'),
    ('entli', 'ent'),
    ('eli', 'e'),
    ('ousli', 'ous'),
    ('ization', 'ize'),
    ('ation', 'ate'),
    ('ator', 'ate'),
    ('alism', 'al'),
    ('iveness', 'ive'),
    ('fulness', 'ful'),
    ('ousness', 'ous'),
    ('aliti', 'al'),
    ('iviti', 'ive'),
    ('biliti', 'ble'),
    ('logi', 'log'),
  ];
  for (final (String suffix, String replacement) in step2Suffixes) {
    if (stem.endsWith(suffix)) {
      final String base = stem.substring(0, stem.length - suffix.length);
      if (measure(base) > 0) {
        stem = '$base$replacement';
      }
      break;
    }
  }

  // Step 3
  const List<(String, String)> step3Suffixes = <(String, String)>[
    ('icate', 'ic'),
    ('ative', ''),
    ('alize', 'al'),
    ('iciti', 'ic'),
    ('ical', 'ic'),
    ('ful', ''),
    ('ness', ''),
  ];
  for (final (String suffix, String replacement) in step3Suffixes) {
    if (stem.endsWith(suffix)) {
      final String base = stem.substring(0, stem.length - suffix.length);
      if (measure(base) > 0) {
        stem = '$base$replacement';
      }
      break;
    }
  }

  // Step 4
  const List<String> step4Suffixes = <String>[
    'al',
    'ance',
    'ence',
    'er',
    'ic',
    'able',
    'ible',
    'ant',
    'ement',
    'ment',
    'ent',
    'ion',
    'ou',
    'ism',
    'ate',
    'iti',
    'ous',
    'ive',
    'ize',
  ];
  for (final String suffix in step4Suffixes) {
    if (stem.endsWith(suffix)) {
      final String base = stem.substring(0, stem.length - suffix.length);
      if (measure(base) > 1) {
        if (suffix == 'ion') {
          if (base.endsWith('s') || base.endsWith('t')) {
            stem = base;
          }
        } else {
          stem = base;
        }
      }
      break;
    }
  }

  // Step 5a
  if (stem.endsWith('e')) {
    final String base = stem.substring(0, stem.length - 1);
    final int m = measure(base);
    if (m > 1 || (m == 1 && !cvc(base))) {
      stem = base;
    }
  }

  // Step 5b
  if (measure(stem) > 1 && doubleConsonant(stem) && stem.endsWith('l')) {
    stem = stem.substring(0, stem.length - 1);
  }

  return stem;
}

Map<String, int> _countTokens(List<String> tokens) {
  final Map<String, int> counts = <String, int>{};
  for (final String token in tokens) {
    counts[token] = (counts[token] ?? 0) + 1;
  }
  return counts;
}
