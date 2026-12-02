import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:adk_dart/src/agents/llm_agent.dart';
import 'package:adk/src/dev/cli.dart';
import 'package:adk/src/dev/project.dart';
import 'package:adk/src/dev/runtime.dart';
import 'package:adk/src/dev/web_server.dart';
import 'package:adk_dart/src/models/base_llm.dart';
import 'package:adk_dart/src/models/llm_request.dart';
import 'package:adk_dart/src/models/llm_response.dart';
import 'package:adk_dart/src/models/registry.dart';
import 'package:adk_dart/src/runners/runner.dart';
import 'package:adk_dart/src/tools/function_tool.dart';
import 'package:adk_dart/src/types/content.dart';
import 'package:adk_dart/src/utils/yaml_utils.dart';
import 'package:test/test.dart';

class _CapturedSink {
  _CapturedSink() : _controller = StreamController<List<int>>() {
    _controller.stream.listen(_bytes.addAll);
    sink = IOSink(_controller.sink);
  }

  final StreamController<List<int>> _controller;
  final List<int> _bytes = <int>[];
  late final IOSink sink;

  Future<String> closeAndRead() async {
    await sink.flush();
    await sink.close();
    await _controller.done;
    return utf8.decode(_bytes);
  }
}

class _StubGeminiModel extends BaseLlm {
  _StubGeminiModel({required super.model});

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    yield LlmResponse(content: Content.modelText('stub response'));
  }
}

class _ReplayProbeState {
  bool failModel = false;
  bool failTool = false;
  int toolRuns = 0;
}

class _ReplayProbeModel extends BaseLlm {
  _ReplayProbeModel(this.state) : super(model: 'replay-probe-model');

  final _ReplayProbeState state;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    if (state.failModel) {
      throw StateError('model should not run during conformance replay');
    }

    final FunctionResponse? toolResponse = _lastToolResponse(request);
    if (toolResponse != null && toolResponse.name == 'probe_tool') {
      yield LlmResponse(
        content: Content.modelText(
          'probe:${toolResponse.response['value'] ?? 'missing'}',
        ),
      );
      return;
    }

    yield LlmResponse(
      content: Content(
        role: 'model',
        parts: <Part>[
          Part.fromFunctionCall(
            name: 'probe_tool',
            args: <String, Object?>{'query': _lastUserText(request) ?? ''},
          ),
        ],
      ),
    );
  }

  FunctionResponse? _lastToolResponse(LlmRequest request) {
    for (final Content content in request.contents.reversed) {
      for (final Part part in content.parts.reversed) {
        if (part.functionResponse != null) {
          return part.functionResponse;
        }
      }
    }
    return null;
  }

  String? _lastUserText(LlmRequest request) {
    for (final Content content in request.contents.reversed) {
      if (content.role != 'user') {
        continue;
      }
      for (final Part part in content.parts.reversed) {
        final String? text = part.text;
        if (text != null && text.trim().isNotEmpty) {
          return text.trim();
        }
      }
    }
    return null;
  }
}

Map<String, Object?> _runReplayProbeTool(
  _ReplayProbeState state, {
  String? query,
}) {
  if (state.failTool) {
    throw StateError('tool should not run during conformance replay');
  }
  state.toolRuns += 1;
  return <String, Object?>{
    'value': 'tool-${state.toolRuns}',
    'query': query ?? '',
  };
}

