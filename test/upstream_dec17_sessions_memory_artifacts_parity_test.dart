import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Dec 17 InMemorySessionService event ID index parity', () {
    test('dedupes duplicates, tolerates same-id distinct events, and invalidates on toggle', () async {
      resetFeatureRegistryForTest();
      final InMemorySessionService service = InMemorySessionService();
      final Session session = await service.createSession(
        appName: 'app',
        userId: 'u1',
      );

      await withTemporaryFeatureOverrideAsync(
        FeatureName.inMemorySessionServiceEventIdIndex,
        true,
        () async {
          final Event e1 = Event(
            id: 'evt-1',
            invocationId: 'inv-1',
            author: 'user',
            content: Content.userText('hello'),
          );
          await service.appendEvent(session: session, event: e1);
          // Exact duplicate is ignored.
          await service.appendEvent(session: session, event: e1);
          expect(session.events, hasLength(1));

          // Distinct event sharing the same ID is still appended.
          final Event e1Different = Event(
            id: 'evt-1',
            invocationId: 'inv-1',
            author: 'user',
            content: Content.userText('different'),
          );
          await service.appendEvent(session: session, event: e1Different);
          expect(session.events, hasLength(2));
        },
      );

      // Append while flag is disabled (default false) -> clears stale index.
      final Event e2 = Event(
        id: 'evt-2',
        invocationId: 'inv-2',
        author: 'model',
        content: Content.modelText('while off'),
      );
      await service.appendEvent(session: session, event: e2);
      expect(session.events, hasLength(3));

      // Re-enable flag: duplicate of e2 must still be detected after rebuild.
      await withTemporaryFeatureOverrideAsync(
        FeatureName.inMemorySessionServiceEventIdIndex,
        true,
        () async {
          await service.appendEvent(session: session, event: e2);
          expect(session.events, hasLength(3));
        },
      );
    });
  });

  group('Dec 17 InMemoryMemoryService truncated session parity', () {
    test('preserves turns outside a truncated session window', () async {
      final InMemoryMemoryService memory = InMemoryMemoryService();
      final Event older = Event(
        id: 'e-old',
        invocationId: 'inv-1',
        author: 'user',
        timestamp: 100,
        content: Content.userText('favorite color is cerulean'),
      );
      final Event newer = Event(
        id: 'e-new',
        invocationId: 'inv-2',
        author: 'user',
        timestamp: 200,
        content: Content.userText('weather is sunny'),
      );

      await memory.addSessionToMemory(
        Session(
          id: 'sess-trunc',
          appName: 'app',
          userId: 'u1',
          events: <Event>[older, newer],
        ),
      );

      // Re-add truncated session containing only newer event.
      await memory.addSessionToMemory(
        Session(
          id: 'sess-trunc',
          appName: 'app',
          userId: 'u1',
          events: <Event>[newer],
        ),
      );

      final SearchMemoryResponse search = await memory.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'cerulean',
      );
      expect(search.memories, hasLength(1));
      expect(search.memories.single.id, equals('e-old'));
    });
  });

  group('Dec 17 FileArtifactService Windows filename validation parity', () {
    test('rejects Windows-invalid characters without creating files and allows user: prefix', () async {
      final Directory root = Directory.systemTemp.createTempSync('adk_art_win_');
      addTearDown(() {
        fileArtifactServiceIsWindowsForTest = null;
        if (root.existsSync()) {
          root.deleteSync(recursive: true);
        }
      });

      final FileArtifactService service = FileArtifactService(root.path);
      fileArtifactServiceIsWindowsForTest = true;

      for (final ({String app, String user, String session, String file}) c
          in <({String app, String user, String session, String file})>[
        (app: 'app<1>', user: 'u1', session: 's1', file: 'note.txt'),
        (app: 'app', user: 'auth0|abc', session: 's1', file: 'note.txt'),
        (app: 'app', user: 'u1', session: 's?1', file: 'note.txt'),
        (app: 'app', user: 'u1', session: 's1', file: 'meeting 10:30.txt'),
        (app: 'app', user: 'u1', session: 's1', file: 'user:notes/a*b.txt'),
      ]) {
        await expectLater(
          service.saveArtifact(
            appName: c.app,
            userId: c.user,
            sessionId: c.session,
            filename: c.file,
            artifact: Part.text('data'),
          ),
          throwsA(isA<InputValidationError>()),
        );
      }
      expect(root.listSync(recursive: true), isEmpty);

      // user: namespace skips session_id check and strips 'user:' prefix.
      final int ver = await service.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's?1',
        filename: 'user:notes/report.txt',
        artifact: Part.text('ok'),
      );
      expect(ver, equals(0));
    });
  });
}
