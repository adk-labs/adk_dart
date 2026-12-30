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
/// Uses keyword matching instead of semantic search. A search returns at most
/// ten memories, the ones sharing the most words with the query, newest first
/// when they tie.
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
  final Map<(String, String, String?), (Set<String>, Set<String>)>
  _rewoundIdsBySessionKey =
      <(String, String, String?), (Set<String>, Set<String>)>{};

  @override
  Future<void> addSessionToMemory(
    Session session, {
    Map<String, Object?>? customMetadata,
  }) async {
    final (String, String) key = _userKey(session.appName, session.userId);
    final Set<String> deletedIds =
        _deletedMemoryIdsByUserKey[key] ?? const <String>{};
    final Map<String?, List<Event>> sessions = _sessionEventsByUserKey[key] ??=
        <String?, List<Event>>{};
    // Merged into what is stored, so turns outside a session loaded with
    // numRecentEvents are kept. Stored copies of session events are left
    // out, so rewinds walk the session order and cannot drop a live turn.
    final Set<String> sessionIds = <String>{
      for (final Event event in session.events) event.id,
    };
    final (Set<String> rewoundIds, Set<String> rewoundInvocationIds) =
        _rewoundIdsBySessionKey.putIfAbsent(
          (session.appName, session.userId, session.id),
          () => (<String>{}, <String>{}),
        );
    final List<Event> existing = sessions[session.id] ?? const <Event>[];
    sessions[session.id] = _mergeEvents(
      <Event>[
        for (final Event event in existing)
          if (!sessionIds.contains(event.id)) event,
      ],
      session.events,
      deletedIds,
      rewoundIds,
      rewoundInvocationIds,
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
    final (String, String) key = _userKey(appName, userId);
    final Set<String> deletedIds =
        _deletedMemoryIdsByUserKey[key] ?? const <String>{};
    final Map<String?, List<Event>> sessions = _sessionEventsByUserKey[key] ??=
        <String?, List<Event>>{};
    final (Set<String> rewoundIds, Set<String> rewoundInvocationIds) =
        _rewoundIdsBySessionKey.putIfAbsent(
          (appName, userId, normalizedSessionId),
          () => (<String>{}, <String>{}),
        );
    sessions[normalizedSessionId] = _mergeEvents(
      sessions[normalizedSessionId] ?? const <Event>[],
      events,
      deletedIds,
      rewoundIds,
      rewoundInvocationIds,
    );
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
    final List<(int, double, int, MemoryEntry)> scoredMemories =
        <(int, double, int, MemoryEntry)>[];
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
            event.timestamp,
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

    // Keep the events matching the most query words and, among equal matches,
    // the newest. Otherwise the ten oldest would hide every later one.
    // insertionIndex preserves deterministic stability when timestamps also tie.
    scoredMemories.sort((
      (int, double, int, MemoryEntry) a,
      (int, double, int, MemoryEntry) b,
    ) {
      final int scoreCompare = b.$1.compareTo(a.$1);
      if (scoreCompare != 0) {
        return scoreCompare;
      }
      final int timestampCompare = b.$2.compareTo(a.$2);
      if (timestampCompare != 0) {
        return timestampCompare;
      }
      return a.$3.compareTo(b.$3);
    });

    final List<MemoryEntry> topMemories = scoredMemories
        .take(_maxSearchResults)
        .map(((int, double, int, MemoryEntry) item) => item.$4)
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
        final List<Event> events = entry.value;
        if (events.any(
          (Event event) => event.id == memoryId && event.content != null,
        )) {
          (_deletedMemoryIdsByUserKey[key] ??= <String>{}).add(memoryId);
          final List<Event> kept = <Event>[];
          final Set<String> invocationIds = <String>{};
          for (final Event event in events) {
            final bool startsInvocation = !invocationIds.contains(
              event.invocationId,
            );
            invocationIds.add(event.invocationId);
            if (event.id != memoryId || event.content == null) {
              kept.add(event);
            } else if (event.invocationId.isNotEmpty && startsInvocation) {
              kept.add(_anchor(event));
            }
          }
          sessions[entry.key] = kept;
        }
      }
    }
  }
}

(String, String) _userKey(String appName, String userId) => (appName, userId);

Event _anchor(Event event) {
  return Event(id: event.id, invocationId: event.invocationId);
}

List<Event> _mergeEvents(
  List<Event> storedEvents,
  List<Event> events,
  Set<String> deletedIds,
  Set<String> rewoundIds,
  Set<String> rewoundInvocationIds,
) {
  // Stored events are already copies or anchors; identify them by reference.
  final Set<Event> storedRefs = Set<Event>.identity()..addAll(storedEvents);
  final List<Event> allEvents = <Event>[...storedEvents, ...events];
  final List<Event> activeEvents = getActiveEvents(allEvents);
  final Set<String> activeIds = <String>{
    for (final Event event in activeEvents) event.id,
  };
  final Set<String> activeInvocationIds = <String>{
    for (final Event event in activeEvents) event.invocationId,
  };
  for (final Event event in allEvents) {
    final String? target = event.actions.rewindBeforeInvocationId;
    if (target != null && target.isNotEmpty) {
      if (!activeInvocationIds.contains(target)) {
        rewoundInvocationIds.add(target);
      }
    } else if (!activeIds.contains(event.id)) {
      rewoundIds.add(event.id);
      if (event.invocationId.isNotEmpty &&
          !activeInvocationIds.contains(event.invocationId)) {
        rewoundInvocationIds.add(event.invocationId);
      }
    }
  }
  final List<Event> merged = <Event>[];
  final Set<String> payloadIds = <String>{};
  final Set<String> invocationIds = <String>{};
  for (final Event event in activeEvents) {
    if (storedRefs.contains(event)) {
      merged.add(event);
      if (event.content != null) {
        payloadIds.add(event.id);
      }
      invocationIds.add(event.invocationId);
    } else if (payloadIds.contains(event.id) ||
        rewoundIds.contains(event.id) ||
        rewoundInvocationIds.contains(event.invocationId)) {
      continue;
    } else if (event.content != null &&
        event.content!.parts.isNotEmpty &&
        !deletedIds.contains(event.id)) {
      merged.add(event.copyWith());
      payloadIds.add(event.id);
      invocationIds.add(event.invocationId);
    } else if (event.invocationId.isNotEmpty &&
        !invocationIds.contains(event.invocationId)) {
      merged.add(_anchor(event));
      invocationIds.add(event.invocationId);
    }
  }
  return merged;
}

bool _isAscii(String str) => isAsciiString(str);

String _normalizeCommonNfc(String text) {
  if (_isAscii(text)) {
    return text;
  }
  return unorm.nfc(text);
}

// Digit keycap emoji: a digit, an optional U+FE0F, and U+20E3.
final RegExp _digitKeycapRegex = RegExp(r'[0-9]\uFE0F?\u20E3');

List<String> _extractTokens(String text) {
  final String normalized = _normalizeCommonNfc(text);
  // Keycap marks count as word characters, so "1️⃣Install" would otherwise be
  // a single token and a query for "Install" would match nothing.
  final String separated = normalized.replaceAllMapped(
    _digitKeycapRegex,
    (Match m) => ' ${m.group(0)!} ',
  );
  return extractWordTokens(separated);
}

Set<String> _extractWordsLower(String text) {
  return _extractTokens(text).map((String word) => word.toLowerCase()).toSet();
}

Set<String> _extractSearchableWords(String text) {
  final Set<String> words = <String>{};
  for (final String word in _extractTokens(text)) {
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
