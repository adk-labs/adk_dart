import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

void main() {
  group('LangGraphAgent rewind filtering (964eaea3a)', () {
    test('skips rewound turns when building messages', () async {
      List<LangGraphMessage> captured = <LangGraphMessage>[];
      final LangGraphAgent agent = LangGraphAgent(
        name: 'lg',
        invokeGraph: ({
          required List<LangGraphMessage> messages,
          required String threadId,
        }) {
          captured = messages;
          return 'ok';
        },
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      session.events.addAll(<Event>[
        Event(
          invocationId: 'inv-1',
          author: 'user',
          content: Content.userText('keep me'),
        ),
        Event(
          invocationId: 'inv-1',
          author: 'lg',
          content: Content.modelText('kept reply'),
        ),
        Event(
          invocationId: 'inv-2',
          author: 'user',
          content: Content.userText('drop me'),
        ),
        Event(
          invocationId: 'inv-2',
          author: 'lg',
          content: Content.modelText('dropped reply'),
        ),
        Event(
          invocationId: 'inv-3',
          author: 'user',
          actions: EventActions(rewindBeforeInvocationId: 'inv-2'),
        ),
        Event(
          invocationId: 'inv-4',
          author: 'user',
          content: Content.userText('latest'),
        ),
      ]);

      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv-4',
        agent: agent,
        session: session,
        sessionService: sessionService,
      );
      await agent.runAsync(ctx).toList();
      expect(
        captured.map((LangGraphMessage m) => m.content).toList(),
        <String>['keep me', 'kept reply', 'latest'],
      );
    });
  });

  group('State nested container JSON recovery (955eb4549)', () {
    test('resumes tracking after non-JSON value is replaced with JSON', () {
      final Map<String, Object?> value = <String, Object?>{
        'cfg': <String, Object?>{'a': 1},
      };
      final Map<String, Object?> delta = <String, Object?>{};
      final State state = State(value: value, delta: delta);

      final Map<String, Object?> cfg = state['cfg']! as Map<String, Object?>;
      cfg['bad'] = DateTime.utc(2026);
      expect(state.hasDelta(), isFalse);

      cfg['bad'] = 'good';
      expect(state.hasDelta(), isTrue);
      expect(delta['cfg'], <String, Object?>{'a': 1, 'bad': 'good'});
    });

    test('reverting non-JSON mutation back to original leaves empty delta', () {
      final Map<String, Object?> value = <String, Object?>{
        'cfg': <String, Object?>{'a': 1},
      };
      final Map<String, Object?> delta = <String, Object?>{};
      final State state = State(value: value, delta: delta);

      final Map<String, Object?> cfg = state['cfg']! as Map<String, Object?>;
      cfg['bad'] = DateTime.utc(2026);
      expect(state.hasDelta(), isFalse);

      cfg.remove('bad');
      expect(state.hasDelta(), isFalse);
      expect(delta, isEmpty);
    });

    test('withdrawn pending nested write is re-recorded once non-JSON is removed', () {
      final Map<String, Object?> value = <String, Object?>{
        'cfg': <String, Object?>{'a': 1},
      };
      final Map<String, Object?> delta = <String, Object?>{};
      final State state = State(value: value, delta: delta);

      final Map<String, Object?> cfg = state['cfg']! as Map<String, Object?>;
      cfg['b'] = 2;
      expect(state.hasDelta(), isTrue);
      expect(delta['cfg'], <String, Object?>{'a': 1, 'b': 2});

      cfg['bad'] = DateTime.utc(2026);
      expect(state.hasDelta(), isFalse);
      expect(delta, isEmpty);

      cfg.remove('bad');
      expect(state.hasDelta(), isTrue);
      expect(delta['cfg'], <String, Object?>{'a': 1, 'b': 2});
    });

    test('committed nested write does not re-record after non-JSON is removed', () {
      final Map<String, Object?> value = <String, Object?>{
        'cfg': <String, Object?>{'a': 1},
      };
      final Map<String, Object?> delta = <String, Object?>{};
      final State state = State(value: value, delta: delta);

      final Map<String, Object?> cfg = state['cfg']! as Map<String, Object?>;
      cfg['b'] = 2;
      expect(state.hasDelta(), isTrue);
      delta.clear();

      cfg['bad'] = DateTime.utc(2026);
      expect(state.hasDelta(), isFalse);
      cfg.remove('bad');
      expect(state.hasDelta(), isFalse);
      expect(delta, isEmpty);
    });

    test('list container resumes tracking after popping non-JSON item', () {
      final Map<String, Object?> value = <String, Object?>{
        'items': <Object?>[1, 2],
      };
      final Map<String, Object?> delta = <String, Object?>{};
      final State state = State(value: value, delta: delta);

      final List<Object?> items = state['items']! as List<Object?>;
      items.add(DateTime.utc(2026));
      expect(state.hasDelta(), isFalse);

      items.removeLast();
      items.add(3);
      expect(state.hasDelta(), isTrue);
      expect(delta['items'], <Object?>[1, 2, 3]);
    });

    test('assigned container mutated with non-JSON tracks subsequent removal', () {
      final Map<String, Object?> value = <String, Object?>{};
      final Map<String, Object?> delta = <String, Object?>{};
      final State state = State(value: value, delta: delta);

      final Map<String, Object?> cfg = <String, Object?>{'a': 1};
      state['cfg'] = cfg;
      // Reading back from State registers the snapshot for subsequent nested mutations.
      final Map<String, Object?> tracked = state['cfg']! as Map<String, Object?>;
      tracked['t'] = DateTime.utc(2026);
      expect(state.hasDelta(), isTrue);
      delta.clear();

      tracked.remove('t');
      expect(state.hasDelta(), isTrue);
      expect(delta['cfg'], <String, Object?>{'a': 1});
    });
  });

  group('InMemoryMemoryService keycap emoji splitting (2a6261888)', () {
    test('splits digit keycap emoji from adjacent words', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            Event(
              id: 'e-install',
              invocationId: 'inv-1',
              author: 'user',
              content: Content.userText('1️⃣Install the package'),
            ),
            Event(
              id: 'e-step',
              invocationId: 'inv-2',
              author: 'user',
              content: Content.userText('Step1️⃣ complete'),
            ),
          ],
        ),
      );

      final SearchMemoryResponse installRes = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'Install',
      );
      expect(installRes.memories.map((MemoryEntry m) => m.id), <String>[
        'e-install',
      ]);

      final SearchMemoryResponse keycapRes = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: '1️⃣',
      );
      expect(keycapRes.memories, hasLength(2));

      final SearchMemoryResponse stepRes = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'Step',
      );
      expect(stepRes.memories.map((MemoryEntry m) => m.id), <String>[
        'e-step',
      ]);
    });

    test('SqliteMemoryService matches Step1️⃣ over Room 1 for FTS on and off', () async {
      for (final String ftsMode in <String>['on', 'off']) {
        final Directory tempDir = Directory.systemTemp.createTempSync(
          'adk_sqlite_keycap_${ftsMode}_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final SqliteMemoryService service = SqliteMemoryService(
          '${tempDir.path}/mem.db',
          fts: ftsMode,
        );
        addTearDown(service.close);

        await service.addSessionToMemory(
          Session(
            id: 's1',
            appName: 'app',
            userId: 'u1',
            events: <Event>[
              Event(
                id: 'e-step',
                invocationId: 'inv-1',
                author: 'user',
                content: Content.userText('Step1️⃣'),
              ),
              Event(
                id: 'e-room',
                invocationId: 'inv-2',
                author: 'user',
                content: Content.userText('Room 1'),
              ),
            ],
          ),
        );

        final SearchMemoryResponse res = await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'Step1️⃣',
        );
        expect(
          res.memories.map((MemoryEntry m) => m.id).toList(),
          <String>['e-step'],
          reason: 'fts=$ftsMode',
        );
      }
    });
  });
}
