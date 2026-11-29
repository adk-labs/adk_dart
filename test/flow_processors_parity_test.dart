import 'dart:convert';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _NoopModel extends BaseLlm {
  _NoopModel() : super(model: 'noop');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {}
}

class _CaptureModel extends BaseLlm {
  _CaptureModel() : super(model: 'capture-model');

  int callCount = 0;
  LlmRequest? lastRequest;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    lastRequest = request;
    yield LlmResponse(content: Content.modelText('ok'));
  }
}

class _CaptureGeminiModel extends BaseLlm {
  _CaptureGeminiModel() : super(model: 'gemini-2.5-flash');

  int callCount = 0;
  LlmRequest? lastRequest;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    lastRequest = request;
    yield LlmResponse(content: Content.modelText('native schema response'));
  }
}

class _OutputSchemaModel extends BaseLlm {
  _OutputSchemaModel() : super(model: 'output-schema-model');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.fromFunctionCall(
            name: 'set_model_response',
            args: <String, dynamic>{'answer': 'done'},
          ),
        ],
      ),
    );
  }
}

class _HitlMockModel extends BaseLlm {
  _HitlMockModel() : super(model: 'hitl-mock-model');

  int callCount = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    if (callCount > 1) {
      yield LlmResponse(
        content: Content.modelText(
          'Successfully processed your request after confirmation.',
        ),
      );
      return;
    }

    yield LlmResponse(
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.fromFunctionCall(
            name: 'secure_action',
            id: 'secure_call_1',
            args: <String, dynamic>{'action_name': 'deploy_prod'},
          ),
          Part.fromFunctionCall(
            name: 'secure_action',
            id: 'secure_call_2',
            args: <String, dynamic>{'action_name': 'delete_db'},
          ),
        ],
      ),
    );
  }
}

class _CodeExecutionLoopModel extends BaseLlm {
  _CodeExecutionLoopModel() : super(model: 'code-execution-loop');

  int callCount = 0;
  LlmRequest? secondRequest;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    if (callCount == 1) {
      yield LlmResponse(
        content: Content.modelText('Run command:\n```python\nprint("hello")\n```'),
      );
      return;
    }

    secondRequest = request;
    final String mergedContext = request.contents
        .expand((Content content) => content.parts)
        .map((Part part) => part.text ?? '')
        .join('\n');
    if (mergedContext.contains('Code execution result:') &&
        mergedContext.contains('hello')) {
      yield LlmResponse(content: Content.modelText('final: hello observed'));
      return;
    }
    yield LlmResponse(content: Content.modelText('final: missing result'));
  }
}

class _UnknownToolModel extends BaseLlm {
  _UnknownToolModel() : super(model: 'unknown-tool-model');

  int callCount = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    callCount += 1;
    if (callCount == 1) {
      yield LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'no_such_tool',
              args: <String, dynamic>{},
            ),
          ],
        ),
      );
    } else {
      yield LlmResponse(
        content: Content.modelText('sorry, let me try again'),
      );
    }
  }
}

class _AuthRequiredToolset extends BaseToolset {
  bool getToolsCalled = false;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    getToolsCalled = true;
    return <BaseTool>[];
  }

  @override
  AuthConfig? getAuthConfig() {
    return AuthConfig(
      authScheme: 'oauth2_authorization_code',
      rawAuthCredential: AuthCredential(
        authType: AuthCredentialType.oauth2,
        oauth2: OAuth2Auth(clientId: 'client-id', clientSecret: 'secret'),
      ),
      credentialKey: 'toolset-auth-key',
    );
  }
}

class _MalformedAuthToolset extends BaseToolset {
  bool getToolsCalled = false;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    getToolsCalled = true;
    return <BaseTool>[];
  }

  @override
  AuthConfig? getAuthConfig() {
    return AuthConfig(
      authScheme: 'oauth2_authorization_code',
      rawAuthCredential: AuthCredential(
        authType: AuthCredentialType.oauth2,
        oauth2: OAuth2Auth(),
      ),
      credentialKey: 'toolset-auth-invalid',
    );
  }
}

class _FixedCredentialProvider extends BaseAuthProvider {
  @override
  Iterable<Object> get supportedAuthSchemes => const <Object>[
    'custom_provider',
  ];

