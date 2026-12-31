import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _NoopModel extends BaseLlm {
  _NoopModel() : super(model: 'noop');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('ok'));
  }
}

void main() {
  group('Rewind state type restoration (345588edf)', () {
    test('stateValuesEqualForRewind distinguishes int vs double at every nesting level', () {
      expect(stateValuesEqualForRewind(1, 1.0), isFalse);
      expect(stateValuesEqualForRewind(0, 0.0), isFalse);
      expect(stateValuesEqualForRewind(1, 1), isTrue);
      expect(stateValuesEqualForRewind(1.0, 1.0), isTrue);
      expect(
        stateValuesEqualForRewind(
          <Object?, Object?>{1: 'v'},
          <Object?, Object?>{1.0: 'v'},
        ),
        isFalse,
      );
      expect(
        stateValuesEqualForRewind(
          <String, Object?>{'a': 1},
          <String, Object?>{'a': 1.0},
        ),
        isFalse,
      );
      expect(
        stateValuesEqualForRewind(<Object?>{1}, <Object?>{1.0}),
        isFalse,
      );
      expect(
        stateValuesEqualForRewind(<Object?>[1, 2], <Object?>[1.0, 2]),
        isFalse,
      );
      expect(
        stateValuesEqualForRewind(
          <String, Object?>{'n': <Object?>[1, <Object?, Object?>{2: 3}]},
          <String, Object?>{'n': <Object?>[1, <Object?, Object?>{2: 3}]},
        ),
        isTrue,
      );
    });

    test('runner.rewindAsync restores original int type when later value is equal double', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final Runner runner = Runner(
        appName: 'rewind_type_app',
        agent: LlmAgent(name: 'root', model: _NoopModel()),
        sessionService: sessionService,
      );
      final Session session = await sessionService.createSession(
        appName: 'rewind_type_app',
        userId: 'u1',
        sessionId: 's1',
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-1',
          author: 'root',
          actions: EventActions(
            stateDelta: <String, Object?>{
              'count': 1,
              'byKey': <String, Object?>{'one': 1},
              'numList': <Object?>[1],
            },
          ),
        ),
      );
      await sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv-2',
          author: 'root',
          actions: EventActions(
            stateDelta: <String, Object?>{
              'count': 1.0,
              'byKey': <String, Object?>{'one': 1.0},
              'numList': <Object?>[1.0],
            },
          ),
        ),
      );

      await runner.rewindAsync(
        userId: 'u1',
        sessionId: 's1',
        rewindBeforeInvocationId: 'inv-2',
      );

      final Session? rewound = await sessionService.getSession(
        appName: 'rewind_type_app',
        userId: 'u1',
        sessionId: 's1',
      );
      expect(rewound!.state['count'], isA<int>());
      expect(rewound.state['count'], 1);
      final Map<String, Object?> byKey =
          (rewound.state['byKey']! as Map).cast<String, Object?>();
      expect(byKey['one'], isA<int>());
      final List<Object?> numList = rewound.state['numList']! as List<Object?>;
      expect(numList.single, isA<int>());
    });
  });

  group('Scoped task input with includeContents none (827e6ed47)', () {
    test('keeps scoped task input on first turn and avoids duplicating resume reply', () {
      final Event delegatingCall = Event(
        invocationId: 'inv-1',
        author: 'coordinator',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'worker',
              args: <String, dynamic>{'task': 'Draft release notes'},
              id: 'scope-1',
            ),
          ],
        ),
      );

      // First turn: no in-scope user message yet, scoped call args must still appear.
      final List<Content> firstTurn = getCurrentTurnContents(
        currentBranch: null,
        events: <Event>[delegatingCall],
        agentName: 'worker',
        isolationScope: 'scope-1',
        invocationId: 'inv-1',
      );
      expect(firstTurn, hasLength(1));
      expect(firstTurn.single.role, 'user');
      expect(
        firstTurn.single.parts.single.text,
        contains('Draft release notes'),
      );

      // Resume turn: resume reply equals userContent, must not be duplicated.
      final Content resumeContent = Content.userText('Use bullet points');
      final Event resumeReply = Event(
        invocationId: 'inv-2',
        author: 'user',
        isolationScope: 'scope-1',
        content: resumeContent,
      );
      final List<Content> resumed = getCurrentTurnContents(
        currentBranch: null,
        events: <Event>[delegatingCall, resumeReply],
        agentName: 'worker',
        isolationScope: 'scope-1',
        userContent: resumeContent,
        invocationId: 'inv-2',
      );
      final List<String?> texts = resumed
          .expand((Content c) => c.parts)
          .map((Part p) => p.text)
          .toList();
      expect(
        texts.where((String? t) => t == 'Use bullet points'),
        hasLength(1),
      );
      expect(
        texts.any((String? t) => t != null && t.contains('Draft release notes')),
        isTrue,
      );
    });

    test('buildTaskInputUserContent skips functionResponse userContent fallback', () {
      final Content toolResultUserContent = Content(
        role: 'user',
        parts: <Part>[
          Part.fromFunctionResponse(
            name: 'lookup',
            response: <String, dynamic>{'ok': true},
            id: 'fc-1',
          ),
        ],
      );
      expect(
        buildTaskInputUserContent(
          events: const <Event>[],
          isolationScope: 'scope-2',
          userContent: toolResultUserContent,
        ),
        isNull,
      );
    });

    test('unscoped non-relayable peer event returns empty contents', () {
      final Event signatureOnlyPeer = Event(
        invocationId: 'inv-1',
        author: 'other_agent',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part(text: 'internal', thought: true),
          ],
        ),
      );
      final List<Content> contents = getCurrentTurnContents(
        currentBranch: null,
        events: <Event>[signatureOnlyPeer],
        agentName: 'worker',
      );
      expect(contents, isEmpty);
    });

    test('scoped single_turn agent does not inherit caller delegating call args', () {
      final Event delegatingCall = Event(
        invocationId: 'inv-1',
        author: 'coordinator',
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'worker',
              args: <String, dynamic>{'task': 'Secret parent arg'},
              id: 'scope-st',
            ),
          ],
        ),
      );
      final List<Content> contents = getCurrentTurnContents(
        currentBranch: null,
        events: <Event>[delegatingCall],
        agentName: 'worker',
        isolationScope: 'scope-st',
        isSingleTurn: true,
        invocationId: 'inv-1',
      );
      expect(contents, isEmpty);
    });
  });

  group('Workflow rerun hold until recorded join (c59d01d63)', () {
    test('completed static node increments runCounter on rerun', () async {
      final List<int> runCounts = <int>[];
      final FunctionNode nodeA = node(
        (WorkflowContext ctx, Object? input) {
          runCounts.add(ctx.nodeStates['a']?.runCounter ?? -1);
          if (runCounts.length == 1) {
            ctx.route = 'rerun';
            return 'first';
          }
          return 'done';
        },
        name: 'a',
      );
      final FunctionNode nodeB = node(
        (WorkflowContext ctx, Object? input) => 'back',
        name: 'b',
      );
      final Workflow workflow = Workflow(
        name: 'rerun_wf',
        edges: <Edge>[
          Edge(fromNode: START, toNode: nodeA),
          Edge(fromNode: nodeA, toNode: nodeB, route: 'rerun'),
          Edge(fromNode: nodeB, toNode: nodeA),
        ],
        nodes: <BaseNode>[nodeA, nodeB],
      );
      final WorkflowResult result = await workflow.runWorkflow(input: 'go');
      expect(result.outputs['a'], 'done');
      expect(runCounts, <int>[1, 2]);
    });
  });
}
