/// Plugin that clips oversized tool outputs before they enter LLM context.
library;

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

import '../platform/uuid.dart';
import '../tools/base_tool.dart';
import '../tools/computer_use/computer_use_tool.dart';
import '../tools/tool_context.dart';
import '../types/content.dart';
import 'base_plugin.dart';

/// Default maximum serialized JSON character budget for a tool response.
const int defaultToolOutputMaxChars = 20000;

/// Default maximum UTF-8 byte size for full unclipped tool output artifacts.
const int defaultToolOutputMaxArtifactBytes = 20 * 1024 * 1024; // 20 MB

const int _maxFilenameToolChars = 64;
const int _maxFilenameSuffixChars = 48;
const String _loadArtifactsToolName = 'load_artifacts';
const List<String> _preservedStatusKeys = <String>[
  'status',
  'error',
  'error_message',
  'isError',
];
final RegExp _safeFilenameRe = RegExp(r'[^A-Za-z0-9_.-]+');
final RegExp _leadingTrailingUnderscoresRe = RegExp(r'^_+|_+$');

/// Clipping strategy applied to oversized strings and lists.
enum ToolOutputClippingStrategy {
  /// Keeps the beginning of the text or list.
  head('head'),

  /// Keeps the end of the text or list.
  tail('tail'),

  /// Keeps both ends and clips the middle.
  headTail('head_tail');

  /// Creates a clipping strategy with its canonical [value] string.
  const ToolOutputClippingStrategy(this.value);

  /// Canonical wire/configuration name (`head`, `tail`, or `head_tail`).
  final String value;
}

bool _isMediaPart(Object? value) {
  return value is Part && (value.inlineData != null || value.fileData != null);
}

bool _isTextPart(Object? value) {
  return value is Part && !_isMediaPart(value) && value.text != null;
}

bool _isComputerUseTool(BaseTool tool) {
  return tool is ComputerUseTool;
}

bool _containsMediaPart(Object? value) {
  if (_isMediaPart(value)) {
    return true;
  }
  if (value is List) {
    return value.any(_isMediaPart);
  }
  if (value is Map) {
    return value.values.any(_isMediaPart);
  }
  return false;
}

(List<Object?>, List<Part>) _hoistNestedMediaFromSequence(List<Object?> seq) {
  if (!seq.any(
    (Object? item) => (item is Map || item is List) && _containsMediaPart(item),
  )) {
    return (const <Object?>[], const <Part>[]);
  }

  final List<Object?> cleaned = <Object?>[];
  final List<Part> hoisted = <Part>[];
  for (final Object? item in seq) {
    if (_isMediaPart(item)) {
      hoisted.add(item as Part);
    } else if (item is Map) {
      final Map<Object?, Object?> keptMap = <Object?, Object?>{};
      item.forEach((Object? k, Object? v) {
        if (_isMediaPart(v)) {
          hoisted.add(v as Part);
        } else {
          keptMap[k] = v;
        }
      });
      if (keptMap.isNotEmpty || item.isEmpty) {
        cleaned.add(keptMap);
      }
    } else if (item is List) {
      final List<Object?> keptSub = <Object?>[];
      for (final Object? sub in item) {
        if (_isMediaPart(sub)) {
          hoisted.add(sub as Part);
        } else {
          keptSub.add(sub);
        }
      }
      if (keptSub.isNotEmpty || item.isEmpty) {
        cleaned.add(keptSub);
      }
    } else {
      cleaned.add(item);
    }
  }
  return (cleaned, hoisted);
}

List<Part> _extractMediaPartsShallow(Map<Object?, Object?> value) {
  final List<Part> parts = <Part>[];
  for (final Object? val in value.values) {
    if (_isMediaPart(val)) {
      parts.add(val as Part);
    } else if (val is List) {
      for (final Object? item in val) {
        if (_isMediaPart(item)) {
          parts.add(item as Part);
        }
      }
    } else if (val is Map) {
      for (final Object? nested in val.values) {
        if (_isMediaPart(nested)) {
          parts.add(nested as Part);
        }
      }
    }
  }
  return parts;
}

