import 'dart:convert';
import 'dart:math';

import 'package:adk_dart/a2a.dart' as a2a;
import 'package:adk_dart/adk_core.dart' as core;
import 'package:adk_dart/adk_dart.dart';
import 'package:adk_dart/tools.dart' as tools;
import 'package:test/test.dart';

void main() {
  group('P0 A2A security parity', () {
    test(
      'convertA2aRequestToAgentRunRequest trusts userName only when isAuthenticated is true',
      () {
        final A2aRequestContext unauthRequest = A2aRequestContext(
          taskId: 't1',
          contextId: 'ctx_1',
          callContext: A2aCallContext(user: A2aUser(userName: 'spoofed_user')),
          message: A2aMessage(
            messageId: 'm1',
            role: A2aRole.user,
            parts: <A2aPart>[A2aPart.text('hi')],
          ),
        );
        final AgentRunRequest unauthRun = convertA2aRequestToAgentRunRequest(
          unauthRequest,
        );
        expect(unauthRun.userId, 'A2A_USER_ctx_1');

        final A2aRequestContext authRequest = A2aRequestContext(
          taskId: 't2',
          contextId: 'ctx_2',
          callContext: A2aCallContext(
            user: A2aUser(userName: 'verified_user', isAuthenticated: true),
          ),
          message: A2aMessage(
            messageId: 'm2',
            role: A2aRole.user,
            parts: <A2aPart>[A2aPart.text('hi')],
          ),
        );
        final AgentRunRequest authRun = convertA2aRequestToAgentRunRequest(
          authRequest,
        );
        expect(authRun.userId, 'verified_user');
      },
    );

    test(
      'AgentCardBuilder does not leak instruction/globalInstruction or mine instruction examples',
      () async {
        final LlmAgent agent = LlmAgent(
          name: 'secret_agent',
          description: 'Public description',
          instruction:
              'SECRET_SYS_PROMPT Example Query: "secret q" Example Response: "secret a"',
          globalInstruction: 'SECRET_GLOBAL_PROMPT',
        );
        final AgentCard card = await AgentCardBuilder(agent: agent).build();
        final AgentSkill skill = card.skills.first;
        expect(skill.description, 'Public description');
        expect(skill.description, isNot(contains('SECRET_SYS_PROMPT')));
        expect(skill.description, isNot(contains('SECRET_GLOBAL_PROMPT')));
        expect(skill.examples, isEmpty);
      },
    );

    test(
      'event converter strips internal customMetadata on outbound and inbound',
      () {
        final Event outbound = Event(
          invocationId: 'inv_1',
          author: 'agent',
          customMetadata: <String, dynamic>{
            'public_key': 'visible',
            '${internalMetadataPrefix}secret': 'hidden',
          },
          content: Content.modelText('ok'),
        );
        final Session session = Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
        );
        final InvocationContext ctx = InvocationContext(
          sessionService: InMemorySessionService(),
          invocationId: 'inv_1',
          agent: LlmAgent(name: 'a'),
          session: session,
        );
        final List<A2aEvent> a2aEvents = convertEventToA2aEvents(
          outbound,
          ctx,
          taskId: 't1',
          contextId: 'c1',
        );
        final A2aTaskStatusUpdateEvent statusEvent =
            a2aEvents.single as A2aTaskStatusUpdateEvent;
        final Object? outCustom =
            statusEvent.metadata[getAdkMetadataKey('custom_metadata')];
        expect(outCustom, <String, Object?>{'public_key': 'visible'});

        final A2aMessage inboundMsg = A2aMessage(
          messageId: 'm1',
          role: A2aRole.agent,
          parts: <A2aPart>[A2aPart.text('reply')],
          metadata: <String, Object?>{
            getAdkMetadataKey('custom_metadata'): <String, Object?>{
              'safe': 1,
              '${internalMetadataPrefix}secret': 2,
            },
          },
        );
        final Event inboundEvent = convertA2aMessageToEvent(inboundMsg);
        expect(inboundEvent.customMetadata, <String, dynamic>{'safe': 1});
      },
    );
  });

  group('P1 & P2 A2A wire and executor parity', () {
    test('toA2aContextId / fromA2aContextId percent-encode segments', () {
      final String encoded = toA2aContextId('my/app', 'user%1', 'sess/42');
      expect(encoded, 'ADK/my%2Fapp/user%251/sess%2F42');
      expect(fromA2aContextId(encoded), ('my/app', 'user%1', 'sess/42'));
      expect(fromA2aContextId('ADK/%ZZ/u/s'), (null, null, null));
      expect(fromA2aContextId('ADK//u/s'), (null, null, null));
    });

    test(
      'TaskResultAggregator sets finalEvent=false when rewriting to working',
      () {
        final TaskResultAggregator agg = TaskResultAggregator();
        final A2aTaskStatusUpdateEvent ev = A2aTaskStatusUpdateEvent(
          taskId: 't1',
          contextId: 'c1',
          finalEvent: true,
          status: A2aTaskStatus(state: A2aTaskState.completed),
        );
        agg.processEvent(ev);
        expect(ev.status.state, A2aTaskState.working);
        expect(ev.finalEvent, isFalse);
      },
    );

    test(
      'includeArtifactsInA2aEventInterceptor works with A2aAgentExecutorConfig',
      () {
        final A2aAgentExecutorConfig config = A2aAgentExecutorConfig(
          executeInterceptors: <A2aExecuteInterceptor>[
            includeArtifactsInA2aEventInterceptor,
          ],
        );
        expect(config.executeInterceptors, hasLength(1));
      },
    );

    test(
      'AgentCard & AgentSkill emit camelCase wire keys and parse both cases',
      () {
        final AgentCard card = AgentCard(
          name: 'agent',
          description: 'desc',
          url: 'http://localhost',
          version: '1.0',
          docUrl: 'http://docs',
          securitySchemes: <String, A2aSecurityScheme>{
            'bearer': A2aSecurityScheme(type: 'http'),
          },
          skills: <AgentSkill>[
            AgentSkill(
              id: 's1',
              name: 'skill',
              description: 'desc',
              inputModes: <String>['text/plain'],
              outputModes: <String>['application/json'],
              security: <Map<String, List<String>>>[
                <String, List<String>>{
                  'bearer': <String>['read'],
                },
              ],
            ),
          ],
        );
        final Map<String, Object?> wire = card.toJson();
        expect(wire.containsKey('defaultInputModes'), isTrue);
        expect(wire.containsKey('documentationUrl'), isTrue);
        expect(wire.containsKey('securitySchemes'), isTrue);

        final AgentCard fromCamel = AgentCard.fromJson(wire);
        expect(fromCamel.docUrl, 'http://docs');
        expect(fromCamel.securitySchemes['bearer']?.type, 'http');
        expect(fromCamel.skills.single.security, isNotNull);

        final AgentCard fromSnake = AgentCard.fromJson(<String, Object?>{
          'name': 'a',
          'description': 'd',
          'url': 'u',
          'version': 'v',
          'default_input_modes': <String>['text/plain'],
          'default_output_modes': <String>['text/plain'],
          'supports_authenticated_extended_card': true,
          'doc_url': 'http://snake-doc',
          'security_schemes': <String, Object?>{
            'apiKey': <String, Object?>{'type': 'apiKey'},
          },
          'skills': <Object?>[
            <String, Object?>{
              'id': 's',
              'name': 'n',
              'description': 'd',
              'input_modes': <String>['text/plain'],
              'output_modes': <String>['text/plain'],
            },
          ],
        });
        expect(fromSnake.supportsAuthenticatedExtendedCard, isTrue);
        expect(fromSnake.docUrl, 'http://snake-doc');
        expect(fromSnake.securitySchemes['apiKey']?.type, 'apiKey');
        expect(fromSnake.skills.single.inputModes, <String>['text/plain']);
      },
    );

    test(
      'AgentCardBuilder supports Workflow, defaultSkillSecurity, and responseModalities',
      () async {
        final LlmAgent llm = LlmAgent(
          name: 'llm',
          description: 'LLM',
          generateContentConfig: GenerateContentConfig(
            responseModalities: <String>['TEXT', 'AUDIO'],
          ),
        );
        final AgentCard llmCard = await AgentCardBuilder(
          agent: llm,
          securitySchemes: <String, A2aSecurityScheme>{
            'oauth2': A2aSecurityScheme(type: 'oauth2'),
          },
          defaultSkillSecurity: <Map<String, List<String>>>[
            <String, List<String>>{
              'oauth2': <String>['read'],
            },
          ],
        ).build();
        expect(llmCard.skills.first.outputModes, <String>['TEXT', 'AUDIO']);
        expect(llmCard.skills.first.security, isNotNull);

        final Workflow wf = Workflow(
          name: 'wf',
          description: 'Graph workflow',
          nodes: <BaseNode>[FunctionNode(name: 'n1', function: (_, _) => 'ok')],
        );
        final AgentCard wfCard = await AgentCardBuilder(agent: wf).build();
        expect(wfCard.skills.first.name, 'workflow');
        expect(wfCard.skills.first.tags, contains('graph_workflow'));
      },
    );

    test(
      'event & part converters: roles, history filter, artifactEventId, datapart HITL, file.name',
      () {
        expect(artifactEventId('art_1', null), isNull);

        final Event userEv = Event(
          invocationId: 'inv',
          author: 'user',
          content: Content.userText('hello'),
        );
        final A2aMessage? userMsg = convertEventToA2aMessage(userEv);
        expect(userMsg?.role, A2aRole.user);
        expect(convertA2aMessageToEvent(userMsg!).content?.role, 'user');

        final Event taskEv = convertA2aTaskToEvent(
          A2aTask(
            id: 't1',
            contextId: 'c1',
            status: A2aTaskStatus(state: A2aTaskState.completed),
            history: <A2aMessage>[
              A2aMessage(
                messageId: 'm_agent',
                role: A2aRole.agent,
                parts: <A2aPart>[A2aPart.text('agent answer')],
              ),
              A2aMessage(
                messageId: 'm_user',
                role: A2aRole.user,
                parts: <A2aPart>[A2aPart.text('trailing user msg')],
              ),
            ],
          ),
        );
        expect(taskEv.content?.parts.single.text, 'agent answer');

        final Part dataPartBlob = Part.fromInlineData(
          mimeType: a2aDataPartTextMimeType,
          data: utf8.encode(
            '<a2a_datapart_json>${jsonEncode(<String, Object?>{'data': 'Enter OTP'})}</a2a_datapart_json>',
          ),
        );
        final (List<Part> hitlParts, Set<String> hitlIds) =
            createMockFunctionCallForRequiredUserInput(
              A2aTaskState.inputRequired,
              <Part>[dataPartBlob],
              <String>{},
            );
        expect(hitlIds, isNotEmpty);
        expect(hitlParts.single.functionCall?.args['input_required'], 'Enter OTP');

        final A2aPart a2aFilePart =
            convertGenaiPartToA2aPart(
                  Part.fromFileData(
                    fileUri: 'gs://bucket/o.txt',
                    mimeType: 'text/plain',
                    displayName: 'o.txt',
                  ),
                )
                as A2aPart;
        expect((a2aFilePart.root as A2aFilePart).file.name, 'o.txt');
        final Part roundtripFile =
            convertA2aPartToGenaiPart(
                  a2aFilePart,
                  fileUriPolicy: FileUriPolicy.allowAll(),
                )
                as Part;
        expect(roundtripFile.fileData?.displayName, 'o.txt');
      },
    );
  });

  group('P1 & P2 Platform, Streaming, Schema, Events, Errors & Exports', () {
    test('Zone-scoped platform providers and random provider work', () {
      final String id = runWithIdProvider(() => 'zone-id-1', newUuid);
      expect(id, 'zone-id-1');

      final double t = runWithTimeProvider(() => 1234.5, getTime);
      expect(t, 1234.5);

      setRandomProvider(() => Random(42));
      addTearDown(resetRandomProvider);
      expect(getRandom().nextInt(100), Random(42).nextInt(100));
    });

    test(
      'StreamingResponseAggregator preserves usageMetadata, supports array index paths, and deduplicates FC IDs',
      () async {
        final StreamingResponseAggregator agg = StreamingResponseAggregator();
        await agg
            .processResponse(
              LlmResponse(
                usageMetadata: <String, Object?>{'totalTokenCount': 10},
                content: Content.modelText('hi'),
              ),
            )
            .drain<void>();
        await agg
            .processResponse(
              LlmResponse(usageMetadata: null, finishReason: 'STOP'),
            )
            .drain<void>();
        final LlmResponse? closed = agg.close();
        expect(closed?.usageMetadata, <String, Object?>{'totalTokenCount': 10});
        expect(closed?.content?.role, 'model');

        final StreamingResponseAggregator fcAgg = StreamingResponseAggregator();
        await fcAgg
            .processResponse(
              LlmResponse(
                content: Content(
                  role: 'model',
                  parts: <Part>[
                    Part.fromFunctionCall(
                      name: 'tool_a',
                      id: 'model-fc-1',
                      partialArgs: <Map<String, Object?>>[
                        <String, Object?>{
                          'json_path': r'$.items[0]',
                          'string_value': 'first',
                        },
                      ],
                      willContinue: false,
                    ),
                    Part.fromFunctionCall(
                      name: 'tool_a',
                      id: 'model-fc-1',
                      args: <String, dynamic>{
                        'items': <String>['first'],
                      },
                    ),
                  ],
                ),
              ),
            )
            .drain<void>();
        final LlmResponse? fcClosed = fcAgg.close();
        expect(fcClosed?.content?.parts, hasLength(1));
        expect(
          fcClosed?.content?.parts.single.functionCall?.args['items'],
          <String>['first'],
        );
      },
    );

    test(
      r'schema_utils: lowercaseSchemaTypes ignores default/example; oneOf/allOf/$ref validated',
      () {
        final Map<String, Object?> schema = <String, Object?>{
          'type': 'OBJECT',
          'default': <String, Object?>{'type': 'KEEP_UPPER'},
          'properties': <String, Object?>{
            'kind': <String, Object?>{'type': 'STRING'},
          },
        };
        lowercaseSchemaTypes(schema);
        expect(schema['type'], 'object');
        expect((schema['default'] as Map)['type'], 'KEEP_UPPER');
        expect(
          ((schema['properties'] as Map)['kind'] as Map)['type'],
          'string',
        );

        final Map<String, Object?> oneOfSchema = <String, Object?>{
          r'$defs': <String, Object?>{
            'StrOrInt': <String, Object?>{
              'oneOf': <Object?>[
                <String, Object?>{'type': 'string'},
                <String, Object?>{'type': 'string'},
              ],
            },
          },
          r'$ref': r'#/$defs/StrOrInt',
        };
        expect(
          () => validateSchema(oneOfSchema, '"abc"'),
          throwsA(isA<InputValidationError>()),
        );
      },
    );

    test(
      'model_name_utils handles provider prefixes, malformed projects/, and 3.x live',
      () {
        expect(
          extractModelName('openrouter/google/gemini-2.5-pro:online'),
          'gemini-2.5-pro:online',
        );
        expect(
          extractModelName('projects/bad/path/gemini-2.5-flash'),
          'projects/bad/path/gemini-2.5-flash',
        );
        expect(isGemini3XLive('gemini-3.0-live-preview'), isTrue);
        expect(isGemini3XLive('gemini-3.5-live-translate'), isFalse);
        expect(isGemini35LiveTranslate('gemini-3.5-live-translate'), isTrue);
      },
    );

    test(
      'Event, EventActions, NodePathBuilder, StaleSessionError, and barrel exports',
      () {
        final Event ev = Event(
          id: '',
          invocationId: 'inv',
          author: 'user',
          message: 'hello',
        );
        expect(ev.id, isNotEmpty);
        expect(ev.content?.parts.single.text, 'hello');

        final EventActions actions = EventActions(
          requestedAuthConfigs: <String, Object>{
            'auth1': AuthConfig(authScheme: 'apiKey'),
          },
        );
        final Map<String, Object?> serialized = eventActionsToJson(actions);
        expect(serialized['requestedAuthConfigs'], isA<Map>());
        final EventActions roundtrip = eventActionsFromJson(<String, Object?>{
          'skip_summarization': true,
          'state_delta': <String, Object?>{'k': 'v'},
        });
        expect(roundtrip.skipSummarization, isTrue);
        expect(roundtrip.stateDelta['k'], 'v');

        expect(parentNodePath('a.b'), '');
        expect(parentNodePath('wf@1/node@2'), 'wf@1');
        final BranchPath bp = BranchPath.fromString('a@b@run1.c@run2');
        expect(bp.orderedRunIds, <String>['run1', 'run2']);
        expect(bp.parent?.segments, <String>['a@b@run1']);

        expect(StaleSessionError(), isA<Exception>());

        // Public barrel checks
        expect(a2a.handleUserInput, isNotNull);
        expect(core.InvocationNotFoundError, isNotNull);
        expect(core.UiWidget, isNotNull);
        expect(core.isAbortEvent, isNotNull);
        expect(core.withoutInternalMetadata, isNotNull);
        expect(core.getRandom, isNotNull);
        expect(tools.BigQueryToolset, isNotNull);
        expect(tools.ExecuteSqlTool, isNotNull);
        expect(WorkflowRetryConfig, isNotNull);
        expect(A2aSecurityScheme, isNotNull);
        expect(experimental(FeatureName.snakeCaseSkillName), isNotNull);
        expect(stable, isNotNull);
        expect(workingInProgress, isNotNull);
      },
    );
  });
}