  @override
  Future<AuthCredential?> getAuthCredential(
    AuthConfig authConfig,
    Context context,
  ) async {
    return AuthCredential(authType: AuthCredentialType.apiKey, apiKey: 'k1');
  }
}

class _ScopedCredentialToolset extends BaseToolset {
  bool getToolsCalled = false;
  final AuthConfig authConfig = AuthConfig(
    authScheme: 'custom_provider',
    credentialKey: 'toolset-auth-scoped',
  );
  AuthCredential? seenCredential;

  @override
  Future<List<BaseTool>> getTools({ReadonlyContext? readonlyContext}) async {
    getToolsCalled = true;
    seenCredential = readonlyContext
        ?.getCredential(authConfig.credentialKey)
        ?.copyWith();
    return <BaseTool>[];
  }

  @override
  AuthConfig? getAuthConfig() {
    return authConfig;
  }
}

Future<List<Event>> _collect(Stream<Event> stream) => stream.toList();

Map<String, Object?> _secureAction(Map<String, dynamic> args) {
  return <String, Object?>{
    'executed': true,
    'action_name': args['action_name'],
  };
}

class _HitlFixture {
  _HitlFixture({
    required this.runner,
    required this.confirmationIdsByOriginalId,
  });

  final InMemoryRunner runner;
  final Map<String, String> confirmationIdsByOriginalId;
}

Future<_HitlFixture> _startParallelHitlRun() async {
  final _HitlMockModel model = _HitlMockModel();
  final Agent agent = Agent(
    name: 'hitl_tester',
    description: 'HITL tester agent',
    instruction: 'You are a secure helper.',
    model: model,
    tools: <Object>[
      FunctionTool(
        func: _secureAction,
        name: 'secure_action',
        description: 'performs a sensitive secure action',
        requireConfirmation: true,
      ),
    ],
    disallowTransferToParent: true,
    disallowTransferToPeers: true,
  );
  final InMemoryRunner runner = InMemoryRunner(
    appName: 'testApp',
    agent: agent,
  );
  final Session session = await runner.sessionService.createSession(
    appName: runner.appName,
    userId: 'testUser',
    sessionId: 'testSession',
  );

  final List<Event> turn1Events = await _collect(
    runner.runAsync(
      userId: session.userId,
      sessionId: session.id,
      newMessage: Content.userText('Please run prod deploy and db delete'),
      runConfig: RunConfig(streamingMode: StreamingMode.sse),
    ),
  );

  expect(turn1Events, hasLength(3));
  expect(turn1Events[0].getFunctionCalls(), hasLength(2));

  final List<FunctionCall> confirmationCalls = turn1Events[1]
      .getFunctionCalls();
  expect(confirmationCalls, hasLength(2));
  final Map<String, String> confirmationIdsByOriginalId = <String, String>{};
  for (final FunctionCall call in confirmationCalls) {
    expect(call.name, requestConfirmationFunctionCallName);
    expect(call.id, isNotNull);
    final Object? originalRaw = call.args['originalFunctionCall'];
    expect(originalRaw, isA<Map>());
    final Map<Object?, Object?> original =
        originalRaw! as Map<Object?, Object?>;
    confirmationIdsByOriginalId[original['id']! as String] = call.id!;
  }
  expect(
    confirmationIdsByOriginalId.keys,
    containsAll(<String>['secure_call_1', 'secure_call_2']),
  );

  final List<FunctionResponse> placeholders = turn1Events[2]
      .getFunctionResponses();
  expect(placeholders, hasLength(2));
  expect(
    placeholders.map((FunctionResponse response) => response.id),
    containsAll(<String>['secure_call_1', 'secure_call_2']),
  );
  for (final FunctionResponse response in placeholders) {
    expect(response.name, 'secure_action');
    expect(response.response['error'], contains('requires confirmation'));
  }

  return _HitlFixture(
    runner: runner,
    confirmationIdsByOriginalId: confirmationIdsByOriginalId,
  );
}

Part _confirmationResponsePart(String confirmationRequestId, bool confirmed) {
  return Part.fromFunctionResponse(
    name: requestConfirmationFunctionCallName,
    id: confirmationRequestId,
    response: <String, dynamic>{
      'response': jsonEncode(<String, Object?>{'confirmed': confirmed}),
    },
  );
}