Object? _stripParts(Object? value) {
  if (_isMediaPart(value)) {
    return '';
  }
  if (_isTextPart(value)) {
    return (value as Part).text;
  }
  if (value is double && !value.isFinite) {
    return value.toString();
  }
  if (value is List) {
    return <Object?>[
      for (final Object? item in value)
        if (!_isMediaPart(item)) _stripParts(item),
    ];
  }
  if (value is Map) {
    final Map<String, Object?> out = <String, Object?>{};
    value.forEach((Object? k, Object? v) {
      if (!_isMediaPart(v)) {
        out['$k'] = _stripParts(v);
      }
    });
    return out;
  }
  return value;
}

Object? _prepareForArtifact(Object? value) {
  if (_isMediaPart(value)) {
    final Part part = value as Part;
    if (part.inlineData != null) {
      final InlineData inlineData = part.inlineData!;
      return <String, Object?>{
        '_part_type': 'inline_data',
        'mime_type': inlineData.mimeType,
        'size_bytes': inlineData.data.length,
      };
    }
    final FileData fileData = part.fileData!;
    return <String, Object?>{
      '_part_type': 'file_data',
      'file_uri': fileData.fileUri,
      'mime_type': fileData.mimeType,
    };
  }
  if (_isTextPart(value)) {
    return (value as Part).text;
  }
  if (value is double && !value.isFinite) {
    return value.toString();
  }
  if (value is List) {
    return <Object?>[
      for (final Object? item in value) _prepareForArtifact(item),
    ];
  }
  if (value is Map) {
    final Map<String, Object?> out = <String, Object?>{};
    value.forEach((Object? k, Object? v) {
      out['$k'] = _prepareForArtifact(v);
    });
    return out;
  }
  return value;
}

Object? _jsonFallback(Object? object) => object.toString();

String _serializeJson(Object? value) {
  return jsonEncode(_stripParts(value), toEncodable: _jsonFallback);
}

String _serializeForArtifact(Object? value) {
  return jsonEncode(_prepareForArtifact(value), toEncodable: _jsonFallback);
}

int _measuredJsonLen(Object? value) {
  if (_isMediaPart(value)) {
    return 0;
  }
  return _serializeJson(value).length;
}

/// Returns the compact serialized JSON length if `<= limit`, else `null`.
///
/// Dart's [jsonEncode] emits compact separators (`,` and `:`, each width 1).
int? _boundedJsonLen(Object? value, int limit) {
  if (_isMediaPart(value)) {
    return 0;
  }
  if (_isTextPart(value)) {
    final String text = (value as Part).text!;
    if (text.length + 2 > limit) {
      return null;
    }
    final int fullLen = _serializeJson(text).length;
    return fullLen <= limit ? fullLen : null;
  }
  if (value is String) {
    if (value.length + 2 > limit) {
      return null;
    }
    final int fullLen = _serializeJson(value).length;
    return fullLen <= limit ? fullLen : null;
  }
  if (value is List) {
    int total = 2; // "[]"
    if (total > limit) {
      return null;
    }
    int nonMediaSeen = 0;
    for (final Object? item in value) {
      if (_isMediaPart(item)) {
        continue;
      }
      final int sep = nonMediaSeen > 0 ? 1 : 0; // ","
      if (total + sep > limit) {
        return null;
      }
      final int? itemLen = _boundedJsonLen(item, limit - total - sep);
      if (itemLen == null) {
        return null;
      }
      total += sep + itemLen;
      nonMediaSeen += 1;
    }
    return total;
  }
  if (value is Map) {
    int total = 2; // "{}"
    if (total > limit) {
      return null;
    }
    int nonMediaSeen = 0;
    for (final MapEntry<Object?, Object?> entry in value.entries) {
      if (_isMediaPart(entry.value)) {
        continue;
      }
      final int sep = nonMediaSeen > 0 ? 1 : 0; // ","
      final int keyOverhead = jsonEncode('${entry.key}').length + 1; // "k":
      if (total + sep + keyOverhead > limit) {
        return null;
      }
      final int? valLen = _boundedJsonLen(
        entry.value,
        limit - total - sep - keyOverhead,
      );
      if (valLen == null) {
        return null;
      }
      total += sep + keyOverhead + valLen;
      nonMediaSeen += 1;
    }
    return total;
  }
  final int fullLen = _serializeJson(value).length;
  return fullLen <= limit ? fullLen : null;
}

