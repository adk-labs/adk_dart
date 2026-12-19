import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _ScriptedModel extends BaseLlm {
  _ScriptedModel({required this.script}) : super(model: 'scripted');

  final List<LlmResponse> Function(LlmRequest req, int callNum) script;
  int calls = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest llmRequest, {
    bool stream = false,
  }) async* {
    calls += 1;
    for (final LlmResponse r in script(llmRequest, calls)) {
      yield r;
    }
  }
}

class _ClosingTrackingPlugin extends BasePlugin {
  _ClosingTrackingPlugin() : super(name: 'closing_tracker');

  int modelCallbacks = 0;
  int closeCalls = 0;

  @override
  Future<LlmResponse?> beforeModelCallback({
    required CallbackContext callbackContext,
    required LlmRequest llmRequest,
  }) async {
    modelCallbacks += 1;
    return null;
  }

  @override
  Future<void> close() async {
    closeCalls += 1;
  }
}

void main() {
  group('Dec 19 Unit 2 parity (Core, Flows, Workflow, State, Rewind, Security)', () {
    test('Multi-turn shared tool response event sends each FunctionResponse once', () async {
      final List<Event> history = <Event>[
        Event(
          invocationId: 'i1',
          author: 'user',
          content: Content.userText('start'),
        ),
        Event(
          invocationId: 'i1',
          author: 'agent',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(name: 'tool_a', id: 'c1', args: const {}),
            ],
          ),
        ),
        Event(
          invocationId: 'i1',
          author: 'agent',
          content: Content.modelText('waiting for tool_a'),
        ),
        Event(
          invocationId: 'i2',
          author: 'agent',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(name: 'tool_b', id: 'c2', args: const {}),
            ],
          ),
        ),
        Event(
          invocationId: 'i2',
          author: 'user',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                name: 'tool_a',
                id: 'c1',
                response: const <String, Object?>{'v': 'A'},
              ),
              Part.fromFunctionResponse(
                name: 'tool_b',
                id: 'c2',
                response: const <String, Object?>{'v': 'B'},
              ),
              Part.text('note'),
            ],
          ),
        ),
      ];

      final LlmRequest req = LlmRequest(contents: <Content>[]);
      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      session.events.addAll(history);
      final InvocationContext ctx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'i3',
        agent: LlmAgent(
          name: 'agent',
          model: _ScriptedModel(script: (_, _) => const <LlmResponse>[]),
        ),
        session: session,
      );
      await ContentsLlmRequestProcessor().runAsync(ctx, req).toList();

      final List<FunctionResponse> frs = <FunctionResponse>[
        for (final Content c in req.contents)
          for (final Part p in c.parts)
            if (p.functionResponse != null) p.functionResponse!,
      ];
      expect(frs.where((FunctionResponse f) => f.id == 'c1'), hasLength(1));
      expect(frs.where((FunctionResponse f) => f.id == 'c2'), hasLength(1));
      final int noteCount = req.contents
          .expand((Content c) => c.parts)
          .where((Part p) => p.text == 'note')
          .length;
      expect(noteCount, 1);
    });

    test('Workflow RequestInput with string result field preserves JSON text', () async {
      final Workflow wf = Workflow(
        name: 'string_result_wf',
        nodes: <BaseNode>[
          node((WorkflowContext ctx, Object? input) async {
            return RequestInput(
              responseSchema: <String, Object?>{
                'type': 'object',
                'properties': <String, Object?>{
                  'result': <String, Object?>{'type': 'string'},
                },
                'required': <String>['result'],
              },
              message: 'Enter JSON text',
            );
          }, name: 'ask', rerunOnResume: true),
        ],
      );
      final InMemorySessionService sessionService = InMemorySessionService();
      final Runner runner = Runner(
        appName: 'app',
        agent: wf,
        sessionService: sessionService,
        autoCreateSession: true,
      );
      final List<Event> first = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_wf_str',
            newMessage: Content.userText('go'),
          )
          .toList();
      final FunctionCall askCall = first
          .expand((Event e) => e.getFunctionCalls())
          .first;

      final List<Event> resumed = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_wf_str',
            invocationId: first.first.invocationId,
            newMessage: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: askCall.name,
                  id: askCall.id,
                  response: const <String, Object?>{'result': '{"a": 1}'},
                ),
              ],
            ),
          )
          .toList();
      // Should not fail schema validation with missing 'result' property.
      expect(resumed, isNotEmpty);
    });

    test('Parallel scalar state writes follow temporal write order and strip tracking', () async {
      final Completer<void> firstDone = Completer<void>();
      final FunctionTool fastTool = FunctionTool(
        name: 'write_fast',
        description: 'Writes first then signals.',
        func: (Map<String, dynamic> args, ToolContext ctx) async {
          ctx.state['winner'] = 'first';
          firstDone.complete();
          return <String, Object?>{'ok': true};
        },
      );
      final FunctionTool slowTool = FunctionTool(
        name: 'write_slow',
        description: 'Writes last after firstDone.',
        func: (Map<String, dynamic> args, ToolContext ctx) async {
          await firstDone.future;
          ctx.state['winner'] = 'last';
          return <String, Object?>{'ok': true};
        },
      );

      final InMemorySessionService sessionService = InMemorySessionService();
      final Session session = await sessionService.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final LlmAgent agent = LlmAgent(
        name: 'agent',
        model: _ScriptedModel(script: (_, _) => const <LlmResponse>[]),
        tools: <BaseTool>[slowTool, fastTool],
      );
      final InvocationContext ctx = InvocationContext(
        sessionService: sessionService,
        invocationId: 'inv-par',
        agent: agent,
        session: session,
      );
      // slowTool is listed FIRST in call order, but writes SECOND in time.
      final Event? merged = await handleFunctionCallsAsync(
        ctx,
        Event(
          invocationId: 'inv-par',
          author: 'agent',
          content: Content(
            role: 'model',
            parts: <Part>[
              Part.fromFunctionCall(
                name: 'write_slow',
                id: 'c_slow',
                args: const {},
              ),
              Part.fromFunctionCall(
                name: 'write_fast',
                id: 'c_fast',
                args: const {},
              ),
            ],
          ),
        ),
        <String, BaseTool>{'write_slow': slowTool, 'write_fast': fastTool},
      );
      expect(merged, isNotNull);
      expect(merged!.actions.stateDelta['winner'], 'last');
      expect(hasTrackedToolStateWrites(merged), isFalse);
    });

    test('Rewind preserves artifact customMetadata', () async {
      final InMemorySessionService sessionService = InMemorySessionService();
      final InMemoryArtifactService artifactService = InMemoryArtifactService();
      final Runner runner = Runner(
        appName: 'app',
        agent: LlmAgent(
          name: 'root',
          model: _ScriptedModel(
            script: (LlmRequest req, int callNum) => <LlmResponse>[
              LlmResponse(content: Content.modelText('reply-$callNum')),
            ],
          ),
        ),
        sessionService: sessionService,
        artifactService: artifactService,
        autoCreateSession: true,
      );

      final List<Event> turn1 = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_rw',
            newMessage: Content.userText('one'),
          )
          .toList();
      final int v0 = await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_rw',
        filename: 'dist.txt',
        artifact: Part.fromInlineData(
          mimeType: 'text/plain',
          data: Uint8List.fromList(utf8.encode('10')),
        ),
        customMetadata: const <String, Object?>{'unit': 'km'},
      );
      final Session sAfterV0 = (await sessionService.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_rw',
      ))!;
      await sessionService.appendEvent(
        session: sAfterV0,
        event: Event(
          invocationId: turn1.first.invocationId,
          author: 'root',
          actions: EventActions(
            artifactDelta: <String, int>{'dist.txt': v0},
          ),
        ),
      );

      final List<Event> turn2 = await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_rw',
            newMessage: Content.userText('two'),
          )
          .toList();
      final int v1 = await artifactService.saveArtifact(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_rw',
        filename: 'dist.txt',
        artifact: Part.fromInlineData(
          mimeType: 'text/plain',
          data: Uint8List.fromList(utf8.encode('99')),
        ),
        customMetadata: const <String, Object?>{'unit': 'mi'},
      );
      final Session sAfterV1 = (await sessionService.getSession(
        appName: 'app',
        userId: 'u1',
        sessionId: 's_rw',
      ))!;
      await sessionService.appendEvent(
        session: sAfterV1,
        event: Event(
          invocationId: turn2.first.invocationId,
          author: 'root',
          actions: EventActions(
            artifactDelta: <String, int>{'dist.txt': v1},
          ),
        ),
      );

      await runner.rewindAsync(
        userId: 'u1',
        sessionId: 's_rw',
        rewindBeforeInvocationId: turn2.first.invocationId,
      );
      final ArtifactVersion? restored = await artifactService
          .getArtifactVersion(
            appName: 'app',
            userId: 'u1',
            sessionId: 's_rw',
            filename: 'dist.txt',
          );
      expect(restored, isNotNull);
      expect(restored!.customMetadata, const <String, Object?>{'unit': 'km'});
    });

    test('Config symbol resolver blocks pydantic, fastapi, and private segments in any package', () {
      for (final String ref in const <String>[
        'pydantic.BaseModel',
        'pydantic.TypeAdapter',
        'fastapi.FastAPI',
        'third_party._internal.helper',
        'third_party.__main__.run',
        'third_party.__builtins__',
        'google.genai._gaos.utils.serializers.create_model',
      ]) {
        expect(
          () => resolveFullyQualifiedName(
            ref,
            resolvers: AgentConfigResolvers(),
          ),
          throwsArgumentError,
          reason: 'Should block $ref',
        );
      }
    });

    test('Nested AgentTool keeps shared plugins open until root Runner.close', () async {
      final _ClosingTrackingPlugin plugin = _ClosingTrackingPlugin();
      final LlmAgent leaf = LlmAgent(
        name: 'leaf',
        model: _ScriptedModel(
          script: (_, _) => <LlmResponse>[
            LlmResponse(content: Content.modelText('leaf-ok')),
          ],
        ),
      );
      final LlmAgent middle = LlmAgent(
        name: 'middle',
        model: _ScriptedModel(
          script: (LlmRequest req, int callNum) {
            if (callNum == 1) {
              return <LlmResponse>[
                LlmResponse(
                  content: Content(
                    role: 'model',
                    parts: <Part>[
                      Part.fromFunctionCall(
                        name: 'leaf',
                        id: 'leaf-1',
                        args: const <String, Object?>{'request': 'hi'},
                      ),
                    ],
                  ),
                ),
              ];
            }
            return <LlmResponse>[
              LlmResponse(content: Content.modelText('mid-ok')),
            ];
          },
        ),
        tools: <BaseTool>[AgentTool(agent: leaf, includePlugins: true)],
      );
      final LlmAgent root = LlmAgent(
        name: 'root',
        model: _ScriptedModel(
          script: (LlmRequest req, int callNum) {
            if (callNum == 1) {
              return <LlmResponse>[
                LlmResponse(
                  content: Content(
                    role: 'model',
                    parts: <Part>[
                      Part.fromFunctionCall(
                        name: 'middle',
                        id: 'mid-1',
                        args: const <String, Object?>{'request': 'go'},
                      ),
                    ],
                  ),
                ),
              ];
            }
            return <LlmResponse>[
              LlmResponse(content: Content.modelText('root-ok')),
            ];
          },
        ),
        tools: <BaseTool>[AgentTool(agent: middle, includePlugins: true)],
      );

      final Runner runner = Runner(
        appName: 'app',
        agent: root,
        sessionService: InMemorySessionService(),
        plugins: <BasePlugin>[plugin],
        autoCreateSession: true,
      );
      await runner
          .runAsync(
            userId: 'u1',
            sessionId: 's_nest',
            newMessage: Content.userText('start'),
          )
          .toList();
      expect(plugin.closeCalls, 0);
      expect(plugin.modelCallbacks, greaterThanOrEqualTo(3));

      await runner.close();
      expect(plugin.closeCalls, 1);
    });
  });
}
