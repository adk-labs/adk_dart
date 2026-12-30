import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

Event _interruptEvent({
  required String invocationId,
  required String nodePath,
  required String interruptId,
  String author = 'agent',
  String toolName = 'ask_user',
  Map<String, Object?> args = const <String, Object?>{},
  bool longRunning = true,
}) {
  return Event(
    invocationId: invocationId,
    author: author,
    nodeInfo: NodeInfo(path: nodePath),
    longRunningToolIds: longRunning ? <String>{interruptId} : null,
    content: Content(
      role: 'model',
      parts: <Part>[
        Part.fromFunctionCall(name: toolName, args: args, id: interruptId),
      ],
    ),
  );
}

Event _sealEvent({
  required String invocationId,
  required String nodePath,
  required String interruptId,
  String author = 'user',
  String errorCode = 'CANCELLED',
}) {
  return Event(
    invocationId: invocationId,
    author: author,
    nodeInfo: NodeInfo(path: nodePath),
    errorCode: errorCode,
    content: Content(
      role: 'user',
      parts: <Part>[
        Part.fromFunctionResponse(
          name: 'ask_user',
          response: <String, Object?>{'error': errorCode},
          id: interruptId,
        ),
      ],
    ),
  );
}

Event _userReply({
  required String invocationId,
  required String interruptId,
  Map<String, Object?> response = const <String, Object?>{'result': 'ok'},
  String? branch,
}) {
  return Event(
    invocationId: invocationId,
    author: 'user',
    branch: branch,
    content: Content(
      role: 'user',
      parts: <Part>[
        Part.fromFunctionResponse(
          name: 'ask_user',
          response: response,
          id: interruptId,
        ),
      ],
    ),
  );
}

Future<Context> _makeContext({
  required List<Event> events,
  String invocationId = 'inv-1',
  String workflowPath = 'wf@1',
}) async {
  final InMemorySessionService sessionService = InMemorySessionService();
  final Session session = await sessionService.createSession(
    appName: 'app',
    userId: 'u1',
    sessionId: 's1',
  );
  session.events.addAll(events);
  final InvocationContext invCtx = InvocationContext(
    invocationId: invocationId,
    agent: Agent(name: 'root', model: 'gemini-2.5-flash'),
    session: session,
    sessionService: sessionService,
    nodePath: workflowPath,
  );
  return Context(invCtx);
}

