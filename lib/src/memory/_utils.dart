/// Shared helpers for memory service serialization, Unicode tokenization, and formatting.
library;

/// The ISO-8601 timestamp string converted from UNIX seconds [timestamp].
String formatTimestamp(num timestamp) {
  final int milliseconds = (timestamp * 1000).round();
  return DateTime.fromMillisecondsSinceEpoch(milliseconds).toIso8601String();
}

final RegExp _letterOrDigitCharRegex = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _markCharRegex = RegExp(r'\p{M}', unicode: true);

/// Whether [str] contains only 7-bit ASCII code units.
bool isAsciiString(String str) {
  for (int i = 0; i < str.length; i += 1) {
    if (str.codeUnitAt(i) > 127) {
      return false;
    }
  }
  return true;
}

/// Whether [rune] is ASCII word-like or in a Latin Unicode script block.
bool isLatinRune(int rune) {
  if (rune < 0x80) {
    return (rune >= 0x30 && rune <= 0x39) ||
        (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A) ||
        rune == 0x5F;
  }
  if ((rune >= 0x00C0 && rune <= 0x00D6) ||
      (rune >= 0x00D8 && rune <= 0x00F6) ||
      (rune >= 0x00F8 && rune <= 0x024F)) {
    return true;
  }
  if ((rune >= 0x1D00 && rune <= 0x1D25) ||
      (rune >= 0x1D6B && rune <= 0x1D77) ||
      (rune >= 0x1D79 && rune <= 0x1D9A) ||
      (rune >= 0x1E00 && rune <= 0x1EFF) ||
      rune == 0x2071 ||
      rune == 0x207F ||
      (rune >= 0x2090 && rune <= 0x209C) ||
      (rune >= 0x2C60 && rune <= 0x2C7F) ||
      (rune >= 0xA720 && rune <= 0xA7FF) ||
      (rune >= 0xAB30 && rune <= 0xAB65) ||
      (rune >= 0xFB00 && rune <= 0xFB06)) {
    return true;
  }
  return false;
}

/// Whether [rune] is a Unicode combining mark (category `M*`).
bool isCombiningMarkRune(int rune) {
  if (rune < 0x0300) {
    return false;
  }
  return _markCharRegex.hasMatch(String.fromCharCode(rune));
}

bool _isAlphaOrDigitRune(int rune) {
  if (rune < 0x80) {
    return (rune >= 0x30 && rune <= 0x39) ||
        (rune >= 0x41 && rune <= 0x5A) ||
        (rune >= 0x61 && rune <= 0x7A);
  }
  if (rune < 0xA0) {
    return false;
  }
  return _letterOrDigitCharRegex.hasMatch(String.fromCharCode(rune));
}

/// Extracts word tokens from [text], keeping combining marks attached to their
/// base characters and dropping leading orphan marks (such as `U+FE0F`).
List<String> extractWordTokens(String text, {String extraChars = ''}) {
  if (text.isEmpty) {
    return const <String>[];
  }
  final Set<int> extraRunes = extraChars.isEmpty
      ? const <int>{}
      : extraChars.runes.toSet();
  final List<String> tokens = <String>[];
  final StringBuffer current = StringBuffer();
  for (final int rune in text.runes) {
    if (_isAlphaOrDigitRune(rune) ||
        rune == 0x5F ||
        extraRunes.contains(rune)) {
      current.writeCharCode(rune);
    } else if (isCombiningMarkRune(rune)) {
      if (current.isNotEmpty) {
        current.writeCharCode(rune);
      }
    } else if (current.isNotEmpty) {
      tokens.add(current.toString());
      current.clear();
    }
  }
  if (current.isNotEmpty) {
    tokens.add(current.toString());
  }
  return tokens;
}

/// Splits [word] into Latin and non-Latin runs while keeping combining marks
/// attached to the preceding script run and dropping leading orphan marks.
List<String> splitScriptRuns(String word) {
  if (word.isEmpty) {
    return const <String>[];
  }
  if (isAsciiString(word)) {
    return <String>[word];
  }

  final List<int> runes = word.runes.toList(growable: false);
  int start = 0;
  while (start < runes.length && isCombiningMarkRune(runes[start])) {
    start += 1;
  }
  if (start >= runes.length) {
    return const <String>[];
  }

  final List<String> runs = <String>[];
  int runStart = start;
  bool currentIsLatin = isLatinRune(runes[start]);
  for (int i = start + 1; i < runes.length; i += 1) {
    final int rune = runes[i];
    if (!isCombiningMarkRune(rune)) {
      final bool runeIsLatin = isLatinRune(rune);
      if (runeIsLatin != currentIsLatin) {
        runs.add(String.fromCharCodes(runes.sublist(runStart, i)));
        runStart = i;
        currentIsLatin = runeIsLatin;
      }
    }
  }
  runs.add(String.fromCharCodes(runes.sublist(runStart)));
  return runs;
}
