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

class _CapturingModel extends BaseLlm {
  _CapturingModel() : super(model: 'capturing');

  LlmRequest? lastRequest;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    lastRequest = request;
    yield LlmResponse(
      content: Content.modelText('Summary output'),
      finishReason: 'STOP',
    );
  }
}

class _StubRunner extends Runner {
  _StubRunner(this._streamFactory)
    : super(
        appName: 'slack_app',
        agent: Agent(name: 'root_agent', model: _NoopModel()),
        sessionService: InMemorySessionService(),
        autoCreateSession: true,
      );

  final Stream<Event> Function() _streamFactory;

  @override
  Stream<Event> runAsync({
    required String userId,
    required String sessionId,
    String? invocationId,
    Content? newMessage,
    Map<String, Object?>? stateDelta,
    RunConfig? runConfig,
    bool yieldUserMessage = false,
    AdkAbortSignal? abortSignal,
  }) => _streamFactory();
}

class _FakeSlackApiClient implements SlackApiClient {
  final List<Map<String, String>> updates = <Map<String, String>>[];
  final List<Map<String, String>> deletes = <Map<String, String>>[];

  @override
  Future<void> chatDelete({required String channel, required String ts}) async {
    deletes.add(<String, String>{'channel': channel, 'ts': ts});
  }

  @override
  Future<void> chatUpdate({
    required String channel,
    required String ts,
    required String text,
  }) async {
    updates.add(<String, String>{'channel': channel, 'ts': ts, 'text': text});
  }
}

class _FakeSlackApp implements SlackAppAdapter {
  @override
  final _FakeSlackApiClient client = _FakeSlackApiClient();

  final Map<String, SlackEventHandler> handlers = <String, SlackEventHandler>{};

  @override
  void onEvent(String eventName, SlackEventHandler handler) {
    handlers[eventName] = handler;
  }

  Future<void> emit(
    String eventName,
    Map<String, Object?> event,
    SlackSay say,
  ) async {
    await handlers[eventName]!(event, say);
  }
}

