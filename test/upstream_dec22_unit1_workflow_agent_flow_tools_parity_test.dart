import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/tools/_function_response_utils.dart';
import 'package:adk_dart/src/workflow/workflow.dart' as wf;
import 'package:test/test.dart';

class _TimeoutParallelWorkerNode extends wf.Node {
  _TimeoutParallelWorkerNode({
    required super.name,
    super.retryConfig,
    super.timeout,
  }) : super(parallelWorker: true);

  int runAttempts = 0;

  @override
  Future<Object?> run(wf.WorkflowContext context, Object? input) async {
    runAttempts += 1;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    return 'done';
  }
}

class _ThrowingParallelWorkerNode extends wf.Node {
  _ThrowingParallelWorkerNode({
    required super.name,
    super.retryConfig,
  }) : super(parallelWorker: true);

  int runAttempts = 0;

  @override
  Future<Object?> run(wf.WorkflowContext context, Object? input) async {
    runAttempts += 1;
    throw StateError('worker failed');
  }
}

class _EchoModel extends BaseLlm {
  _EchoModel(String model) : super(model: model);

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('ok from $model'));
  }
}

void main() {
  group('eda8f0733: parallel worker Node retries never rerun whole worker', () {
    test('Node with parallelWorker=true does not retry on timeout', () async {
      final _TimeoutParallelWorkerNode worker = _TimeoutParallelWorkerNode(
        name: 'batch_worker',
        retryConfig: wf.RetryConfig(
          maxAttempts: 3,
          initialDelay: const Duration(milliseconds: 1),
        ),
        timeout: const Duration(milliseconds: 25),
      );
      final wf.Workflow workflow = wf.Workflow(
        name: 'wf_timeout',
        nodes: <wf.BaseNode>[worker],
        edges: <wf.Edge>[wf.Edge(fromNode: 'START', toNode: worker)],
      );
      final InMemoryRunner runner = InMemoryRunner(agent: workflow);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
      );
      await expectLater(
        () => runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('go'),
            )
            .toList(),
        throwsA(isA<wf.NodeTimeoutError>()),
      );
      expect(worker.runAttempts, 1);
    });

    test('Node with parallelWorker=true does not retry outer run() exceptions', () async {
      final _ThrowingParallelWorkerNode worker = _ThrowingParallelWorkerNode(
        name: 'throw_worker',
        retryConfig: wf.RetryConfig(
          maxAttempts: 3,
          initialDelay: const Duration(milliseconds: 1),
        ),
      );
      final wf.Workflow workflow = wf.Workflow(
        name: 'wf_throw',
        nodes: <wf.BaseNode>[worker],
        edges: <wf.Edge>[wf.Edge(fromNode: 'START', toNode: worker)],
      );
      final InMemoryRunner runner = InMemoryRunner(agent: workflow);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'u1',
      );
      await expectLater(
        () => runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('go'),
            )
            .toList(),
        throwsA(isA<StateError>()),
      );
      expect(worker.runAttempts, 1);
    });
  });

  group('46f96de27: LlmAgent transfer allowlist enforced on resume', () {
    Future<void> runResumeWithTransferTarget({
      required LlmAgent root,
      required LlmAgent active,
      required String targetName,
    }) async {
      final App app = App(
        name: 'transfer_app',
        rootAgent: root,
        resumabilityConfig: ResumabilityConfig(isResumable: true),
      );
      final InMemoryRunner runner = InMemoryRunner(app: app);
      final Session session = await runner.sessionService.createSession(
        appName: app.name,
        userId: 'u1',
        sessionId: 's1',
      );
      await runner.sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv1',
          author: 'user',
          content: Content.userText('start'),
        ),
      );
      if (!identical(active, root)) {
        await runner.sessionService.appendEvent(
          session: session,
          event: Event(
            invocationId: 'inv1',
            author: root.name,
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'transfer_to_agent',
                  response: const <String, Object?>{'result': null},
                  id: 'fc_to_active',
                ),
              ],
            ),
            actions: EventActions(transferToAgent: active.name),
          ),
        );
      }
      await runner.sessionService.appendEvent(
        session: session,
        event: Event(
          invocationId: 'inv1',
          author: active.name,
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'transfer_to_agent',
                response: const <String, Object?>{'result': null},
                id: 'fc_t1',
              ),
            ],
          ),
          actions: EventActions(transferToAgent: targetName),
        ),
      );
      await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's1',
            invocationId: 'inv1',
          )
          .toList();
    }

    test('rejects disallowed parent, peer, and unrelated target on resume', () async {
      final LlmAgent unrelated = LlmAgent(
        name: 'unrelated',
        model: _EchoModel('m_unrel'),
      );
      final LlmAgent branchB = LlmAgent(
        name: 'branch_b',
        model: _EchoModel('m_b'),
        subAgents: <BaseAgent>[unrelated],
      );
      final LlmAgent childNoParentNoPeer = LlmAgent(
        name: 'child_a',
        model: _EchoModel('m_a'),
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final LlmAgent root = LlmAgent(
        name: 'root',
        model: _EchoModel('m_root'),
        subAgents: <BaseAgent>[childNoParentNoPeer, branchB],
      );

      await expectLater(
        () => runResumeWithTransferTarget(
          root: root,
          active: childNoParentNoPeer,
          targetName: 'root',
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => runResumeWithTransferTarget(
          root: root,
          active: childNoParentNoPeer,
          targetName: 'branch_b',
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => runResumeWithTransferTarget(
          root: root,
          active: childNoParentNoPeer,
          targetName: 'unrelated',
        ),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => runResumeWithTransferTarget(
          root: root,
          active: childNoParentNoPeer,
          targetName: 'does_not_exist',
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('allows direct sub-agent target on resume', () async {
      final LlmAgent allowedChild = LlmAgent(
        name: 'allowed_child',
        model: _EchoModel('m_child'),
      );
      final LlmAgent root = LlmAgent(
        name: 'root',
        model: _EchoModel('m_root'),
        subAgents: <BaseAgent>[allowedChild],
      );
      await runResumeWithTransferTarget(
        root: root,
        active: root,
        targetName: 'allowed_child',
      );
    });
  });

  group('369dfd3be: tool-appended contents & findFunctionResponses', () {
    test('skips tool-appended and transient contents while isolating isTransientUserContent', () {
      final Content frContent = Content(
        role: 'user',
        parts: <Part>[
          Part.fromFunctionResponse(
            name: 'load_artifacts',
            response: const <String, Object?>{
              'artifact_names': <String>['doc.txt'],
            },
          ),
          Part.fromFunctionResponse(
            name: 'load_mcp_resource',
            response: const <String, Object?>{
              'resource_names': <String>['res://a'],
            },
          ),
        ],
      );
      final LlmRequest request = LlmRequest(contents: <Content>[frContent]);
      final Content appended = Content(
        role: 'user',
        parts: <Part>[Part.text('Artifact doc.txt is:')],
      );
      appendToolContent(request, appended);
      request.insertTransientUserContent(<Content>[
        Content.userText('transient note'),
      ]);

      expect(isToolAppendedContent(request, appended), isTrue);
      expect(isTransientUserContent(request, appended), isFalse);
      expect(lastNonTransientContent(request), same(appended));

      expect(
        findFunctionResponses(request, name: 'load_artifacts'),
        hasLength(1),
      );
      expect(
        findFunctionResponses(request, name: 'load_mcp_resource'),
        hasLength(1),
      );

      // Clone preserves tool-appended tracking on copied Content instances.
      final LlmRequest clone = request.sanitizedForModelCall();
      expect(
        clone.contents.any((Content c) => isToolAppendedContent(clone, c)),
        isTrue,
      );
      expect(
        findFunctionResponses(clone, name: 'load_mcp_resource'),
        hasLength(1),
      );

      // A new real user turn stops backwards lookup.
      request.contents.add(Content.userText('next turn'));
      expect(findFunctionResponses(request, name: 'load_artifacts'), isEmpty);
    });

    test('LoadArtifactsTool still locates its response after trailing transient and tool-appended content', () async {
      final InMemoryArtifactService artifactService = InMemoryArtifactService();
      await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        filename: 'note.txt',
        artifact: Part.fromInlineData(
          mimeType: 'text/plain',
          data: 'hello artifact'.codeUnits,
        ),
      );
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
      );
      final InvocationContext ctx = InvocationContext(
        invocationId: 'inv1',
        agent: LlmAgent(name: 'a', model: _EchoModel('m')),
        session: session,
        sessionService: sessionService,
        artifactService: artifactService,
      );
      final ToolContext toolContext = Context(ctx);
      final LlmRequest request = LlmRequest(
        contents: <Content>[
          Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'load_artifacts',
                response: const <String, Object?>{
                  'artifact_names': <String>['note.txt'],
                },
              ),
            ],
          ),
        ],
      );
      appendToolContent(request, Content.userText('other loader output'));
      request.insertTransientUserContent(<Content>[
        Content.userText('transient instruction'),
      ]);

      final LoadArtifactsTool tool = LoadArtifactsTool();
      await tool.processLlmRequest(
        toolContext: toolContext,
        llmRequest: request,
      );

      expect(request.toolAppendedContents, hasLength(2));
      expect(
        request.toolAppendedContents.last.parts
            .any((Part p) => (p.text ?? '').contains('Artifact note.txt is:')),
        isTrue,
      );
    });
  });

  group('ab5c9ec5f: getCurrentTurnContents skips rewound user messages', () {
    test('anchors on earlier live user message when later turn was rewound', () {
      final Event e1 = Event(
        id: 'e1',
        invocationId: 'inv1',
        author: 'user',
        content: Content.userText('keep me'),
      );
      final Event e2 = Event(
        id: 'e2',
        invocationId: 'inv1',
        author: 'agent',
        content: Content.modelText('ok'),
      );
      final Event e3 = Event(
        id: 'e3',
        invocationId: 'inv2',
        author: 'user',
        content: Content.userText('rewound'),
      );
      final Event e4 = Event(
        id: 'e4',
        invocationId: 'inv2',
        author: 'model',
        content: Content.modelText('bad'),
      );
      final Event rw = Event(
        id: 'rw',
        invocationId: 'inv3',
        author: 'user',
        actions: EventActions(rewindBeforeInvocationId: 'inv2'),
      );

      final List<Content> contents = getCurrentTurnContents(
        currentBranch: null,
        events: <Event>[e1, e2, e3, e4, rw],
        agentName: 'agent',
      );
      expect(contents, hasLength(2));
      expect(contents.first.parts.first.text, 'keep me');
      expect(contents.last.parts.first.text, 'ok');
    });
  });
}