bool _exceedsBudget(Object? value, int maxChars) {
  return _boundedJsonLen(value, maxChars) == null;
}

bool _isHighSurrogate(int codeUnit) => codeUnit >= 0xD800 && codeUnit <= 0xDBFF;
bool _isLowSurrogate(int codeUnit) => codeUnit >= 0xDC00 && codeUnit <= 0xDFFF;

String _safePrefix(String text, int length) {
  if (length <= 0) {
    return '';
  }
  if (length >= text.length) {
    return text;
  }
  int end = length;
  if (_isHighSurrogate(text.codeUnitAt(end - 1)) &&
      _isLowSurrogate(text.codeUnitAt(end))) {
    end -= 1;
  }
  return text.substring(0, end);
}

String _safeSuffix(String text, int length) {
  if (length <= 0) {
    return '';
  }
  if (length >= text.length) {
    return text;
  }
  int start = text.length - length;
  if (_isLowSurrogate(text.codeUnitAt(start)) &&
      _isHighSurrogate(text.codeUnitAt(start - 1))) {
    start += 1;
  }
  return text.substring(start);
}

String _sliceRaw(
  String text,
  int keep,
  ToolOutputClippingStrategy strategy,
  double headRatio,
) {
  if (keep <= 0) {
    return '';
  }
  if (keep >= text.length) {
    return text;
  }
  if (strategy == ToolOutputClippingStrategy.head) {
    return _safePrefix(text, keep);
  }
  if (strategy == ToolOutputClippingStrategy.tail) {
    return _safeSuffix(text, keep);
  }
  if (keep == 1) {
    return _safePrefix(text, 1);
  }
  final int headLen = math.max(1, math.min(keep - 1, (keep * headRatio).toInt()));
  final int tailLen = keep - headLen;
  return '${_safePrefix(text, headLen)}${_safeSuffix(text, tailLen)}';
}

String _formatWithMarker(
  String text,
  int keep,
  ToolOutputClippingStrategy strategy,
  double headRatio,
) {
  final int origLen = text.length;
  final int dropped = origLen - keep;
  final String marker = '... [clipped $dropped chars; original $origLen chars] ...';
  if (keep <= 0) {
    return marker;
  }
  if (strategy == ToolOutputClippingStrategy.head) {
    return '${_safePrefix(text, keep)}$marker';
  }
  if (strategy == ToolOutputClippingStrategy.tail) {
    return '$marker${_safeSuffix(text, keep)}';
  }
  if (keep == 1) {
    return '${_safePrefix(text, 1)}$marker';
  }
  final int headLen = math.max(1, math.min(keep - 1, (keep * headRatio).toInt()));
  final int tailLen = keep - headLen;
  return '${_safePrefix(text, headLen)}$marker${_safeSuffix(text, tailLen)}';
}

