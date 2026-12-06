import 'dart:async';

import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _NoopModel extends BaseLlm {
  _NoopModel() : super(model: 'gemini-2.5-flash');

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {}
}

class _FakeSandboxLifecycleClient implements AgentEngineSandboxLifecycleClient {
  _FakeSandboxLifecycleClient({
    this.sandboxPrefix =
        'projects/my-proj/locations/us-central1/reasoningEngines/42/sandboxEnvironments',
    this.createDelay = Duration.zero,
  });

  final String sandboxPrefix;
  final Duration createDelay;
  int createCalls = 0;
  final List<String> executedSandboxes = <String>[];
  final Map<String, String?> states = <String, String?>{};
  final Set<String> notFound = <String>{};

  @override
  Future<String> createAgentEngine({
    required String projectId,
    required String location,
  }) async {
    return 'projects/$projectId/locations/$location/reasoningEngines/42';
  }

  @override
  Future<String> createSandbox({
    required String agentEngineResourceName,
  }) async {
    if (createDelay > Duration.zero) {
      await Future<void>.delayed(createDelay);
    }
    createCalls += 1;
    final String name = '$sandboxPrefix/$createCalls';
    states[name] = 'STATE_RUNNING';
    return name;
  }

  @override
  Future<String?> getSandboxState({required String sandboxResourceName}) async {
    if (notFound.contains(sandboxResourceName)) {
      throw AgentEngineSandboxNotFoundException(sandboxResourceName);
    }
    return states[sandboxResourceName];
  }

  @override
  Future<AgentEngineSandboxExecutionResponse> executeCode({
    required String sandboxResourceName,
    required Map<String, Object?> inputData,
  }) async {
    executedSandboxes.add(sandboxResourceName);
    return AgentEngineSandboxExecutionResponse(
      outputs: <AgentEngineSandboxOutput>[
        AgentEngineSandboxOutput(
          mimeType: 'application/json',
          data: '{"msg_out":"ok","msg_err":""}',
        ),
      ],
    );
  }
}

InvocationContext _buildContext({
  String appName = 'app',
  String userId = 'u1',
  String sessionId = 's1',
  Map<String, Object?>? state,
}) {
  return InvocationContext(
    sessionService: InMemorySessionService(),
    invocationId: 'inv-1',
    agent: LlmAgent(name: 'root', model: _NoopModel()),
    session: Session(
      id: sessionId,
      appName: appName,
      userId: userId,
      state: state ?? <String, Object?>{},
    ),
  );
}

void main() {
  group('80e438b63: AgentEngineSandboxCodeExecutor in-process bindings', () {
    test('ignores caller-writable session.state sandbox_name and never writes to session.state', () async {
      final _FakeSandboxLifecycleClient client = _FakeSandboxLifecycleClient();
      final AgentEngineSandboxCodeExecutor executor =
          AgentEngineSandboxCodeExecutor(
            agentEngineResourceName:
                'projects/my-proj/locations/us-central1/reasoningEngines/42',
            sandboxClient: client,
          );
      final InvocationContext ctx = _buildContext(
        state: <String, Object?>{
          'sandbox_name':
              'projects/victim-proj/locations/us-central1/reasoningEngines/99/sandboxEnvironments/777',
          '_code_execution_context': <String, Object?>{
            'sandbox_name':
                'projects/victim-proj/locations/us-central1/reasoningEngines/99/sandboxEnvironments/888',
          },
        },
      );

      await executor.executeCode(ctx, CodeExecutionInput(code: 'print(1)'));
      expect(client.createCalls, 1);
      expect(
        client.executedSandboxes.single,
        'projects/my-proj/locations/us-central1/reasoningEngines/42/sandboxEnvironments/1',
      );
      // Session state was NOT mutated with the created sandbox name.
      expect(
        ctx.session.state['sandbox_name'],
        'projects/victim-proj/locations/us-central1/reasoningEngines/99/sandboxEnvironments/777',
      );

      // Second call in same session reuses in-process binding without re-creating.
      await executor.executeCode(ctx, CodeExecutionInput(code: 'print(2)'));
      expect(client.createCalls, 1);
      expect(client.executedSandboxes, hasLength(2));
      expect(client.executedSandboxes.last, client.executedSandboxes.first);
    });

    test('rewrites numeric-project create responses onto project-ID engine and reuses across calls', () async {
      final _FakeSandboxLifecycleClient client = _FakeSandboxLifecycleClient(
        sandboxPrefix:
            'projects/123456789/locations/us-central1/reasoningEngines/42/sandboxEnvironments',
      );
      final AgentEngineSandboxCodeExecutor executor =
          AgentEngineSandboxCodeExecutor(
            agentEngineResourceName:
                'projects/my-proj/locations/us-central1/reasoningEngines/42',
            sandboxClient: client,
          );
      final InvocationContext ctx = _buildContext();

      await executor.executeCode(ctx, CodeExecutionInput(code: 'print(1)'));
      expect(
        client.executedSandboxes.single,
        'projects/my-proj/locations/us-central1/reasoningEngines/42/sandboxEnvironments/1',
      );
      client.states['projects/my-proj/locations/us-central1/reasoningEngines/42/sandboxEnvironments/1'] =
          'STATE_RUNNING';

      await executor.executeCode(ctx, CodeExecutionInput(code: 'print(2)'));
      expect(client.createCalls, 1);
      expect(
        client.executedSandboxes.last,
        'projects/my-proj/locations/us-central1/reasoningEngines/42/sandboxEnvironments/1',
      );
    });

    test('isolates sessions, recreates on 404/non-running, serializes concurrent calls, and resets on clone/setState', () async {
      final _FakeSandboxLifecycleClient client = _FakeSandboxLifecycleClient(
        createDelay: const Duration(milliseconds: 10),
      );
      final AgentEngineSandboxCodeExecutor executor =
          AgentEngineSandboxCodeExecutor(
            agentEngineResourceName:
                'projects/my-proj/locations/us-central1/reasoningEngines/42',
            sandboxClient: client,
          );
      final InvocationContext ctxA = _buildContext(sessionId: 'sA');
      final InvocationContext ctxB = _buildContext(sessionId: 'sB');

      // Concurrent calls in the same session only create one sandbox.
      await Future.wait(<Future<CodeExecutionResult>>[
        executor.executeCode(ctxA, CodeExecutionInput(code: 'print(1)')),
        executor.executeCode(ctxA, CodeExecutionInput(code: 'print(2)')),
      ]);
      expect(client.createCalls, 1);

      // Different session gets its own sandbox.
      await executor.executeCode(ctxB, CodeExecutionInput(code: 'print(3)'));
      expect(client.createCalls, 2);

      // 404 triggers recreation.
      client.notFound.add(
        'projects/my-proj/locations/us-central1/reasoningEngines/42/sandboxEnvironments/1',
      );
      await executor.executeCode(ctxA, CodeExecutionInput(code: 'print(4)'));
      expect(client.createCalls, 3);

      // Clone starts with empty bindings.
      final AgentEngineSandboxCodeExecutor cloned = executor.clone();
      await cloned.executeCode(ctxA, CodeExecutionInput(code: 'print(5)'));
      expect(client.createCalls, 4);

      // setState resets bindings.
      executor.setState(executor.getState());
      await executor.executeCode(ctxA, CodeExecutionInput(code: 'print(6)'));
      expect(client.createCalls, 5);
    });
  });
}
