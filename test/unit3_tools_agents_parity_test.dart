import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/src/flows/llm_flows/functions.dart' as flow_functions;
import 'package:adk_dart/src/flows/llm_flows/output_schema_processor.dart'
    as output_schema;
import 'package:test/test.dart';

class _QueuedLlm extends BaseLlm {
  _QueuedLlm(this.responses) : super(model: 'queued-llm');

  final List<LlmResponse> responses;
  final List<LlmRequest> requests = <LlmRequest>[];
  int _index = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    requests.add(request);
    if (_index < responses.length) {
      yield responses[_index++];
      return;
    }
    yield LlmResponse(content: Content.modelText('done'));
  }
}

class _SimpleTool extends BaseTool {
  _SimpleTool({
    required super.name,
    super.description = 'simple tool',
    required this.handler,
    this.requireConfirmation = false,
    super.responseScheduling,
  });

  final FutureOr<Object?> Function(
    Map<String, dynamic> args,
    ToolContext toolContext,
  )
  handler;
  final bool requireConfirmation;

  @override
  FunctionDeclaration? getDeclaration() =>
      FunctionDeclaration(name: name, description: description);

  @override
  Future<bool> checkRequireConfirmation(
    Map<String, dynamic> args,
    ToolContext toolContext,
  ) async => requireConfirmation;

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async => handler(args, toolContext);
}

class _AgentErrorRecordingPlugin extends BasePlugin {
  _AgentErrorRecordingPlugin() : super(name: 'error_recorder');

  int errorCallbackCount = 0;
  int afterAgentCount = 0;

  @override
  Future<void> onAgentErrorCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
    required Object error,
  }) async {
    errorCallbackCount += 1;
  }

  @override
  Future<Content?> afterAgentCallback({
    required BaseAgent agent,
    required CallbackContext callbackContext,
  }) async {
    afterAgentCount += 1;
    return null;
  }
}

class _AbortThrowingAgent extends BaseAgent {
  _AbortThrowingAgent({
    required super.name,
    super.beforeAgentCallback,
    this.throwAbort = true,
  });

  final bool throwAbort;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    if (throwAbort) {
      throw AdkAbortException('cancelled by test');
    }
    throw StateError('normal error');
  }
}

class _PauseOnceSubAgent extends BaseAgent {
  _PauseOnceSubAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      longRunningToolIds: <String>{'pause_call'},
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.fromFunctionCall(
            name: 'long_running',
            id: 'pause_call',
            args: <String, dynamic>{},
          ),
        ],
      ),
    );
  }
}

class _StubLiveAgent extends LlmAgent {
  _StubLiveAgent({required super.name, super.instruction});

  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {}
}

Future<InvocationContext> _createContext({
  required BaseAgent agent,
  PluginManager? pluginManager,
  bool resumable = false,
}) async {
  final InMemorySessionService sessionService = InMemorySessionService();
  final Session session = await sessionService.createSession(
    appName: 'app',
    userId: 'u1',
  );
  return InvocationContext(
    sessionService: sessionService,
    invocationId: 'inv-unit3',
    agent: agent,
    session: session,
    pluginManager: pluginManager,
    resumabilityConfig: ResumabilityConfig(isResumable: resumable),
  );
}

