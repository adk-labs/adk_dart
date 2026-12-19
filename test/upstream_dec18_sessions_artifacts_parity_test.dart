import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Dec 18 Unit 3 parity (Sessions & Artifacts)', () {
    test('FsspecArtifactService rejects hierarchical name collisions on memory:// and file:// and prunes empty dirs', () async {
      overrideFeatureEnabled(FeatureName.fsspecArtifactService, true);
      addTearDown(
        () => overrideFeatureEnabled(FeatureName.fsspecArtifactService, false),
      );
      final InMemoryFsspecFilesystem memFs = InMemoryFsspecFilesystem(
        protocol: 'memory',
      );
      final FsspecArtifactService memService = FsspecArtifactService(
        'memory://bucket',
        fs: memFs,
      );

      final Part bin = Part.fromInlineData(
        mimeType: 'application/octet-stream',
        data: <int>[1, 2, 3],
      );

      await memService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report',
        artifact: bin,
      );
      await expectLater(
        () => memService.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'report/0',
          artifact: bin,
        ),
        throwsA(isA<InputValidationError>()),
      );

      await memService.deleteArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report',
      );

      // After deletion & dir pruning, saving nested report/0/sub succeeds.
      final int nestedV = await memService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report/0/sub',
        artifact: bin,
      );
      expect(nestedV, 0);

      // Saving flat 'report' now collides with directory 'report/0'.
      await expectLater(
        () => memService.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'report',
          artifact: bin,
        ),
        throwsA(isA<InputValidationError>()),
      );

      // Delete nested artifact -> prunes empty dirs -> saving 'report' succeeds at v0.
      await memService.deleteArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report/0/sub',
      );
      final int recreatedV = await memService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'report',
        artifact: bin,
      );
      expect(recreatedV, 0);

      // Flat object store (gs://) allows both report and report/0 concurrently.
      final InMemoryFsspecFilesystem gsFs = InMemoryFsspecFilesystem(
        protocol: 'gs',
      );
      final FsspecArtifactService gsService = FsspecArtifactService(
        'gs://bucket',
        fs: gsFs,
      );
      expect(
        await gsService.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'report',
          artifact: bin,
        ),
        0,
      );
      expect(
        await gsService.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: 'report/0',
          artifact: bin,
        ),
        0,
      );
    });

    test('FileArtifactService rejects trailing dots/spaces and Windows reserved device names', () async {
      final Directory tempDir = Directory.systemTemp.createTempSync(
        'adk_win_artifacts_',
      );
      final bool? prevWindows = fileArtifactServiceIsWindowsForTest;
      fileArtifactServiceIsWindowsForTest = true;
      addTearDown(() {
        fileArtifactServiceIsWindowsForTest = prevWindows;
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final FileArtifactService service = FileArtifactService(tempDir.path);
      final Part part = Part.text('hello');

      for (final (String userId, String sessionId, String filename) in <(String, String, String)>[
        ('alice.', 's1', 'ok.txt'),
        ('u1', 's1', 'notes.'),
        ('u1', 's1', 'dir /a.txt'),
        ('NUL', 's1', 'ok.txt'),
        ('u1', 'com1', 'ok.txt'),
        ('u1', 's1', 'sub/Aux'),
        ('u1', 's1', 'con.txt'),
        ('u1', 's1', 'con .txt'),
      ]) {
        await expectLater(
          () => service.saveArtifact(
            appName: 'app',
            userId: userId,
            sessionId: sessionId,
            filename: filename,
            artifact: part,
          ),
          throwsA(isA<InputValidationError>()),
        );
      }

      // Allowed names (outer whitespace trimmed, non-device stem, inner dot, '.' segment)
      for (final String validName in <String>[
        'report.txt ',
        'console.txt',
        'notes/v1.2/report.txt',
        'a/./b.txt',
      ]) {
        final int v = await service.saveArtifact(
          appName: 'app',
          userId: 'u1',
          sessionId: 's1',
          filename: validName,
          artifact: part,
        );
        expect(v, 0);
      }
    });

    test('DatabaseSessionService batches appendEvents in one transaction and NetworkDatabaseSessionService supports batching', () async {
      final DatabaseSessionService db = DatabaseSessionService(
        'sqlite+aiosqlite:///:memory:',
      );
      expect(db.supportsBatchAppendEvents, isTrue);

      final BufferedSessionService buffered = BufferedSessionService(db);
      final Session session = await buffered.createSession(
        appName: 'app',
        userId: 'u1',
        state: <String, Object?>{'k': 'v0'},
      );

      final double base = session.lastUpdateTime;
      final Event e1 = Event(
        invocationId: 'inv-1',
        author: 'user',
        timestamp: base + 10.0,
        content: Content.userText('one'),
        actions: EventActions(
          stateDelta: <String, Object?>{'k': 'v1', 'temp:t': 'tmp'},
        ),
      );
      final Event e2 = Event(
        invocationId: 'inv-1',
        author: 'model',
        timestamp: base + 20.0,
        content: Content.modelText('two'),
        actions: EventActions(stateDelta: <String, Object?>{'k2': 'v2'}),
      );

      await buffered.appendEvent(session: session, event: e1);
      await buffered.appendEvent(session: session, event: e2);
      await buffered.flush();

      final Session? reloaded = await db.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: session.id,
      );
      expect(reloaded, isNotNull);
      expect(reloaded!.events.length, 2);
      expect(reloaded.state['k'], 'v1');
      expect(reloaded.state['k2'], 'v2');
      expect(reloaded.state.containsKey('temp:t'), isFalse);
      expect(reloaded.lastUpdateTime, base + 20.0);

      // NetworkDatabaseSessionService reports supportsBatchAppendEvents == true
      // and short-circuits partial-only batches without initializing DB.
      final NetworkDatabaseSessionService netDb = NetworkDatabaseSessionService(
        'postgresql://user:pass@localhost:5432/adk',
      );
      expect(netDb.supportsBatchAppendEvents, isTrue);
      final List<Event> partialOnly = await netDb.appendEvents(
        session: session,
        events: <Event>[
          Event(invocationId: 'inv-1', author: 'model', partial: true),
        ],
      );
      expect(partialOnly.length, 1);
      expect(partialOnly.first.partial, isTrue);
      await db.close();
    });
  });
}
