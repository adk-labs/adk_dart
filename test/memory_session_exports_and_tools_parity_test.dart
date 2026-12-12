import 'package:adk_dart/adk_core.dart' as core;
import 'package:adk_dart/adk_dart.dart' as adk;
import 'package:adk_dart/sessions.dart' as sessions;
import 'package:test/test.dart';

void main() {
  group('Memory and session exports, typing, and tools parity', () {
    test('barrel libraries export NetworkDatabaseSessionService, session errors, memory utils, and memory tools', () {
      expect(
        sessions.NetworkDatabaseSessionService,
        equals(adk.NetworkDatabaseSessionService),
      );
      expect(
        sessions.AlreadyExistsError('dup'),
        isA<adk.AlreadyExistsError>(),
      );
      expect(
        sessions.SessionNotFoundError('missing'),
        isA<adk.SessionNotFoundError>(),
      );
      expect(
        sessions.StaleSessionError('stale'),
        isA<adk.StaleSessionError>(),
      );
      expect(core.loadMemoryTool, isA<core.LoadMemoryTool>());
      expect(core.preloadMemoryTool, isA<core.PreloadMemoryTool>());
      expect(core.formatTimestamp(0), isNotEmpty);
      expect(
        core.extractText(
          core.MemoryEntry(content: core.Content.userText('hello')),
        ),
        'hello',
      );
    });

    test('InvocationContext and Runner type memoryService as BaseMemoryService?', () {
      final adk.InMemoryMemoryService memoryService =
          adk.InMemoryMemoryService();
      final adk.Runner runner = adk.Runner(
        agent: adk.LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
        appName: 'app',
        sessionService: adk.InMemorySessionService(),
        memoryService: memoryService,
      );
      final adk.BaseMemoryService? typedRunnerMem = runner.memoryService;
      expect(typedRunnerMem, same(memoryService));

      final adk.InvocationContext ctx = adk.InvocationContext(
        sessionService: runner.sessionService,
        memoryService: memoryService,
        invocationId: 'inv_1',
        agent: runner.agent,
        session: adk.Session(id: 's1', appName: 'app', userId: 'u1'),
      );
      final adk.BaseMemoryService? typedCtxMem = ctx.memoryService;
      expect(typedCtxMem, same(memoryService));
    });

    test('loadMemory returns LoadMemoryResponse and PreloadMemoryTool matches upstream contract', () async {
      final adk.InMemoryMemoryService memoryService =
          adk.InMemoryMemoryService();
      await memoryService.addEventsToMemory(
        appName: 'app',
        userId: 'u1',
        sessionId: 's1',
        events: <adk.Event>[
          adk.Event(
            id: 'e1',
            invocationId: 'inv_1',
            author: 'user',
            content: adk.Content.userText('favorite drink is matcha'),
          ),
        ],
      );

      final adk.InvocationContext ctx = adk.InvocationContext(
        sessionService: adk.InMemorySessionService(),
        memoryService: memoryService,
        invocationId: 'inv_1',
        agent: adk.LlmAgent(name: 'a', model: 'gemini-2.5-flash'),
        session: adk.Session(id: 's1', appName: 'app', userId: 'u1'),
      );
      final adk.ToolContext toolContext = adk.ToolContext(ctx);

      final core.LoadMemoryResponse res = await core.loadMemory(
        query: 'matcha',
        toolContext: toolContext,
      );
      expect(res.memories, hasLength(1));
      expect(res.memories.single.id, 'e1');
      expect(res.toJson()['memories'], hasLength(1));

      expect(core.preloadMemoryTool.description, 'preload_memory');
      await expectLater(
        () => core.preloadMemoryTool.run(
          args: const <String, dynamic>{},
          toolContext: toolContext,
        ),
        throwsUnsupportedError,
      );
    });
  });
}
