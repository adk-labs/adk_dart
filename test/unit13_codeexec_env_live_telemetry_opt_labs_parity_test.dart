import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/adk_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

class _NoopAgent extends BaseAgent {
  _NoopAgent({required super.name});

  @override
  Stream<Event> runAsyncImpl(InvocationContext context) async* {}
}

class _FakeTool extends BaseTool {
  _FakeTool({super.name = 'test_tool', super.description = 'desc', super.customMetadata});

  @override
  Future<Object?> run({
    required Map<String, dynamic> args,
    required ToolContext toolContext,
  }) async {
    return null;
  }
}

class _HttpError implements Exception {
  _HttpError(this.statusCode);
  final int statusCode;
}

class _FakeContainerRuntime implements ContainerRuntimeClient {
  bool lastNetworkEnabled = true;
  int activeExecCount = 0;
  int maxConcurrentExecCount = 0;
  List<int>? lastStdinBytes;
  int nextExitCode = 0;

  @override
  Future<void> buildImage({
    required String dockerPath,
    required String imageTag,
  }) async {}

  @override
  Future<String> startContainer({
    required String imageTag,
    bool networkEnabled = false,
  }) async {
    lastNetworkEnabled = networkEnabled;
    return 'cid-1';
  }

  @override
  Future<DockerExecResult> exec({
    required String containerId,
    required List<String> command,
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    List<int>? stdinBytes,
  }) async {
    if (command.length == 2 && command[0] == 'which') {
      return DockerExecResult(exitCode: 0, stdout: '/usr/bin/python3');
    }
    if (stdinBytes != null) {
      lastStdinBytes = stdinBytes;
    }
    if (command.first == 'python3' && command.length == 5) {
      activeExecCount += 1;
      if (activeExecCount > maxConcurrentExecCount) {
        maxConcurrentExecCount = activeExecCount;
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      activeExecCount -= 1;
      return DockerExecResult(exitCode: nextExitCode, stdout: 'ok');
    }
    if (command.length == 3 && command[0] == 'sh') {
      return DockerExecResult(exitCode: 0, stdout: '[]');
    }
    return DockerExecResult(exitCode: 0);
  }

  @override
  Future<void> stopContainer({required String containerId}) async {}

  @override
  Future<bool> isAvailable() async => true;
}

class _LifecycleSandboxClient implements AgentEngineSandboxLifecycleClient {
  int createEngineCalls = 0;
  int createSandboxCalls = 0;
  String sandboxState = 'STATE_RUNNING';
  bool throwNotFoundOnGet = false;
  Map<String, Object?>? lastInputData;

  @override
  Future<String> createAgentEngine({
    required String projectId,
    required String location,
  }) async {
    createEngineCalls += 1;
    return 'projects/$projectId/locations/$location/reasoningEngines/99';
  }

  @override
  Future<String?> getSandboxState({required String sandboxResourceName}) async {
    if (throwNotFoundOnGet) {
      throwAgentNotFound(sandboxResourceName);
    }
    return sandboxState;
  }

  void throwAgentNotFound(String name) {
    throw AgentEngineSandboxNotFoundException(name);
  }

  @override
  Future<String> createSandbox({required String agentEngineResourceName}) async {
    createSandboxCalls += 1;
    return '$agentEngineResourceName/sandboxEnvironments/$createSandboxCalls';
  }

  @override
  Future<AgentEngineSandboxExecutionResponse> executeCode({
    required String sandboxResourceName,
    required Map<String, Object?> inputData,
  }) async {
    lastInputData = inputData;
    return AgentEngineSandboxExecutionResponse(
      outputs: <AgentEngineSandboxOutput>[
        AgentEngineSandboxOutput(
          mimeType: 'application/json',
          data: jsonEncode(<String, Object?>{'msg_out': 'done', 'msg_err': ''}),
        ),
      ],
    );
  }
}

class _StubLlm extends BaseLlm {
  _StubLlm({required super.model, required this.response});
  final LlmResponse response;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield response;
  }
}

InvocationContext _makeInvocationContext({
  BaseAgent? agent,
  Map<String, Object?>? state,
}) {
  return InvocationContext(
    sessionService: InMemorySessionService(),
    invocationId: 'inv-1',
    agent: agent ?? _NoopAgent(name: 'root'),
    session: Session(
      id: 'sess-1',
      appName: 'app',
      userId: 'user',
      state: state ?? <String, Object?>{},
    ),
  );
}

