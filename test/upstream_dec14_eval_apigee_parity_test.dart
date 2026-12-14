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
}
