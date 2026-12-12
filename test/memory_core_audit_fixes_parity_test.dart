import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Memory _utils audit fixes', () {
    test('isLatinRune covers IPA and Latin phonetic extensions', () {
      expect(isLatinRune(0x0259), isTrue); // Latin small letter schwa
      expect(isLatinRune(0x1D43), isTrue); // Modifier letter small a
      expect(isLatinRune(0x00C9), isTrue); // E-acute
      expect(isLatinRune(0xAC00), isFalse); // Hangul syllable Ga
    });
  });

  group('InMemoryMemoryService audit fixes', () {
    test('normalizes NFD Hangul via unorm.nfc and returns mutable empty list', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      // NFD decomposed "한글" (\u1112\u1161\u11AB \u1100\u1173\u11AF) vs NFC "한글"
      const String nfdHangul = '\u1112\u1161\u11AB\u1100\u1173\u11AF';
      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        events: <Event>[
          Event(
            id: 'e1',
            invocationId: 'inv1',
            author: 'user',
            timestamp: 1.0,
            content: Content.userText(nfdHangul),
          ),
        ],
      );

      final SearchMemoryResponse hit = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: '한글',
      );
      expect(hit.memories, hasLength(1));

      final SearchMemoryResponse empty = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: '',
      );
      expect(empty.memories, isEmpty);
      empty.memories.add(hit.memories.single);
      expect(empty.memories, hasLength(1));
    });
  });

  group('SqliteMemoryService audit fixes', () {
    test('accepts plain filename starting with sqlite, protects metadata keys, and treats null/empty deleteMemory as no-op', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'adk_sqlite_mem_plain_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final String dbPath = '${tempDir.path}/sqlite_memory.db';
      final SqliteMemoryService service = SqliteMemoryService(dbPath);
      addTearDown(service.close);

      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: '',
        events: <Event>[
          Event(
            id: 'e1',
            invocationId: 'inv1',
            author: 'user',
            timestamp: 10.0,
            content: Content.userText('alpha beta'),
          ),
        ],
        customMetadata: <String, Object?>{
          'session_id': 'hijacked_session',
          'event_id': 'hijacked_event',
          'topic': 'testing',
        },
      );

      // null/empty memoryId is a no-op
      await service.deleteMemory(appName: 'app', userId: 'u1', memoryId: null);
      await service.deleteMemory(appName: 'app', userId: 'u1', memoryId: '');

      final SearchMemoryResponse res = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'alpha',
      );
      expect(res.memories, hasLength(1));
      expect(res.memories.single.customMetadata['session_id'], '__unknown_session__');
      expect(res.memories.single.customMetadata['event_id'], 'e1');
      expect(res.memories.single.customMetadata['topic'], 'testing');
    });

    test('ranks LIKE fallback by matched token count and rebuilds FTS on existing DB', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'adk_sqlite_mem_like_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final String dbPath = '${tempDir.path}/mem.db';

      final SqliteMemoryService noFts = SqliteMemoryService(dbPath, fts: 'off');
      await noFts.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        events: <Event>[
          Event(
            id: 'one_match_newer',
            invocationId: 'i1',
            author: 'user',
            timestamp: 200.0,
            content: Content.userText('dark theme'),
          ),
          Event(
            id: 'two_matches_older',
            invocationId: 'i2',
            author: 'user',
            timestamp: 100.0,
            content: Content.userText('dark mode'),
          ),
        ],
      );

      final SearchMemoryResponse likeRes = await noFts.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'dark mode',
      );
      expect(likeRes.memories, hasLength(2));
      expect(likeRes.memories.first.id, 'two_matches_older');
      await noFts.close();

      // Reopen with fts: 'on' — should rebuild FTS from existing memory_events rows
      final SqliteMemoryService withFts = SqliteMemoryService(dbPath, fts: 'on');
      addTearDown(withFts.close);
      final SearchMemoryResponse ftsRes = await withFts.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'mode',
      );
      expect(ftsRes.memories, hasLength(1));
      expect(ftsRes.memories.single.id, 'two_matches_older');

      // Read-only URI mode can search without failing on write DDL
      final SqliteMemoryService readOnly = SqliteMemoryService(
        'sqlite:///$dbPath?mode=ro',
        fts: 'on',
      );
      addTearDown(readOnly.close);
      final SearchMemoryResponse roRes = await readOnly.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'dark',
      );
      expect(roRes.memories, hasLength(2));
    });
  });
}
