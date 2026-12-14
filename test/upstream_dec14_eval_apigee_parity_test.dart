import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _SeedCheckModel extends BaseLlm {
  _SeedCheckModel() : super(model: 'seed-check');

  final List<List<String>> seenUserTexts = <List<String>>[];

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    seenUserTexts.add(
      request.contents
          .expand((Content c) => c.parts)
          .map((Part p) => p.text)
          .whereType<String>()
          .toList(),
    );
    yield LlmResponse(
      content: Content.modelText('ack'),
      turnComplete: true,
    );
  }
}

void main() {
  group('SessionInput.events parity (9101195ae)', () {
    test('round-trips events through SessionInput JSON and legacy schema conversion', () {
      final Event seedEvent = Event(
        id: 'seed_1',
        invocationId: 'inv_seed',
        author: 'user',
        content: Content.userText('My name is Alice.'),
        actions: EventActions(
          stateDelta: <String, Object?>{'user_name': 'Alice'},
        ),
      );

      final SessionInput input = SessionInput(
        appName: 'demo_app',
        userId: 'u1',
        sessionId: 'sess_seed',
        state: <String, Object?>{'tier': 'pro'},
        events: <Event>[seedEvent],
      );
      final Map<String, Object?> json = input.toJson();
      final SessionInput decoded = SessionInput.fromJson(json);

      expect(decoded.appName, 'demo_app');
      expect(decoded.userId, 'u1');
      expect(decoded.sessionId, 'sess_seed');
      expect(decoded.state['tier'], 'pro');
      expect(decoded.events, hasLength(1));
      expect(decoded.events!.single.id, 'seed_1');
      expect(
        decoded.events!.single.content?.parts.single.text,
        'My name is Alice.',
      );

      final EvalSet legacyConverted = convertEvalSetToModernSchema(
        'legacy_set',
        <Map<String, Object?>>[
          <String, Object?>{
            'name': 'case_1',
            'data': <Object?>[],
            'initial_session': <String, Object?>{
              'app_name': 'demo_app',
              'user_id': 'u1',
              'state': <String, Object?>{'k': 'v'},
              'events': <Object?>[encodeEventData(seedEvent)],
            },
          },
        ],
      );
      expect(legacyConverted.evalCases, hasLength(1));
      expect(legacyConverted.evalCases.single.sessionInput?.events, hasLength(1));
      expect(
        legacyConverted.evalCases.single.sessionInput?.events?.single.id,
        'seed_1',
      );
    });

    test('EvaluationGenerator seeds events on new session, marks restored, applies stateDelta, skips partial, and skips on existing pinned session', () async {
      final _SeedCheckModel model = _SeedCheckModel();
      final LlmAgent agent = LlmAgent(name: 'helper', model: model);
      final InMemorySessionService sessionService = InMemorySessionService();

      final Event validSeed = Event(
        id: 'seed_valid',
        invocationId: 'inv_old',
        author: 'user',
        content: Content.userText('Remember my favorite color is teal.'),
        actions: EventActions(
          stateDelta: <String, Object?>{'favorite_color': 'teal'},
        ),
      )..customMetadata = <String, Object?>{'_adk_internal': 'drop'};
      final Event partialSeed = Event(
        id: 'seed_partial',
        invocationId: 'inv_old',
        author: 'model',
        partial: true,
        content: Content.modelText('partial chunk'),
      );

      final List<Event> originalSeeds = <Event>[validSeed, partialSeed];
      final EvalCase evalCase = EvalCase(
        evalId: 'case_seed',
        sessionInput: SessionInput(
          appName: 'demo_app',
          userId: 'u1',
          sessionId: 'pinned_new_sess',
          state: <String, Object?>{'initial_flag': true},
          events: originalSeeds,
        ),
        conversation: <Invocation>[
          Invocation(
            invocationId: 'inv_eval_1',
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'What is my favorite color?'},
              ],
            },
          ),
        ],
      );

      final List<Invocation> results =
          await EvaluationGenerator.generateInferencesFromRootAgent(
            rootAgent: agent,
            evalCase: evalCase,
            initialSession: evalCase.sessionInput,
            sessionService: sessionService,
          );
      expect(results, hasLength(1));
      // Model should see both the seeded event and the eval query.
      expect(
        model.seenUserTexts.single,
        containsAll(<String>[
          'Remember my favorite color is teal.',
          'What is my favorite color?',
        ]),
      );

      final Session? createdSession = await sessionService.getSession(
        appName: 'demo_app',
        userId: 'u1',
        sessionId: 'pinned_new_sess',
      );
      expect(createdSession, isNotNull);
      expect(createdSession!.state['initial_flag'], isTrue);
      expect(createdSession.state['favorite_color'], 'teal');
      // Partial seed event was dropped; valid seed event was marked restored.
      expect(
        createdSession.events.where((Event e) => e.id == 'seed_partial'),
        isEmpty,
      );
      final Event persistedSeed = createdSession.events.firstWhere(
        (Event e) => e.id == 'seed_valid',
      );
      expect(persistedSeed.customMetadata?[restoredEventKey], isTrue);
      // Original seed event was not mutated.
      expect(validSeed.customMetadata?[restoredEventKey], isNull);

      // Re-running with an already existing pinned sessionId skips seeding.
      model.seenUserTexts.clear();
      final Session preExisting = await sessionService.createSession(
        appName: 'demo_app',
        userId: 'u1',
        sessionId: 'existing_pinned',
        state: <String, Object?>{'pre_existing': 1},
      );
      expect(preExisting.events, isEmpty);

      final EvalCase existingCase = EvalCase(
        evalId: 'case_existing',
        sessionInput: SessionInput(
          appName: 'demo_app',
          userId: 'u1',
          sessionId: 'existing_pinned',
          state: <String, Object?>{'should_not_apply': true},
          events: <Event>[validSeed],
        ),
        conversation: <Invocation>[
          Invocation(
            invocationId: 'inv_eval_2',
            userContent: <String, Object?>{
              'role': 'user',
              'parts': <Object?>[
                <String, Object?>{'text': 'Hello again'},
              ],
            },
          ),
        ],
      );
      await EvaluationGenerator.generateInferencesFromRootAgent(
        rootAgent: agent,
        evalCase: existingCase,
        initialSession: existingCase.sessionInput,
        sessionService: sessionService,
      );
      final Session? afterExisting = await sessionService.getSession(
        appName: 'demo_app',
        userId: 'u1',
        sessionId: 'existing_pinned',
      );
      expect(afterExisting!.state.containsKey('should_not_apply'), isFalse);
      expect(
        afterExisting.events.where((Event e) => e.id == 'seed_valid'),
        isEmpty,
      );
    });
  });

  group('ApigeeLlm allowedFunctionNames and VALIDATED parity (ca937f769)', () {
    List<ToolDeclaration> sampleTools() => <ToolDeclaration>[
      ToolDeclaration(
        functionDeclarations: <FunctionDeclaration>[
          FunctionDeclaration(name: 'alpha', description: 'Alpha tool'),
          FunctionDeclaration(name: 'beta', description: 'Beta tool'),
          FunctionDeclaration(name: 'gamma', description: 'Gamma tool'),
        ],
      ),
    ];

    LlmRequest buildRequest({
      required FunctionCallingConfigMode mode,
      List<String>? allowedFunctionNames,
      bool includeTools = true,
    }) {
      return LlmRequest(
        model: 'apigee/gemini-2.5-flash',
        contents: <Content>[Content.userText('run tool')],
        config: GenerateContentConfig(
          tools: includeTools ? sampleTools() : null,
          toolConfig: LlmToolConfig(
            functionCallingConfig: FunctionCallingConfig(
              mode: mode,
              allowedFunctionNames: allowedFunctionNames,
            ),
          ),
        ),
      );
    }

    Map<String, Object?> buildPayload(LlmRequest req, {bool stream = false}) =>
        ApigeeLlm.buildChatCompletionsPayload(req, stream: stream);

    test('maps ANY mode with 0, 1, and multiple deduplicated allowed names while preserving tools', () {
      final Map<String, Object?> anyAll = buildPayload(
        buildRequest(mode: FunctionCallingConfigMode.any),
      );
      expect(anyAll['tool_choice'], 'required');
      expect((anyAll['tools'] as List), hasLength(3));

      final Map<String, Object?> anySingle = buildPayload(
        buildRequest(
          mode: FunctionCallingConfigMode.any,
          allowedFunctionNames: <String>['beta', 'beta'],
        ),
      );
      expect(anySingle['tool_choice'], <String, Object?>{
        'type': 'function',
        'function': <String, Object?>{'name': 'beta'},
      });
      expect((anySingle['tools'] as List), hasLength(3));

      final Map<String, Object?> anyMulti = buildPayload(
        buildRequest(
          mode: FunctionCallingConfigMode.any,
          allowedFunctionNames: <String>['alpha', 'gamma', 'alpha'],
        ),
        stream: true,
      );
      expect(anyMulti['tool_choice'], <String, Object?>{
        'type': 'allowed_tools',
        'allowed_tools': <String, Object?>{
          'mode': 'required',
          'tools': <Map<String, Object?>>[
            <String, Object?>{
              'type': 'function',
              'function': <String, Object?>{'name': 'alpha'},
            },
            <String, Object?>{
              'type': 'function',
              'function': <String, Object?>{'name': 'gamma'},
            },
          ],
        },
      });
      expect((anyMulti['tools'] as List), hasLength(3));
    });

    test('maps AUTO and VALIDATED modes and NONE/modeUnspecified edge cases', () {
      for (final FunctionCallingConfigMode mode in <FunctionCallingConfigMode>[
        FunctionCallingConfigMode.auto,
        FunctionCallingConfigMode.validated,
      ]) {
        final Map<String, Object?> unfiltered = buildPayload(
          buildRequest(mode: mode),
        );
        expect(unfiltered['tool_choice'], 'auto');

        final Map<String, Object?> restricted = buildPayload(
          buildRequest(
            mode: mode,
            allowedFunctionNames: <String>['alpha'],
          ),
        );
        expect(restricted['tool_choice'], <String, Object?>{
          'type': 'allowed_tools',
          'allowed_tools': <String, Object?>{
            'mode': 'auto',
            'tools': <Map<String, Object?>>[
              <String, Object?>{
                'type': 'function',
                'function': <String, Object?>{'name': 'alpha'},
              },
            ],
          },
        });
      }

      final Map<String, Object?> noneWithTools = buildPayload(
        buildRequest(
          mode: FunctionCallingConfigMode.none,
          allowedFunctionNames: <String>['undeclared_ignored'],
        ),
      );
      expect(noneWithTools['tool_choice'], 'none');

      final Map<String, Object?> noneWithoutTools = buildPayload(
        buildRequest(
          mode: FunctionCallingConfigMode.none,
          includeTools: false,
        ),
      );
      expect(noneWithoutTools.containsKey('tool_choice'), isFalse);

      final Map<String, Object?> unspecified = buildPayload(
        buildRequest(
          mode: FunctionCallingConfigMode.modeUnspecified,
          allowedFunctionNames: <String>['alpha'],
        ),
      );
      expect(unspecified.containsKey('tool_choice'), isFalse);
    });

    test('throws ArgumentError on undeclared allowedFunctionNames and omits tool_choice when ANY has no tools', () {
      expect(
        () => buildPayload(
          buildRequest(
            mode: FunctionCallingConfigMode.any,
            allowedFunctionNames: <String>['missing_fn'],
          ),
        ),
        throwsArgumentError,
      );

      expect(
        () => buildPayload(
          buildRequest(
            mode: FunctionCallingConfigMode.validated,
            allowedFunctionNames: <String>['missing_fn'],
            includeTools: false,
          ),
        ),
        throwsArgumentError,
      );

      final Map<String, Object?> anyNoTools = buildPayload(
        buildRequest(
          mode: FunctionCallingConfigMode.any,
          includeTools: false,
        ),
      );
      expect(anyNoTools.containsKey('tool_choice'), isFalse);
    });

    test('serializes FunctionCallingConfigMode.validated in GenerateContentBody', () {
      final Map<String, dynamic> body = toGenerateContentBody(
        buildRequest(mode: FunctionCallingConfigMode.validated),
      );
      final Map<String, dynamic> toolConfig =
          body['toolConfig'] as Map<String, dynamic>;
      final Map<String, dynamic> fcc =
          toolConfig['functionCallingConfig'] as Map<String, dynamic>;
      expect(fcc['mode'], 'VALIDATED');
    });
  });
}
