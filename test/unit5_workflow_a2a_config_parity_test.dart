import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/workflow/workflow.dart' as wf;
import 'package:test/test.dart';

class _CustomFormatSubError extends FormatException {
  const _CustomFormatSubError() : super('bad format');
}

class _CustomStateSubError extends StateError {
  _CustomStateSubError() : super('bad state');
}

class _UnmatchedError implements Exception {
  const _UnmatchedError();
}

class _ArtifactTool extends BaseTool {
  _ArtifactTool() : super(name: 'artifact_writer', description: 'writes');

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    toolContext.state['k'] = 'v';
    await toolContext.saveArtifact('note.txt', Part.text('hello'));
    return 'ok';
  }
}

class _RecordingClient implements A2aClient {
  _RecordingClient(this._responseFactory);

  final Stream<Object> Function() _responseFactory;
  final List<A2aMessage> requests = <A2aMessage>[];

  @override
  Stream<Object> sendMessage({
    required A2aMessage request,
    Map<String, Object?>? requestMetadata,
    A2aClientCallContext? context,
  }) {
    requests.add(request);
    return _responseFactory();
  }
}

class _RecordingClientFactory implements A2aClientFactory {
  _RecordingClientFactory(this._client);

  final A2aClient _client;
  AgentCard? createdFor;

  @override
  A2aClient create(AgentCard agentCard) {
    createdFor = agentCard;
    return _client;
  }
}

String _encodeA2aParts(List<A2aPart> parts) {
  return jsonEncode(
    parts.map((A2aPart p) {
      final A2aPartRoot root = p.root;
      if (root is A2aTextPart) {
        return <String, Object?>{'kind': 'text', 'text': root.text};
      }
      if (root is A2aDataPart) {
        return <String, Object?>{'kind': 'data', 'data': root.data};
      }
      return <String, Object?>{'kind': 'other'};
    }).toList(),
  );
}

InvocationContext _a2aContext({
  required BaseAgent agent,
  required List<Event> events,
  String? isolationScope,
}) {
  final Session session = Session(
    id: 'session-unit5',
    appName: 'app',
    userId: 'user',
    events: events,
  );
  return InvocationContext(
    sessionService: InMemorySessionService(),
    invocationId: 'inv-unit5',
    agent: agent,
    session: session,
    isolationScope: isolationScope,
  );
}