void main() {
  group('1. code_executors parity', () {
    test('BuiltInCodeExecutor processes Gemini requests and no-ops executeCode', () async {
      final BuiltInCodeExecutor executor = BuiltInCodeExecutor();
      expect(executor, isA<BaseCodeExecutor>());

      final LlmRequest geminiReq = LlmRequest(model: 'gemini-2.5-flash');
      executor.processLlmRequest(geminiReq);
      expect(geminiReq.config.tools?.single.codeExecution, isNotNull);

      final LlmRequest nonGeminiReq = LlmRequest(model: 'gpt-4o');
      expect(() => executor.processLlmRequest(nonGeminiReq), throwsArgumentError);

      final CodeExecutionResult res = await executor.executeCode(
        _makeInvocationContext(),
        CodeExecutionInput(code: 'print(1)'),
      );
      expect(res.stdout, isEmpty);
      expect(res.exitCode, isNull);
    });

    test('ContainerCodeExecutor enforces hardening, mutex, tar stdin, and timeout', () async {
      final _FakeContainerRuntime runtime = _FakeContainerRuntime();
      final ContainerCodeExecutor executor = ContainerCodeExecutor(
        image: 'py:latest',
        runtimeClient: runtime,
        timeoutSeconds: 10,
      );
      expect(executor.networkEnabled, isFalse);
      expect(
        () => ContainerCodeExecutor(
          image: 'py:latest',
          runtimeClient: runtime,
          timeoutSeconds: 0,
        ),
        throwsArgumentError,
      );

      final InvocationContext ctx = _makeInvocationContext();
      await Future.wait(<Future<CodeExecutionResult>>[
        executor.executeCode(
          ctx,
          CodeExecutionInput(
            code: 'print(1)',
            inputFiles: <CodeExecutionFile>[
              CodeExecutionFile(name: 'a.txt', content: 'hello'),
            ],
          ),
        ),
        executor.executeCode(ctx, CodeExecutionInput(code: 'print(2)')),
      ]);
      expect(runtime.lastNetworkEnabled, isFalse);
      expect(runtime.maxConcurrentExecCount, 1);
      expect(runtime.lastStdinBytes, isNotNull);
      expect(runtime.lastStdinBytes!.length, greaterThanOrEqualTo(1024));

      runtime.nextExitCode = 124;
      final CodeExecutionResult timedOutRes = await executor.executeCode(
        ctx,
        CodeExecutionInput(code: 'while True: pass'),
      );
      expect(timedOutRes.timedOut, isTrue);
      expect(timedOutRes.stderr, contains('timed out after 10 seconds'));
    });

    test('AgentEngineSandboxCodeExecutor auto-creates engine, stores per-session sandbox_name, and fixes file keys', () async {
      final _LifecycleSandboxClient client = _LifecycleSandboxClient();
      final AgentEngineSandboxCodeExecutor executor =
          AgentEngineSandboxCodeExecutor(
            sandboxClient: client,
            environment: const <String, String>{
              'GOOGLE_CLOUD_PROJECT': 'proj-1',
              'GOOGLE_CLOUD_LOCATION': 'us-central1',
            },
          );
      final InvocationContext ctx = _makeInvocationContext();
      final CodeExecutionResult result = await executor.executeCode(
        ctx,
        CodeExecutionInput(
          code: 'print(1)',
          inputFiles: <CodeExecutionFile>[
            CodeExecutionFile(
              name: 'data.csv',
              content: 'a,b',
              mimeType: 'text/csv',
            ),
          ],
        ),
      );
      expect(result.stdout, 'done');
      expect(executor.sandboxResourceName, isNull);
      expect(
        ctx.session.state['sandbox_name'],
        'projects/proj-1/locations/us-central1/reasoningEngines/99/sandboxEnvironments/1',
      );
      expect(
        (ctx.session.state['_code_execution_context'] as Map)['sandbox_name'],
        ctx.session.state['sandbox_name'],
      );
      final List<Object?> files = client.lastInputData!['files']! as List<Object?>;
      final Map<String, Object?> firstFile = files.first! as Map<String, Object?>;
      expect(firstFile['content'], 'a,b');
      expect(firstFile['mime_type'], 'text/csv');

      client.throwNotFoundOnGet = true;
      await executor.executeCode(ctx, CodeExecutionInput(code: 'print(2)'));
      expect(client.createSandboxCalls, 2);

      await expectLater(
        executor.executeCode(
          ctx,
          CodeExecutionInput(
            code: 'print(3)',
            inputFiles: <CodeExecutionFile>[
              CodeExecutionFile(name: '../escape.txt', content: 'x'),
            ],
          ),
        ),
        throwsArgumentError,
      );
    });

    test('AgentEngineSandboxCodeExecutor and VertexAiCodeExecutor fail fast without client', () async {
      final AgentEngineSandboxCodeExecutor aes = AgentEngineSandboxCodeExecutor(
        agentEngineResourceName:
            'projects/p/locations/us-central1/reasoningEngines/1',
      );
      await expectLater(
        aes.execute(CodeExecutionRequest(command: 'print(1)')),
        throwsStateError,
      );

      final VertexAiCodeExecutor vertex = VertexAiCodeExecutor();
      await expectLater(
        vertex.execute(CodeExecutionRequest(command: 'print(1)')),
        throwsStateError,
      );
    });

    test('CodeExecutionUtils, CodeExecutorContext, and UnsafeLocalCodeExecutor parity', () async {
      final Content content = Content(
        role: 'model',
        parts: <Part>[
          Part(codeExecutionResult: <String, Object?>{'outcome': 'OUTCOME_OK'}),
        ],
      );
      CodeExecutionUtils.convertCodeExecutionParts(
        content,
        ('```python\n', '\n```'),
        ('```tool_output\n', '\n```'),
      );
      expect(content.parts.single.text, '');
      expect(content.role, 'user');

      final Map<String, Object?> state = <String, Object?>{};
      final CodeExecutorContext ctxState = CodeExecutorContext(state);
      ctxState.clearInputFiles();
      expect(state.containsKey('_code_executor_input_files'), isFalse);

      final UnsafeLocalCodeExecutor local = UnsafeLocalCodeExecutor(
        timeoutSeconds: 10,
      );
      final CodeExecutionResult okRes = await local.execute(
        CodeExecutionRequest(command: 'echo warn >&2; echo hi'),
      );
      expect(okRes.exitCode, 0);
      expect(okRes.stderr, isEmpty);

      final CodeExecutionResult errRes = await local.execute(
        CodeExecutionRequest(command: 'exit 7'),
      );
      expect(errRes.exitCode, 7);
      expect(errRes.stderr, 'Code execution exited with status 7.');
    });
  });

  group('2. environment parity', () {
    test('LocalEnvironment blocks symlink escape and supports null timeout', () async {
      final Directory root = await Directory.systemTemp.createTemp('adk_env_test_');
      final Directory outside = await Directory.systemTemp.createTemp('adk_env_out_');
      try {
        await File('${outside.path}/secret.txt').writeAsString('top-secret');
        await Link('${root.path}/escape_link').create(outside.path);

        final LocalEnvironment env = LocalEnvironment(workingDir: root);
        await env.initialize();

        await expectLater(
          env.readFile('escape_link/secret.txt'),
          throwsA(isA<FileSystemException>()),
        );
        await expectLater(
          env.writeFile('escape_link/new.txt', 'data'),
          throwsA(isA<FileSystemException>()),
        );

        final EnvironmentExecutionResult res = await env.execute('echo ok');
        expect(res.exitCode, 0);
        expect(res.stdout.trim(), 'ok');
      } finally {
        await root.delete(recursive: true);
        await outside.delete(recursive: true);
      }
    });
  });

  group('3. live parity', () {
    test('LiveRequestQueue multi-waiter fairness and sendAudioStreamEnd', () async {
      final LiveRequestQueue queue = LiveRequestQueue();
      final Future<LiveRequest> f1 = queue.get();
      final Future<LiveRequest> f2 = queue.get();

      queue.sendContent(Content.userText('first'));
      queue.sendAudioStreamEnd();

      final LiveRequest r1 = await f1;
      final LiveRequest r2 = await f2;
      expect(r1.content?.parts.first.text, 'first');
      expect(r1.partial, isFalse);
      expect(r2.audioStreamEnd, isTrue);
    });

    test('GeminiSTT defaults and GeminiTTS string speechConfig', () {
      final GeminiSTT stt = GeminiSTT(silenceDurationMs: 300);
      expect(stt.replayTailMs, 300);
      expect(stt.flushTimeout, const Duration(seconds: 5));

      final GeminiTTS tts = GeminiTTS(speechConfig: 'Puck');
      expect(tts.speechConfig, 'Puck');
    });
  });

  group('4. telemetry parity', () {
    test('SqliteSpanExporter handles 128-bit traceId, unsigned 64-bit spanId, and idempotent shutdown', () async {
      final Directory dir = await Directory.systemTemp.createTemp('adk_sqlite_');
      try {
        final String dbPath = '${dir.path}/spans.db';
        final SqliteSpanExporter exporter = SqliteSpanExporter(dbPath: dbPath);
        final SpanContext ctx = SpanContext(
          traceId: BigInt.parse('0123456789abcdef0123456789abcdef', radix: 16),
          spanId: BigInt.parse('ffffffffffffffff', radix: 16),
          isRemote: false,
          traceFlags: TraceFlags.sampled,
          traceState: const TraceState(),
        );
        final SpanExportResult res = exporter.export(<ReadableSpan>[
          ReadableSpan(
            name: 'test_span',
            context: ctx,
            attributes: <String, Object?>{'gcp.vertex.agent.session_id': 's1'},
          ),
        ]);
        expect(res, SpanExportResult.success);
        final List<ReadableSpan> loaded = exporter.getAllSpansForSession('s1');
        expect(loaded.single.context.traceIdHex, '0123456789abcdef0123456789abcdef');
        expect(loaded.single.context.spanIdHex, 'ffffffffffffffff');
        exporter.shutdown();
        exporter.shutdown();
      } finally {
        await dir.delete(recursive: true);
      }
    });

    test('tracing redacts secrets, scopes Zone spans, sets MCP metadata and HTTP error.type', () async {
      expect(resolveErrorType(_HttpError(429)), '429');

      final TraceSpanRecord span = TraceSpanRecord('execute_tool');
      traceToolCall(
        _FakeTool(
          name: 'auth_tool',
          customMetadata: <String, Object?>{
            'gcp.mcp.server.destination.id': 'mcp://server/1',
          },
        ),
        <String, Object?>{},
        Event(
          invocationId: 'inv-1',
          author: 'root',
          content: Content(
            role: 'user',
            parts: <Part>[
              Part.fromFunctionResponse(
                id: 'c1',
                name: 'auth_tool',
                response: <String, Object?>{
                  'access_token': 'secret-123',
                  'ok': true,
                },
              ),
            ],
          ),
        ),
        errorType: 'TOOL_FAIL',
        span: span,
        environment: const <String, String>{
          'ADK_TELEMETRY_SCHEMA_VERSION_OPT_IN': '1',
        },
      );
      expect(span.attributes['gcp.mcp.server.destination.id'], 'mcp://server/1');
      expect(span.status.statusCode, StatusCode.error);
      expect(
        span.attributes['gcp.vertex.agent.tool_response'],
        contains(redacted),
      );
      expect(
        span.attributes['gcp.vertex.agent.tool_response'],
        isNot(contains('secret-123')),
      );

      tracer.clear();
      await Future.wait(<Future<void>>[
        tracer.inSpanAsync('s1', (TraceSpanRecord s) async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          expect(identical(tracer.currentSpan, s), isTrue);
        }),
        tracer.inSpanAsync('s2', (TraceSpanRecord s) async {
          expect(identical(tracer.currentSpan, s), isTrue);
        }),
      ]);
    });

    test('google_cloud log name fallback, mTLS cert gate, and 60s metric interval', () {
      final BatchLogRecordProcessor logProc =
          getGcpLogsExporter(
                'proj',
                environment: const <String, String>{
                  'GOOGLE_CLOUD_AGENT_ENGINE_ID': 'ae-1',
                },
              )
              as BatchLogRecordProcessor;
      final CloudLoggingExporter logExp =
          logProc.exporter as CloudLoggingExporter;
      expect(logExp.defaultLogName, defaultAgentEngineLogName);

      expect(
        resolveTelemetryTracesEndpoint(
          environment: const <String, String>{
            'GOOGLE_API_USE_MTLS_ENDPOINT': 'always',
          },
        ),
        defaultTelemetryTracesEndpoint,
      );

      final PeriodicExportingMetricReader reader =
          getGcpMetricsExporter('proj') as PeriodicExportingMetricReader;
      expect(reader.exportIntervalMillis, 60000);
    });
  });

  group('5. optimization and labs parity', () {
    test('LocalEvalSampler splits and clones BaseLlm', () async {
      final InMemoryEvalSetsManager evalSets = InMemoryEvalSetsManager();
      await evalSets.createEvalSet('app', 'train');
      await evalSets.addEvalCase(
        'app',
        'train',
        EvalCase(evalId: 'c1', input: 'hi', expectedOutput: 'hello'),
      );

      expect(
        () => LocalEvalSampler.create(
          config: LocalEvalSamplerConfig(
            evalConfig: EvalConfig(),
            appName: 'app',
            trainEvalSet: 'train',
            trainEvalCaseIds: const <String>[],
          ),
          evalSetsManager: evalSets,
        ),
        throwsArgumentError,
      );

      final LocalEvalSampler sampler = await LocalEvalSampler.create(
        config: LocalEvalSamplerConfig(
          evalConfig: EvalConfig(),
          appName: 'app',
          trainEvalSet: 'train',
        ),
        evalSetsManager: evalSets,
      );
      expect(sampler.getValidationExampleIds(), <String>['c1']);

      final Gemini originalModel = Gemini(model: 'gemini-2.5-flash');
      final LlmAgent agent = LlmAgent(name: 'root', model: originalModel);
      final LlmAgent cloned =
          cloneAgentWithParams(agent, const <String, Object?>{}) as LlmAgent;
      expect(identical(cloned.model, originalModel), isFalse);
    });

    test('AntigravityAgent requires sdkAgentFactory and ToolResultBuffer dual-indexes', () async {
      final AntigravityAgent agent = AntigravityAgent(name: 'ag');
      final InvocationContext agCtx = _makeInvocationContext(agent: agent);
      agCtx.userContent = Content.userText('hello');
      expect(
        () => agent.runAsync(agCtx).toList(),
        throwsUnsupportedError,
      );

      final ToolResultBuffer buf = ToolResultBuffer();
      buf.record(const AntigravityToolResult(name: 'drop_me'));
      expect(buf.length, 0);

      buf.record(
        const AntigravityToolResult(
          name: 'search',
          id: 'tc_1',
          stepId: 5,
          result: '{"k": 1}',
        ),
      );
      final List<AntigravityToolResult> taken = buf.take(<String>['step_5']);
      expect(taken, hasLength(1));
      expect(buf.length, 0);

      final List<Event> events = convertStepToEvents(
        const AntigravityStep(
          stepIndex: 1,
          type: StepType.textResponse,
          isCompleteResponse: false,
          content: 'draft',
        ),
        invocationId: 'inv-1',
        author: 'ag',
        pendingFunctionCalls: <FunctionCall>[],
        pendingThoughts: <Part>[],
        resultBuffer: buf,
      );
      expect(events, isEmpty);
    });

    test('Classifiers widen instructions, preserve nullable modelVersion, and support mTLS', () async {
      final Choice q = Choice(
        instructions: <String, Object?>{'rule': 'pick one'},
        criteria: <String, Object?>{'a': null, 'b': null},
      );
      expect(q.instructions, isA<Map>());

      final LlmClassifier llmClassifier = LlmClassifier(
        model: _StubLlm(
          model: 'gemini-2.5-flash',
          response: LlmResponse(
            content: Content.modelText('{"q":{"a":0.9,"b":0.1}}'),
            modelVersion: null,
          ),
        ),
      );
      final ClassifierResponse resp = await llmClassifier.classify(
        input: 'hi',
        questions: <String, ClassifierQuestion>{'q': q},
      );
      expect(resp.modelVersion, isNull);

      Uri? requestedUri;
      final GeminiDecisionsClassifier decisions = GeminiDecisionsClassifier(
        apiKey: 'test-key',
        useMtlsEndpoint: true,
        httpClient: MockClient((http.Request req) async {
          requestedUri = req.url;
          return http.Response(
            jsonEncode(<String, Object?>{
              'answers': <String, Object?>{
                'q': <String, Object?>{
                  'type': 'choice',
                  'choice': 'a',
                  'confidence': 0.9,
                  'probabilities': <String, Object?>{'a': 0.9, 'b': 0.1},
                },
              },
            }),
            200,
          );
        }),
      );
      await decisions.classify(
        input: 'hi',
        questions: <String, ClassifierQuestion>{
          'q': Choice(
            instructions: 'pick',
            criteria: <String, Object?>{'a': null, 'b': null},
          ),
        },
      );
      expect(
        requestedUri.toString(),
        startsWith(GeminiDecisionsClassifier.defaultMtlsBaseUrl),
      );
    });
  });
}