void main() {
  test(
    'request confirmation processor resumes tool with user decision',
    () async {
      String dangerousTool({required String value}) => 'approved:$value';

      final Agent agent = Agent(
        name: 'root_agent',
        model: _NoopModel(),
        tools: <Object>[
          FunctionTool(
            func: dangerousTool,
            name: 'dangerous_tool',
            requireConfirmation: true,
          ),
        ],
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );

      final Session session = Session(
        id: 's_confirm',
        appName: 'app',
        userId: 'u1',
        events: <Event>[
          Event(
            invocationId: 'inv_confirm',
            author: 'root_agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'dangerous_tool',
                  id: 'tool_call_1',
                  args: <String, dynamic>{'value': 'x'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv_confirm',
            author: 'root_agent',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: requestConfirmationFunctionCallName,
                  id: 'confirm_req_1',
                  args: <String, dynamic>{
                    'originalFunctionCall': <String, dynamic>{
                      'name': 'dangerous_tool',
                      'id': 'tool_call_1',
                      'args': <String, dynamic>{'value': 'x'},
                    },
                    'toolConfirmation': <String, dynamic>{'hint': 'approve?'},
                  },
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv_confirm',
            author: 'user',
            content: Content(
              role: 'user',
              parts: <Part>[
                Part.fromFunctionResponse(
                  name: requestConfirmationFunctionCallName,
                  id: 'confirm_req_1',
                  response: <String, dynamic>{'confirmed': true},
                ),
              ],
            ),
          ),
        ],
      );

      final InvocationContext invocationContext = InvocationContext(
        sessionService: InMemorySessionService(),
        invocationId: 'inv_confirm',
        agent: agent,
        session: session,
      );

      final RequestConfirmationLlmRequestProcessor processor =
          RequestConfirmationLlmRequestProcessor();
      final List<Event> resumedEvents = await processor
          .runAsync(invocationContext, LlmRequest())
          .toList();

      expect(resumedEvents, hasLength(1));
      final List<FunctionResponse> responses = resumedEvents.first
          .getFunctionResponses();
      expect(responses, hasLength(1));
      expect(responses.first.name, 'dangerous_tool');
      expect(responses.first.id, 'tool_call_1');
      expect(responses.first.response['result'], 'approved:x');
    },
  );

  test(
    'parallel function calls requiring HITL pause and resume after confirmations',
    () async {
      final _HitlFixture fixture = await _startParallelHitlRun();
      final List<Event> turn2Events = await _collect(
        fixture.runner.runAsync(
          userId: 'testUser',
          sessionId: 'testSession',
          newMessage: Content(
            role: 'user',
            parts: <Part>[
              _confirmationResponsePart(
                fixture.confirmationIdsByOriginalId['secure_call_1']!,
                true,
              ),
              _confirmationResponsePart(
                fixture.confirmationIdsByOriginalId['secure_call_2']!,
                true,
              ),
            ],
          ),
          runConfig: RunConfig(streamingMode: StreamingMode.sse),
        ),
      );

      expect(turn2Events, hasLength(2));
      final List<FunctionResponse> responses = turn2Events[0]
          .getFunctionResponses();
      expect(responses, hasLength(2));
      expect(
        responses.map((FunctionResponse response) => response.id),
        containsAll(<String>['secure_call_1', 'secure_call_2']),
      );
      for (final FunctionResponse response in responses) {
        expect(response.name, 'secure_action');
        expect(response.response['executed'], isTrue);
      }
      expect(
        turn2Events[1].content?.parts.single.text,
        'Successfully processed your request after confirmation.',
      );
    },
  );

  test('parallel HITL resume executes only confirmed calls', () async {
    final _HitlFixture fixture = await _startParallelHitlRun();
    final List<Event> turn2Events = await _collect(
      fixture.runner.runAsync(
        userId: 'testUser',
        sessionId: 'testSession',
        newMessage: Content(
          role: 'user',
          parts: <Part>[
            _confirmationResponsePart(
              fixture.confirmationIdsByOriginalId['secure_call_2']!,
              true,
            ),
          ],
        ),
        runConfig: RunConfig(streamingMode: StreamingMode.sse),
      ),
    );

    expect(turn2Events, hasLength(2));
    final List<FunctionResponse> responses = turn2Events[0]
        .getFunctionResponses();
    expect(responses, hasLength(1));
    expect(responses.single.id, 'secure_call_2');
    expect(responses.single.name, 'secure_action');
    expect(responses.single.response['executed'], isTrue);
    expect(responses.single.response['action_name'], 'delete_db');
    expect(
      turn2Events[1].content?.parts.single.text,
      'Successfully processed your request after confirmation.',
    );
  });

  test(
    'single flow request processors populate model and instructions',
    () async {
      final _CaptureModel model = _CaptureModel();
      final Agent agent = Agent(
        name: 'root_agent',
        model: model,
        instruction: 'dynamic instruction',
        globalInstruction: 'global instruction',
        staticInstruction: 'static instruction',
        outputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'answer': <String, dynamic>{'type': 'string'},
          },
        },
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );

      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_instruction',
      );

      await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('hello'),
        ),
      );

      expect(model.callCount, 1);
      final LlmRequest? request = model.lastRequest;
      expect(request, isNotNull);
      expect(request!.model, 'capture-model');
      expect(request.config.responseSchema, isNotNull);
      final String systemInstruction = request.config.systemInstruction ?? '';
      expect(systemInstruction, contains('global instruction'));
      expect(systemInstruction, contains('static instruction'));
      expect(systemInstruction, isNot(contains('dynamic instruction')));
      expect(
        systemInstruction,
        contains('You are an agent. Your internal name is "root_agent".'),
      );
      final bool hasDynamicInstructionInContents = request.contents.any((
        Content content,
      ) {
        return content.parts.any(
          (Part part) =>
              part.text != null &&
              part.text!.contains(instructionBegin) &&
              part.text!.contains('dynamic instruction') &&
              part.text!.contains(instructionEnd),
        );
      });
      expect(hasDynamicInstructionInContents, isTrue);
    },
  );

  test('single_turn mode omits framework identity instruction', () async {
    final _CaptureModel model = _CaptureModel();
    final Agent agent = Agent(
      name: 'one_shot_agent',
      model: model,
      mode: 'single_turn',
      globalInstruction: 'global instruction',
      staticInstruction: 'static instruction',
    );

    final InMemoryRunner runner = InMemoryRunner(agent: agent);
    final Session session = await runner.sessionService.createSession(
      appName: runner.appName,
      userId: 'user_1',
      sessionId: 's_single_turn_identity',
    );

    await _collect(
      runner.runAsync(
        userId: 'user_1',
        sessionId: session.id,
        newMessage: Content.userText('hello'),
      ),
    );

    expect(model.callCount, 1);
    final String systemInstruction =
        model.lastRequest!.config.systemInstruction ?? '';
    expect(systemInstruction, contains('global instruction'));
    expect(systemInstruction, contains('static instruction'));
    expect(systemInstruction, isNot(contains('one_shot_agent')));
    expect(
      systemInstruction,
      isNot(contains('You are an agent. Your internal name is')),
    );
  });

  test('contents processor keeps request_input events', () async {
    final Agent testAgent = Agent(
      name: 'root_agent',
      model: _NoopModel(),
    );

    final RequestInput input = RequestInput(
      interruptId: 'input_call_1',
      message: 'Provide your name',
    );
    final Event requestInputCall = createRequestInputEvent(
      input,
      invocationId: 'inv_1',
      author: 'root_agent',
      role: 'model',
    );
    final Event requestInputResponse = Event(
      invocationId: 'inv_1',
      author: 'user',
      content: Content(
        role: 'user',
        parts: <Part>[
          createRequestInputResponse(
            'input_call_1',
            <String, dynamic>{'name': 'John'},
          )
        ],
      ),
    );

    final Session session = Session(
      id: 's_request_input_keep',
      appName: 'app',
      userId: 'u1',
      events: <Event>[requestInputCall, requestInputResponse],
    );

    final InvocationContext context = InvocationContext(
      sessionService: InMemorySessionService(),
      invocationId: 'inv_1',
      agent: testAgent,
      session: session,
    );

    final LlmRequest request = LlmRequest();
    await ContentsLlmRequestProcessor().runAsync(context, request).drain();

    expect(request.contents, hasLength(2));
    expect(request.contents[0].parts.single.functionCall?.name,
        requestInputFunctionCallName);
    expect(request.contents[1].parts.single.functionResponse?.name,
        requestInputFunctionCallName);
  });

  test(
    'contents processor isolates task scope and rebuilds task input',
    () async {
      final Agent taskAgent = Agent(
        name: 'task_agent',
        model: _NoopModel(),
        mode: 'single_turn',
      );
      final Session session = Session(
        id: 's_task_scope',
        appName: 'app',
        userId: 'u1',
        events: <Event>[
          Event(
            invocationId: 'inv_scope',
            author: 'coordinator',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.fromFunctionCall(
                  name: 'task_agent',
                  id: 'task_call_1',
                  args: <String, dynamic>{'request': 'write a concise report'},
                ),
              ],
            ),
          ),
          Event(
            invocationId: 'inv_scope',
            author: 'coordinator',
            content: Content.modelText('unscoped coordinator reply'),
          ),
          Event(
            invocationId: 'inv_scope',
            author: 'task_agent',
            isolationScope: 'task_call_1',
            content: Content.modelText('scoped task progress'),
          ),
          Event(
            invocationId: 'inv_scope',
            author: 'task_agent',
            isolationScope: 'other_task_call',
            content: Content.modelText('other task progress'),
          ),
        ],
      );
      final InvocationContext context = InvocationContext(
        sessionService: InMemorySessionService(),
        invocationId: 'inv_scope',
        isolationScope: 'task_call_1',
        agent: taskAgent,
        session: session,
      );
      final LlmRequest request = LlmRequest();

      await ContentsLlmRequestProcessor().runAsync(context, request).drain();

      expect(request.contents, hasLength(2));
      expect(request.contents.first.role, 'user');
      final Map<String, Object?> taskInput =
          jsonDecode(request.contents.first.parts.first.text!)
              as Map<String, Object?>;
      expect(taskInput['request'], 'write a concise report');
      expect(
        request.contents.first.parts[1].text,
        contains('You will not receive any user replies'),
      );
      final String mergedText = request.contents
          .expand((Content content) => content.parts)
          .map((Part part) => part.text ?? '')
          .join('\n');
      expect(mergedText, contains('scoped task progress'));
      expect(mergedText, isNot(contains('unscoped coordinator reply')));
      expect(mergedText, isNot(contains('other task progress')));
    },
  );

  test('basic processor mirrors runConfig into liveConnectConfig', () async {
    final _CaptureModel model = _CaptureModel();
    final Agent agent = Agent(
      name: 'root_agent',
      model: model,
      disallowTransferToParent: true,
      disallowTransferToPeers: true,
    );

    final InMemoryRunner runner = InMemoryRunner(agent: agent);
    final Session session = await runner.sessionService.createSession(
      appName: runner.appName,
      userId: 'user_1',
      sessionId: 's_live_cfg',
    );

    await _collect(
      runner.runAsync(
        userId: 'user_1',
        sessionId: session.id,
        newMessage: Content.userText('hello'),
        runConfig: RunConfig(
          responseModalities: <String>['AUDIO'],
          speechConfig: <String, Object?>{'voice': 'alloy'},
          outputAudioTranscription: <String, Object?>{'enabled': true},
          inputAudioTranscription: <String, Object?>{'enabled': true},
          realtimeInputConfig: <String, Object?>{'chunkMs': 100},
          enableAffectiveDialog: true,
          proactivity: <String, Object?>{'mode': 'auto'},
          sessionResumption: <String, Object?>{'enabled': true},
          historyConfig: <String, Object?>{
            'initial_history_in_client_content': false,
          },
          contextWindowCompression: <String, Object?>{'enabled': true},
        ),
      ),
    );

    final LlmRequest request = model.lastRequest!;
    expect(request.liveConnectConfig.responseModalities, <String>['AUDIO']);
    expect(request.liveConnectConfig.speechConfig, isNotNull);
    expect(request.liveConnectConfig.outputAudioTranscription, isNotNull);
    expect(request.liveConnectConfig.inputAudioTranscription, isNotNull);
    expect(request.liveConnectConfig.realtimeInputConfig, isNotNull);
    expect(request.liveConnectConfig.enableAffectiveDialog, isTrue);
    expect(request.liveConnectConfig.proactivity, isNotNull);
    expect(request.liveConnectConfig.sessionResumption, isNotNull);
    expect(request.liveConnectConfig.historyConfig, isNotNull);
    expect(request.liveConnectConfig.contextWindowCompression, isNotNull);
  });

  test(
    'toolset auth is resolved before listing tools and yields auth event',
    () async {
      final _CaptureModel model = _CaptureModel();
      final _AuthRequiredToolset toolset = _AuthRequiredToolset();
      final Agent agent = Agent(
        name: 'root_agent',
        model: model,
        tools: <Object>[toolset],
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_toolset_auth',
      );

      final List<Event> events = await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('hello'),
        ),
      );

      expect(model.callCount, 0);
      expect(toolset.getToolsCalled, isFalse);
      expect(events, hasLength(1));
      final List<FunctionCall> calls = events.first.getFunctionCalls();
      expect(calls, hasLength(1));
      expect(calls.first.name, requestEucFunctionCallName);
      expect(
        '${calls.first.args['function_call_id']}',
        startsWith(toolsetAuthCredentialIdPrefix),
      );
    },
  );

  test(
    'toolset auth resolution skips malformed auth request configs without blocking model execution',
    () async {
      final _CaptureModel model = _CaptureModel();
      final _MalformedAuthToolset toolset = _MalformedAuthToolset();
      final Agent agent = Agent(
        name: 'root_agent',
        model: model,
        tools: <Object>[toolset],
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_toolset_auth_invalid',
      );

      final List<Event> events = await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('hello'),
        ),
      );

      expect(model.callCount, 1);
      expect(toolset.getToolsCalled, isTrue);
      final List<FunctionCall> functionCalls = events
          .expand((Event event) => event.getFunctionCalls())
          .toList();
      expect(
        functionCalls.where(
          (FunctionCall call) => call.name == requestEucFunctionCallName,
        ),
        isEmpty,
      );
    },
  );

  test(
    'toolset auth keeps shared auth config clean and exposes invocation-scoped credential to getTools',
    () async {
      addTearDown(CredentialManager.clearGlobalAuthProvidersForTest);
      CredentialManager.registerGlobalAuthProvider(_FixedCredentialProvider());

      final _CaptureModel model = _CaptureModel();
      final _ScopedCredentialToolset toolset = _ScopedCredentialToolset();
      final Agent agent = Agent(
        name: 'root_agent',
        model: model,
        tools: <Object>[toolset],
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_toolset_auth_scoped',
      );

      await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('hello'),
        ),
      );

      expect(model.callCount, 1);
      expect(toolset.getToolsCalled, isTrue);
      expect(toolset.seenCredential?.apiKey, 'k1');
      expect(toolset.authConfig.exchangedAuthCredential, isNull);
    },
  );

  test(
    'output schema with tools uses native response schema on Vertex Gemini 2+',
    () async {
      String noopTool({required String query}) => query;

      final _CaptureGeminiModel model = _CaptureGeminiModel();
      final Agent agent = Agent(
        name: 'root_agent',
        model: model,
        outputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'answer': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['answer'],
        },
        tools: <Object>[FunctionTool(func: noopTool, name: 'noop_tool')],
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_output_schema_vertex_native',
      );

      final List<Event> events = await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('answer this'),
        ),
      );

      expect(model.callCount, 1);
      final LlmRequest request = model.lastRequest!;
      expect(request.config.responseSchema, isNotNull);
      expect(request.config.responseMimeType, 'application/json');

      final List<String> toolNames =
          request.config.tools
              ?.expand(
                (ToolDeclaration declaration) =>
                    declaration.functionDeclarations,
              )
              .map((FunctionDeclaration declaration) => declaration.name)
              .toList() ??
          <String>[];
      expect(toolNames, contains('noop_tool'));
      expect(toolNames, isNot(contains('set_model_response')));

      final String systemInstruction = request.config.systemInstruction ?? '';
      expect(systemInstruction, isNot(contains('set_model_response')));
      expect(
        events.any(
          (Event event) => event.getFunctionCalls().any(
            (FunctionCall call) => call.name == 'set_model_response',
          ),
        ),
        isFalse,
      );
    },
    skip: !isEnvEnabled('GOOGLE_GENAI_USE_VERTEXAI')
        ? 'requires GOOGLE_GENAI_USE_VERTEXAI=true'
        : false,
  );

  test(
    'task mode uses finish_task instead of generic output schema handling',
    () async {
      final _CaptureModel model = _CaptureModel();
      final Agent agent = Agent(
        name: 'task_agent',
        model: model,
        mode: 'task',
        outputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'answer': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['answer'],
        },
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_task_output_schema',
      );

      await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('answer this'),
        ),
      );

      final LlmRequest request = model.lastRequest!;
      expect(request.config.responseSchema, isNull);
      final List<String> toolNames =
          request.config.tools
              ?.expand(
                (ToolDeclaration declaration) =>
                    declaration.functionDeclarations,
              )
              .map((FunctionDeclaration declaration) => declaration.name)
              .toList() ??
          <String>[];
      expect(toolNames, contains(finishTaskToolName));
      expect(toolNames, isNot(contains('set_model_response')));
      final String systemInstruction = request.config.systemInstruction ?? '';
      expect(systemInstruction, contains('finish_task'));
      expect(systemInstruction, isNot(contains('set_model_response')));
    },
  );

  test(
    'output schema processor converts set_model_response into final text event',
    () async {
      String noopTool({required String query}) => query;

      final Agent agent = Agent(
        name: 'root_agent',
        model: _OutputSchemaModel(),
        outputSchema: <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'answer': <String, dynamic>{'type': 'string'},
          },
          'required': <String>['answer'],
        },
        tools: <Object>[FunctionTool(func: noopTool, name: 'noop_tool')],
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_output_schema',
      );

      final List<Event> events = await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('answer this'),
        ),
      );

      expect(events.length, greaterThanOrEqualTo(3));
      expect(events[0].getFunctionCalls().first.name, 'set_model_response');
      expect(events[1].getFunctionResponses().first.name, 'set_model_response');
      expect(events[2].content?.parts.first.text, contains('"answer":"done"'));
    },
  );

  test(
    'context cache and interactions processors fill request cache fields',
    () async {
      final Agent agent = Agent(
        name: 'root_agent',
        model: Gemini(model: 'gemini-2.5-flash', useInteractionsApi: true),
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final Session session = Session(
        id: 's_cache',
        appName: 'app',
        userId: 'u1',
        events: <Event>[
          Event(
            invocationId: 'prev_invocation',
            author: 'root_agent',
            interactionId: 'interaction_123',
            usageMetadata: <String, Object?>{'prompt_token_count': 42},
            cacheMetadata: <String, Object?>{
              'cache_name': 'cache_a',
              'invocations_used': 3,
            },
          ),
        ],
      );
      final InvocationContext invocationContext = InvocationContext(
        sessionService: InMemorySessionService(),
        invocationId: 'new_invocation',
        agent: agent,
        session: session,
        contextCacheConfig: <String, Object?>{'enabled': true},
      );
      final LlmRequest request = LlmRequest();

      await ContextCacheRequestProcessor()
          .runAsync(invocationContext, request)
          .toList();
      await InteractionsRequestProcessor()
          .runAsync(invocationContext, request)
          .toList();

      expect(request.cacheConfig, isA<Map<String, Object?>>());
      expect(request.cacheMetadata, isA<Map<String, dynamic>>());
      expect(request.cacheableContentsTokenCount, 42);
      expect(request.previousInteractionId, 'interaction_123');

      final Map<String, dynamic> metadata =
          request.cacheMetadata! as Map<String, dynamic>;
      expect(metadata['invocations_used'], 4);
    },
  );

  test('single flow includes code execution processors', () {
    final SingleFlow flow = SingleFlow();
    expect(
      flow.requestProcessors.any(
        (BaseLlmRequestProcessor processor) =>
            processor is CodeExecutionRequestProcessor,
      ),
      isTrue,
    );
    expect(
      flow.responseProcessors.any(
        (BaseLlmResponseProcessor processor) =>
            processor is CodeExecutionResponseProcessor,
      ),
      isTrue,
    );
  });

  test(
    'code execution processor runs fenced command and continues loop',
    () async {
      final _CodeExecutionLoopModel model = _CodeExecutionLoopModel();
      final Agent agent = Agent(
        name: 'root_agent',
        model: model,
        codeExecutor: UnsafeLocalCodeExecutor(),
        disallowTransferToParent: true,
        disallowTransferToPeers: true,
      );
      final InMemoryRunner runner = InMemoryRunner(agent: agent);
      final Session session = await runner.sessionService.createSession(
        appName: runner.appName,
        userId: 'user_1',
        sessionId: 's_code_exec_loop',
      );

      final List<Event> events = await _collect(
        runner.runAsync(
          userId: 'user_1',
          sessionId: session.id,
          newMessage: Content.userText('please run command'),
        ),
      );

      expect(model.callCount, 2);
      expect(
        events.any((Event event) => event.hasTrailingCodeExecutionResult()),
        isTrue,
      );
      expect(
        events.any(
          (Event event) =>
              event.content?.parts.first.text == 'final: hello observed',
        ),
        isTrue,
      );
    },
  );

  test('mergeParallelFunctionResponseEvents merges state_delta lists', () {
    const String invocationId = 'base_invocation_123';

    final Event event1 = Event(
      invocationId: invocationId,
      author: 'tool',
      content: Content(
        role: 'user',
        parts: <Part>[
          Part.fromFunctionResponse(
            name: 'func_1',
            response: <String, dynamic>{'result': 'ok'},
          ),
        ],
      ),
      actions: EventActions(
        stateDelta: <String, Object?>{
          'items': <Object?>['a'],
        },
      ),
    );

    final Event event2 = Event(
      invocationId: invocationId,
      author: 'tool',
      content: Content(
        role: 'user',
        parts: <Part>[
          Part.fromFunctionResponse(
            name: 'func_2',
            response: <String, dynamic>{'result': 'ok'},
          ),
        ],
      ),
      actions: EventActions(
        stateDelta: <String, Object?>{
          'items': <Object?>['b'],
        },
      ),
    );

    final Event mergedEvent = mergeParallelFunctionResponseEvents(<Event>[event1, event2]);

    expect(mergedEvent.actions.stateDelta, equals(<String, Object?>{
      'items': <Object?>['a', 'b'],
    }));
  });

  test('unknown tool name is reported to the model as error payload instead of throwing', () async {
    final _UnknownToolModel model = _UnknownToolModel();
    final Agent agent = Agent(
      name: 'root_agent',
      model: model,
      tools: <Object>[
        FunctionTool(
          name: 'get_weather',
          description: 'Get weather',
          func: ({String? city}) async => 'sunny',
        ),
      ],
    );
    final InMemoryRunner runner = InMemoryRunner(agent: agent);
    final Session session = await runner.sessionService.createSession(
      appName: runner.appName,
      userId: 'user_1',
      sessionId: 's_unknown_tool',
    );

    final List<Event> events = await _collect(
      runner.runAsync(
        userId: 'user_1',
        sessionId: session.id,
        newMessage: Content.userText('what is the weather'),
      ),
    );

    expect(model.callCount, 2);
    final Event finalResponse = events.lastWhere((Event e) => e.isFinalResponse());
    expect(finalResponse.content?.parts.first.text, 'sorry, let me try again');

    final Event toolResponseEvent = events.firstWhere(
      (Event e) => e.getFunctionResponses().isNotEmpty,
    );
    final FunctionResponse response = toolResponseEvent.getFunctionResponses().first;
    expect(response.name, 'no_such_tool');
    final String error = response.response['error'] as String;
    expect(error, contains('no_such_tool'));
    expect(error, contains('get_weather'));
  });

  test('handleFunctionCallsAsync does not execute tools on partial event', () async {
    final InvocationContext context = InvocationContext(
      sessionService: InMemorySessionService(),
      invocationId: 'inv_partial_tool',
      agent: LlmAgent(name: 'test_agent', model: 'gemini-2.5-flash'),
      session: Session(id: 's', appName: 'app', userId: 'u'),
    );
    int toolCallCount = 0;
    final FunctionTool testTool = FunctionTool(
      name: 'my_tool',
      description: 'test tool',
      func: () async {
        toolCallCount++;
        return 'done';
      },
    );
    final Event partialEvent = Event(
      invocationId: 'inv_partial_tool',
      author: 'test_agent',
      partial: true,
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.fromFunctionCall(
            name: 'my_tool',
            args: <String, Object?>{'param': 'val'},
          ),
        ],
      ),
    );

    final Event? response = await handleFunctionCallsAsync(
      context,
      partialEvent,
      <String, BaseTool>{'my_tool': testTool},
    );

    expect(response, isNull);
    expect(toolCallCount, 0);
  });
}