String _clipJsonString(
  String text,
  int maxChars,
  ToolOutputClippingStrategy strategy,
  double headRatio,
) {
  if (text.length + 2 <= maxChars && _serializeJson(text).length <= maxChars) {
    return text;
  }

  final String emptyMarker = _formatWithMarker(text, 0, strategy, headRatio);
  if (_serializeJson(emptyMarker).length <= maxChars) {
    int lo = 0;
    int hi = math.min(text.length - 1, math.max(0, maxChars - 2));
    String best = emptyMarker;
    while (lo <= hi) {
      final int mid = (lo + hi) ~/ 2;
      final String candidate = _formatWithMarker(text, mid, strategy, headRatio);
      if (_serializeJson(candidate).length <= maxChars) {
        best = candidate;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }

  // Tiny budget where even the marker alone cannot fit: binary-search raw slice.
  int lo = 0;
  int hi = math.min(text.length, math.max(0, maxChars - 2));
  String best = '';
  while (lo <= hi) {
    final int mid = (lo + hi) ~/ 2;
    final String candidate = _sliceRaw(text, mid, strategy, headRatio);
    if (_serializeJson(candidate).length <= maxChars) {
      best = candidate;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  return best;
}

List<Object?> _clipList(
  List<Object?> items,
  int maxChars,
  ToolOutputClippingStrategy strategy,
  double headRatio,
) {
  if (items.isEmpty || !_exceedsBudget(items, maxChars)) {
    return List<Object?>.from(items);
  }

  final int origCount = items.length;
  final int nonMediaTotal = items.where((Object? x) => !_isMediaPart(x)).length;
  final bool hasMedia = nonMediaTotal < origCount;
  final int perItemCap = nonMediaTotal <= 1
      ? math.max(1, maxChars - 2)
      : math.max(1, maxChars ~/ 2);

  String marker(int dropped) =>
      '... [clipped $dropped items; original $origCount items] ...';

  (Object?, int, int) prepareItem(Object? rawItem) {
    if (_isMediaPart(rawItem)) {
      return (rawItem, 0, 0);
    }
    final Object? clippedItem = _clipValue(
      rawItem,
      perItemCap,
      strategy,
      headRatio,
    );
    return (clippedItem, _measuredJsonLen(clippedItem), 1);
  }

  int projectedLen(int payloadSum, int textElemCount, int dropped) {
    final int totalElements = textElemCount + (dropped > 0 ? 1 : 0);
    final int sepOverhead = math.max(0, totalElements - 1); // "," width 1
    final int markerLen = dropped > 0
        ? _serializeJson(marker(dropped)).length
        : 0;
    return 2 + payloadSum + markerLen + sepOverhead;
  }

  if (strategy == ToolOutputClippingStrategy.head) {
    final List<Object?> kept = <Object?>[];
    int payloadSum = 0;
    int textCount = 0;
    for (final Object? rawItem in items) {
      final (Object? item, int itemLen, int isText) = prepareItem(rawItem);
      final int dropped = nonMediaTotal - (textCount + isText);
      if (projectedLen(payloadSum + itemLen, textCount + isText, dropped) >
          maxChars) {
        break;
      }
      kept.add(item);
      payloadSum += itemLen;
      textCount += isText;
    }
    final List<Object?> rescuedMedia = hasMedia
        ? <Object?>[
            for (int i = kept.length; i < origCount; i++)
              if (_isMediaPart(items[i])) items[i],
          ]
        : const <Object?>[];
    final int dropped = nonMediaTotal - textCount;
    return <Object?>[
      ...kept,
      if (dropped > 0) marker(dropped),
      ...rescuedMedia,
    ];
  }

  if (strategy == ToolOutputClippingStrategy.tail) {
    final List<Object?> keptRev = <Object?>[];
    int payloadSum = 0;
    int textCount = 0;
    for (int i = origCount - 1; i >= 0; i--) {
      final (Object? item, int itemLen, int isText) = prepareItem(items[i]);
      final int dropped = nonMediaTotal - (textCount + isText);
      if (projectedLen(payloadSum + itemLen, textCount + isText, dropped) >
          maxChars) {
        break;
      }
      keptRev.add(item);
      payloadSum += itemLen;
      textCount += isText;
    }
    final List<Object?> kept = keptRev.reversed.toList();
    final List<Object?> rescuedMedia = hasMedia
        ? <Object?>[
            for (int i = 0; i < origCount - kept.length; i++)
              if (_isMediaPart(items[i])) items[i],
          ]
        : const <Object?>[];
    final int dropped = nonMediaTotal - textCount;
    return <Object?>[
      ...rescuedMedia,
      if (dropped > 0) marker(dropped),
      ...kept,
    ];
  }

  // head_tail: lazily visit items from front and back according to headRatio.
  final List<Object?> head = <Object?>[];
  final List<Object?> tail = <Object?>[];
  int payloadSum = 0;
  int textCount = 0;
  int left = 0;
  int right = origCount - 1;
  (int, Object?, int, int)? cachedLeft;
  (int, Object?, int, int)? cachedRight;

  bool tryTakeLeft() {
    if (cachedLeft == null || cachedLeft!.$1 != left) {
      final (Object? lItem, int lLen, int lText) = prepareItem(items[left]);
      cachedLeft = (left, lItem, lLen, lText);
    }
    final (_, Object? lItem, int lLen, int lText) = cachedLeft!;
    final int dropped = nonMediaTotal - (textCount + lText);
    if (projectedLen(payloadSum + lLen, textCount + lText, dropped) <=
        maxChars) {
      head.add(lItem);
      payloadSum += lLen;
      textCount += lText;
      left += 1;
      return true;
    }
    return false;
  }

  bool tryTakeRight() {
    if (cachedRight == null || cachedRight!.$1 != right) {
      final (Object? rItem, int rLen, int rText) = prepareItem(items[right]);
      cachedRight = (right, rItem, rLen, rText);
    }
    final (_, Object? rItem, int rLen, int rText) = cachedRight!;
    final int dropped = nonMediaTotal - (textCount + rText);
    if (projectedLen(payloadSum + rLen, textCount + rText, dropped) <=
        maxChars) {
      tail.add(rItem);
      payloadSum += rLen;
      textCount += rText;
      right -= 1;
      return true;
    }
    return false;
  }

  while (left <= right) {
    final int totalKept = head.length + tail.length;
    final bool wantHead = totalKept == 0 || (head.length / totalKept) < headRatio;
    if (wantHead) {
      if (tryTakeLeft() || tryTakeRight()) {
        continue;
      }
    } else {
      if (tryTakeRight() || tryTakeLeft()) {
        continue;
      }
    }
    break;
  }

  final List<Object?> reversedTail = tail.reversed.toList();
  final List<Object?> rescuedMedia = hasMedia && left <= right
      ? <Object?>[
          for (int i = left; i <= right; i++)
            if (_isMediaPart(items[i])) items[i],
        ]
      : const <Object?>[];
  final int dropped = nonMediaTotal - textCount;
  if (dropped <= 0) {
    return <Object?>[...head, ...rescuedMedia, ...reversedTail];
  }
  return <Object?>[...head, marker(dropped), ...rescuedMedia, ...reversedTail];
}

Object? _clipValue(
  Object? value,
  int maxChars,
  ToolOutputClippingStrategy strategy,
  double headRatio,
) {
  if (_isMediaPart(value)) {
    return value;
  }
  if (_isTextPart(value)) {
    final String clippedText = _clipJsonString(
      (value as Part).text!,
      maxChars,
      strategy,
      headRatio,
    );
    return Part.text(clippedText);
  }
  if (value is String) {
    return _clipJsonString(value, maxChars, strategy, headRatio);
  }
  if (value is List) {
    return _clipList(value, maxChars, strategy, headRatio);
  }
  if (value is Map) {
    if (value.isEmpty || !_exceedsBudget(value, maxChars)) {
      return Map<String, dynamic>.from(
        value.map<String, dynamic>(
          (Object? k, Object? v) => MapEntry<String, dynamic>('$k', v),
        ),
      );
    }
    final Map<Object?, Object?> clipped = <Object?, Object?>{};
    final List<Object?> nonMediaKeys = <Object?>[];
    value.forEach((Object? k, Object? v) {
      if (_isMediaPart(v)) {
        clipped[k] = v;
      } else {
        nonMediaKeys.add(k);
      }
    });
    final Map<Object?, int> itemSizes = <Object?, int>{};
    for (final Object? k in nonMediaKeys) {
      final int? bounded = _boundedJsonLen(value[k], maxChars);
      itemSizes[k] = bounded ?? maxChars + 1;
    }
    int smallOverhead = 2; // "{}"
    for (int i = 0; i < nonMediaKeys.length; i++) {
      final Object? k = nonMediaKeys[i];
      smallOverhead += jsonEncode('$k').length + 1; // "k":
      if (i > 0) {
        smallOverhead += 1; // ","
      }
    }
    int remaining = math.max(1, maxChars - smallOverhead);
    final List<Object?> sortedKeys = List<Object?>.from(nonMediaKeys)
      ..sort((Object? a, Object? b) => itemSizes[a]!.compareTo(itemSizes[b]!));
    for (int idx = 0; idx < sortedKeys.length; idx++) {
      final Object? key = sortedKeys[idx];
      final int keysLeft = sortedKeys.length - idx;
      final int fairShare = math.max(1, remaining ~/ keysLeft);
      if (itemSizes[key]! <= fairShare) {
        clipped[key] = value[key];
        remaining = math.max(1, remaining - itemSizes[key]!);
      } else {
        final Object? clippedVal = _clipValue(
          value[key],
          fairShare,
          strategy,
          headRatio,
        );
        clipped[key] = clippedVal;
        remaining = math.max(1, remaining - _measuredJsonLen(clippedVal));
      }
    }
    // Preserve original key ordering.
    return <String, dynamic>{
      for (final Object? k in value.keys) '$k': clipped[k],
    };
  }
  return value;
}

String _sanitizeFilenamePart(String raw, int maxLen) {
  final String cleaned = raw
      .replaceAll(_safeFilenameRe, '_')
      .replaceAll(_leadingTrailingUnderscoresRe, '');
  final String base = cleaned.isEmpty ? 'tool' : cleaned;
  if (base.length <= maxLen) {
    return base;
  }
  final String digest = sha256.convert(utf8.encode(raw)).toString().substring(0, 8);
  final int keep = math.max(1, maxLen - digest.length - 1);
  return '${base.substring(0, keep)}_$digest';
}

/// A plugin that clips oversized tool outputs before they enter LLM context.
///
/// Unlike session-level event compaction (which summarizes older turns using an
/// LLM call) or `ContextFilterPlugin` (which drops entire older invocations),
/// this plugin operates inline in [afterToolCallback] to cap each individual
/// tool response before it is persisted to session events or sent to the next
/// model turn.
///
/// When a tool result is within [maxChars], the plugin returns `null` so the
/// original result passes through untouched and downstream callbacks are not
/// short-circuited.
///
/// When [saveToArtifact] is `true`, the full unclipped JSON payload (up to
/// [maxArtifactBytes]) is saved via [ToolContext.saveArtifact] before clipping,
/// and the saved artifact filename is attached to the clipped response.
///
/// Note: Returning a clipped map from [afterToolCallback] short-circuits not
/// only later plugins, but also every agent-level `afterToolCallback`
/// regardless of plugin registration order. Register this plugin *after*
/// plugins that need to inspect unclipped tool results (such as
/// `ReflectAndRetryToolPlugin`).
class ToolOutputClippingPlugin extends BasePlugin {
  /// Creates a tool output clipping plugin.
  ///
  /// Throws [ArgumentError] if [maxChars] `<= 0`, [maxArtifactBytes] `<= 0`,
  /// or [headRatio] is not strictly between `0` and `1`.
  ToolOutputClippingPlugin({
    this.maxChars = defaultToolOutputMaxChars,
    this.strategy = ToolOutputClippingStrategy.headTail,
    this.headRatio = 0.5,
    Iterable<String>? toolNames,
    Iterable<String>? excludedToolNames,
    this.saveToArtifact = false,
    this.maxArtifactBytes = defaultToolOutputMaxArtifactBytes,
    super.name = 'tool_output_clipping_plugin',
  }) : _toolNames = toolNames != null ? Set<String>.unmodifiable(toolNames) : null,
       _excludedToolNames = Set<String>.unmodifiable(<String>{
         ...?excludedToolNames,
         if (saveToArtifact &&
             (toolNames == null || !toolNames.contains(_loadArtifactsToolName)))
           _loadArtifactsToolName,
       }) {
    if (maxChars <= 0) {
      throw ArgumentError.value(maxChars, 'maxChars', 'must be positive.');
    }
    if (maxArtifactBytes != null && maxArtifactBytes! <= 0) {
      throw ArgumentError.value(
        maxArtifactBytes,
        'maxArtifactBytes',
        'must be positive.',
      );
    }
    if (!(headRatio > 0.0 && headRatio < 1.0)) {
      throw ArgumentError.value(
        headRatio,
        'headRatio',
        'must be strictly between 0 and 1.',
      );
    }
  }

  /// Maximum serialized JSON character budget before clipping triggers.
  final int maxChars;

  /// Clipping strategy used for oversized text and lists.
  final ToolOutputClippingStrategy strategy;

  /// Fraction of kept characters allocated to the head for `headTail`.
  final double headRatio;

  /// Whether to save the full unclipped JSON payload as a session artifact.
  final bool saveToArtifact;

  /// Maximum UTF-8 byte size allowed when saving full output artifacts.
  final int? maxArtifactBytes;

  final Set<String>? _toolNames;
  final Set<String> _excludedToolNames;

  bool _shouldClipTool(String toolName) {
    if (_excludedToolNames.contains(toolName)) {
      return false;
    }
    if (_toolNames != null && !_toolNames.contains(toolName)) {
      return false;
    }
    return true;
  }

  Future<String?> _maybeSaveArtifact(
    String toolName,
    ToolContext toolContext,
    Map<String, dynamic> working,
  ) async {
    if (!saveToArtifact) {
      return null;
    }

    if (maxArtifactBytes != null &&
        _exceedsBudget(working, maxArtifactBytes!)) {
      developer.log(
        "Output for tool '$toolName' exceeds maxArtifactBytes "
        '($maxArtifactBytes); skipping artifact save and returning clipped output.',
        name: 'adk_dart.plugins.tool_output_clipping_plugin',
        level: 900,
      );
      return null;
    }

    try {
      final List<int> payloadBytes = utf8.encode(_serializeForArtifact(working));
      if (maxArtifactBytes != null &&
          payloadBytes.length > maxArtifactBytes!) {
        developer.log(
          "Output for tool '$toolName' (${payloadBytes.length} bytes) exceeds "
          'maxArtifactBytes ($maxArtifactBytes); skipping artifact save and '
          'returning clipped output.',
          name: 'adk_dart.plugins.tool_output_clipping_plugin',
          level: 900,
        );
        return null;
      }

      final String safeTool = _sanitizeFilenamePart(
        toolName,
        _maxFilenameToolChars,
      );
      final String? rawCallId = toolContext.functionCallId;
      final String suffix = rawCallId != null && rawCallId.isNotEmpty
          ? _sanitizeFilenamePart(rawCallId, _maxFilenameSuffixChars)
          : newUuid().replaceAll('-', '').substring(0, 8);
      final String filename = 'clipped_${safeTool}_$suffix.json';
      final Part part = Part.fromInlineData(
        mimeType: 'application/json',
        data: payloadBytes,
      );
      await toolContext.saveArtifact(filename, part);
      return filename;
    } catch (error, stackTrace) {
      developer.log(
        "Failed to save full output for tool '$toolName' as artifact; "
        'returning clipped output without artifact reference: $error',
        name: 'adk_dart.plugins.tool_output_clipping_plugin',
        level: 900,
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  @override
  Future<Map<String, dynamic>?> afterToolCallback({
    required BaseTool tool,
    required Map<String, dynamic> toolArgs,
    required ToolContext toolContext,
    required Map<String, dynamic> result,
  }) async {
    // In Dart, functions.dart wraps bare Part/String/List tool returns as
    // {'result': ...} before calling afterToolCallback.
    if (result.length == 1 &&
        result.containsKey('result') &&
        _isMediaPart(result['result'])) {
      return null;
    }
    if (!_shouldClipTool(tool.name)) {
      return null;
    }
    if (_isComputerUseTool(tool) && _toolNames == null) {
      return null;
    }
    if (!_exceedsBudget(result, maxChars)) {
      return null;
    }

    final Map<String, dynamic> artifactSource = result;
    Map<String, dynamic> working = result;
    List<Part> hoistedMedia = const <Part>[];
    if (result.length == 1 &&
        result.containsKey('result') &&
        result['result'] is List) {
      final (List<Object?> cleanedSeq, List<Part> hoisted) =
          _hoistNestedMediaFromSequence(result['result'] as List<Object?>);
      hoistedMedia = hoisted;
      if (hoistedMedia.isNotEmpty) {
        working = <String, dynamic>{'result': cleanedSeq};
      }
    }

    final String? artifactFilename = await _maybeSaveArtifact(
      tool.name,
      toolContext,
      artifactSource,
    );
    final Map<String, String> artifactMeta = artifactFilename != null
        ? <String, String>{
            '_clipped_artifact': artifactFilename,
            '_clipped_hint':
                "Full output saved to artifact '$artifactFilename'. "
                'Use an artifact tool to inspect it if needed.',
          }
        : const <String, String>{};
    final int artifactOverhead = artifactMeta.isNotEmpty
        ? _serializeJson(artifactMeta).length
        : 0;
    final int clipBudget = math.max(1, maxChars - artifactOverhead);

    final Object? clippedRaw = _clipValue(
      working,
      clipBudget,
      strategy,
      headRatio,
    );
    final Map<String, dynamic>? clipped = clippedRaw is Map<String, dynamic>
        ? clippedRaw
        : null;
    if (clipped != null && artifactMeta.isNotEmpty) {
      clipped.addAll(artifactMeta);
    }

    if (clipped == null || _exceedsBudget(clipped, maxChars)) {
      final String serialized = _serializeJson(working);
      final int originalLen = serialized.length;
      final Map<String, dynamic> preview = <String, dynamic>{
        'clipped': true,
        'original_chars': originalLen,
        ...artifactMeta,
      };
      for (final String key in _preservedStatusKeys) {
        if (working.containsKey(key) && !preview.containsKey(key)) {
          final Object? val = working[key];
          if (_containsMediaPart(val)) {
            continue;
          }
          final int valLen = _measuredJsonLen(val);
          if (valLen <= 256) {
            final Map<String, dynamic> candidatePreview = <String, dynamic>{
              ...preview,
              key: val,
            };
            if (_measuredJsonLen(candidatePreview) + '"output":""'.length + 1 <=
                maxChars) {
              preview[key] = val;
            }
          }
        }
      }
      final int baseOverhead =
          _measuredJsonLen(preview) + ',"output":'.length;
      final int outputBudget = math.max(2, maxChars - baseOverhead);
      preview['output'] = _clipJsonString(
        serialized,
        outputBudget,
        strategy,
        headRatio,
      );
      final List<Part> preservedMedia = <Part>[
        ..._extractMediaPartsShallow(working),
        ...hoistedMedia,
      ];
      if (preservedMedia.isNotEmpty) {
        preview['_preserved_media'] = preservedMedia;
      }
      return preview;
    }

    if (hoistedMedia.isNotEmpty) {
      clipped['_preserved_media'] = hoistedMedia;
    }
    return clipped;
  }
}
