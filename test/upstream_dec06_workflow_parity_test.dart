import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _CapturingSingleTurnModel extends BaseLlm {
  _CapturingSingleTurnModel() : super(model: 'gemini-2.5-flash');

  final List<List<Content>> seenRequests = <List<Content>>[];
  int callCount = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    seenRequests.add(request.contents.map((Content c) => c.copyWith()).toList());
    yield LlmResponse(
      content: Content.modelText('final answer after resume'),
      turnComplete: true,
    );
  }
}

class _CustomItemNode extends Node {
  _CustomItemNode({
    required super.name,
    super.rerunOnResume,
    super.parallelWorker,
    super.maxParallelWorkers,
  });

  _CustomItemNode copyWith({
    String? name,
    bool? rerunOnResume,
    bool? parallelWorker,
    int? maxParallelWorkers,
  }) {
    final bool nextParallel = parallelWorker ?? this.parallelWorker;
    return _CustomItemNode(
      name: name ?? this.name,
      rerunOnResume: resolveClonedRerunOnResume(
        rerunOnResumeOverride: rerunOnResume,
        nextParallelWorker: nextParallel,
      ),
      parallelWorker: nextParallel,
      maxParallelWorkers: nextParallel
          ? (maxParallelWorkers ?? this.maxParallelWorkers)
          : null,
    );
  }

  @override
  FutureOr<Object?> run(WorkflowContext context, Object? nodeInput) =>
      nodeInput;
}

