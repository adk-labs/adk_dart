/// In-memory implementation of memory storage and search.
library;

import 'package:unorm_dart/unorm_dart.dart' as unorm;

import '../events/event.dart';
import '../events/rewind_events.dart';
import '../sessions/session.dart';
import '_utils.dart';
import 'base_memory_service.dart';
import 'memory_entry.dart';

/// Memory service backed by process-local event collections.
///
/// ```dart
/// final memoryService = InMemoryMemoryService();
/// await memoryService.addSessionToMemory(session);
/// final results = await memoryService.searchMemory(
///   appName: 'my_app',
///   userId: 'user_1',
///   query: 'project deadline',
/// );
/// ```
class InMemoryMemoryService extends BaseMemoryService {
  /// Creates an in-memory memory service.
  InMemoryMemoryService();

  static const int _maxSearchResults = 10;

  final Map<(String, String), Map<String?, List<Event>>>
  _sessionEventsByUserKey = <(String, String), Map<String?, List<Event>>>{};
  final Map<(String, String), Set<String>> _deletedMemoryIdsByUserKey =
      <(String, String), Set<String>>{};

  @override
  Future<void> addSessionToMemory(
    Session session, {
    Map<String, Object?>? customMetadata,
  }) async {
    _addEventsToMemory(
      appName: session.appName,
      userId: session.userId,
      sessionId: session.id,
      events: applyRewinds(session.events),
      replaceSessionEvents: true,
    );
  }

  @override
  Future<void> addEventsToMemory({
    required String appName,
    required String userId,
    required List<Event> events,
    String? sessionId,
    Map<String, Object?>? customMetadata,
  }) async {
    final String? normalizedSessionId =
        (sessionId == null || sessionId.isEmpty) ? null : sessionId;
    _addEventsToMemory(
      appName: appName,
      userId: userId,
      sessionId: normalizedSessionId,
      events: events,
      replaceSessionEvents: false,
    );
  }

  void _addEventsToMemory({
    required String appName,
    required String userId,
    required String? sessionId,
    required List<Event> events,
    required bool replaceSessionEvents,
  }) {
    final (String, String) key = _userKey(appName, userId);
    final Set<String> deletedIds =
        _deletedMemoryIdsByUserKey[key] ?? const <String>{};
    final Map<String?, List<Event>> sessions = _sessionEventsByUserKey[key] ??=
        <String?, List<Event>>{};

    if (replaceSessionEvents) {
      final List<Event> replaced = <Event>[];
      for (final Event event in events) {
        if (event.content == null || event.content!.parts.isEmpty) {
          continue;
        }
        if (deletedIds.contains(event.id)) {
          continue;
        }
        replaced.add(event.copyWith());
      }
      sessions[sessionId] = replaced;
      return;
    }

    final List<Event> target = sessions[sessionId] ??= <Event>[];
    final Set<String> existingIds = target
        .map((Event event) => event.id)
        .toSet();
    for (final Event event in events) {
      if (event.content == null || event.content!.parts.isEmpty) {
        continue;
      }
      if (existingIds.contains(event.id) || deletedIds.contains(event.id)) {
        continue;
      }
      target.add(event.copyWith());
      existingIds.add(event.id);
    }
  }