void main() {
  group('Unit 3: Tool execution, callbacks, confirmation, auth & agents', () {
    test(
      '1. afterToolCallback override updates rawResult including non-map results',
      () async {
        final _SimpleTool tool = _SimpleTool(
          name: 'echo',
          handler: (Map<String, dynamic> args, ToolContext ctx) => 'original',
        );
        final LlmAgent agent = LlmAgent(
          name: 'agent',
          model: _QueuedLlm(const <LlmResponse>[]),
          tools: <Object>[tool],
          afterToolCallback:
              (
                BaseTool t,
                Map<String, dynamic> args,
                ToolContext ctx,
                Map<String, dynamic> toolResponse,
              ) {
                return <String, dynamic>{'result': 'overridden'};
              },
        );
        final InvocationContext ctx = await _createContext(agent: agent);
        final Event? event = await flow_functions.handleFunctionCallListAsync(
          ctx,
          <FunctionCall>[
            FunctionCall(name: 'echo', id: 'c1', args: <String, dynamic>{}),
          ],
          <String, BaseTool>{'echo': tool},
        );

        expect(event, isNotNull);
        final FunctionResponse fr = event!.getFunctionResponses().single;
        expect(fr.response, equals(<String, dynamic>{'result': 'overridden'}));
      },
    );

    test(
      '2. missing tool runs beforeToolCallback first; skips afterToolCallback if not answered',
      () async {
        int afterCalls = 0;
        int onErrorCalls = 0;

        // Case A: beforeToolCallback answers the missing tool -> afterToolCallback runs
        final LlmAgent answeredAgent = LlmAgent(
          name: 'answered_agent',
          model: _QueuedLlm(const <LlmResponse>[]),
          beforeToolCallback:
              (BaseTool tool, Map<String, dynamic> args, ToolContext ctx) {
                if (tool.name == 'ghost_tool') {
                  return <String, dynamic>{'handled': 'by_before'};
                }
                return null;
              },
          afterToolCallback:
              (
                BaseTool tool,
                Map<String, dynamic> args,
                ToolContext ctx,
                Map<String, dynamic> response,
              ) {
                afterCalls += 1;
                return <String, dynamic>{...response, 'after': true};
              },
          onToolErrorCallback:
              (
                BaseTool tool,
                Map<String, dynamic> args,
                ToolContext ctx,
                Exception error,
              ) {
                onErrorCalls += 1;
                return null;
              },
        );
        final InvocationContext answeredCtx = await _createContext(
          agent: answeredAgent,
        );
        final Event? answeredEvent = await flow_functions
            .handleFunctionCallListAsync(
              answeredCtx,
              <FunctionCall>[
                FunctionCall(
                  name: 'ghost_tool',
                  id: 'c1',
                  args: <String, dynamic>{},
                ),
              ],
              const <String, BaseTool>{},
            );
        expect(afterCalls, equals(1));
        expect(onErrorCalls, equals(0));
        expect(
          answeredEvent!.getFunctionResponses().single.response,
          equals(<String, dynamic>{'handled': 'by_before', 'after': true}),
        );

        // Case B: beforeToolCallback returns null -> onToolErrorCallback runs, afterToolCallback skipped
        afterCalls = 0;
        final LlmAgent unansweredAgent = LlmAgent(
          name: 'unanswered_agent',
          model: _QueuedLlm(const <LlmResponse>[]),
          beforeToolCallback:
              (BaseTool tool, Map<String, dynamic> args, ToolContext ctx) =>
                  null,
          afterToolCallback:
              (
                BaseTool tool,
                Map<String, dynamic> args,
                ToolContext ctx,
                Map<String, dynamic> response,
              ) {
                afterCalls += 1;
                return null;
              },
          onToolErrorCallback:
              (
                BaseTool tool,
                Map<String, dynamic> args,
                ToolContext ctx,
                Exception error,
              ) {
                onErrorCalls += 1;
                return <String, dynamic>{'recovered': error.toString()};
              },
        );
        final InvocationContext unansweredCtx = await _createContext(
          agent: unansweredAgent,
        );
        final Event? unansweredEvent = await flow_functions
            .handleFunctionCallListAsync(
              unansweredCtx,
              <FunctionCall>[
                FunctionCall(
                  name: 'ghost_tool',
                  id: 'c2',
                  args: <String, dynamic>{},
                ),
              ],
              const <String, BaseTool>{},
            );
        expect(afterCalls, equals(0));
        expect(onErrorCalls, equals(1));
        expect(
          unansweredEvent!.getFunctionResponses().single.response['recovered'],
          contains('ghost_tool'),
        );
      },
    );

    test(
      '3. skipSummarization text injection restricted to AgentTool and NodeTool with non-empty displayable result',
      () async {
        final NodeTool nodeTool = NodeTool(
          node: node(
            (WorkflowContext ctx, Object? input) => 'node-output',
            name: 'worker_node',
          ),
        );
        final NodeTool emptyNodeTool = NodeTool(
          node: node((WorkflowContext ctx, Object? input) => '', name: 'empty'),
        );

        final LlmAgent agent = LlmAgent(
          name: 'root',
          model: _QueuedLlm(const <LlmResponse>[]),
          beforeToolCallback:
              (BaseTool tool, Map<String, dynamic> args, ToolContext ctx) {
                ctx.actions.skipSummarization = true;
                return null;
              },
        );
        final InvocationContext ctx = await _createContext(agent: agent);

        final Event? nodeEvent = await flow_functions
            .handleFunctionCallListAsync(
              ctx,
              <FunctionCall>[
                FunctionCall(
                  name: 'worker_node',
                  id: 'n1',
                  args: <String, dynamic>{'input': 'x'},
                ),
              ],
              <String, BaseTool>{'worker_node': nodeTool},
            );
        expect(
          nodeEvent!.content!.parts.where((Part p) => p.text != null),
          hasLength(1),
        );
        expect(
          nodeEvent.content!.parts.last.text,
          equals('node-output'),
        );

        final Event? emptyNodeEvent = await flow_functions
            .handleFunctionCallListAsync(
              ctx,
              <FunctionCall>[
                FunctionCall(
                  name: 'empty',
                  id: 'n2',
                  args: <String, dynamic>{'input': 'x'},
                ),
              ],
              <String, BaseTool>{'empty': emptyNodeTool},
            );
        expect(
          emptyNodeEvent!.content!.parts.where((Part p) => p.text != null),
          isEmpty,
        );
      },
    );

    test(
      '4a. generateRequestConfirmationEvent sets role=model and serializes ToolConfirmation via toJson',
      () async {
        final LlmAgent agent = LlmAgent(name: 'root');
        final InvocationContext ctx = await _createContext(agent: agent);
        final Event fcEvent = Event(
          invocationId: ctx.invocationId,
          author: 'root',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                name: 'danger',
                id: 'fc_1',
                args: <String, dynamic>{'target': 'prod'},
              ),
            ],
          ),
        );
        final Event frEvent = Event(
          invocationId: ctx.invocationId,
          author: 'root',
          actions: EventActions(
            requestedToolConfirmations: <String, Object>{
              'fc_1': ToolConfirmation(hint: 'Are you sure?', payload: 'extra'),
            },
          ),
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'danger',
                id: 'fc_1',
                response: <String, dynamic>{'error': 'needs confirmation'},
              ),
            ],
          ),
        );

        final Event? confirmationEvent = flow_functions
            .generateRequestConfirmationEvent(ctx, fcEvent, frEvent);
        expect(confirmationEvent, isNotNull);
        expect(confirmationEvent!.content?.role, equals('model'));
        final FunctionCall confCall = confirmationEvent
            .getFunctionCalls()
            .single;
        expect(
          confCall.args['toolConfirmation'],
          equals(<String, dynamic>{
            'hint': 'Are you sure?',
            'confirmed': false,
            'payload': 'extra',
          }),
        );
      },
    );

    test(
      '4b. settled sibling response alongside confirmation clears skipSummarization and yields before confirmationEvent',
      () async {
        final _SimpleTool safeTool = _SimpleTool(
          name: 'safe_tool',
          handler: (Map<String, dynamic> args, ToolContext ctx) {
            ctx.actions.skipSummarization = true;
            return <String, dynamic>{'ok': true};
          },
        );
        final _SimpleTool confirmTool = _SimpleTool(
          name: 'confirm_tool',
          requireConfirmation: true,
          handler: (Map<String, dynamic> args, ToolContext ctx) =>
              <String, dynamic>{'done': true},
        );
        final _QueuedLlm llm = _QueuedLlm(<LlmResponse>[
          LlmResponse(
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'safe_tool',
                  id: 'fc_safe',
                  args: <String, dynamic>{},
                ),
                Part.fromFunctionCall(
                  name: 'confirm_tool',
                  id: 'fc_confirm',
                  args: <String, dynamic>{},
                ),
              ],
            ),
          ),
          LlmResponse(content: Content.modelText('after')),
        ]);
        final LlmAgent agent = LlmAgent(
          name: 'root',
          model: llm,
          tools: <Object>[safeTool, confirmTool],
          disallowTransferToParent: true,
          disallowTransferToPeers: true,
        );
        final InMemoryRunner runner = InMemoryRunner(agent: agent);
        final Session session = await runner.sessionService.createSession(
          appName: runner.appName,
          userId: 'u1',
        );

        final List<Event> events = await runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('go'),
            )
            .toList();

        expect(events.length, greaterThanOrEqualTo(3));
        // events[0] is model FC, events[1] must be functionResponseEvent (settled sibling),
        // events[2] must be confirmationEvent
        expect(events[1].getFunctionResponses(), hasLength(2));
        expect(events[1].actions.skipSummarization, isNull);
        expect(
          events[2].getFunctionCalls().single.name,
          equals(flow_functions.requestConfirmationFunctionCallName),
        );
      },
    );

    test(
      '4c. RequestConfirmationLlmRequestProcessor validates history, registration, confirmation requirement, args, and supports transfer_to_agent & multi-event turns',
      () async {
        final _SimpleTool confirmTool = _SimpleTool(
          name: 'confirm_tool',
          requireConfirmation: true,
          handler: (Map<String, dynamic> args, ToolContext ctx) =>
              <String, dynamic>{'ran': args['x']},
        );
        final _SimpleTool plainTool = _SimpleTool(
          name: 'plain_tool',
          requireConfirmation: false,
          handler: (Map<String, dynamic> args, ToolContext ctx) =>
              <String, dynamic>{'plain': true},
        );
        final _SimpleTool dynamicTool = _SimpleTool(
          name: 'dynamic_tool',
          requireConfirmation: false,
          handler: (Map<String, dynamic> args, ToolContext ctx) =>
              <String, dynamic>{'dynamic': true},
        );
        final LlmAgent sub = LlmAgent(
          name: 'sub',
          description: 'sub agent',
          model: _QueuedLlm(const <LlmResponse>[]),
        );
        final LlmAgent agent = LlmAgent(
          name: 'root',
          model: _QueuedLlm(const <LlmResponse>[]),
          tools: <Object>[confirmTool, plainTool, dynamicTool],
          subAgents: <BaseAgent>[sub],
        );

        Future<List<Event>> runProcessorWithSession(List<Event> events) async {
          final InMemorySessionService sessionService =
              InMemorySessionService();
          final Session session = await sessionService.createSession(
            appName: 'app',
            userId: 'u1',
          );
          session.events.addAll(events);
          final InvocationContext ctx = InvocationContext(
            sessionService: sessionService,
            invocationId: 'inv-conf',
            agent: agent,
            session: session,
          );
          return RequestConfirmationLlmRequestProcessor()
              .runAsync(ctx, LlmRequest())
              .toList();
        }

        // Case 1: Missing original FC in history -> throws ArgumentError
        await expectLater(
          runProcessorWithSession(<Event>[
            Event(
              invocationId: 'inv-conf',
              author: 'root',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: flow_functions.requestConfirmationFunctionCallName,
                    id: 'conf_1',
                    args: <String, dynamic>{
                      'originalFunctionCall': <String, dynamic>{
                        'name': 'confirm_tool',
                        'id': 'missing_fc',
                        'args': <String, dynamic>{'x': 1},
                      },
                      'toolConfirmation': <String, dynamic>{'hint': 'ok?'},
                    },
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-conf',
              author: 'user',
              content: Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFunctionResponse(
                    name: flow_functions.requestConfirmationFunctionCallName,
                    id: 'conf_1',
                    response: <String, dynamic>{'confirmed': true},
                  ),
                ],
              ),
            ),
          ]),
          throwsA(isA<ArgumentError>()),
        );

        // Case 2: Tool does not require confirmation statically or dynamically -> throws ArgumentError
        await expectLater(
          runProcessorWithSession(<Event>[
            Event(
              invocationId: 'inv-conf',
              author: 'root',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: 'plain_tool',
                    id: 'fc_plain',
                    args: <String, dynamic>{},
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-conf',
              author: 'root',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: flow_functions.requestConfirmationFunctionCallName,
                    id: 'conf_plain',
                    args: <String, dynamic>{
                      'originalFunctionCall': <String, dynamic>{
                        'name': 'plain_tool',
                        'id': 'fc_plain',
                        'args': <String, dynamic>{},
                      },
                      'toolConfirmation': <String, dynamic>{'hint': 'ok?'},
                    },
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-conf',
              author: 'user',
              content: Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFunctionResponse(
                    name: flow_functions.requestConfirmationFunctionCallName,
                    id: 'conf_plain',
                    response: <String, dynamic>{'confirmed': true},
                  ),
                ],
              ),
            ),
          ]),
          throwsA(isA<ArgumentError>()),
        );

        // Case 3: Args mismatch -> throws ArgumentError
        await expectLater(
          runProcessorWithSession(<Event>[
            Event(
              invocationId: 'inv-conf',
              author: 'root',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: 'confirm_tool',
                    id: 'fc_1',
                    args: <String, dynamic>{'x': 1},
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-conf',
              author: 'root',
              content: Content(
                role: 'model',
                parts: <Part>[
                  Part.fromFunctionCall(
                    name: flow_functions.requestConfirmationFunctionCallName,
                    id: 'conf_1',
                    args: <String, dynamic>{
                      'originalFunctionCall': <String, dynamic>{
                        'name': 'confirm_tool',
                        'id': 'fc_1',
                        'args': <String, dynamic>{'x': 999},
                      },
                      'toolConfirmation': <String, dynamic>{'hint': 'ok?'},
                    },
                  ),
                ],
              ),
            ),
            Event(
              invocationId: 'inv-conf',
              author: 'user',
              content: Content(
                role: 'user',
                parts: <Part>[
                  Part.fromFunctionResponse(
                    name: flow_functions.requestConfirmationFunctionCallName,
                    id: 'conf_1',
                    response: <String, dynamic>{'confirmed': true},
                  ),
                ],
              ),
            ),
          ]),
          throwsA(isA<ArgumentError>()),
        );

        // Case 4: Valid multi-event confirmations including dynamic confirmation and transfer_to_agent
        final List<Event> resumed = await runProcessorWithSession(<Event>[
          Event(
            invocationId: 'inv-conf',
            author: 'root',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'dynamic_tool',
                  id: 'fc_dyn',
                  args: <String, dynamic>{},
                ),
                Part.fromFunctionCall(
                  name: 'transfer_to_agent',
                  id: 'fc_xfer',
                  args: <String, dynamic>{'agent_name': 'sub'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv-conf',
            author: 'root',
            actions: EventActions(
              requestedToolConfirmations: <String, Object>{
                'fc_dyn': ToolConfirmation(hint: 'dyn?'),
                'fc_xfer': ToolConfirmation(hint: 'xfer?'),
              },
            ),
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'dynamic_tool',
                  id: 'fc_dyn',
                  response: <String, dynamic>{'error': 'confirm'},
                ),
                Part.fromFunctionResponse(
                  name: 'transfer_to_agent',
                  id: 'fc_xfer',
                  response: <String, dynamic>{'error': 'confirm'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv-conf',
            author: 'root',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: flow_functions.requestConfirmationFunctionCallName,
                  id: 'conf_dyn',
                  args: <String, dynamic>{
                    'originalFunctionCall': <String, dynamic>{
                      'name': 'dynamic_tool',
                      'id': 'fc_dyn',
                      'args': <String, dynamic>{},
                    },
                    'toolConfirmation': <String, dynamic>{'hint': 'dyn?'},
                  },
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv-conf',
            author: 'root',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: flow_functions.requestConfirmationFunctionCallName,
                  id: 'conf_xfer',
                  args: <String, dynamic>{
                    'originalFunctionCall': <String, dynamic>{
                      'name': 'transfer_to_agent',
                      'id': 'fc_xfer',
                      'args': <String, dynamic>{'agent_name': 'sub'},
                    },
                    'toolConfirmation': <String, dynamic>{'hint': 'xfer?'},
                  },
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv-conf',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: flow_functions.requestConfirmationFunctionCallName,
                  id: 'conf_dyn',
                  response: <String, dynamic>{'confirmed': true},
                ),
                Part.fromFunctionResponse(
                  name: flow_functions.requestConfirmationFunctionCallName,
                  id: 'conf_xfer',
                  response: <String, dynamic>{'confirmed': true},
                ),
              ],
            ),
          ),
        ]);
        expect(resumed, hasLength(1));
        expect(resumed.single.getFunctionResponses(), hasLength(2));
        expect(resumed.single.actions.transferToAgent, equals('sub'));
      },
    );

    test(
      '5a. buildAuthRequestEvent deduplicates by credentialKey',
      () async {
        final LlmAgent agent = LlmAgent(name: 'root');
        final InvocationContext ctx = await _createContext(agent: agent);
        final AuthConfig shared1 = AuthConfig(
          authScheme: 'oauth2',
          credentialKey: 'shared_key',
        );
        final AuthConfig shared2 = AuthConfig(
          authScheme: 'oauth2',
          credentialKey: 'shared_key',
        );
        final AuthConfig unique = AuthConfig(
          authScheme: 'api_key',
          credentialKey: 'other_key',
        );

        final Event authEvent = flow_functions.buildAuthRequestEvent(
          ctx,
          <String, AuthConfig>{
            'fc_1': shared1,
            'fc_2': shared2,
            'fc_3': unique,
          },
        );
        expect(authEvent.getFunctionCalls(), hasLength(2));
        expect(authEvent.longRunningToolIds, hasLength(2));
      },
    );

    test(
      '5b. multimodal depth-1 extraction (fileData + nested containers) & FunctionResponse scheduling override',
      () async {
        final _SimpleTool mediaTool = _SimpleTool(
          name: 'media_tool',
          responseScheduling: FunctionResponseScheduling.whenIdle,
          handler: (Map<String, dynamic> args, ToolContext ctx) {
            return FunctionResponse(
              name: 'ignored',
              scheduling: FunctionResponseScheduling.interrupt,
              response: <String, dynamic>{
                'summary': 'done',
                'nested_only_media': <String, Object?>{
                  'doc': Part.fromFileData(
                    fileUri: 'gs://bucket/file.pdf',
                    mimeType: 'application/pdf',
                  ),
                },
                'nested_mixed': <Object?>[
                  Part.fromInlineData(
                    mimeType: 'image/png',
                    data: <int>[1, 2, 3],
                  ),
                  'kept-item',
                ],
              },
            );
          },
        );
        final LlmAgent agent = LlmAgent(
          name: 'root',
          model: _QueuedLlm(const <LlmResponse>[]),
          tools: <Object>[mediaTool],
        );
        final InvocationContext ctx = await _createContext(agent: agent);

        final Event? event = await flow_functions.handleFunctionCallListAsync(
          ctx,
          <FunctionCall>[
            FunctionCall(
              name: 'media_tool',
              id: 'm1',
              args: <String, dynamic>{},
            ),
          ],
          <String, BaseTool>{'media_tool': mediaTool},
        );
        final FunctionResponse fr = event!.getFunctionResponses().single;
        expect(fr.scheduling, equals(FunctionResponseScheduling.interrupt));
        expect(fr.parts, hasLength(2));
        expect(fr.parts![0].fileData?.fileUri, equals('gs://bucket/file.pdf'));
        expect(fr.parts![1].inlineData?.data, equals(<int>[1, 2, 3]));
        expect(fr.response.containsKey('nested_only_media'), isFalse);
        expect(fr.response['nested_mixed'], equals(<Object?>['kept-item']));
        expect(fr.response['summary'], equals('done'));
      },
    );

    test(
      '5c. mergeParallelFunctionResponseEvents replaces lists and copies transferReason, route, liveSessionId',
      () {
        final Event ev1 = Event(
          invocationId: 'inv',
          author: 'root',
          liveSessionId: 'live-123',
          actions: EventActions(
            stateDelta: <String, Object?>{
              'tags': <String>['a'],
            },
            transferReason: 'first reason',
            route: 'route_a',
          ),
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 't1',
                id: '1',
                response: <String, dynamic>{},
              ),
            ],
          ),
        );
        final Event ev2 = Event(
          invocationId: 'inv',
          author: 'root',
          actions: EventActions(
            stateDelta: <String, Object?>{
              'tags': <String>['b'],
            },
            transferReason: 'second reason',
            route: 'route_b',
          ),
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 't2',
                id: '2',
                response: <String, dynamic>{},
              ),
            ],
          ),
        );

        final Event merged = flow_functions.mergeParallelFunctionResponseEvents(
          <Event>[ev1, ev2],
        );
        expect(merged.actions.stateDelta['tags'], equals(<String>['b']));
        expect(merged.actions.transferReason, equals('second reason'));
        expect(merged.actions.route, equals('route_b'));
        expect(merged.liveSessionId, equals('live-123'));
      },
    );

    test(
      '6a. self-transfer via transfer_to_agent succeeds in BaseLlmFlow',
      () async {
        final _QueuedLlm llm = _QueuedLlm(<LlmResponse>[
          LlmResponse(
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'transfer_to_agent',
                  id: 'x1',
                  args: <String, dynamic>{'agent_name': 'root'},
                ),
              ],
            ),
          ),
          LlmResponse(content: Content.modelText('self-transferred ok')),
        ]);
        final LlmAgent child = LlmAgent(
          name: 'child',
          description: 'child',
          model: llm,
        );
        final LlmAgent root = LlmAgent(
          name: 'root',
          model: llm,
          subAgents: <BaseAgent>[child],
        );
        final InMemoryRunner runner = InMemoryRunner(agent: root);
        final Session session = await runner.sessionService.createSession(
          appName: runner.appName,
          userId: 'u1',
        );

        final List<Event> events = await runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('hi'),
            )
            .toList();
        expect(
          events.last.content?.parts.single.text,
          equals('self-transferred ok'),
        );
      },
    );

    test(
      '6b. SetModelResponseTool returns error without setting setModelResponse so LLM retries',
      () async {
        final _QueuedLlm llm = _QueuedLlm(<LlmResponse>[
          LlmResponse(
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'set_model_response',
                  id: 's1',
                  args: <String, dynamic>{'count': 'not-an-int'},
                ),
              ],
            ),
          ),
          LlmResponse(
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'set_model_response',
                  id: 's2',
                  args: <String, dynamic>{'count': 42},
                ),
              ],
            ),
          ),
        ]);

        final LlmAgent agent = LlmAgent(
          name: 'root',
          model: llm,
          tools: <Object>[
            _SimpleTool(
              name: 'helper',
              handler: (Map<String, dynamic> args, ToolContext ctx) => 'ok',
            ),
          ],
          outputSchema: <String, Object?>{
            'type': 'object',
            'properties': <String, Object?>{
              'count': <String, Object?>{'type': 'integer'},
            },
            'required': <String>['count'],
          },
          disallowTransferToParent: true,
          disallowTransferToPeers: true,
        );
        final InMemoryRunner runner = InMemoryRunner(agent: agent);
        final Session session = await runner.sessionService.createSession(
          appName: runner.appName,
          userId: 'u1',
        );

        final List<Event> events = await runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('go'),
            )
            .toList();

        final List<Event> frEvents = events
            .where((Event e) => e.getFunctionResponses().isNotEmpty)
            .toList();
        expect(frEvents, hasLength(2));
        expect(frEvents[0].actions.setModelResponse, isNull);
        expect(
          frEvents[0].getFunctionResponses().single.response['error'],
          contains('Validation Error'),
        );
        expect(
          output_schema.getStructuredModelResponse(frEvents[0]),
          isNull,
        );
        expect(
          frEvents[1].actions.setModelResponse,
          equals(<String, dynamic>{'count': 42}),
        );
        expect(events.last.content?.parts.single.text, equals('{"count":42}'));
      },
    );

    test(
      '7. LlmAgent: beforeAgent short-circuit outputKey, empty string outputKey, resume pause, canonicalTools transfer check, defaultModel & canonicalLiveModel',
      () async {
        expect(LlmAgent.defaultModel, equals('gemini-3.5-flash'));
        expect(
          LlmAgent.defaultLiveModel,
          equals('gemini-live-2.5-flash-native-audio'),
        );

        // 7a. Ancestor live model resolution & defaults
        final LlmAgent childNoModel = LlmAgent(name: 'child');
        final LlmAgent parentWithModel = LlmAgent(
          name: 'parent',
          model: 'gemini-2.5-flash',
          subAgents: <BaseAgent>[childNoModel],
        );
        expect(
          childNoModel.canonicalLiveModel.model,
          equals('gemini-2.5-flash'),
        );
        expect(
          LlmAgent(name: 'standalone').canonicalLiveModel.model,
          equals('gemini-live-2.5-flash-native-audio'),
        );
        expect(parentWithModel.canonicalModel.model, equals('gemini-2.5-flash'));

        // 7b. beforeAgentCallback short-circuit saves outputKey
        final LlmAgent cachedAgent = LlmAgent(
          name: 'cached',
          outputKey: 'out',
          beforeAgentCallback: (CallbackContext ctx) =>
              Content.modelText('cached-answer'),
        );
        final InMemoryRunner runner = InMemoryRunner(agent: cachedAgent);
        final Session session = await runner.sessionService.createSession(
          appName: runner.appName,
          userId: 'u1',
        );
        await runner
            .runAsync(
              userId: 'u1',
              sessionId: session.id,
              newMessage: Content.userText('hi'),
            )
            .drain<void>();
        final Session? updated = await runner.sessionService.getSession(
          appName: runner.appName,
          userId: 'u1',
          sessionId: session.id,
        );
        expect(updated?.state['out'], equals('cached-answer'));

        // 7c. empty string "" is saved to outputKey
        final LlmAgent emptyOutAgent = LlmAgent(
          name: 'empty_out',
          model: _QueuedLlm(<LlmResponse>[
            LlmResponse(content: Content(role: 'model', parts: <Part>[Part.text('')])),
          ]),
          outputKey: 'out',
          disallowTransferToParent: true,
          disallowTransferToPeers: true,
        );
        final InMemoryRunner emptyRunner = InMemoryRunner(agent: emptyOutAgent);
        final Session emptySession = await emptyRunner.sessionService
            .createSession(appName: emptyRunner.appName, userId: 'u1');
        await emptyRunner
            .runAsync(
              userId: 'u1',
              sessionId: emptySession.id,
              newMessage: Content.userText('hi'),
            )
            .drain<void>();
        final Session? storedEmpty = await emptyRunner.sessionService.getSession(
          appName: emptyRunner.appName,
          userId: 'u1',
          sessionId: emptySession.id,
        );
        expect(storedEmpty?.state.containsKey('out'), isTrue);
        expect(storedEmpty?.state['out'], equals(''));

        // 7d. canonicalTools treats transfer targets as multipleTools=true
        final LlmAgent transferSearchParent = LlmAgent(
          name: 'search_parent',
          model: 'gemini-2.5-flash',
          tools: <Object>[GoogleSearchTool(bypassMultiToolsLimit: true)],
          subAgents: <BaseAgent>[
            LlmAgent(name: 'helper', description: 'helper'),
          ],
        );
        final List<BaseTool> resolvedTools = await transferSearchParent
            .canonicalTools();
        expect(resolvedTools.single, isA<GoogleSearchAgentTool>());

        // 7e. sub-agent resume loop pauses cleanly without endOfAgent when sub-agent pauses
        final _PauseOnceSubAgent pausingChild = _PauseOnceSubAgent(
          name: 'pausing_child',
        );
        final LlmAgent resumingParent = LlmAgent(
          name: 'resuming_parent',
          subAgents: <BaseAgent>[pausingChild],
        );
        final InvocationContext resumeCtx = await _createContext(
          agent: resumingParent,
          resumable: true,
        );
        resumeCtx.agentStates['resuming_parent'] = <String, Object?>{};
        resumeCtx.session.events.add(
          Event(
            invocationId: resumeCtx.invocationId,
            author: 'resuming_parent',
            actions: EventActions(transferToAgent: 'pausing_child'),
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: 'transfer_to_agent',
                  id: 'x1',
                  response: <String, dynamic>{},
                ),
              ],
            ),
          ),
        );
        final List<Event> resumeEvents = await resumingParent
            .runAsync(resumeCtx)
            .toList();
        expect(resumeEvents, hasLength(1));
        expect(resumeEvents.single.author, equals('pausing_child'));
        expect(resumeEvents.single.actions.endOfAgent, isNot(true));
      },
    );

    test(
      '8. BaseAgent emits before-callback artifactDelta and handles AdkAbortException cleanup without onAgentErrorCallback',
      () async {
        final _AgentErrorRecordingPlugin plugin = _AgentErrorRecordingPlugin();
        final _AbortThrowingAgent agent = _AbortThrowingAgent(
          name: 'aborting',
          beforeAgentCallback: (CallbackContext ctx) {
            ctx.actions.artifactDelta['file.txt'] = 1;
            return null;
          },
          throwAbort: true,
        );
        final InvocationContext ctx = await _createContext(
          agent: agent,
          pluginManager: PluginManager(plugins: <BasePlugin>[plugin]),
        );

        final List<Event> collected = <Event>[];
        await expectLater(
          () async {
            await for (final Event e in agent.runAsync(ctx)) {
              collected.add(e);
            }
          }(),
          throwsA(isA<AdkAbortException>()),
        );
        expect(collected, hasLength(1));
        expect(collected.single.actions.artifactDelta['file.txt'], equals(1));
        expect(plugin.errorCallbackCount, equals(0));
        expect(plugin.afterAgentCount, equals(1));
      },
    );

    test(
      '9. LoopAgent clone max_iterations alias, SequentialAgent wraps InstructionProvider, BaseTool.propagateGroundingMetadata',
      () async {
        final LoopAgent loop = LoopAgent(name: 'loop', maxIterations: 3);
        final LoopAgent cloned = loop.clone(
          update: <String, Object?>{'max_iterations': 5},
        );
        expect(cloned.maxIterations, equals(5));

        final _StubLiveAgent child = _StubLiveAgent(
          name: 'child',
          instruction: (ReadonlyContext ctx) => 'dynamic',
        );
        final SequentialAgent seq = SequentialAgent(
          name: 'seq',
          subAgents: <BaseAgent>[child],
        );
        final InvocationContext ctx = await _createContext(agent: seq);
        await seq.runLive(ctx).drain<void>();
        expect(child.instruction, isA<InstructionProvider>());
        final String resolvedInstruction = await (child.instruction
                as InstructionProvider)(ReadonlyContext(ctx));
        expect(resolvedInstruction, contains('dynamic'));
        expect(resolvedInstruction, contains('task_completed'));

        final _SimpleTool tool = _SimpleTool(
          name: 'plain',
          handler: (Map<String, dynamic> args, ToolContext c) => null,
        );
        expect(tool.propagateGroundingMetadata, isFalse);
      },
    );
  });
}