void main() {
  group('SlackRunner upstream dec29 parity (a946fefa4, 7f73f7542)', () {
    test('skips thought parts in mixed and thought-only events', () async {
      final _StubRunner runner = _StubRunner(
        () => Stream<Event>.fromIterable(<Event>[
          Event(
            invocationId: 'inv-1',
            author: 'root_agent',
            content: Content(
              role: 'model',
              parts: <Part>[Part.text('internal reasoning', thought: true)],
            ),
          ),
          Event(
            invocationId: 'inv-1',
            author: 'root_agent',
            content: Content(
              role: 'model',
              parts: <Part>[
                Part.text('more hidden thoughts', thought: true),
                Part.text('Visible reply'),
              ],
            ),
          ),
        ]),
      );
      final _FakeSlackApp slackApp = _FakeSlackApp();
      SlackRunner(runner, slackApp);
      final List<String> sayTexts = <String>[];

      await slackApp.emit(
        'app_mention',
        <String, Object?>{
          'text': 'Hello',
          'user': 'U1',
          'channel': 'C1',
          'ts': '100.1',
        },
        ({required String text, String? threadTs}) async {
          sayTexts.add(text);
          return <String, Object?>{'ts': 'thinking_ts'};
        },
      );

      expect(sayTexts, <String>['_Thinking..._']);
      expect(slackApp.client.updates, <Map<String, String>>[
        <String, String>{
          'channel': 'C1',
          'ts': 'thinking_ts',
          'text': 'Visible reply',
        },
      ]);
      expect(slackApp.client.deletes, isEmpty);
    });

    test('deletes thinking message when agent emits only thoughts', () async {
      final _StubRunner runner = _StubRunner(
        () => Stream<Event>.value(
          Event(
            invocationId: 'inv-1',
            author: 'root_agent',
            content: Content(
              role: 'model',
              parts: <Part>[Part.text('secret chain', thought: true)],
            ),
          ),
        ),
      );
      final _FakeSlackApp slackApp = _FakeSlackApp();
      SlackRunner(runner, slackApp);

      await slackApp.emit(
        'app_mention',
        <String, Object?>{
          'text': 'Think quietly',
          'user': 'U1',
          'channel': 'C1',
          'ts': '100.2',
        },
        ({required String text, String? threadTs}) async {
          return <String, Object?>{'ts': 'thinking_ts'};
        },
      );

      expect(slackApp.client.updates, isEmpty);
      expect(slackApp.client.deletes, <Map<String, String>>[
        <String, String>{'channel': 'C1', 'ts': 'thinking_ts'},
      ]);
    });

    test('redacts exception details from Slack error replies', () async {
      final _StubRunner runner = _StubRunner(
        () => Stream<Event>.error(Exception('secret db password')),
      );
      final _FakeSlackApp slackApp = _FakeSlackApp();
      SlackRunner(runner, slackApp);

      await slackApp.emit(
        'app_mention',
        <String, Object?>{
          'text': 'Boom',
          'user': 'U1',
          'channel': 'C1',
          'ts': '100.3',
        },
        ({required String text, String? threadTs}) async {
          return <String, Object?>{'ts': 'thinking_ts'};
        },
      );

      expect(slackApp.client.updates, hasLength(1));
      final String reply = slackApp.client.updates.single['text']!;
      expect(reply, contains('Sorry, I encountered an error.'));
      expect(reply, matches(RegExp(r'\(error_id: [0-9a-f]{12}\)')));
      expect(reply, isNot(contains('secret db password')));
    });
  });

  group('updateCredentialWithTokens refresh preservation (580c24ee4)', () {
    test('preserves existing refreshToken when omitted, null, or empty', () {
      for (final Map<String, Object?> tokens in <Map<String, Object?>>[
        <String, Object?>{'access_token': 'new-access-1'},
        <String, Object?>{'access_token': 'new-access-2', 'refresh_token': null},
        <String, Object?>{'access_token': 'new-access-3', 'refresh_token': ''},
      ]) {
        final AuthCredential credential = AuthCredential(
          authType: AuthCredentialTypes.oauth2,
          oauth2: OAuth2Auth(
            accessToken: 'old-access',
            refreshToken: 'keep-me',
          ),
        );
        updateCredentialWithTokens(credential, tokens);
        expect(credential.oauth2?.accessToken, tokens['access_token']);
        expect(credential.oauth2?.refreshToken, 'keep-me');
      }
    });

    test('rotates refreshToken when response includes non-empty value', () {
      final AuthCredential credential = AuthCredential(
        authType: AuthCredentialTypes.oauth2,
        oauth2: OAuth2Auth(accessToken: 'old-access', refreshToken: 'old-ref'),
      );
      updateCredentialWithTokens(credential, <String, Object?>{
        'access_token': 'new-access',
        'refresh_token': 'rotated-ref',
      });
      expect(credential.oauth2?.accessToken, 'new-access');
      expect(credential.oauth2?.refreshToken, 'rotated-ref');
    });
  });

  group('LlmEventSummarizer exact identifier instruction (bff36c2a7)', () {
    test('default prompt asks to copy exact identifiers verbatim', () async {
      final _CapturingModel model = _CapturingModel();
      final LlmEventSummarizer summarizer = LlmEventSummarizer(llm: model);

      await summarizer.maybeSummarizeEvents(
        events: <Event>[
          Event(
            author: 'user',
            invocationId: 'inv-1',
            timestamp: 1.0,
            content: Content.userText('Order ID is ORD-987654321.'),
          ),
        ],
      );

      final String prompt = model.lastRequest!.contents.single.parts.single.text!;
      expect(
        prompt,
        contains(
          '3. Copy exact identifiers and values verbatim (for example IDs, '
          'codes, numbers, amounts, dates, URLs and file paths) that may be '
          'needed later; never shorten, round or invent them.',
        ),
      );
    });
  });

  group('InMemoryMemoryService newest-first tie-break (d1d06cd51)', () {
    test('returns newest 10 memories when more than 10 tie on matches', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      final List<Event> events = <Event>[
        for (int i = 0; i < 15; i++)
          Event(
            id: 'e-$i',
            invocationId: 'inv-$i',
            author: 'user',
            timestamp: i.toDouble(),
            content: Content.userText('project note $i'),
          ),
      ];
      await service.addSessionToMemory(
        Session(id: 's1', appName: 'app', userId: 'u1', events: events),
      );

      final SearchMemoryResponse res = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'project',
      );
      expect(
        res.memories.map((MemoryEntry m) => m.id).toList(),
        <String>[for (int i = 14; i >= 5; i--) 'e-$i'],
      );
    });

    test('higher match count still outranks a newer fewer-match memory', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            Event(
              id: 'older-two',
              invocationId: 'inv-1',
              author: 'user',
              timestamp: 10.0,
              content: Content.userText('alpha beta details'),
            ),
            Event(
              id: 'newer-one',
              invocationId: 'inv-2',
              author: 'user',
              timestamp: 200.0,
              content: Content.userText('alpha only'),
            ),
          ],
        ),
      );

      final SearchMemoryResponse res = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'alpha beta',
      );
      expect(res.memories.map((MemoryEntry m) => m.id).toList(), <String>[
        'older-two',
        'newer-one',
      ]);
    });

    test('preserves insertion order when matches and timestamps are equal', () async {
      final InMemoryMemoryService service = InMemoryMemoryService();
      await service.addSessionToMemory(
        Session(
          id: 's1',
          appName: 'app',
          userId: 'u1',
          events: <Event>[
            for (int i = 0; i < 12; i++)
              Event(
                id: 'same-$i',
                invocationId: 'inv-$i',
                author: 'user',
                timestamp: 50.0,
                content: Content.userText('shared token $i'),
              ),
          ],
        ),
      );

      final SearchMemoryResponse res = await service.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'shared',
      );
      expect(
        res.memories.map((MemoryEntry m) => m.id).toList(),
        <String>[for (int i = 0; i < 10; i++) 'same-$i'],
      );
    });
  });
}
