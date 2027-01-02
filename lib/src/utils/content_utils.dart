/// Content-part helpers for multimodal filtering.
library;

import '../types/content.dart';

/// Sentinel thought signature accepted when forwarding synthetic or unsigned
/// tool-call parts to Gemini models that validate thought signatures.
const String skipThoughtSignatureValidator =
    'skip_thought_signature_validator';

/// Converts [value] into a user-role [Content] object, or returns `null` when
/// [value] is `null`.
Content? toUserContent(Object? value) {
  if (value == null) {
    return null;
  }
  if (value is Content) {
    return value.role == null
        ? value.copyWith(role: 'user')
        : value.copyWith();
  }
  if (value is Part) {
    return Content(role: 'user', parts: <Part>[value.copyWith()]);
  }
  if (value is String) {
    return Content.userText(value);
  }
  if (value is List) {
    final List<Part> parts = <Part>[];
    for (final Object? item in value) {
      if (item is Part) {
        parts.add(item.copyWith());
      } else if (item is String) {
        parts.add(Part.text(item));
      } else if (item != null) {
        parts.add(Part.text('$item'));
      }
    }
    return Content(role: 'user', parts: parts);
  }
  return Content.userText('$value');
}

/// Whether [part] contains audio data.
bool isAudioPart(Part part) {
  return (part.inlineData != null &&
          part.inlineData!.mimeType.toLowerCase().startsWith('audio/')) ||
      (part.fileData != null &&
          (part.fileData!.mimeType ?? '').toLowerCase().startsWith('audio/'));
}

/// Whether [part] references an internal `_adk_live` artifact.
bool isAdkLiveArtifactPart(Part part) {
  final String? fileUri = part.fileData?.fileUri;
  if (fileUri == null) {
    return false;
  }
  return fileUri.startsWith('artifact://') && fileUri.contains('/_adk_live/');
}

/// The [content] copy without audio parts.
///
/// Returns `null` when [content] is empty or all parts are audio.
Content? filterAudioParts(Content content) {
  if (content.parts.isEmpty) {
    return null;
  }
  final List<Part> filtered = content.parts
      .where((Part part) => !isAudioPart(part))
      .map((Part part) => part.copyWith())
      .toList(growable: false);
  if (filtered.isEmpty) {
    return null;
  }
  return Content(role: content.role, parts: filtered);
}

/// Filters media parts out of history replayed to a live connection.
///
/// Removes internal `_adk_live` artifact references (audio and other media
/// persisted when `save_live_blob` is enabled) and any remaining audio parts.
/// Inline image and video parts (e.g. sent via `send_content`) are kept.
Content? filterMediaParts(Content content) {
  if (content.parts.isEmpty) {
    return null;
  }
  final List<Part> filtered = content.parts
      .where((Part part) => !isAudioPart(part) && !isAdkLiveArtifactPart(part))
      .map((Part part) => part.copyWith())
      .toList(growable: false);
  if (filtered.isEmpty) {
    return null;
  }
  return Content(role: content.role, parts: filtered);
}

/// Filters media parts out of a list of history [Content] items, omitting
/// entries whose parts are all removed.
List<Content> filterMediaHistory(List<Content> history) {
  final List<Content> filtered = <Content>[];
  for (final Content content in history) {
    final Content? cleaned = filterMediaParts(content);
    if (cleaned != null) {
      filtered.add(cleaned);
    }
  }
  return filtered;
}

/// Extracts non-thought text from [content] joined by [separator].
///
/// Returns `null` when [content] is `null` or contains no non-empty non-thought
/// text parts.
String? extractTextFromContent(Content? content, {String separator = ' '}) {
  if (content == null || content.parts.isEmpty) {
    return null;
  }
  final List<String> texts = <String>[];
  for (final Part part in content.parts) {
    if (part.thought) {
      continue;
    }
    final String? text = part.text;
    if (text != null && text.isNotEmpty) {
      texts.add(text);
    }
  }
  if (texts.isEmpty) {
    return null;
  }
  return texts.join(separator);
}


