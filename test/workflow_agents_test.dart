import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _EmitAgent extends BaseAgent {
  _EmitAgent({
    required super.name,
    this.delay = Duration.zero,
    this.escalate = false,
  });

  final Duration delay;
  final bool escalate;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      content: Content.modelText('hello $name'),
      actions: escalate ? EventActions(escalate: true) : EventActions(),
    );

    if (escalate) {
      yield Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        content: Content.modelText('done $name'),
      );
    }
  }

  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      content: Content.modelText('live $name'),
    );
  }
}

class _LiveStubLlmAgent extends LlmAgent {
  _LiveStubLlmAgent({required super.name, super.instruction = 'stub'});

  @override
  Stream<Event> runLiveImpl(InvocationContext context) async* {
    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      content: Content.modelText('live-llm $name'),
    );
  }
}

class _PauseOnceAgent extends BaseAgent {
  _PauseOnceAgent({required super.name, this.delay = Duration.zero});

  final Duration delay;
  static const String _longRunningToolId = 'call_pause';
  bool hasPaused = false;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }

    if (!hasPaused) {
      hasPaused = true;
      yield Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'long_running',
              id: _longRunningToolId,
              args: <String, Object?>{'agent': name},
            ),
          ],
        ),
        longRunningToolIds: <String>{_longRunningToolId},
      );
      return;
    }

    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      content: Content.modelText('resumed $name'),
    );

    if (context.isResumable) {
      context.setAgentState(name, endOfAgent: true);
      yield createAgentStateEvent(context);
    }
  }
}

class _DelayedMultiEventAgent extends BaseAgent {
  _DelayedMultiEventAgent({
    required super.name,
    this.firstDelay = Duration.zero,
    this.secondDelay = Duration.zero,
  });

  final Duration firstDelay;
  final Duration secondDelay;
  int emittedEvents = 0;
  bool streamClosed = false;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    try {
      if (firstDelay > Duration.zero) {
        await Future<void>.delayed(firstDelay);
      }

      emittedEvents += 1;
      yield Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        content: Content.modelText('first $name'),
      );

      if (secondDelay > Duration.zero) {
        await Future<void>.delayed(secondDelay);
      }

      emittedEvents += 1;
      yield Event(
        invocationId: context.invocationId,
        author: name,
        branch: context.branch,
        content: Content.modelText('second $name'),
      );
    } finally {
      streamClosed = true;
    }
  }
}

class _CompletingCheckpointAgent extends BaseAgent {
  _CompletingCheckpointAgent({required super.name});
  int runCount = 0;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    runCount += 1;

    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      content: Content.modelText('done $name'),
    );

    if (context.isResumable) {
      context.setAgentState(name, endOfAgent: true);
      yield createAgentStateEvent(context);
    }
  }
}

class _EndInvocationAgent extends BaseAgent {
  _EndInvocationAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    context.endInvocation = true;
    yield Event(
      invocationId: context.invocationId,
      author: name,
      branch: context.branch,
      content: Content.modelText('stop $name'),
    );
  }
}

Future<InvocationContext> _newContext({
  required BaseAgent agent,
  required bool resumable,
}) async {
  final InMemorySessionService service = InMemorySessionService();
  final Session session = await service.createSession(
    appName: 'test_app',
    userId: 'test_user',
  );
  return InvocationContext(
    invocationId: 'inv_1',
    agent: agent,
    session: session,
    sessionService: service,
    resumabilityConfig: ResumabilityConfig(isResumable: resumable),
  );
}