void main() {
  setUpAll(() {
    LLMRegistry.clear();
    LLMRegistry.register(
      supportedModels: <RegExp>[
        RegExp(r'gemini-4-hydrogen'),
        RegExp(r'gemini-2\.5-flash'),
      ],
      factory: (String model) => _StubGeminiModel(model: model),
    );
  });

  tearDownAll(LLMRegistry.clear);

  group('extended CLI commands', () {
    test('eval_set create and add_eval_case write eval set file', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_eval_set_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      await createDevProject(projectDirPath: tempDir.path);

      final int createExitCode = await runAdkCli(<String>[
        'eval_set',
        'create',
        tempDir.path,
        'smoke_set',
      ]);
      expect(createExitCode, 0);

      final File scenarios = File(
        '${tempDir.path}${Platform.pathSeparator}scenarios.json',
      );
      await scenarios.writeAsString('''
{
  "scenarios": [
    {
      "starting_prompt": "hello",
      "conversation_plan": "One turn conversation."
    }
  ]
}
''');
      final File sessionInput = File(
        '${tempDir.path}${Platform.pathSeparator}session_input.json',
      );
      await sessionInput.writeAsString('''
{
  "app_name": "app",
  "user_id": "test_user",
  "state": {}
}
''');

      final int addExitCode = await runAdkCli(<String>[
        'eval_set',
        'add_eval_case',
        tempDir.path,
        'smoke_set',
        '--scenarios_file',
        scenarios.path,
        '--session_input_file',
        sessionInput.path,
      ]);
      expect(addExitCode, 0);

      final File evalSetFile = File(
        '${tempDir.path}${Platform.pathSeparator}smoke_set.evalset.json',
      );
      expect(await evalSetFile.exists(), isTrue);
      final Map<String, Object?> json =
          (jsonDecode(await evalSetFile.readAsString()) as Map).map(
            (Object? key, Object? value) => MapEntry('$key', value),
          );
      final List<dynamic> evalCases =
          (json['eval_cases'] as List?) ?? <dynamic>[];
      expect(evalCases, isNotEmpty);
    });

    test('eval command runs with local eval set id', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_eval_local_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      await createDevProject(projectDirPath: tempDir.path);

      final File evalSetFile = File(
        '${tempDir.path}${Platform.pathSeparator}smoke_set.evalset.json',
      );
      await evalSetFile.writeAsString('''
{
  "eval_set_id": "smoke_set",
  "eval_cases": [
    {
      "eval_id": "eval_1",
      "input": "hello",
      "expected_output": "stub response"
    }
  ]
}
''');

      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();
      final int exitCode = await runAdkCli(
        <String>['eval', tempDir.path, 'smoke_set'],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );
      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 0);
      expect(stdoutText, contains('Eval Run Summary'));
      expect(stdoutText, contains('smoke_set'));
      expect(stderrText, isEmpty);
    });

    test('eval command runs with eval set file path', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_eval_file_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });
      await createDevProject(projectDirPath: tempDir.path);

      final File evalSetFile = File(
        '${tempDir.path}${Platform.pathSeparator}sample.evalset.json',
      );
      await evalSetFile.writeAsString('''
{
  "eval_set_id": "sample_set",
  "eval_cases": [
    {
      "eval_id": "case1",
      "input": "hello",
      "expected_output": "stub response"
    }
  ]
}
''');

      final int exitCode = await runAdkCli(<String>[
        'eval',
        tempDir.path,
        evalSetFile.path,
      ]);
      expect(exitCode, 0);
    });

    test(
      'optimize command runs GEPA optimizer with local eval sampler',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_cli_optimize_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
        await createDevProject(projectDirPath: tempDir.path);

        final String appName = projectDirName(tempDir.path);
        final File evalSetFile = File(
          '${tempDir.path}${Platform.pathSeparator}optimize_set.evalset.json',
        );
        await evalSetFile.writeAsString('''
{
  "eval_set_id": "optimize_set",
  "eval_cases": [
    {
      "eval_id": "case1",
      "input": "hello",
      "expected_output": "stub response"
    }
  ]
}
''');

        final File samplerConfigFile = File(
          '${tempDir.path}${Platform.pathSeparator}sampler_config.json',
        );
        await samplerConfigFile.writeAsString(
          jsonEncode(<String, Object?>{
            'app_name': appName,
            'train_eval_set': 'optimize_set',
            'eval_config': <String, Object?>{
              'criteria': <String, Object?>{'final_response_match_v2': 1.0},
            },
          }),
        );

        final _CapturedSink outCapture = _CapturedSink();
        final _CapturedSink errCapture = _CapturedSink();
        final int exitCode = await runAdkCli(
          <String>[
            'optimize',
            tempDir.path,
            '--sampler_config_file_path',
            samplerConfigFile.path,
            '--print_detailed_results',
          ],
          outSink: outCapture.sink,
          errSink: errCapture.sink,
        );
        final String stdoutText = await outCapture.closeAndRead();
        final String stderrText = await errCapture.closeAndRead();

        expect(exitCode, 0);
        expect(stdoutText, contains('Optimized root agent instructions'));
        expect(stdoutText, contains('Detailed GEPA optimization metrics'));
        expect(stderrText, isEmpty);
      },
    );

    test('migrate session validates required options', () async {
      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();

      final int exitCode = await runAdkCli(
        <String>[
          'migrate',
          'session',
          '--source_db_url',
          'sqlite:///source.db',
        ],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 64);
      expect(stdoutText, isEmpty);
      expect(stderrText, contains('Missing required option --dest_db_url.'));
    });

    test('conformance test accepts live mode flag', () async {
      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();

      final int exitCode = await runAdkCli(
        <String>['conformance', 'test', '--mode', 'live'],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 1);
      expect(
        stdoutText,
        contains('Running ADK conformance tests in live mode'),
      );
      expect(stdoutText, contains('No test cases found!'));
      expect(stdoutText, contains('STREAMING MODE: none'));
      expect(stdoutText, contains('STREAMING MODE: sse'));
      expect(stdoutText, contains('No tests were run.'));
      expect(stderrText, isEmpty);
    });

    test('conformance test live mode executes discovered spec', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_conformance_live_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final Directory caseDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}core${Platform.pathSeparator}smoke_case',
      );
      await caseDir.create(recursive: true);
      final File specFile = File(
        '${caseDir.path}${Platform.pathSeparator}spec.yaml',
      );
      await specFile.writeAsString('''
description: smoke live case
agent: test_app
initial_state: {}
user_messages:
  - text: hello
''');

      final DevProjectConfig config = const DevProjectConfig(
        appName: 'test_app',
        agentName: 'root_agent',
        description: 'test',
      );
      final DevAgentRuntime runtime = DevAgentRuntime(config: config);
      final HttpServer server = await startAdkDevWebServer(
        runtime: runtime,
        project: config,
        port: 0,
        autoCreateSession: true,
      );
      addTearDown(() async {
        await server.close(force: true);
        await runtime.runner.close();
      });

      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();
      final int exitCode = await runAdkCli(
        <String>[
          'conformance',
          'test',
          tempDir.path,
          '--mode',
          'live',
          '--base_url',
          'http://127.0.0.1:${server.port}',
          '--user_id',
          'u1',
        ],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 0);
      expect(
        stdoutText,
        contains(
          'Found 1 test cases to run in live mode for streaming mode none.',
        ),
      );
      expect(
        stdoutText,
        contains(
          'Found 1 test cases to run in live mode for streaming mode sse.',
        ),
      );
      expect(
        RegExp(r'Running core/smoke_case\.\.\. PASS').allMatches(stdoutText),
        hasLength(2),
      );
      expect(stderrText, isEmpty);
    });

    test('conformance record writes sse fixtures when requested', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_conformance_record_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final Directory caseDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}core${Platform.pathSeparator}smoke_case',
      );
      await caseDir.create(recursive: true);
      final File specFile = File(
        '${caseDir.path}${Platform.pathSeparator}spec.yaml',
      );
      await specFile.writeAsString('''
description: smoke record case
agent: test_app
initial_state: {}
user_messages:
  - text: hello
''');

      final DevProjectConfig config = const DevProjectConfig(
        appName: 'test_app',
        agentName: 'root_agent',
        description: 'test',
      );
      final DevAgentRuntime runtime = DevAgentRuntime(config: config);
      final HttpServer server = await startAdkDevWebServer(
        runtime: runtime,
        project: config,
        port: 0,
        autoCreateSession: true,
      );
      addTearDown(() async {
        await server.close(force: true);
        await runtime.runner.close();
      });

      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();
      final int exitCode = await runAdkCli(
        <String>[
          'conformance',
          'record',
          tempDir.path,
          '--base_url',
          'http://127.0.0.1:${server.port}',
          '--user_id',
          'u1',
          '--streaming_mode',
          'sse',
        ],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 0);
      expect(stdoutText, contains('streaming mode sse'));
      expect(
        File(
          '${caseDir.path}${Platform.pathSeparator}generated-session-sse.yaml',
        ).existsSync(),
        isTrue,
      );
      expect(
        File(
          '${caseDir.path}${Platform.pathSeparator}generated-recordings-sse.yaml',
        ).existsSync(),
        isTrue,
      );
      expect(stderrText, isEmpty);
    });

    test('conformance record accepts positional streaming mode', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_conformance_record_positional_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final Directory caseDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}core${Platform.pathSeparator}smoke_case',
      );
      await caseDir.create(recursive: true);
      final File specFile = File(
        '${caseDir.path}${Platform.pathSeparator}spec.yaml',
      );
      await specFile.writeAsString('''
description: smoke positional record case
agent: test_app
initial_state: {}
user_messages:
  - text: hello
''');

      final DevProjectConfig config = const DevProjectConfig(
        appName: 'test_app',
        agentName: 'root_agent',
        description: 'test',
      );
      final DevAgentRuntime runtime = DevAgentRuntime(config: config);
      final HttpServer server = await startAdkDevWebServer(
        runtime: runtime,
        project: config,
        port: 0,
        autoCreateSession: true,
      );
      addTearDown(() async {
        await server.close(force: true);
        await runtime.runner.close();
      });

      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();
      final int exitCode = await runAdkCli(
        <String>[
          'conformance',
          'record',
          tempDir.path,
          'sse',
          '--base_url',
          'http://127.0.0.1:${server.port}',
          '--user_id',
          'u1',
        ],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 0);
      expect(stdoutText, contains('streaming mode sse'));
      expect(
        File(
          '${caseDir.path}${Platform.pathSeparator}generated-session-sse.yaml',
        ).existsSync(),
        isTrue,
      );
      expect(
        File(
          '${caseDir.path}${Platform.pathSeparator}generated-recordings-sse.yaml',
        ).existsSync(),
        isTrue,
      );
      expect(stderrText, isEmpty);
    });

    test(
      'conformance replay reuses recorded llm and tool interactions',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_cli_conformance_replay_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final Directory caseDir = Directory(
          '${tempDir.path}${Platform.pathSeparator}core${Platform.pathSeparator}replay_case',
        );
        await caseDir.create(recursive: true);
        await File(
          '${caseDir.path}${Platform.pathSeparator}spec.yaml',
        ).writeAsString('''
description: replay smoke case
agent: test_app
initial_state: {}
user_messages:
  - text: hello
''');

        final _ReplayProbeState probeState = _ReplayProbeState();
        final _ReplayProbeModel probeModel = _ReplayProbeModel(probeState);
        final Agent agent = Agent(
          name: 'root_agent',
          description: 'test',
          instruction: 'Use probe_tool when the user says hello.',
          model: probeModel,
          tools: <Object>[
            FunctionTool(
              name: 'probe_tool',
              description: 'Returns a probe payload.',
              func: ({String? query}) =>
                  _runReplayProbeTool(probeState, query: query),
            ),
          ],
        );
        final DevProjectConfig config = const DevProjectConfig(
          appName: 'test_app',
          agentName: 'root_agent',
          description: 'test',
        );
        final DevAgentRuntime runtime = DevAgentRuntime(
          config: config,
          runner: InMemoryRunner(appName: config.appName, agent: agent),
        );
        final HttpServer server = await startAdkDevWebServer(
          runtime: runtime,
          project: config,
          port: 0,
          autoCreateSession: true,
        );
        addTearDown(() async {
          await server.close(force: true);
          await runtime.runner.close();
        });

        final int recordExitCode = await runAdkCli(<String>[
          'conformance',
          'record',
          tempDir.path,
          '--base_url',
          'http://127.0.0.1:${server.port}',
          '--user_id',
          'u1',
        ]);
        expect(recordExitCode, 0);

        final File recordingsFile = File(
          '${caseDir.path}${Platform.pathSeparator}generated-recordings.yaml',
        );
        expect(await recordingsFile.exists(), isTrue);
        final Object? recordingsRaw = loadYamlFile(recordingsFile.path);
        expect(recordingsRaw, isA<Map>());
        final Map<String, Object?> recordings = (recordingsRaw as Map).map(
          (Object? key, Object? value) => MapEntry('$key', value),
        );
        expect(recordings['recordings'], isA<List>());

        probeState.failModel = true;

        final _CapturedSink outCapture = _CapturedSink();
        final _CapturedSink errCapture = _CapturedSink();
        final int replayExitCode = await runAdkCli(
          <String>[
            'conformance',
            'test',
            tempDir.path,
            '--mode',
            'replay',
            '--base_url',
            'http://127.0.0.1:${server.port}',
            '--user_id',
            'u1',
          ],
          outSink: outCapture.sink,
          errSink: errCapture.sink,
        );

        final String stdoutText = await outCapture.closeAndRead();
        final String stderrText = await errCapture.closeAndRead();
        expect(replayExitCode, 0);
        expect(
          stdoutText,
          contains(
            'Found 1 test cases to run in replay mode for streaming mode none.',
          ),
        );
        expect(
          stdoutText,
          contains(
            'Found 1 test cases to run in replay mode for streaming mode sse.',
          ),
        );
        expect(
          RegExp(r'Running core/replay_case\.\.\. PASS').allMatches(stdoutText),
          hasLength(2),
        );
        expect(stderrText, isEmpty);
      },
    );

    test(
      'eval_set generate_eval_cases generates simulated cases into eval set',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_cli_generate_eval_cases_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
        await createDevProject(projectDirPath: tempDir.path);

        final int createExit = await runAdkCli(<String>[
          'eval_set',
          'create',
          tempDir.path,
          'gen_set',
        ]);
        expect(createExit, 0);

        final File genConfig = File(
          '${tempDir.path}${Platform.pathSeparator}gen_config.json',
        );
        await genConfig.writeAsString(
          jsonEncode(<String, Object?>{
            'count': 1,
            'scenarios': <Map<String, Object?>>[
              <String, Object?>{
                'starting_prompt': 'hello',
                'conversation_plan': 'Ask a greeting question.',
              },
            ],
          }),
        );
        final File sessionInput = File(
          '${tempDir.path}${Platform.pathSeparator}session_input.json',
        );
        await sessionInput.writeAsString(
          jsonEncode(<String, Object?>{
            'app_name': projectDirName(tempDir.path),
            'user_id': 'test_user',
            'state': <String, Object?>{},
          }),
        );

        final _CapturedSink outCapture = _CapturedSink();
        final _CapturedSink errCapture = _CapturedSink();
        final int genExit = await runAdkCli(
          <String>[
            'eval_set',
            'generate_eval_cases',
            tempDir.path,
            'gen_set',
            '--conversation_generation_config_file',
            genConfig.path,
            '--session_input_file',
            sessionInput.path,
            '--repeat_num=2',
            '--log_level=INFO',
          ],
          outSink: outCapture.sink,
          errSink: errCapture.sink,
        );
        await outCapture.closeAndRead();
        final String stderrText = await errCapture.closeAndRead();
        expect(genExit, 0);
        expect(stderrText, isEmpty);

        final File evalSetFile = File(
          '${tempDir.path}${Platform.pathSeparator}gen_set.evalset.json',
        );
        expect(await evalSetFile.exists(), isTrue);
        final Map<String, Object?> decoded =
            (jsonDecode(await evalSetFile.readAsString()) as Map)
                .cast<String, Object?>();
        final List<dynamic> cases =
            (decoded['eval_cases'] as List?) ?? <dynamic>[];
        expect(cases, hasLength(2));
      },
    );
  });
}