void main() {
  group('Workflow InterruptTracker & ReplayManager (16cba76fc)', () {
    test('isUserReply rejects synthetic error responses authored by user', () {
      expect(isUserReply(_userReply(invocationId: 'i1', interruptId: 'c1')), isTrue);
      expect(
        isUserReply(_sealEvent(invocationId: 'i1', nodePath: '', interruptId: 'c1')),
        isFalse,
      );
    });

    test('ownedInterruptIds enforces path ownership for wf_auth and wf_tool_confirmation', () {
      final Event wrongAuth = _interruptEvent(
        invocationId: 'i1',
        nodePath: 'wf@1/peer@1',
        interruptId: 'wf_auth:wf@1/tool@1',
      );
      expect(ownedInterruptIds(wrongAuth), isEmpty);
      expect(isTerminalWorkflowEvent(wrongAuth), isFalse);

      final Event rightAuth = _interruptEvent(
        invocationId: 'i1',
        nodePath: 'wf@1/tool@1',
        interruptId: 'wf_auth:wf@1/tool@1',
      );
      expect(ownedInterruptIds(rightAuth), <String>{'wf_auth:wf@1/tool@1'});
      expect(isTerminalWorkflowEvent(rightAuth), isTrue);

      final Event wrongConfirm = _interruptEvent(
        invocationId: 'i1',
        nodePath: 'wf@1/peer@1',
        interruptId: 'wf_tool_confirmation:wf@1/tool@1',
      );
      expect(ownedInterruptIds(wrongConfirm), isEmpty);
      expect(isTerminalWorkflowEvent(wrongConfirm), isFalse);
    });

    test('path-scoped seal preserves sibling emitter and its schema', () {
      final InterruptTracker tracker = InterruptTracker();
      final Event a = _interruptEvent(
        invocationId: 'inv-1',
        nodePath: 'wf@1/a@1',
        interruptId: 'shared',
        args: <String, Object?>{'source': 'a'},
      );
      final Event b = _interruptEvent(
        invocationId: 'inv-1',
        nodePath: 'wf@1/b@1',
        interruptId: 'shared',
        args: <String, Object?>{'source': 'b'},
      );
      tracker.record(a, 'wf@1/a@1');
      tracker.record(b, 'wf@1/b@1');

      final List<(String, String)> closed = tracker.seal(
        _sealEvent(invocationId: 'inv-1', nodePath: 'wf@1/a@1', interruptId: 'shared'),
        'wf@1/a@1',
      );
      expect(closed, <(String, String)>[('shared', 'wf@1/a@1')]);

      final List<InterruptReply>? replies = tracker.replies(
        _userReply(invocationId: 'inv-1', interruptId: 'shared'),
      );
      expect(replies, hasLength(1));
      expect(replies!.single.owner, 'wf@1/b@1');
      expect(identical(replies.single.source, b), isTrue);
    });

    test('pathless abort closes branch-answered call but skips direct-answered call', () {
      final InterruptTracker branchTracker = InterruptTracker();
      branchTracker.record(
        _interruptEvent(invocationId: 'inv-1', nodePath: 'wf@1/a@1', interruptId: 'call-1'),
        'wf@1/a@1',
      );
      final List<InterruptReply>? branchReplies = branchTracker.replies(
        _userReply(
          invocationId: 'inv-1',
          interruptId: 'nested-call',
          branch: 'wf@1.a@call-1',
        ),
      );
      expect(branchReplies, hasLength(1));
      expect(
        branchTracker.seal(
          _sealEvent(invocationId: 'inv-1', nodePath: '', interruptId: 'call-1'),
          '',
        ),
        <(String, String)>[('call-1', 'wf@1/a@1')],
      );

      final InterruptTracker directTracker = InterruptTracker();
      directTracker.record(
        _interruptEvent(invocationId: 'inv-1', nodePath: 'wf@1/a@1', interruptId: 'call-2'),
        'wf@1/a@1',
      );
      directTracker.replies(_userReply(invocationId: 'inv-1', interruptId: 'call-2'));
      expect(
        directTracker.seal(
          _sealEvent(invocationId: 'inv-1', nodePath: '', interruptId: 'call-2'),
          '',
        ),
        isEmpty,
      );
    });

    test('wf_auth and wf_tool_confirmation reject branch replies', () {
      final InterruptTracker tracker = InterruptTracker();
      tracker.record(
        _interruptEvent(
          invocationId: 'inv-1',
          nodePath: 'wf@1/tool@1',
          interruptId: 'wf_auth:wf@1/tool@1',
        ),
        'wf@1/tool@1',
      );

      final List<InterruptReply>? branchAttempt = tracker.replies(
        _userReply(
          invocationId: 'inv-1',
          interruptId: 'other-call',
          branch: 'wf@1.tool@wf_auth:wf@1/tool@1',
        ),
      );
      expect(branchAttempt, isNull);

      final List<InterruptReply>? directAttempt = tracker.replies(
        _userReply(
          invocationId: 'inv-1',
          interruptId: 'wf_auth:wf@1/tool@1',
        ),
      );
      expect(directAttempt, hasLength(1));
    });

    test('throws WorkflowDataError when two emitters share one direct-child owner', () {
      final InterruptTracker tracker = InterruptTracker();
      tracker.record(
        _interruptEvent(
          invocationId: 'inv-1',
          nodePath: 'wf@1/a@1',
          interruptId: 'dup',
        ),
        'a@1',
      );
      tracker.record(
        _interruptEvent(
          invocationId: 'inv-1',
          nodePath: 'wf@1/a@1/nested@1',
          interruptId: 'dup',
        ),
        'a@1',
      );

      expect(
        () => tracker.replies(
          _userReply(invocationId: 'inv-1', interruptId: 'dup'),
        ),
        throwsA(isA<WorkflowDataError>()),
      );
    });

    test('ReplayManager resets cached index after ambiguous reply error', () async {
      final ReplayManager manager = ReplayManager();
      final Event e1 = _interruptEvent(
        invocationId: 'inv-1',
        nodePath: 'wf@1/a@1',
        interruptId: 'dup',
      );
      final Event e2 = _interruptEvent(
        invocationId: 'inv-1',
        nodePath: 'wf@1/b@1',
        interruptId: 'dup',
      );
      final Event reply = _userReply(invocationId: 'inv-1', interruptId: 'dup');
      final Context ctx = await _makeContext(events: <Event>[e1, e2, reply]);

      expect(
        () => manager.scanWorkflowEvents(ctx, workflowPath: 'wf@1'),
        throwsA(isA<WorkflowDataError>()),
      );

      // Remove the conflicting emitter and verify retry rebuilds cleanly.
      ctx.invocationContext.session.events
        ..clear()
        ..addAll(<Event>[e1, reply]);
      expect(
        manager.scanWorkflowEvents(ctx, workflowPath: 'wf@1'),
        <String>['a@1'],
      );
    });

    test('user-authored error seal is not indexed as a root user prompt', () async {
      final ReplayManager manager = ReplayManager();
      final Event e1 = _interruptEvent(
        invocationId: 'inv-1',
        nodePath: 'wf@1/a@1',
        interruptId: 'call-1',
      );
      final Event seal = _sealEvent(
        invocationId: 'inv-1',
        nodePath: '',
        interruptId: 'call-1',
      );
      final Event b = Event(
        invocationId: 'inv-1',
        author: 'b',
        nodeInfo: NodeInfo(path: 'wf@1/b@1/sub@1'),
        output: 'done',
      );
      final Context ctx = await _makeContext(events: <Event>[e1, seal, b]);
      final List<Event> rehydrated = manager.getEventsForRehydration(
        ctx,
        'wf@1/b@1/sub@1',
      );
      expect(rehydrated.contains(seal), isFalse);
    });
  });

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