void main() {
  group('SequentialAgent', () {
    test('allows duplicate sub-agent names (warn-only parity)', () {
      final _EmitAgent first = _EmitAgent(name: 'dup');
      final _EmitAgent second = _EmitAgent(name: 'dup');
      final SequentialAgent root = SequentialAgent(
        name: 'root',
        subAgents: <BaseAgent>[first, second],
      );

      expect(root.subAgents, hasLength(2));
      expect(root.subAgents[0].name, 'dup');
      expect(root.subAgents[1].name, 'dup');
    });

    test(
      'runs sub-agents in order and emits checkpoints when resumable',
      () async {
        final _EmitAgent agent1 = _EmitAgent(name: 'a1');
        final _EmitAgent agent2 = _EmitAgent(name: 'a2');
        final SequentialAgent root = SequentialAgent(
          name: 'root',
          subAgents: <BaseAgent>[agent1, agent2],
        );

        final InvocationContext context = await _newContext(
          agent: root,
          resumable: true,
        );

        final List<Event> events = await root.runAsync(context).toList();
        expect(events, hasLength(5));
        expect(events[0].author, 'root');
        expect(events[0].actions.agentState?['current_sub_agent'], 'a1');
        expect(events[1].author, 'a1');
        expect(events[2].actions.agentState?['current_sub_agent'], 'a2');
        expect(events[3].author, 'a2');
        expect(events[4].actions.endOfAgent, isTrue);
      },
    );

    test('resumes from saved current_sub_agent', () async {
      final _EmitAgent agent1 = _EmitAgent(name: 'a1');
      final _EmitAgent agent2 = _EmitAgent(name: 'a2');
      final SequentialAgent root = SequentialAgent(
        name: 'root',
        subAgents: <BaseAgent>[agent1, agent2],
      );

      final InvocationContext context = await _newContext(
        agent: root,
        resumable: true,
      );
      context.agentStates[root.name] = <String, Object?>{
        'current_sub_agent': 'a2',
      };

      final List<Event> events = await root.runAsync(context).toList();
      expect(events, hasLength(2));
      expect(events[0].author, 'a2');
      expect(events[1].actions.endOfAgent, isTrue);
    });

    test(
      'marks workflow end_of_agent on resumable run even when invocation ends',
      () async {
        final _EndInvocationAgent stopper = _EndInvocationAgent(
          name: 'stopper',
        );
        final _EmitAgent trailing = _EmitAgent(name: 'trailing');
        final SequentialAgent root = SequentialAgent(
          name: 'root',
          subAgents: <BaseAgent>[stopper, trailing],
        );
        final InvocationContext context = await _newContext(
          agent: root,
          resumable: true,
        );

        final List<Event> events = await root.runAsync(context).toList();

        expect(events.first.author, 'root');
        expect(events.any((Event event) => event.author == 'stopper'), isTrue);
        expect(
          events.where((Event event) => event.actions.endOfAgent == true),
          isNotEmpty,
        );
      },
    );

    test(
      'runLive injects task_completed handoff tool once for LLM sub-agent',
      () async {
        final _LiveStubLlmAgent llm = _LiveStubLlmAgent(
          name: 'llm_child',
          instruction: 'Base instruction.',
        );
        final SequentialAgent root = SequentialAgent(
          name: 'root',
          subAgents: <BaseAgent>[llm],
        );
        final InvocationContext context = await _newContext(
          agent: root,
          resumable: false,
        );

        await root.runLive(context).toList();
        await root.runLive(context).toList();

        final List<BaseTool> taskCompletedTools = llm.tools
            .whereType<BaseTool>()
            .where((BaseTool tool) => tool.name == 'task_completed')
            .toList(growable: false);
        expect(taskCompletedTools, hasLength(1));
        expect(llm.instruction, isA<String>());
        final String instruction = llm.instruction as String;
        expect(
          RegExp(r'\btask_completed\b').allMatches(instruction).length,
          equals(1),
        );
      },
    );
  });

  group('ParallelAgent', () {
    test('runs sub-agents in parallel with isolated branches', () async {
      final _EmitAgent slow = _EmitAgent(
        name: 'slow',
        delay: const Duration(milliseconds: 200),
      );
      final _EmitAgent fast = _EmitAgent(name: 'fast');

      final ParallelAgent root = ParallelAgent(
        name: 'root',
        subAgents: <BaseAgent>[slow, fast],
      );

      final InvocationContext context = await _newContext(
        agent: root,
        resumable: true,
      );

      final List<Event> events = await root.runAsync(context).toList();
      expect(events, hasLength(3));
      expect(events[0].author, 'root');
      expect(events[1].author, 'fast');
      expect(events[2].author, 'slow');
      expect(events[1].branch, 'root.fast');
      expect(events[2].branch, 'root.slow');
      expect(
        events.where((Event event) => event.actions.endOfAgent == true),
        isEmpty,
      );
    });

    test('runLive falls back to async execution', () async {
      final ParallelAgent root = ParallelAgent(
        name: 'root',
        subAgents: <BaseAgent>[_EmitAgent(name: 'child')],
      );
      final InvocationContext context = await _newContext(
        agent: root,
        resumable: false,
      );

      final List<Event> events = await root.runLive(context).toList();
      expect(events, hasLength(1));
      expect(events.single.author, 'child');
      expect(events.single.branch, 'root.child');
    });

    test(
      'continues draining remaining sub-agent streams on pause without finalizing',
      () async {
        final _PauseOnceAgent pauser = _PauseOnceAgent(
          name: 'pauser',
          delay: const Duration(milliseconds: 10),
        );
        final _DelayedMultiEventAgent trailing = _DelayedMultiEventAgent(
          name: 'trailing',
          firstDelay: const Duration(milliseconds: 50),
          secondDelay: const Duration(milliseconds: 50),
        );
        final ParallelAgent root = ParallelAgent(
          name: 'root',
          subAgents: <BaseAgent>[pauser, trailing],
        );

        final InvocationContext context = await _newContext(
          agent: root,
          resumable: true,
        );

        final List<Event> events = await root.runAsync(context).toList();

        expect(events.map((Event event) => event.author), <String>[
          'root',
          'pauser',
          'trailing',
          'trailing',
        ]);
        expect(
          events.where(
            (Event event) =>
                event.author == 'root' && event.actions.endOfAgent == true,
          ),
          isEmpty,
        );
        expect(trailing.emittedEvents, 2);
      },
    );

    test('keeps resumability when paused run is resumed', () async {
      final _CompletingCheckpointAgent completed = _CompletingCheckpointAgent(
        name: 'completed',
      );
      final _PauseOnceAgent pauser = _PauseOnceAgent(
        name: 'pauser',
        delay: const Duration(milliseconds: 50),
      );
      final ParallelAgent root = ParallelAgent(
        name: 'root',
        subAgents: <BaseAgent>[completed, pauser],
      );

      final InvocationContext context = await _newContext(
        agent: root,
        resumable: true,
      );

      final List<Event> firstRun = await root.runAsync(context).toList();
      expect(
        firstRun.where(
          (Event event) =>
              event.author == 'root' && event.actions.endOfAgent == true,
        ),
        isEmpty,
      );
      expect(completed.runCount, 1);

      context.session.events.addAll(firstRun);
      context.populateInvocationAgentStates();

      final List<Event> resumedRun = await root.runAsync(context).toList();
      expect(completed.runCount, 1);
      expect(
        resumedRun.where((Event event) => event.author == 'completed'),
        isEmpty,
      );
      expect(resumedRun.map((Event event) => event.author), <String>[
        'pauser',
        'pauser',
        'root',
      ]);
      expect(resumedRun[0].content?.parts.single.text, 'resumed pauser');
      expect(resumedRun[1].actions.endOfAgent, isTrue);
      expect(resumedRun[2].actions.endOfAgent, isTrue);
    });

    test('keeps siblings when a nested loop ends itself via escalate', () async {
      final _LoopingEscalateAgent fastAgent = _LoopingEscalateAgent(
        name: 'fast_agent',
        escalateOn: 1,
      );
      final _LoopingEscalateAgent slowAgent = _LoopingEscalateAgent(
        name: 'slow_agent',
        delay: const Duration(milliseconds: 20),
        escalateOn: 3,
      );
      final ParallelAgent parallelAgent = ParallelAgent(
        name: 'parallel_agent',
        subAgents: <BaseAgent>[
          LoopAgent(
            name: 'fast_loop',
            subAgents: <BaseAgent>[fastAgent],
            maxIterations: 5,
          ),
          LoopAgent(
            name: 'slow_loop',
            subAgents: <BaseAgent>[slowAgent],
            maxIterations: 5,
          ),
        ],
      );
      final InvocationContext context = await _newContext(
        agent: parallelAgent,
        resumable: false,
      );

      final List<Event> events = await parallelAgent.runAsync(context).toList();
      final List<String?> texts = events
          .map((Event e) => e.content?.parts.firstOrNull?.text)
          .where((String? t) => t != null)
          .toList();

      expect(texts, containsAllInOrder(<String>[
        'slow_agent#1',
        'slow_agent#2',
        'slow_agent#3',
      ]));
      expect(texts, contains('fast_agent#1'));
      expect(fastAgent.tick, 1);
      expect(slowAgent.tick, 3);
    });

    test('surfaces sub-agent error directly to caller', () async {
      final _FailingAgent failing = _FailingAgent(name: 'failing_agent');
      final ParallelAgent parallel = ParallelAgent(
        name: 'parallel',
        subAgents: <BaseAgent>[failing],
      );
      final InvocationContext context = await _newContext(
        agent: parallel,
        resumable: false,
      );

      await expectLater(
        parallel.runAsync(context).toList(),
        throwsA(isA<FormatException>().having(
          (FormatException e) => e.message,
          'message',
          'simulated sub-agent failure',
        )),
      );
    });
  });

  group('LoopAgent', () {
    test('iterates sub-agents up to maxIterations', () async {
      final _EmitAgent worker = _EmitAgent(name: 'worker');
      final LoopAgent loop = LoopAgent(
        name: 'loop',
        subAgents: <BaseAgent>[worker],
        maxIterations: 2,
      );

      final InvocationContext context = await _newContext(
        agent: loop,
        resumable: true,
      );

      final List<Event> events = await loop.runAsync(context).toList();
      expect(events, hasLength(5));
      expect(events[0].actions.agentState?['times_looped'], 0);
      expect(events[2].actions.agentState?['times_looped'], 1);
      expect(events[4].actions.endOfAgent, isTrue);
    });

    test('stops when a sub-agent escalates', () async {
      final _EmitAgent normal = _EmitAgent(name: 'normal');
      final _EmitAgent escalator = _EmitAgent(
        name: 'escalator',
        escalate: true,
      );
      final _EmitAgent ignored = _EmitAgent(name: 'ignored');

      final LoopAgent loop = LoopAgent(
        name: 'loop',
        subAgents: <BaseAgent>[normal, escalator, ignored],
      );

      final InvocationContext context = await _newContext(
        agent: loop,
        resumable: false,
      );

      final List<Event> events = await loop.runAsync(context).toList();
      expect(events.map((Event e) => e.author), <String>[
        'normal',
        'escalator',
        'escalator',
      ]);
    });

    test('treats maxIterations<=0 as zero iterations and null as unlimited', () async {
      final LoopAgent zeroLoop = LoopAgent(
        name: 'zero_loop',
        subAgents: <BaseAgent>[
          _EmitAgent(name: 'worker'),
          _EmitAgent(name: 'escalator', escalate: true),
        ],
        maxIterations: 0,
      );
      final LoopAgent negativeLoop = LoopAgent(
        name: 'negative_loop',
        subAgents: <BaseAgent>[
          _EmitAgent(name: 'worker'),
          _EmitAgent(name: 'escalator', escalate: true),
        ],
        maxIterations: -2,
      );
      final LoopAgent unlimitedLoop = LoopAgent(
        name: 'unlimited_loop',
        subAgents: <BaseAgent>[
          _EmitAgent(name: 'worker'),
          _EmitAgent(name: 'escalator', escalate: true),
        ],
        maxIterations: null,
      );

      expect(
        await zeroLoop
            .runAsync(await _newContext(agent: zeroLoop, resumable: false))
            .toList(),
        isEmpty,
      );
      expect(
        await negativeLoop
            .runAsync(await _newContext(agent: negativeLoop, resumable: false))
            .toList(),
        isEmpty,
      );

      final List<Event> events = await unlimitedLoop
          .runAsync(await _newContext(agent: unlimitedLoop, resumable: false))
          .toList();
      expect(events.map((Event event) => event.author), <String>[
        'worker',
        'escalator',
        'escalator',
      ]);
    });

    test('preserves sub-agent state when paused', () async {
      final _PauseOnceAgent pauser = _PauseOnceAgent(name: 'pauser');
      final LoopAgent loop = LoopAgent(
        name: 'loop',
        subAgents: <BaseAgent>[pauser],
        maxIterations: 2,
      );
      final InvocationContext context = await _newContext(
        agent: loop,
        resumable: true,
      );

      context.agentStates[pauser.name] = <String, Object?>{
        'some_key': 'some_value',
      };

      await loop.runAsync(context).drain<void>();

      expect(context.agentStates[pauser.name], <String, Object?>{
        'some_key': 'some_value',
      });
    });

    test('runLive falls back to async execution', () async {
      final LoopAgent loop = LoopAgent(
        name: 'loop',
        subAgents: <BaseAgent>[_EmitAgent(name: 'worker')],
        maxIterations: 1,
      );
      final InvocationContext context = await _newContext(
        agent: loop,
        resumable: false,
      );

      final List<Event> events = await loop.runLive(context).toList();
      expect(events, hasLength(1));
      expect(events.single.author, 'worker');
    });
  });
}

class _LoopingEscalateAgent extends BaseAgent {
  _LoopingEscalateAgent({
    required super.name,
    this.delay = Duration.zero,
    this.escalateOn = 1,
  });

  final Duration delay;
  final int escalateOn;
  int tick = 0;

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    if (delay > Duration.zero) {
      await Future<void>.delayed(delay);
    }
    tick += 1;
    final bool escalating = tick >= escalateOn;
    yield Event(
      invocationId: context.invocationId,
      author: name,
      content: Content.modelText('$name#$tick'),
      actions: EventActions(escalate: escalating ? true : null),
    );
  }
}

class _FailingAgent extends BaseAgent {
  _FailingAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {
    throw FormatException('simulated sub-agent failure');
  }
}