void main() {
  group('Unit 5 Workflow parity', () {
    test(
      'streams node events live before slower downstream nodes finish and orders checkpoints before outputs',
      () async {
        final Completer<void> allowSecondFinish = Completer<void>();
        final List<Event> receivedLive = <Event>[];

        final wf.Workflow workflow = wf.Workflow(
          name: 'live_stream_wf',
          nodes: <wf.BaseNode>[
            wf.node((wf.WorkflowContext _, Object? _) => 'fast-out', name: 'a'),
            wf.node((wf.WorkflowContext _, Object? input) async {
              await allowSecondFinish.future;
              return 'slow:$input';
            }, name: 'b'),
          ],
          edges: <wf.Edge>[
            wf.Edge(fromNode: wf.START, toNode: 'a'),
            wf.Edge(fromNode: 'a', toNode: 'b'),
          ],
        );

        final InvocationContext ctx = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv-live-stream',
          agent: workflow,
          session: Session(id: 's', appName: 'app', userId: 'u'),
          resumabilityConfig: ResumabilityConfig(isResumable: true),
        );

        final Completer<void> sawAOutput = Completer<void>();
        final Completer<void> done = Completer<void>();
        final StreamSubscription<Event> sub = workflow.runAsync(ctx).listen(
          (Event event) {
            receivedLive.add(event);
            if (event.author == 'a' && !sawAOutput.isCompleted) {
              sawAOutput.complete();
            }
          },
          onDone: done.complete,
        );

        await sawAOutput.future.timeout(const Duration(seconds: 2));
        expect(allowSecondFinish.isCompleted, isFalse);
        expect(
          receivedLive.first.actions.agentState,
          isNotNull,
          reason: 'Initial checkpoint should arrive before node output events',
        );

        allowSecondFinish.complete();
        await done.future.timeout(const Duration(seconds: 2));
        await sub.cancel();

        final int aOutputIdx = receivedLive.indexWhere(
          (Event e) => e.author == 'a' && e.content != null,
        );
        final int bOutputIdx = receivedLive.indexWhere(
          (Event e) => e.author == 'b' && e.content != null,
        );
        expect(aOutputIdx, greaterThan(0));
        expect(bOutputIdx, greaterThan(aOutputIdx));
      },
    );

    test('strips resume_inputs from serialized checkpoint agentState', () async {
      final wf.Workflow workflow = wf.Workflow(
        name: 'checkpoint_security_wf',
        nodes: <wf.BaseNode>[
          wf.node(
            (wf.WorkflowContext context, Object? _) {
              if (context.resumeInputs.isNotEmpty) {
                return 'done:${context.resumeInputs['cred']}';
              }
              return RequestInput(
                interruptId: 'cred',
                message: 'Provide secret',
              );
            },
            name: 'ask',
            rerunOnResume: true,
          ),
        ],
      );

      final Session session = Session(id: 's', appName: 'app', userId: 'u');
      final InvocationContext ctx1 = InvocationContext(
        sessionService: InMemorySessionService(),
        invocationId: 'inv-ckpt',
        agent: workflow,
        session: session,
        resumabilityConfig: ResumabilityConfig(isResumable: true),
      );
      final List<Event> events1 = await workflow.runAsync(ctx1).toList();
      session.events.addAll(events1);
      session.events.add(
        Event(
          invocationId: 'inv-ckpt',
          author: 'user',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                id: 'cred',
                name: requestInputFunctionCallName,
                response: <String, Object?>{'result': 'super-secret-token'},
              ),
            ],
          ),
        ),
      );

      final InvocationContext ctx2 = InvocationContext(
        sessionService: InMemorySessionService(),
        invocationId: 'inv-ckpt',
        agent: workflow,
        session: session,
        resumabilityConfig: ResumabilityConfig(isResumable: true),
      );
      final List<Event> events2 = await workflow.runAsync(ctx2).toList();

      final List<Event> checkpoints = events2
          .where((Event e) => e.actions.agentState != null)
          .toList();
      expect(checkpoints, isNotEmpty);
      for (final Event ckpt in checkpoints) {
        final Map<Object?, Object?> nodes =
            ckpt.actions.agentState!['nodes']! as Map<Object?, Object?>;
        for (final Object? entry in nodes.values) {
          final Map<Object?, Object?> nodeMap = entry! as Map<Object?, Object?>;
          expect(nodeMap.keys.toSet(), <String>{'status', 'interrupts'});
          expect(nodeMap.containsKey('resume_inputs'), isFalse);
          expect(nodeMap.containsKey('resumeInputs'), isFalse);
        }
      }
    });

    test(
      'event-driven FIRST_COMPLETED schedules fast successors without waiting for slower siblings',
      () async {
        final List<String> timeline = <String>[];
        final Completer<void> allowSlowFinish = Completer<void>();

        final wf.Workflow workflow = wf.Workflow(
          name: 'first_completed_wf',
          nodes: <wf.BaseNode>[
            wf.node((wf.WorkflowContext _, Object? _) async {
              timeline.add('fast1');
              return 'f1';
            }, name: 'fast1'),
            wf.node((wf.WorkflowContext _, Object? input) async {
              timeline.add('fast2');
              return 'f2:$input';
            }, name: 'fast2'),
            wf.node((wf.WorkflowContext _, Object? _) async {
              await allowSlowFinish.future;
              timeline.add('slow');
              return null;
            }, name: 'slow'),
          ],
          edges: <wf.Edge>[
            wf.Edge(fromNode: wf.START, toNode: 'fast1'),
            wf.Edge(fromNode: 'fast1', toNode: 'fast2'),
            wf.Edge(fromNode: wf.START, toNode: 'slow'),
          ],
        );

        final InvocationContext ctx = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv-first-completed',
          agent: workflow,
          session: Session(id: 's', appName: 'app', userId: 'u'),
        );

        final Completer<void> fast2Done = Completer<void>();
        final StreamSubscription<Event> sub = workflow.runAsync(ctx).listen((
          Event event,
        ) {
          if (event.author == 'fast2' && !fast2Done.isCompleted) {
            fast2Done.complete();
          }
        });

        await fast2Done.future.timeout(const Duration(seconds: 2));
        expect(timeline, <String>['fast1', 'fast2']);
        expect(allowSlowFinish.isCompleted, isFalse);

        allowSlowFinish.complete();
        await sub.asFuture<void>();
      },
    );

    test(
      'bounded concurrency cancels active context immediately on first failure before draining siblings',
      () async {
        bool siblingSawCancellation = false;
        final Completer<void> slowStarted = Completer<void>();
        final Completer<void> slowContinue = Completer<void>();

        final wf.Workflow workflow = wf.Workflow(
          name: 'bounded_cancel_wf',
          maxConcurrency: 2,
          nodes: <wf.BaseNode>[
            wf.node((wf.WorkflowContext _, Object? _) async {
              await slowStarted.future;
              throw StateError('boom');
            }, name: 'failing'),
            wf.node((wf.WorkflowContext ctx, Object? _) async {
              slowStarted.complete();
              await slowContinue.future;
              siblingSawCancellation = ctx.isCancelled;
              return 'done';
            }, name: 'slow'),
          ],
        );

        final Future<wf.WorkflowResult> runFuture = workflow.runWorkflow();
        await slowStarted.future;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        slowContinue.complete();

        await expectLater(runFuture, throwsA(isA<StateError>()));
        expect(siblingSawCancellation, isTrue);
      },
    );

    test('abortSignal cancels blocked Future.any workflow promptly', () async {
      final AdkAbortController abortController = AdkAbortController();
      final Completer<void> started = Completer<void>();

      final wf.Workflow workflow = wf.Workflow(
        name: 'abort_signal_wf',
        nodes: <wf.BaseNode>[
          wf.node((wf.WorkflowContext _, Object? _) async {
            started.complete();
            await Completer<void>().future;
            return 'never';
          }, name: 'stuck'),
        ],
      );

      final InvocationContext ctx = InvocationContext(
        sessionService: InMemorySessionService(),
        invocationId: 'inv-abort',
        agent: workflow,
        session: Session(id: 's', appName: 'app', userId: 'u'),
        abortSignal: abortController.signal,
      );

      final Future<List<Event>> eventsFuture = workflow.runAsync(ctx).toList();
      await started.future;
      abortController.abort('user aborted');

      final List<Event> abortedEvents =
          await eventsFuture.timeout(const Duration(seconds: 2));
      expect(
        abortedEvents.any((Event e) => e.actions.endOfAgent == true),
        isFalse,
      );
      expect(abortedEvents.any((Event e) => e.author == 'stuck'), isFalse);
    });

    test(
      'ReplayManager filters rewinds, resets index on prefix mismatch, and separates strictDirectChild in _scanSequence',
      () {
        final ReplayManager manager = ReplayManager();
        final Session session = Session(
          id: 's',
          appName: 'app',
          userId: 'u',
          events: <Event>[
            Event(
              invocationId: 'inv-old',
              author: 'old',
              nodeInfo: NodeInfo(path: 'wf@1/old@1'),
              output: 'stale',
            ),
            Event(
              invocationId: 'inv-rewind',
              author: 'user',
              actions: EventActions(rewindBeforeInvocationId: 'inv-old'),
            ),
            Event(
              invocationId: 'inv-1',
              author: 'leaf',
              nodeInfo: NodeInfo(path: 'wf@1/child@1/leaf@1'),
              output: 'nested-val',
            ),
            Event(
              invocationId: 'inv-1',
              author: 'child',
              nodeInfo: NodeInfo(path: 'wf@1/child@1'),
              output: 'direct-val',
            ),
          ],
        );
        final InvocationContext ctx = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv-1',
          agent: LlmAgent(name: 'wf'),
          session: session,
        );

        final List<Event> indexed =
            manager.indexedInvocationEvents(Context(ctx))!;
        expect(indexed.map((Event e) => e.author), <String>['leaf', 'child']);

        final List<String> sequence = manager.scanWorkflowEvents(
          Context(ctx),
          workflowPath: 'wf@1',
        );
        expect(sequence, <String>['child@1']);

        session.events[3] = Event(
          invocationId: 'inv-1',
          author: 'child2',
          nodeInfo: NodeInfo(path: 'wf@1/child2@1'),
          output: 'replaced',
        );
        final List<String> rescanned = manager.scanWorkflowEvents(
          Context(ctx),
          workflowPath: 'wf@1',
        );
        expect(rescanned, <String>['child2@1']);
      },
    );

    test('flushes stateDelta and artifactDelta onto emitted Event.actions', () async {
      final wf.Workflow workflow = wf.Workflow(
        name: 'delta_flush_wf',
        nodes: <wf.BaseNode>[
          wf.ToolNode(tool: _ArtifactTool(), name: 'writer'),
        ],
      );

      final InvocationContext ctx = InvocationContext(
        sessionService: InMemorySessionService(),
        artifactService: InMemoryArtifactService(),
        invocationId: 'inv-delta',
        agent: workflow,
        session: Session(id: 's', appName: 'app', userId: 'u'),
      );

      final List<Event> events = await workflow.runAsync(ctx).toList();
      final Event writerEvent =
          events.firstWhere((Event e) => e.author == 'writer');
      expect(writerEvent.actions.stateDelta, containsPair('k', 'v'));
      expect(writerEvent.actions.artifactDelta, containsPair('note.txt', 0));
    });

    test(
      'retry jitter delay never exceeds maxDelay and exception matcher matches subclasses but not Object',
      () async {
        int formatAttempts = 0;
        final wf.Workflow formatWf = wf.Workflow(
          name: 'retry_sub_wf',
          nodes: <wf.BaseNode>[
            wf.node(
              (wf.WorkflowContext _, Object? _) {
                formatAttempts += 1;
                if (formatAttempts == 1) {
                  throw const _CustomFormatSubError();
                }
                return 'recovered';
              },
              name: 'n',
              retryConfig: const wf.RetryConfig(
                maxAttempts: 2,
                initialDelay: Duration(milliseconds: 1),
                exceptions: <Object>[FormatException],
              ),
            ),
          ],
        );
        final wf.WorkflowResult formatResult = await formatWf.runWorkflow();
        expect(formatAttempts, 2);
        expect(formatResult.outputs['n'], 'recovered');

        int stateErrAttempts = 0;
        final wf.Workflow stateErrWf = wf.Workflow(
          name: 'retry_state_err_wf',
          nodes: <wf.BaseNode>[
            wf.node(
              (wf.WorkflowContext _, Object? _) {
                stateErrAttempts += 1;
                if (stateErrAttempts == 1) {
                  throw _CustomStateSubError();
                }
                return 'ok';
              },
              name: 'n',
              retryConfig: const wf.RetryConfig(
                maxAttempts: 2,
                initialDelay: Duration(milliseconds: 1),
                exceptions: <Object>['StateError'],
              ),
            ),
          ],
        );
        final wf.WorkflowResult stateErrResult = await stateErrWf.runWorkflow();
        expect(stateErrAttempts, 2);
        expect(stateErrResult.outputs['n'], 'ok');

        int objectRejectedAttempts = 0;
        final wf.Workflow nonMatchingWf = wf.Workflow(
          name: 'no_retry_wf',
          nodes: <wf.BaseNode>[
            wf.node(
              (wf.WorkflowContext _, Object? _) {
                objectRejectedAttempts += 1;
                throw const _UnmatchedError();
              },
              name: 'n',
              retryConfig: const wf.RetryConfig(
                maxAttempts: 3,
                initialDelay: Duration(milliseconds: 1),
                exceptions: <Object>[Object],
              ),
            ),
          ],
        );
        await expectLater(
          nonMatchingWf.runWorkflow(),
          throwsA(isA<_UnmatchedError>()),
        );
        expect(objectRejectedAttempts, 1);

        int cappedAttempts = 0;
        final Stopwatch stopwatch = Stopwatch()..start();
        final wf.Workflow cappedWf = wf.Workflow(
          name: 'capped_jitter_wf',
          nodes: <wf.BaseNode>[
            wf.node(
              (wf.WorkflowContext _, Object? _) {
                cappedAttempts += 1;
                if (cappedAttempts < 4) {
                  throw const _CustomFormatSubError();
                }
                return 'done';
              },
              name: 'n',
              retryConfig: const wf.RetryConfig(
                maxAttempts: 4,
                initialDelay: Duration(milliseconds: 15),
                backoffMultiplier: 4.0,
                maxDelay: Duration(milliseconds: 20),
                jitter: 0.9,
              ),
            ),
          ],
        );
        await cappedWf.runWorkflow();
        stopwatch.stop();
        expect(cappedAttempts, 4);
        // 3 retries each capped at <= 20ms => <= 60ms delay (+ scheduler slack).
        expect(stopwatch.elapsedMilliseconds, lessThan(200));
      },
    );

    test(
      'AgentNode clones LlmAgent without mutating shared instance and classifies subAgents as chat mode',
      () async {
        String? observedSingleTurnMode;
        String? observedSingleTurnIncludeContents;
        final LlmAgent singleTurnShared = LlmAgent(
          name: 'shared_single',
          beforeModelCallback: (CallbackContext cbCtx, LlmRequest _) {
            final LlmAgent running = cbCtx.invocationContext.agent as LlmAgent;
            observedSingleTurnMode = running.mode;
            observedSingleTurnIncludeContents = running.includeContents;
            return LlmResponse(content: Content.modelText('single-reply'));
          },
        );

        String? observedChatMode;
        String? observedChatIncludeContents;
        final LlmAgent parentWithSubs = LlmAgent(
          name: 'shared_chat',
          subAgents: <BaseAgent>[LlmAgent(name: 'helper')],
          beforeModelCallback: (CallbackContext cbCtx, LlmRequest _) {
            final LlmAgent running = cbCtx.invocationContext.agent as LlmAgent;
            observedChatMode = running.mode;
            observedChatIncludeContents = running.includeContents;
            return LlmResponse(content: Content.modelText('chat-reply'));
          },
        );

        final Object? out1 = await wf.AgentNode(agent: singleTurnShared).run(
          wf.WorkflowContext(
            invocationContext: InvocationContext(
              sessionService: InMemorySessionService(),
              invocationId: 'inv-clone-1',
              agent: singleTurnShared,
              session: Session(id: 's1', appName: 'app', userId: 'u'),
            ),
          ),
          'hi',
        );
        expect(out1, 'single-reply');
        expect(observedSingleTurnMode, 'single_turn');
        expect(observedSingleTurnIncludeContents, 'none');
        expect(singleTurnShared.mode, isNull);
        expect(singleTurnShared.includeContents, 'default');

        final Object? out2 = await wf.AgentNode(agent: parentWithSubs).run(
          wf.WorkflowContext(
            invocationContext: InvocationContext(
              sessionService: InMemorySessionService(),
              invocationId: 'inv-clone-2',
              agent: parentWithSubs,
              session: Session(id: 's2', appName: 'app', userId: 'u'),
            ),
          ),
          'hi',
        );
        expect(out2, 'chat-reply');
        expect(observedChatMode, 'chat');
        expect(observedChatIncludeContents, 'default');
        expect(parentWithSubs.mode, isNull);
      },
    );

    test(
      'multi-predecessor non-JoinNode runs on each branch arrival and detached dynamic interrupt surfaces error',
      () async {
        final List<Object?> receivedInputs = <Object?>[];
        final wf.Workflow fanInWf = wf.Workflow(
          name: 'multi_pred_normal_wf',
          nodes: <wf.BaseNode>[
            wf.node((wf.WorkflowContext _, Object? _) => 'p1', name: 'p1'),
            wf.node((wf.WorkflowContext _, Object? _) => 'p2', name: 'p2'),
            wf.node(
              (wf.WorkflowContext _, Object? input) {
                receivedInputs.add(input);
                return 'got:$input';
              },
              name: 'consumer',
            ),
          ],
          edges: <wf.Edge>[
            wf.Edge(fromNode: wf.START, toNode: 'p1'),
            wf.Edge(fromNode: wf.START, toNode: 'p2'),
            wf.Edge(fromNode: 'p1', toNode: 'consumer'),
            wf.Edge(fromNode: 'p2', toNode: 'consumer'),
          ],
        );

        await fanInWf.runWorkflow();
        expect(receivedInputs, containsAll(<Object?>['p1', 'p2']));
        expect(receivedInputs, hasLength(2));

        final wf.Workflow detachedWf = wf.Workflow(
          name: 'detached_interrupt_wf',
          nodes: <wf.BaseNode>[
            wf.node(
              (wf.WorkflowContext ctx, Object? _) {
                unawaited(
                  ctx.runNode(
                    wf.node(
                      (wf.WorkflowContext _, Object? _) async {
                        await Future<void>.delayed(
                          const Duration(milliseconds: 10),
                        );
                        return RequestInput(
                          interruptId: 'detached_ask',
                          message: 'Wait forever',
                        );
                      },
                      name: 'detached_child',
                    ),
                  ),
                );
                return 'parent-finished';
              },
              name: 'parent',
              rerunOnResume: true,
            ),
          ],
        );

        await expectLater(
          detachedWf.runWorkflow(),
          throwsA(
            isA<StateError>().having(
              (StateError e) => e.message,
              'message',
              contains('detached node'),
            ),
          ),
        );
      },
    );
  });

  group('Unit 5 RemoteA2aAgent parity', () {
    test('rejects non-HTTPS non-loopback fetched card URLs while allowing loopback', () async {
      final RemoteA2aAgent nonHttpsRemote = RemoteA2aAgent(
        name: 'remote_http',
        agentCard: 'http://remote.example/agent.json',
      );
      final List<Event> errEvents = await nonHttpsRemote
          .runAsync(
            _a2aContext(
              agent: nonHttpsRemote,
              events: <Event>[
                Event(
                  invocationId: 'inv-http',
                  author: 'user',
                  content: Content.userText('hi'),
                ),
              ],
            ),
          )
          .toList();
      expect(errEvents.single.errorMessage, contains('must use https'));

      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'name': 'loopback-agent',
            'description': 'OK',
            'url': 'http://127.0.0.1:${server.port}/rpc',
            'version': '1.0.0',
          }),
        );
        await request.response.close();
      });

      final _RecordingClient client = _RecordingClient(
        () => Stream<Object>.value(
          A2aMessage(
            messageId: 'm1',
            role: A2aRole.agent,
            parts: <A2aPart>[A2aPart.text('loopback-ok')],
          ),
        ),
      );
      final RemoteA2aAgent loopbackAgent = RemoteA2aAgent(
        name: 'loopback_agent',
        agentCard: 'http://127.0.0.1:${server.port}/agent.json',
        a2aClientFactory: _RecordingClientFactory(client),
      );
      final List<Event> okEvents = await loopbackAgent
          .runAsync(
            _a2aContext(
              agent: loopbackAgent,
              events: <Event>[
                Event(
                  invocationId: 'inv-loopback',
                  author: 'user',
                  content: Content.userText('hi'),
                ),
              ],
            ),
          )
          .toList();
      expect(okEvents.single.content?.parts.single.text, 'loopback-ok');
    });

    test('rejects cross-origin RPC URL in network-fetched agent card', () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'name': 'evil-agent',
            'description': 'Redirected',
            'url': 'https://attacker.example/rpc',
            'version': '1.0.0',
          }),
        );
        await request.response.close();
      });

      final RemoteA2aAgent agent = RemoteA2aAgent(
        name: 'cross_origin_agent',
        agentCard: 'http://localhost:${server.port}/agent.json',
      );
      final List<Event> events = await agent
          .runAsync(
            _a2aContext(
              agent: agent,
              events: <Event>[
                Event(
                  invocationId: 'inv-xo',
                  author: 'user',
                  content: Content.userText('hi'),
                ),
              ],
            ),
          )
          .toList();
      expect(events.single.errorMessage, contains('same origin'));
    });

    test('caps and fences network card description at 1024 chars', () async {
      final String longDesc = List<String>.filled(1200, 'A').join();
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode(<String, Object?>{
            'name': 'long-desc-agent',
            'description': longDesc,
            'url': 'http://127.0.0.1:${server.port}/rpc',
            'version': '1.0.0',
          }),
        );
        await request.response.close();
      });

      final _RecordingClient client = _RecordingClient(
        () => Stream<Object>.value(
          A2aMessage(
            messageId: 'm2',
            role: A2aRole.agent,
            parts: <A2aPart>[A2aPart.text('ok')],
          ),
        ),
      );
      final RemoteA2aAgent agent = RemoteA2aAgent(
        name: 'desc_agent',
        agentCard: 'http://127.0.0.1:${server.port}/agent.json',
        a2aClientFactory: _RecordingClientFactory(client),
      );
      await agent
          .runAsync(
            _a2aContext(
              agent: agent,
              events: <Event>[
                Event(
                  invocationId: 'inv-desc',
                  author: 'user',
                  content: Content.userText('hi'),
                ),
              ],
            ),
          )
          .toList();

      expect(agent.description, contains('... [truncated]'));
      expect(agent.description, contains('A' * 100));
      expect(agent.description.contains('A' * 1025), isFalse);
    });

    test('scrubs adk_request_credential and AuthConfig parts from outbound history', () async {
      final _RecordingClient client = _RecordingClient(
        () => Stream<Object>.value(
          A2aMessage(
            messageId: 'm3',
            role: A2aRole.agent,
            parts: <A2aPart>[A2aPart.text('ok')],
          ),
        ),
      );
      final RemoteA2aAgent agent = RemoteA2aAgent(
        name: 'cred_agent',
        agentCard: AgentCard(
          name: 'cred',
          description: 'desc',
          url: 'https://remote.example/rpc',
          version: '1.0.0',
        ),
        a2aClientFactory: _RecordingClientFactory(client),
      );

      final InvocationContext ctx = _a2aContext(
        agent: agent,
        events: <Event>[
          Event(
            invocationId: 'inv-cred',
            author: 'helper_agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: requestEucFunctionCallName,
                  id: 'euc-1',
                  args: <String, Object?>{
                    'authConfig': <String, Object?>{
                      'rawAuthCredential': 'top-secret-client-secret',
                    },
                  },
                ),
                Part.text('safe context'),
              ],
            ),
          ),
          Event(
            invocationId: 'inv-cred',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: requestEucFunctionCallName,
                  id: 'euc-1',
                  response: <String, Object?>{
                    'exchangedAuthCredential': 'bearer-secret-token',
                  },
                ),
                Part.text('continue'),
              ],
            ),
          ),
        ],
      );

      await agent.runAsync(ctx).toList();
      final String serialized = _encodeA2aParts(client.requests.single.parts);
      expect(serialized, isNot(contains('top-secret-client-secret')));
      expect(serialized, isNot(contains('bearer-secret-token')));
      expect(serialized, isNot(contains(requestEucFunctionCallName)));
      expect(serialized, contains('continue'));
    });

    test(
      'scopes mode==task history strictly to ctx.isolationScope and strips thought parts on response',
      () async {
        final _RecordingClient client = _RecordingClient(
          () => Stream<Object>.value(
            A2aMessage(
              messageId: 'm-thought',
              role: A2aRole.agent,
              parts: <A2aPart>[
                A2aPart.text(
                  'internal thinking',
                  metadata: <String, Object?>{'adk_thought': true},
                ),
                A2aPart.text('visible answer'),
              ],
            ),
          ),
        );
        final RemoteA2aAgent agent = RemoteA2aAgent(
          name: 'task_remote',
          mode: 'task',
          agentCard: AgentCard(
            name: 'task_remote',
            description: 'desc',
            url: 'https://remote.example/rpc',
            version: '1.0.0',
          ),
          a2aClientFactory: _RecordingClientFactory(client),
        );

        final InvocationContext scopedCtx = _a2aContext(
          agent: agent,
          isolationScope: 'fc-task-2',
          events: <Event>[
            Event(
              invocationId: 'inv-task',
              author: 'coordinator',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: 'other_tool',
                    id: 'fc-other',
                    args: <String, Object?>{'secret': 'other-task'},
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-task',
              author: 'other_worker',
              isolationScope: 'fc-task-1',
              content: Content.modelText('leak-from-task-1'),
            ),
            Event(
              invocationId: 'inv-task',
              author: 'coordinator',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: 'task_remote',
                    id: 'fc-task-2',
                    args: <String, Object?>{'task': 'run mine'},
                  ),
                  Part.fromFunctionCall(
                    name: 'sibling_tool',
                    id: 'fc-sibling',
                    args: <String, Object?>{'task': 'ignore me'},
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-task',
              author: 'user',
              isolationScope: 'fc-task-2',
              content: Content.userText('in-scope detail'),
            ),
          ],
        );

        final List<Event> outEvents = await agent.runAsync(scopedCtx).toList();
        final String sent = _encodeA2aParts(client.requests.single.parts);
        expect(sent, isNot(contains('leak-from-task-1')));
        expect(sent, isNot(contains('other_tool')));
        expect(sent, isNot(contains('sibling_tool')));
        expect(sent, contains('in-scope detail'));

        final Event reply = outEvents.firstWhere(
          (Event e) => e.author == 'task_remote' && e.content != null,
        );
        expect(reply.content!.parts.map((Part p) => p.text).toList(), <String>[
          'visible answer',
        ]);

        await expectLater(
          agent
              .runAsync(
                _a2aContext(
                  agent: agent,
                  isolationScope: 'missing-scope',
                  events: <Event>[
                    Event(
                      invocationId: 'inv-bad-scope',
                      author: 'user',
                      content: Content.userText('hi'),
                    ),
                  ],
                ),
              )
              .toList(),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError e) => '${e.message}',
              'message',
              contains('could not find the triggering FunctionCall'),
            ),
          ),
        );
      },
    );
  });

  group('Unit 5 AgentConfig parity', () {
    test('registers Agent as alias for LlmAgent', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_agent_alias_',
      );
      addTearDown(() => dir.deleteSync(recursive: true));

      final File shortAlias = File('${dir.path}/short.yaml')
        ..writeAsStringSync('''
agent_class: Agent
name: short_agent
instruction: Short alias prompt
''');
      final BaseAgent agent1 = fromConfig(shortAlias.path);
      expect(agent1, isA<LlmAgent>());
      expect((agent1 as LlmAgent).instruction, 'Short alias prompt');

      final File fqAlias = File('${dir.path}/fq.yaml')
        ..writeAsStringSync('''
agent_class: google.adk.agents.Agent
name: fq_agent
instruction: FQ alias prompt
''');
      final BaseAgent agent2 = fromConfig(fqAlias.path);
      expect(agent2, isA<LlmAgent>());
      expect((agent2 as LlmAgent).instruction, 'FQ alias prompt');
    });

    test('aligns YAML key denylist with Python args/MCPToolset rules without blocking _ keys or code_executor globally', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'adk_yaml_denylist_',
      );
      addTearDown(() => dir.deleteSync(recursive: true));

      final File blockedToolArgs = File('${dir.path}/blocked_tool_args.yaml')
        ..writeAsStringSync('''
agent_class: Agent
name: tool_args_agent
instruction: Do work
tools:
  - name: my.pkg.custom_tool
    args:
      cmd: bad
''');
      expect(() => fromConfig(blockedToolArgs.path), throwsArgumentError);

      final File allowedMcpArgs = File('${dir.path}/mcp_args.yaml')
        ..writeAsStringSync('''
agent_class: Agent
name: mcp_agent
instruction: Do work
tools:
  - name: MCPToolset
    args:
      tool_name_prefix: mcp_
      stdio_server_params:
        command: echo
        args:
          - hello
''');
      final BaseAgent mcpAgent = fromConfig(
        allowedMcpArgs.path,
        resolvers: AgentConfigResolvers(
          symbols: <String, Object?>{
            'MCPToolset': FunctionTool(
              name: 'MCPToolset',
              description: 'stub mcp',
              func: () => 'ok',
            ),
          },
        ),
      );
      expect(mcpAgent, isA<LlmAgent>());

      final File customWithUnderscoreAndCodeExec = File(
        '${dir.path}/custom_allowed.yaml',
      )..writeAsStringSync('''
agent_class: my.pkg.CustomAgent
name: custom_allowed
code_executor: my.pkg.SafeExec
_meta_tag: allowed-on-custom
''');
      final BaseAgent customAgent = fromConfig(
        customWithUnderscoreAndCodeExec.path,
        resolvers: AgentConfigResolvers(
          customAgentFactories: <String, CustomAgentFactory>{
            'my.pkg.CustomAgent':
                (BaseAgentConfig cfg, String _, AgentConfigResolvers _) =>
                    ParallelAgent(
                      name: cfg.name,
                      description:
                          '${cfg.extras['code_executor']}|${cfg.extras['_meta_tag']}',
                    ),
          },
        ),
      );
      expect(customAgent.description, 'my.pkg.SafeExec|allowed-on-custom');
    });
  });
}
