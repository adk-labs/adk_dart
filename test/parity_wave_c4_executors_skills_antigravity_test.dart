import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

Stream<String> _streamChunks() async* {
  yield 'one';
  yield 'two';
}

void main() {
  group('Wave C4 executors, FunctionTool stream, skills & Antigravity', () {
    test('UnsafeLocalCodeExecutor forwards stdin and handles timeout cleanly', () async {
      final UnsafeLocalCodeExecutor executor = UnsafeLocalCodeExecutor();
      final CodeExecutionResult res = await executor.execute(
        CodeExecutionRequest(
          command: 'cat',
          stdin: 'hello stdin',
        ),
      );
      expect(res.exitCode, 0);
      expect(res.stdout, 'hello stdin');

      final CodeExecutionResult timedOut = await executor.execute(
        CodeExecutionRequest(
          command: 'sleep 5',
          timeout: const Duration(milliseconds: 100),
        ),
      );
      expect(timedOut.exitCode, -1);
      expect(timedOut.stderr, contains('timed out'));
    });

    test('FunctionTool drains Stream return values into result list', () async {
      final FunctionTool tool = FunctionTool(
        func: _streamChunks,
        name: 'gen_tool',
      );
      final InMemorySessionService sessions = InMemorySessionService();
      final Session session = await sessions.createSession(
        appName: 'app',
        userId: 'u1',
      );
      final ToolContext ctx = ToolContext(
        InvocationContext(
          invocationId: 'inv-1',
          agent: LlmAgent(name: 'root'),
          session: session,
          sessionService: sessions,
        ),
      );
      final Object? result = await tool.run(
        args: const <String, dynamic>{},
        toolContext: ctx,
      );
      expect(result, <String, Object?>{
        'result': <Object?>['one', 'two'],
      });
    });

    test('loadSkillsFromDirectoriesAsync loads skills in order', () async {
      final Directory root = Directory.systemTemp.createTempSync('adk_skill_c4_');
      addTearDown(() => root.deleteSync(recursive: true));
      final Directory s1 = Directory('${root.path}${Platform.pathSeparator}alpha-skill')
        ..createSync();
      File('${s1.path}${Platform.pathSeparator}SKILL.md').writeAsStringSync(
        '---\nname: alpha-skill\ndescription: Alpha test skill\n---\nBody A',
      );
      final Directory s2 = Directory('${root.path}${Platform.pathSeparator}beta-skill')
        ..createSync();
      File('${s2.path}${Platform.pathSeparator}SKILL.md').writeAsStringSync(
        '---\nname: beta-skill\ndescription: Beta test skill\n---\nBody B',
      );

      final List<Skill> loaded = await loadSkillsFromDirectoriesAsync(
        <String>[s1.path, s2.path],
      );
      expect(loaded.map((Skill s) => s.name).toList(), <String>[
        'alpha-skill',
        'beta-skill',
      ]);
    });

    test('coalesceAntigravityEvents merges consecutive partial text and thought deltas', () {
      final List<Event> raw = <Event>[
        Event(
          invocationId: 'inv-1',
          author: 'model',
          partial: true,
          content: Content(
            role: 'model',
            parts: <Part>[Part(text: 'think ', thought: true)],
          ),
        ),
        Event(
          invocationId: 'inv-1',
          author: 'model',
          partial: true,
          content: Content(
            role: 'model',
            parts: <Part>[Part(text: 'more', thought: true)],
          ),
        ),
        Event(
          invocationId: 'inv-1',
          author: 'model',
          partial: true,
          content: Content.modelText('Hel'),
        ),
        Event(
          invocationId: 'inv-1',
          author: 'model',
          partial: true,
          content: Content.modelText('lo!'),
        ),
      ];
      final List<Event> coalesced = coalesceAntigravityEvents(raw);
      expect(coalesced, hasLength(1));
      expect(coalesced.single.partial, isFalse);
      expect(coalesced.single.content?.parts.first.thought, isTrue);
      expect(coalesced.single.content?.parts.first.text, 'think more');
      expect(coalesced.single.content?.parts.last.text, 'Hello!');
    });
  });
}
