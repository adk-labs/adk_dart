import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('Dec 17 SessionContext cancellation and close race parity', () {
    test('close() before first microtask skips startSession and unblocks start()', () async {
      bool started = false;
      final SessionContext<String> ctx = SessionContext<String>(
        startSession: () async {
          started = true;
          return 'session';
        },
        timeout: const Duration(seconds: 5),
      );

      final Future<String> startFuture = ctx.start();
      final Future<void> closeFuture = ctx.close();

      await expectLater(startFuture, throwsStateError);
      await closeFuture;
      expect(started, isFalse);
      await expectLater(ctx.start(), throwsStateError);
    });

    test('start(cancel: ...) drains and closes late-completing session without leaking', () async {
      final Completer<String> rawStartCompleter = Completer<String>();
      final Completer<void> cancelCompleter = Completer<void>();
      final List<String> closedSessions = <String>[];

      final SessionContext<String> ctx = SessionContext<String>(
        startSession: () => rawStartCompleter.future,
        closeSession: (String session) async {
          closedSessions.add(session);
        },
        cancelDrainTimeout: const Duration(milliseconds: 50),
      );

      final Future<String> startFuture = ctx.start(
        cancel: cancelCompleter.future,
      );
      await Future<void>.microtask(() {});
      cancelCompleter.complete();

      await expectLater(startFuture, throwsStateError);
      expect(ctx.isClosed, isTrue);
      expect(ctx.session, isNull);

      // Simulate slow connect finishing after cancel drain gave up.
      rawStartCompleter.complete('late-session');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(closedSessions, equals(<String>['late-session']));
    });

    test('concurrent close() calls do not double-close the same session', () async {
      int closeCount = 0;
      final Completer<void> closeGate = Completer<void>();
      final SessionContext<String> ctx = SessionContext<String>(
        startSession: () async => 's1',
        closeSession: (String _) async {
          closeCount += 1;
          await closeGate.future;
        },
      );

      expect(await ctx.start(), equals('s1'));
      final Future<void> c1 = ctx.close();
      final Future<void> c2 = ctx.close();
      closeGate.complete();
      await Future.wait(<Future<void>>[c1, c2]);
      expect(closeCount, equals(1));
    });
  });

  group('Dec 17 McpSessionManager detached close and mTLS ordering parity', () {
    tearDown(() {
      McpSessionManager.instance.clear();
    });

    test('close(cancel: ...) detaches remaining sessions and closes mTLS after session drains', () async {
      final McpSessionManager manager = McpSessionManager.instance;
      manager.clear();

      final List<String> events = <String>[];
      final Completer<void> firstCloseGate = Completer<void>();
      final Completer<void> cancelSignal = Completer<void>();

      final SessionContext<String> s1 = SessionContext<String>(
        startSession: () async => 's1',
        closeSession: (String _) async {
          events.add('s1_close_start');
          await firstCloseGate.future;
          events.add('s1_close_done');
        },
      );
      final SessionContext<String> s2 = SessionContext<String>(
        startSession: () async => 's2',
        closeSession: (String _) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          events.add('s2_close_done');
        },
      );
      await s1.start();
      await s2.start();

      manager.registerSessionContext('k1', s1);
      manager.registerSessionContext('k2', s2);
      manager.registerMtlsTransportCloser('mtls1', () async {
        events.add('mtls_close_done');
      });

      final Future<void> closeFuture = manager.close(cancel: cancelSignal.future);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(events, equals(<String>['s1_close_start']));

      cancelSignal.complete();
      await expectLater(closeFuture, throwsStateError);
      expect(manager.sessionContextCount, equals(0));
      expect(manager.mtlsTransportCount, equals(0));

      firstCloseGate.complete();
      await manager.close();

      expect(events, containsAll(<String>['s1_close_done', 's2_close_done', 'mtls_close_done']));
      expect(
        events.indexOf('mtls_close_done'),
        greaterThan(events.indexOf('s2_close_done')),
      );
      expect(
        events.indexOf('mtls_close_done'),
        greaterThan(events.indexOf('s1_close_done')),
      );
    });
  });
}
