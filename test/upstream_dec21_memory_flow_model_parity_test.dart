import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

Event _textEvent({
  required String id,
  required String invocationId,
  required String text,
  String author = 'user',
  double timestamp = 1.0,
}) {
  return Event(
    id: id,
    invocationId: invocationId,
    author: author,
    timestamp: timestamp,
    content: Content.userText(text),
  );
}

Event _rewindEvent({
  required String id,
  required String invocationId,
  required String targetInvocationId,
  double timestamp = 10.0,
}) {
  return Event(
    id: id,
    invocationId: invocationId,
    author: 'user',
    timestamp: timestamp,
    actions: EventActions(rewindBeforeInvocationId: targetInvocationId),
  );
}

void main() {
  group('InMemoryMemoryService rewind snapshot parity (03ffd0692)', () {
    test('older session snapshot cannot resurrect rewound events or unseen sibling events', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      final Event e1 = _textEvent(
        id: 'e1',
        invocationId: 'inv1',
        text: 'keep alpha fact',
        timestamp: 1.0,
      );
      final Event e2 = _textEvent(
        id: 'e2',
        invocationId: 'inv2',
        text: 'rewound beta secret',
        timestamp: 2.0,
      );
      final Event e2Unseen = _textEvent(
        id: 'e2_unseen',
        invocationId: 'inv2',
        text: 'unseen gamma secret',
        timestamp: 2.5,
      );
      final Event rewind = _rewindEvent(
        id: 'rw1',
        invocationId: 'inv3',
        targetInvocationId: 'inv2',
        timestamp: 3.0,
      );
      final Event e4 = _textEvent(
        id: 'e4',
        invocationId: 'inv4',
        text: 'live delta note',
        timestamp: 4.0,
      );

      // Rewound session snapshot added first (contains e2 + rewind + e4).
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[e1, e2, rewind, e4],
        ),
      );

      // Stale snapshot taken before the rewind arrives later, including an
      // unseen event from the rewound invocation inv2.
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[e1, e2, e2Unseen],
        ),
      );

      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'alpha',
        )).memories,
        hasLength(1),
      );
      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'beta',
        )).memories,
        isEmpty,
      );
      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'gamma',
        )).memories,
        isEmpty,
      );
      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'delta',
        )).memories,
        hasLength(1),
      );
    });

    test('rewind target unseen before rewind blocks older snapshot from restoring it', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      final Event e1 = _textEvent(
        id: 'e1',
        invocationId: 'inv1',
        text: 'baseline memory',
      );
      final Event rewind = _rewindEvent(
        id: 'rw1',
        invocationId: 'inv3',
        targetInvocationId: 'inv2',
      );

      // Add only e1 + rewind (inv2 was never seen by memory service).
      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        events: <Event>[e1, rewind],
      );

      // Now an older snapshot containing inv2 arrives.
      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        events: <Event>[
          _textEvent(
            id: 'e2_late',
            invocationId: 'inv2',
            text: 'should stay rewound',
          ),
        ],
      );

      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'should stay rewound',
        )).memories,
        isEmpty,
      );

      // Same invocation ID in a DIFFERENT session is unaffected.
      await service.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's2',
        events: <Event>[
          _textEvent(
            id: 'other_e2',
            invocationId: 'inv2',
            text: 'other session memory',
          ),
        ],
      );

      expect(
        (await service.searchMemory(
          appName: 'app',
          userId: 'u1',
          query: 'other session',
        )).memories,
        hasLength(1),
      );
    });
  });
}
