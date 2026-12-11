import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

enum _SampleColor { red, green }

InvocationContext _buildContext({required BaseAgent agent}) {
  final Session session = Session(
    id: 'session_1',
    appName: 'app_1',
    userId: 'user_1',
  );
  return InvocationContext(
    sessionService: InMemorySessionService(),
    invocationId: 'inv_1',
    agent: agent,
    session: session,
  );
}

void main() {
  group('Dec 11 Unit 1 parity (A2A, Core, Memory, Workflow)', () {
    test('adkVersion is updated to 2.16.1', () {
      expect(adkVersion, '2.16.1');
    });

    test('a2aClientErrorCode remapping and metadata stripping', () {
      expect(a2aClientErrorCode, 'A2A_CLIENT_ERROR');

      final Event clientErr = Event(
        invocationId: 'inv_1',
        author: 'remote',
        errorCode: a2aClientErrorCode,
      );
      final Event markedClient = markA2aTaskFailedEvent(clientErr);
      expect(markedClient.errorCode, a2aTaskFailedErrorCode);
      expect(markedClient.errorMessage, a2aTaskFailedErrorMessage);

      final Event safetyErr = Event(
        invocationId: 'inv_1',
        author: 'remote',
        errorCode: 'SAFETY',
        errorMessage: 'Blocked',
      );
      final Event markedSafety = markA2aTaskFailedEvent(safetyErr);
      expect(markedSafety.errorCode, 'SAFETY');
      expect(markedSafety.errorMessage, 'Blocked');

      final A2aMessage msg = A2aMessage(
        messageId: 'm1',
        role: A2aRole.agent,
        parts: <A2aPart>[A2aPart.text('hi')],
        metadata: <String, Object?>{
          getAdkMetadataKey('error_code'): a2aClientErrorCode,
        },
      );
      final Event converted = convertA2aMessageToEvent(msg);
      expect(converted.errorCode, isNull);
    });

    test('RemoteA2aAgent emits a2aClientErrorCode on init failure', () async {
      final RemoteA2aAgent agent = RemoteA2aAgent(
        name: 'remote_err',
        agentCard: 'http://127.0.0.1:1/nonexistent-card.json',
      );
      final InvocationContext ctx = _buildContext(agent: agent);
      final List<Event> events = await agent.runAsync(ctx).toList();
      expect(events, isNotEmpty);
      expect(events.first.errorCode, a2aClientErrorCode);
      expect(
        events.first.customMetadata?[getAdkMetadataKey('error')] ??
            events.first.customMetadata?['a2a:error'],
        isNotNull,
      );
    });

    test('a2aExperimental default message and passthrough', () {
      expect(
        a2aExperimentalDefaultMessage,
        'This A2A feature is experimental and may change or be removed in '
        'future versions without notice.',
      );
      // ignore: deprecated_member_use_from_same_package
      expect(a2aExperimental<int>(42), 42);
    });

    test('legacy convertEventToA2aEvents preserves session deltas & aggregator keeps last message', () {
      final BaseAgent agent = LlmAgent(name: 'a', model: 'gemini-2.5-flash');
      final InvocationContext ctx = _buildContext(agent: agent);
      final Event deltaEvent = Event(
        invocationId: 'inv_1',
        author: 'a',
        actions: EventActions(stateDelta: <String, Object?>{'k': 'v'}),
      );
      final List<A2aEvent> a2aEvents = convertEventToA2aEvents(
        deltaEvent,
        ctx,
        taskId: 't1',
        contextId: 'c1',
      );
      expect(a2aEvents, hasLength(1));
      final A2aTaskStatusUpdateEvent update =
          a2aEvents.single as A2aTaskStatusUpdateEvent;
      expect(update.status.state, A2aTaskState.working);
      expect(update.status.message, isNull);

      final TaskResultAggregator aggregator = TaskResultAggregator();
      final A2aMessage answer = A2aMessage(
        messageId: 'm_ans',
        role: A2aRole.agent,
        parts: <A2aPart>[A2aPart.text('final answer')],
      );
      aggregator.processEvent(
        A2aTaskStatusUpdateEvent(
          taskId: 't1',
          contextId: 'c1',
          status: A2aTaskStatus(state: A2aTaskState.working, message: answer),
        ),
      );
      aggregator.processEvent(update);
      expect(aggregator.taskStatusMessage, same(answer));
    });

    test('convertA2aMessageToEvent preserves metadata-only empty parts', () {
      final A2aMessage msg = A2aMessage(
        messageId: 'm_meta',
        role: A2aRole.agent,
        parts: <A2aPart>[],
        metadata: <String, Object?>{
          getAdkMetadataKey('usage_metadata'): <String, Object?>{
            'totalTokenCount': 12,
          },
          getAdkMetadataKey('error_code'): 'RATE_LIMIT',
          getAdkMetadataKey('custom_metadata'): <String, Object?>{
            'custom_key': 'custom_val',
          },
        },
      );
      final Event event = convertA2aMessageToEvent(msg);
      expect(event.errorCode, 'RATE_LIMIT');
      expect(event.usageMetadata, isNotNull);
      expect(event.customMetadata?['custom_key'], 'custom_val');
    });

    test('Memory services keep combining marks attached and do not match bare 1 to keycap 1', () async {
      final InMemoryMemoryService inMemory = InMemoryMemoryService();
      final Session s1 = Session(
        id: 's1',
        appName: 'app',
        userId: 'u1',
        events: <Event>[
          Event(
            invocationId: 'inv1',
            author: 'user',
            content: Content.userText('ọ̀rọ̀ 1️⃣'),
          ),
        ],
      );
      await inMemory.addSessionToMemory(s1);
      final SearchMemoryResponse foundCombining = await inMemory.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'ọ̀rọ̀',
      );
      expect(foundCombining.memories, hasLength(1));

      final SearchMemoryResponse bareDigit = await inMemory.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: '1',
      );
      expect(bareDigit.memories, isEmpty);

      final Directory tmpDir = Directory.systemTemp.createTempSync('adk_mem_');
      addTearDown(() => tmpDir.deleteSync(recursive: true));
      final SqliteMemoryService sqliteMem = SqliteMemoryService(
        '${tmpDir.path}/mem.db',
      );
      addTearDown(() => sqliteMem.close());
      await sqliteMem.addSessionToMemory(s1);
      final SearchMemoryResponse sqliteCombining = await sqliteMem.searchMemory(
        appName: 'app',
        userId: 'u1',
        query: 'ọ̀rọ̀',
      );
      expect(sqliteCombining.memories, hasLength(1));
    });

    test('environmentLogSummary masks full config maps', () {
      expect(environmentLogSummary(null), isNull);
      expect(environmentLogSummary('env-str'), 'env-str');
      expect(
        environmentLogSummary(<String, Object?>{
          'environment_id': 'env_123',
          'secret': 'xyz',
        }),
        'env_123',
      );
      expect(
        environmentLogSummary(<String, Object?>{
          'type': 'container',
          'secret': 'xyz',
        }),
        'container',
      );
      expect(
        environmentLogSummary(<String, Object?>{'secret': 'xyz'}),
        '<config>',
      );
    });

    test('getStructuredModelResponse sanitizes DateTime, Enum, and non-string keys', () {
      final Event event = Event(
        invocationId: 'inv_1',
        author: 'agent',
        content: Content(
          role: 'user',
          parts: <Part>[
            Part.fromFunctionResponse(
              name: 'set_model_response',
              response: <String, Object?>{'status': 'ok'},
            ),
          ],
        ),
        actions: EventActions(
          setModelResponse: <Object?, Object?>{
            'when': DateTime.utc(2026, 12, 11),
            'color': _SampleColor.green,
            'altColor': _SampleColor.red,
            42: 'answer',
          },
        ),
      );
      final String? encoded = getStructuredModelResponse(event);
      expect(encoded, isNotNull);
      final Map<String, dynamic> decoded =
          jsonDecode(encoded!) as Map<String, dynamic>;
      expect(decoded['when'], '2026-12-11T00:00:00.000Z');
      expect(decoded['color'], 'green');
      expect(decoded['42'], 'answer');
    });

    test('validateWorkflowResumeResponse applies schema defaults and omits fields without defaults', () {
      final Map<String, Object?> schema = <String, Object?>{
        'type': 'object',
        'properties': <String, Object?>{
          'name': <String, Object?>{'type': 'string'},
          'role': <String, Object?>{'type': 'string', 'default': 'viewer'},
          'tags': <String, Object?>{'type': 'array'},
        },
        'required': <String>['name'],
      };
      final Object? validated = validateWorkflowResumeResponse(
        <String, Object?>{'name': 'Alice'},
        schema,
      );
      expect(validated, <String, Object?>{'name': 'Alice', 'role': 'viewer'});
    });
  });
}