  @override
  Future<SearchMemoryResponse> searchMemory({
    required String appName,
    required String userId,
    required String query,
  }) async {
    final (String, String) key = _userKey(appName, userId);
    final Map<String?, List<Event>> sessions =
        _sessionEventsByUserKey[key] ?? <String?, List<Event>>{};

    final Set<String> wholeWordsInQuery = _extractWordsLower(query);
    final Set<String> wordsInQuery = _extractSearchableWords(query);
    if (wordsInQuery.isEmpty) {
      return SearchMemoryResponse(memories: <MemoryEntry>[]);
    }
    final List<(int, int, MemoryEntry)> scoredMemories =
        <(int, int, MemoryEntry)>[];
    int insertionIndex = 0;

    for (final List<Event> events in sessions.values) {
      for (final Event event in events) {
        final content = event.content;
        if (content == null || content.parts.isEmpty) {
          continue;
        }
        final visibleParts = content.parts
            .where((part) => !part.thought)
            .toList(growable: false);
        final String text = visibleParts
            .where((part) => part.text != null && part.text!.trim().isNotEmpty)
            .map((part) => part.text!.trim())
            .join(' ');
        if (text.isEmpty) {
          continue;
        }
        final String normalizedEventText = _normalizeCommonNfc(text);
        final String textLower = normalizedEventText.toLowerCase();
        final Set<String> wordsInEvent = _extractSearchableWords(
          normalizedEventText,
        );
        if (wordsInEvent.isEmpty) {
          continue;
        }
        int matchedWords = 0;
        for (final String queryWord in wordsInQuery) {
          if (wordsInEvent.contains(queryWord) ||
              // A script run split out of a query word, such as `と` from
              // `Pythonと`, would match nearly any Japanese text as a
              // substring; restrict substring matching to whole query words.
              (wholeWordsInQuery.contains(queryWord) &&
                  !_isAscii(queryWord) &&
                  textLower.contains(queryWord))) {
            matchedWords += 1;
          }
        }
        if (matchedWords > 0) {
          scoredMemories.add((
            matchedWords,
            insertionIndex++,
            MemoryEntry(
              id: event.id,
              content: content.copyWith(
                parts: visibleParts.map((part) => part.copyWith()).toList(),
              ),
              author: event.author,
              timestamp: formatTimestamp(event.timestamp),
            ),
          ));
        }
      }
    }

    scoredMemories.sort(((int, int, MemoryEntry) a, (int, int, MemoryEntry) b) {
      final int scoreCompare = b.$1.compareTo(a.$1);
      if (scoreCompare != 0) {
        return scoreCompare;
      }
      return a.$2.compareTo(b.$2);
    });

    final List<MemoryEntry> topMemories = scoredMemories
        .take(_maxSearchResults)
        .map(((int, int, MemoryEntry) item) => item.$3)
        .toList();

    return SearchMemoryResponse(memories: topMemories);
  }

  @override
  Future<void> deleteMemory({
    required String appName,
    required String userId,
    String? memoryId,
  }) async {
    if (memoryId == null || memoryId.isEmpty) {
      return;
    }
    final (String, String) key = _userKey(appName, userId);
    final Map<String?, List<Event>>? sessions = _sessionEventsByUserKey[key];
    if (sessions != null) {
      for (final MapEntry<String?, List<Event>> entry in sessions.entries) {
        final List<Event> kept = entry.value
            .where((Event event) => event.id != memoryId)
            .toList();
        if (kept.length != entry.value.length) {
          sessions[entry.key] = kept;
          (_deletedMemoryIdsByUserKey[key] ??= <String>{}).add(memoryId);
        }
      }
    }
  }
}

(String, String) _userKey(String appName, String userId) => (appName, userId);

bool _isAscii(String str) => isAsciiString(str);

String _normalizeCommonNfc(String text) {
  if (_isAscii(text)) {
    return text;
  }
  return unorm.nfc(text);
}

Set<String> _extractWordsLower(String text) {
  final String normalized = _normalizeCommonNfc(text);
  return extractWordTokens(
    normalized,
  ).map((String word) => word.toLowerCase()).toSet();
}

Set<String> _extractSearchableWords(String text) {
  final String normalized = _normalizeCommonNfc(text);
  final Set<String> words = <String>{};
  for (final String word in extractWordTokens(normalized)) {
    words.add(word.toLowerCase());
    if (!_isAscii(word)) {
      // Split before lowercasing: `'İ'.toLowerCase()` expands to `'i\u0307'`,
      // where `\u0307` is not Latin, which would otherwise yield a stray `'i'`.
      for (final String run in splitScriptRuns(word)) {
        words.add(run.toLowerCase());
      }
    }
  }
  return words;
}
