import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:test/test.dart';

void main() {
  group('Dec 19 Unit 3 parity (SQLite Sessions & Traces)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('dec19_sqlite_parity_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('SqliteSessionService update_time is strictly increasing and rejects overflow', () async {
      final String dbPath = '${tempDir.path}/sessions.db';
      final SqliteSessionService service = SqliteSessionService(dbPath);
      addTearDown(service.close);

      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final double base = session.lastUpdateTime;

      final Session staleCopy = (await service.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      ))!;

      // Delayed timestamp strictly advances update_time while keeping event.timestamp intact.
      final Event delayed = Event(
        id: 'e_delayed',
        invocationId: 'i1',
        author: 'user',
        timestamp: base - 10.0,
        content: Content.userText('delayed'),
      );
      await service.appendEvent(session: session, event: delayed);
      expect(session.lastUpdateTime, greaterThan(base));
      expect(delayed.timestamp, base - 10.0);

      // Stale copy is now rejected because update_time moved forward.
      await expectLater(
        service.appendEvent(
          session: staleCopy,
          event: Event(
            id: 'e_stale',
            invocationId: 'i2',
            author: 'user',
            timestamp: base,
            content: Content.userText('stale'),
          ),
        ),
        throwsA(isA<StaleSessionError>()),
      );

      // Batch append with tied timestamps matches sequential appendEvent.
      final SqliteSessionService seqService = SqliteSessionService(
        '${tempDir.path}/seq.db',
      );
      final SqliteSessionService batchService = SqliteSessionService(
        '${tempDir.path}/batch.db',
      );
      addTearDown(seqService.close);
      addTearDown(batchService.close);

      final Session sSeq = await seqService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final Session sBatch = await batchService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final double t0 = sSeq.lastUpdateTime;
      final sqlite.Database batchDb = sqlite.sqlite3.open(
        '${tempDir.path}/batch.db',
      );
      batchDb.execute('UPDATE sessions SET update_time = ?', <Object?>[t0]);
      batchDb.close();
      sBatch.lastUpdateTime = t0;
      sBatch.storageUpdateMarker = '$t0';

      await seqService.appendEvent(
        session: sSeq,
        event: Event(
          id: 't1',
          invocationId: 'i',
          author: 'user',
          timestamp: t0,
          content: Content.userText('a'),
        ),
      );
      await seqService.appendEvent(
        session: sSeq,
        event: Event(
          id: 't2',
          invocationId: 'i',
          author: 'user',
          timestamp: t0,
          content: Content.userText('b'),
        ),
      );
      await batchService.appendEvents(
        session: sBatch,
        events: <Event>[
          Event(
            id: 't1',
            invocationId: 'i',
            author: 'user',
            timestamp: t0,
            content: Content.userText('a'),
          ),
          Event(
            id: 't2',
            invocationId: 'i',
            author: 'user',
            timestamp: t0,
            content: Content.userText('b'),
          ),
        ],
      );
      expect(sBatch.lastUpdateTime, sSeq.lastUpdateTime);

      // Overflow to +infinity rolls back and leaves session untouched.
      final double beforeOverflow = session.lastUpdateTime;
      await expectLater(
        service.appendEvents(
          session: session,
          events: <Event>[
            Event(
              id: 'e_max',
              invocationId: 'i3',
              author: 'user',
              timestamp: double.maxFinite,
              content: Content.userText('max'),
            ),
            Event(
              id: 'e_overflow',
              invocationId: 'i3',
              author: 'user',
              timestamp: 1.0,
              content: Content.userText('overflow'),
            ),
          ],
        ),
        throwsArgumentError,
      );
      expect(session.lastUpdateTime, beforeOverflow);
    });

    test('SqliteSessionService reads session history and state from one WAL snapshot', () async {
      final String dbPath = '${tempDir.path}/wal_sessions.db';
      final SqliteSessionService reader = SqliteSessionService(dbPath);
      final SqliteSessionService writer = SqliteSessionService(dbPath);
      addTearDown(reader.close);
      addTearDown(writer.close);

      await writer.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_wal',
        state: <String, Object?>{'app:ver': 'initial'},
      );
      final sqlite.Database setupDb = sqlite.sqlite3.open(dbPath);
      setupDb.execute('PRAGMA journal_mode=WAL;');
      setupDb.close();
      final Session writerSession = (await writer.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_wal',
      ))!;

      bool committed = false;
      reader.onBeforeReadAppStateForTesting = () {
        if (committed) {
          return;
        }
        committed = true;
        final sqlite.Database conn = sqlite.sqlite3.open(dbPath);
        conn.execute(
          "UPDATE app_states SET state = '{\"ver\":\"updated\"}' WHERE app_name = 'app'",
        );
        conn.execute(
          'INSERT INTO events (id, app_name, user_id, session_id, invocation_id, timestamp, event_data) '
          "VALUES ('e_ext', 'app', 'u1', 's_wal', 'i1', ?, ?)",
          <Object?>[
            writerSession.lastUpdateTime + 1.0,
            '{"id":"e_ext","invocation_id":"i1","author":"user","timestamp":1.0}',
          ],
        );
        conn.close();
      };

      final Session? snap = await reader.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_wal',
      );
      expect(committed, isTrue);
      expect(snap, isNotNull);
      expect(snap!.events, isEmpty);
      expect(snap.state['app:ver'], 'initial');

      final Session? fresh = await reader.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_wal',
      );
      expect(fresh!.events, hasLength(1));
      expect(fresh.state['app:ver'], 'updated');
    });

    test('SqliteSpanExporter preserves span links, migrates legacy v2/v3 DBs to v4, and ignores malformed entries', () {
      final String dbPath = '${tempDir.path}/traces.db';
      final SqliteSpanExporter exporter = SqliteSpanExporter(dbPath: dbPath);
      final ReadableSpan linkedSpan = ReadableSpan(
        name: 'linked_op',
        context: SpanContext(
          traceId: '0123456789abcdef0123456789abcdef',
          spanId: '0123456789abcdef',
          isRemote: false,
          traceFlags: TraceFlags.sampled,
          traceState: const TraceState(),
        ),
        attributes: <String, Object?>{
          'gcp.vertex.agent.session_id': 's1',
          'gcp.vertex.agent.event_id': 'ev1',
        },
        links: <SpanLink>[
          SpanLink(
            context: SpanContext(
              traceId: 'fedcba9876543210fedcba9876543210',
              spanId: 'fedcba9876543210',
              isRemote: true,
              traceFlags: TraceFlags.none,
              traceState: const TraceState(<String, String>{
                'vendor': 'val',
                'k2': 'v2',
              }),
            ),
            attributes: <String, Object?>{
              'label': '한글',
              'nums': <int>[1, 2],
              'bad': Object(),
            },
          ),
          SpanLink(
            context: SpanContext(
              traceId: '000000000000000000000000000000aa',
              spanId: '00000000000000bb',
              isRemote: false,
              traceFlags: TraceFlags.sampled,
              traceState: const TraceState(),
            ),
          ),
        ],
      );
      expect(exporter.export(<ReadableSpan>[linkedSpan]), SpanExportResult.success);
      exporter.shutdown();

      final SqliteSpanExporter reopened = SqliteSpanExporter(dbPath: dbPath);
      addTearDown(reopened.shutdown);
      final List<ReadableSpan> loaded = reopened.getAllSpansForSession('s1');
      expect(loaded, hasLength(1));
      expect(loaded.single.links, hasLength(2));
      expect(loaded.single.links[0].context.isRemote, isTrue);
      expect(loaded.single.links[0].context.traceFlags, TraceFlags.none);
      expect(
        loaded.single.links[0].context.traceState.values,
        <String, String>{'vendor': 'val', 'k2': 'v2'},
      );
      expect(loaded.single.links[0].attributes?['label'], '한글');
      expect(loaded.single.links[0].attributes?['nums'], <int>[1, 2]);
      expect(
        loaded.single.links[0].attributes?['bad'],
        '<not serializable>',
      );
      expect(loaded.single.links[1].attributes, isNull);

      final Map<String, Object?>? traceMap = reopened.getTraceByEventId('ev1');
      expect(traceMap?['links'], hasLength(2));

      // Verify legacy v3 DB migration to v4 and malformed links_json handling.
      final String legacyPath = '${tempDir.path}/legacy_v3.db';
      final sqlite.Database legacy = sqlite.sqlite3.open(legacyPath);
      legacy.execute('''
        CREATE TABLE spans (
          span_id TEXT PRIMARY KEY,
          trace_id TEXT NOT NULL,
          parent_span_id TEXT,
          name TEXT NOT NULL,
          start_time_unix_nano INTEGER,
          end_time_unix_nano INTEGER,
          session_id TEXT,
          invocation_id TEXT,
          event_id TEXT,
          attributes_json TEXT NOT NULL,
          kind TEXT NOT NULL DEFAULT 'INTERNAL',
          status_code TEXT NOT NULL DEFAULT 'UNSET',
          status_description TEXT,
          events_json TEXT NOT NULL DEFAULT '[]'
        )
      ''');
      legacy.execute(
        'INSERT INTO spans VALUES '
        "('0000000000000001', '00000000000000000000000000000001', NULL, 'old', 1, 2, 's_old', NULL, NULL, '{}', 'INTERNAL', 'UNSET', NULL, '[]')",
      );
      legacy.execute('PRAGMA user_version = 3;');
      legacy.close();

      final SqliteSpanExporter migrated = SqliteSpanExporter(
        dbPath: legacyPath,
      );
      addTearDown(migrated.shutdown);
      final List<ReadableSpan> oldSpans = migrated.getAllSpansForSession('s_old');
      expect(oldSpans, hasLength(1));
      expect(oldSpans.single.links, isEmpty);

      final sqlite.Database check = sqlite.sqlite3.open(legacyPath);
      expect(check.select('PRAGMA user_version;').first.values.first, 4);
      check.execute(
        'UPDATE spans SET links_json = ? WHERE span_id = ?',
        <Object?>[
          '[{"trace_id":"00000000000000000000000000000002","span_id":"0000000000000002","is_remote":false,"trace_flags":1,"trace_state":"a=b","attributes":"not-a-map"},'
          '{"trace_id":"00000000000000000000000000000003","span_id":"0000000000000003","is_remote":false,"trace_flags":1,"trace_state":5,"attributes":null}]',
          '0000000000000001',
        ],
      );
      check.close();

      final List<ReadableSpan> afterBad = migrated.getAllSpansForSession('s_old');
      expect(afterBad.single.links, hasLength(1));
      expect(afterBad.single.links.single.attributes, isNull);
    });
  });
}