void main() {
  group('b20736916: restore single-turn node input when resuming a workflow', () {
    test('inserts transient node input before first active node event on resume and removes on exit', () async {
      final _CapturingSingleTurnModel model = _CapturingSingleTurnModel();
      final LlmAgent agent = LlmAgent(
        name: 'worker',
        model: model,
        instruction: 'Process node input.',
        mode: 'single_turn',
      );
      final AgentNode agentNode = AgentNode(agent: agent);

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );

      // Simulate persisted events from the paused turn:
      // 1. Root user message
      // 2. Node's model function call (at nodePath wf@1/worker@1)
      // 3. Trailing user function response carrying confirmation/tool response
      final Event rootUser = Event(
        invocationId: 'inv-1',
        author: 'user',
        content: Content.userText('parent workflow message'),
        timestamp: 100.0,
      );
      final Event modelCall = Event(
        invocationId: 'inv-1',
        author: 'worker',
        nodeInfo: NodeInfo(path: 'wf@1/worker@1'),
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              id: 'fc-1',
              name: 'dangerous_tool',
              args: <String, dynamic>{'x': 1},
            ),
          ],
        ),
        timestamp: 200.0,
      );
      final Event toolResponse = Event(
        invocationId: 'inv-1',
        author: 'user',
        content: Content(
          role: 'user',
          parts: <Part>[
            Part.fromFunctionResponse(
              id: 'fc-1',
              name: 'dangerous_tool',
              response: <String, dynamic>{'ok': true},
            ),
          ],
        ),
        timestamp: 300.0,
      );
      session.events.addAll(<Event>[rootUser, modelCall, toolResponse]);

      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-1',
        agent: agent,
        session: session,
        nodePath: 'wf@1/worker@1',
      );
      final WorkflowContext wfCtx = WorkflowContext(
        invocationContext: invCtx,
        resumeInputs: <String, Object?>{'fc-1': <String, Object?>{'ok': true}},
      );

      final Object? output = await agentNode.run(
        wfCtx,
        'node specific payload',
      );
      expect(output, 'final answer after resume');
      expect(model.seenRequests, hasLength(1));

      final List<Content> sent = model.seenRequests.single;
      // The restored node input must appear BEFORE the model function call
      // and the trailing user function response must remain last.
      final int restoredIdx = sent.indexWhere(
        (Content c) =>
            c.role == 'user' &&
            c.parts.any((Part p) => p.text == 'node specific payload'),
      );
      final int callIdx = sent.indexWhere(
        (Content c) =>
            c.role == 'model' &&
            c.parts.any((Part p) => p.functionCall?.id == 'fc-1'),
      );
      final int respIdx = sent.indexWhere(
        (Content c) =>
            c.role == 'user' &&
            c.parts.any((Part p) => p.functionResponse?.id == 'fc-1'),
      );
      expect(restoredIdx, greaterThanOrEqualTo(0));
      expect(callIdx, greaterThan(restoredIdx));
      expect(respIdx, greaterThan(callIdx));

      // Transient restored input event must be removed from session.events on exit.
      final bool stillInSession = session.events.any(
        (Event e) =>
            e.content?.parts.any(
              (Part p) => p.text == 'node specific payload',
            ) ??
            false,
      );
      expect(stillInSession, isFalse);
    });

    test('skips insertion when an input event for the node is already present', () async {
      final _CapturingSingleTurnModel model = _CapturingSingleTurnModel();
      final LlmAgent agent = LlmAgent(
        name: 'worker',
        model: model,
        mode: 'single_turn',
      );
      final AgentNode agentNode = AgentNode(agent: agent);

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      session.events.addAll(<Event>[
        Event(
          invocationId: 'inv-1',
          author: 'user',
          nodeInfo: NodeInfo(path: 'wf@1/worker@1'),
          content: Content.userText('existing node input'),
          timestamp: 150.0,
        ),
        Event(
          invocationId: 'inv-1',
          author: 'worker',
          nodeInfo: NodeInfo(path: 'wf@1/worker@1'),
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                id: 'fc-2',
                name: 'tool_a',
                args: <String, dynamic>{},
              ),
            ],
          ),
          timestamp: 200.0,
        ),
        Event(
          invocationId: 'inv-1',
          author: 'user',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                id: 'fc-2',
                name: 'tool_a',
                response: <String, dynamic>{'done': true},
              ),
            ],
          ),
          timestamp: 250.0,
        ),
      ]);

      final InvocationContext invCtx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-1',
        agent: agent,
        session: session,
        nodePath: 'wf@1/worker@1',
      );
      final WorkflowContext wfCtx = WorkflowContext(
        invocationContext: invCtx,
        resumeInputs: <String, Object?>{'fc-2': <String, Object?>{'done': true}},
      );

      await agentNode.run(wfCtx, 'duplicate payload');
      final List<Content> sent = model.seenRequests.single;
      expect(
        sent.where(
          (Content c) =>
              c.parts.any((Part p) => p.text == 'duplicate payload'),
        ),
        isEmpty,
      );
    });
  });

  group('b454d287d: preserve item rerunOnResume across Node cloning', () {
    test('parallelWorker Node preserves default false itemRerunOnResume across clone and unwrap', () {
      final _CustomItemNode parallel = _CustomItemNode(
        name: 'batch',
        parallelWorker: true,
        maxParallelWorkers: 4,
      );
      expect(parallel.rerunOnResume, isTrue);
      expect(parallel.itemRerunOnResume, isFalse);
      expect(parallel.hasExplicitRerunOnResume, isFalse);

      // Cloning with parallelWorker: true keeps outer true and inner item false.
      final _CustomItemNode clonedParallel = parallel.copyWith(name: 'batch_2');
      expect(clonedParallel.parallelWorker, isTrue);
      expect(clonedParallel.rerunOnResume, isTrue);
      expect(clonedParallel.itemRerunOnResume, isFalse);
      expect(clonedParallel.hasExplicitRerunOnResume, isFalse);
      expect(clonedParallel.maxParallelWorkers, 4);

      // Unwrapping with parallelWorker: false restores item default false.
      final _CustomItemNode unwrapped = parallel.copyWith(
        parallelWorker: false,
      );
      expect(unwrapped.parallelWorker, isFalse);
      expect(unwrapped.rerunOnResume, isFalse);
      expect(unwrapped.itemRerunOnResume, isFalse);
      expect(unwrapped.maxParallelWorkers, isNull);
    });

    test('parallelWorker Node preserves explicit item rerunOnResume=true and validates maxParallelWorkers', () {
      final _CustomItemNode explicit = _CustomItemNode(
        name: 'batch_explicit',
        parallelWorker: true,
        rerunOnResume: true,
      );
      expect(explicit.rerunOnResume, isTrue);
      expect(explicit.itemRerunOnResume, isTrue);
      expect(explicit.hasExplicitRerunOnResume, isTrue);

      final _CustomItemNode unwrapped = explicit.copyWith(
        parallelWorker: false,
      );
      expect(unwrapped.rerunOnResume, isTrue);
      expect(unwrapped.itemRerunOnResume, isTrue);

      expect(
        () => _CustomItemNode(name: 'bad1', maxParallelWorkers: 2),
        throwsA(isA<WorkflowConfigurationError>()),
      );
      expect(
        () => _CustomItemNode(
          name: 'bad2',
          parallelWorker: true,
          maxParallelWorkers: 0,
        ),
        throwsA(isA<WorkflowConfigurationError>()),
      );
    });

    test('buildNode wraps parallelWorker LlmAgent without mutating the original agent', () {
      final LlmAgent agent = LlmAgent(
        name: 'item_agent',
        model: _CapturingSingleTurnModel(),
        parallelWorker: true,
        maxParallelWorkers: 3,
      );
      final BaseNode built = buildNode(agent);
      expect(built, isA<ParallelWorker>());
      expect((built as ParallelWorker).maxParallelWorkers, 3);
      // Original agent retains its parallelWorker configuration.
      expect(agent.parallelWorker, isTrue);
      expect(agent.maxParallelWorkers, 3);
    });
  });
}
