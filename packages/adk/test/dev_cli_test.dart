import 'dart:io';
import 'dart:async';
import 'dart:convert';

import 'package:adk_dart/src/models/base_llm.dart';
import 'package:adk_dart/src/models/llm_request.dart';
import 'package:adk_dart/src/models/llm_response.dart';
import 'package:adk_dart/src/models/registry.dart';
import 'package:adk/src/dev/cli.dart';
import 'package:adk/src/dev/project.dart';
import 'package:adk_dart/src/features/_feature_registry.dart';
import 'package:adk_dart/src/types/content.dart';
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

void main() {
  setUpAll(() {
    disableDartAgentBridgeTestingOverride = true;
    LLMRegistry.clear();
    LLMRegistry.register(
      supportedModels: <RegExp>[
        RegExp(r'gemini-4-hydrogen'),
        RegExp(r'gemini-2\.5-flash'),
      ],
      factory: (String model) => _StubGeminiModel(model: model),
    );
  });
  tearDownAll(() {
    disableDartAgentBridgeTestingOverride = false;
    LLMRegistry.clear();
  });

  group('parseAdkCliArgs', () {
    test('parses create command', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'create',
        'my_agent',
      ]);

      expect(command.type, AdkCommandType.create);
      expect(command.projectDir, 'my_agent');
    });

    test('parses run command with project dir and message', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'run',
        'my_agent',
        '--message',
        'hello',
      ]);

      expect(command.type, AdkCommandType.run);
      expect(command.projectDir, 'my_agent');
      expect(command.message, 'hello');
      expect(command.saveSession, isFalse);
      expect(command.resumeFilePath, isNull);
    });

    test('parses run command save_session and resume options', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'run',
        '.',
        '--save_session',
        '--resume',
        './saved.session.json',
      ]);

      expect(command.type, AdkCommandType.run);
      expect(command.projectDir, '.');
      expect(command.saveSession, isTrue);
      expect(command.resumeFilePath, './saved.session.json');
    });

    test('parses run command service URI options', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'run',
        'my_agent',
        '--session_service_uri',
        'memory://',
        '--artifact_service_uri=memory://',
        '--memory_service_uri',
        'memory://',
      ]);

      expect(command.type, AdkCommandType.run);
      expect(command.projectDir, 'my_agent');
      expect(command.sessionServiceUri, 'memory://');
      expect(command.artifactServiceUri, 'memory://');
      expect(command.memoryServiceUri, 'memory://');
      expect(command.useLocalStorage, isTrue);
    });

    test('parses run feature override options', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'run',
        'my_agent',
        '--enable_features',
        'JSON_SCHEMA_FOR_FUNC_DECL,PROGRESSIVE_SSE_STREAMING',
        '--disable_features=TOOL_CONFIG',
      ]);

      expect(command.enableFeatures, <String>[
        'JSON_SCHEMA_FOR_FUNC_DECL',
        'PROGRESSIVE_SSE_STREAMING',
      ]);
      expect(command.disableFeatures, <String>['TOOL_CONFIG']);
    });

    test('throws when run local storage flag is mixed with service URIs', () {
      expect(
        () => parseAdkCliArgs(<String>[
          'run',
          'my_agent',
          '--no-use_local_storage',
          '--session_service_uri',
          'memory://',
        ]),
        throwsA(isA<CliUsageError>()),
      );
    });

    test('parses run command session_id alias', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'run',
        'my_agent',
        '--session_id',
        'session_alias',
      ]);

      expect(command.sessionId, 'session_alias');
      expect(command.projectDir, 'my_agent');
    });

    test('parses run command replay option', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'run',
        '.',
        '--replay',
        './input.json',
      ]);

      expect(command.type, AdkCommandType.run);
      expect(command.replayFilePath, './input.json');
      expect(command.resumeFilePath, isNull);
    });

    test('throws when --resume and --replay are used together', () {
      expect(
        () => parseAdkCliArgs(<String>[
          'run',
          '.',
          '--resume',
          './saved.session.json',
          '--replay',
          './input.json',
        ]),
        throwsA(isA<CliUsageError>()),
      );
    });

    test('throws when --message and --replay are used together', () {
      expect(
        () => parseAdkCliArgs(<String>[
          'run',
          '.',
          '--message',
          'hello',
          '--replay',
          './input.json',
        ]),
        throwsA(isA<CliUsageError>()),
      );
    });

    test('throws when run command is missing project directory', () {
      expect(
        () => parseAdkCliArgs(<String>['run', '--save_session']),
        throwsA(isA<CliUsageError>()),
      );
    });

    test('parses web command with default options', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>['web']);

      expect(command.type, AdkCommandType.web);
      expect(command.port, 8000);
      expect(command.host?.address, InternetAddress.loopbackIPv4.address);
    });

    test('parses api_server command as web alias', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'api_server',
        '--port',
        '8100',
      ]);

      expect(command.type, AdkCommandType.web);
      expect(command.port, 8100);
      expect(command.enableWebUi, isFalse);
    });

    test('parses api_server parity options including log level', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'api_server',
        '--auto_create_session',
        '--allow_origins',
        'https://example.com',
        '--verbosity=warning',
      ]);

      expect(command.enableWebUi, isFalse);
      expect(command.autoCreateSession, isTrue);
      expect(command.allowOrigins, <String>['https://example.com']);
      expect(command.logLevel, 'WARNING');
    });

    test('parses parity web options', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--allow_origins',
        'https://example.com,regex:https://.*\\.example\\.org',
        '--url_prefix',
        '/adk',
        '--session_service_uri',
        'memory://',
        '--artifact_service_uri',
        'memory://',
        '--memory_service_uri',
        'memory://',
        '--eval_storage_uri',
        'memory://',
        '--auto_create_session',
      ]);

      expect(command.allowOrigins, <String>[
        'https://example.com',
        'regex:https://.*\\.example\\.org',
      ]);
      expect(command.urlPrefix, '/adk');
      expect(command.sessionServiceUri, 'memory://');
      expect(command.artifactServiceUri, 'memory://');
      expect(command.memoryServiceUri, 'memory://');
      expect(command.evalStorageUri, 'memory://');
      expect(command.useLocalStorage, isTrue);
      expect(command.autoCreateSession, isTrue);
      expect(command.enableWebUi, isTrue);
    });

    test('parses web feature override options', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--enable_features=JSON_SCHEMA_FOR_FUNC_DECL',
        '--disable_features',
        'TOOL_CONFIG',
      ]);

      expect(command.enableFeatures, <String>['JSON_SCHEMA_FOR_FUNC_DECL']);
      expect(command.disableFeatures, <String>['TOOL_CONFIG']);
    });

    test(
      'parses web aliases for logo flags and no_use_local_storage and verbose',
      () {
        final ParsedAdkCommand command = parseAdkCliArgs(<String>[
          'web',
          '--logo-text',
          'ADK',
          '--logo-image-url=https://example.com/logo.png',
          '--no_use_local_storage',
          '--verbose',
        ]);

        expect(command.logoText, 'ADK');
        expect(command.logoImageUrl, 'https://example.com/logo.png');
        expect(command.useLocalStorage, isFalse);
        expect(command.logLevel, 'DEBUG');
      },
    );

    test('parses web log level options and normalizes value', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--verbosity=warning',
      ]);

      expect(command.logLevel, 'WARNING');
    });

    test('web explicit log level takes precedence over verbose flag', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--verbose',
        '--log_level',
        'error',
      ]);

      expect(command.logLevel, 'ERROR');
    });

    test('throws usage error for invalid web log level', () {
      expect(
        () => parseAdkCliArgs(<String>['web', '--log_level', 'trace']),
        throwsA(isA<CliUsageError>()),
      );
    });

    test('throws when web local storage flag is mixed with service URIs', () {
      expect(
        () => parseAdkCliArgs(<String>[
          'web',
          '--no_use_local_storage',
          '--session_service_uri',
          'memory://',
        ]),
        throwsA(isA<CliUsageError>()),
      );
    });

    test('parses deprecated web service URI flags and tracks usage', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--session_db_url',
        'sqlite:///tmp/session.db',
        '--artifact_storage_uri=memory://',
      ]);

      expect(command.sessionServiceUri, 'sqlite:///tmp/session.db');
      expect(command.artifactServiceUri, 'memory://');
      expect(command.usedDeprecatedSessionDbUrl, isTrue);
      expect(command.usedDeprecatedArtifactStorageUri, isTrue);
    });

    test('parses web trace/a2a/reload/extra plugin options', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--trace_to_cloud',
        '--otel_to_cloud',
        '--no-reload',
        '--reload_agents',
        '--a2a',
        '--extra_plugins',
        'logging_plugin,debug_logging_plugin',
        '--extra_plugins=reflect_retry_tool_plugin',
      ]);

      expect(command.traceToCloud, isTrue);
      expect(command.otelToCloud, isTrue);
      expect(command.reload, isFalse);
      expect(command.reloadAgents, isTrue);
      expect(command.a2a, isTrue);
      expect(command.extraPlugins, <String>[
        'logging_plugin',
        'debug_logging_plugin',
        'reflect_retry_tool_plugin',
      ]);
    });

    test('parses web command with explicit port', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--port',
        '9000',
      ]);

      expect(command.port, 9000);
      expect(command.projectDir, '.');
    });

    test('parses web command with --port=value syntax', () {
      final ParsedAdkCommand command = parseAdkCliArgs(<String>[
        'web',
        '--port=9100',
      ]);

      expect(command.port, 9100);
    });

    test('throws usage error for invalid port', () {
      expect(
        () => parseAdkCliArgs(<String>['web', '--port', 'bad']),
        throwsA(isA<CliUsageError>()),
      );
    });

    test('throws usage error for unknown command', () {
      expect(
        () => parseAdkCliArgs(<String>['unknown']),
        throwsA(isA<CliUsageError>()),
      );
    });

    test(
      'run command saves and resumes session snapshot in message mode',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_cli_snapshot_test_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        await createDevProject(projectDirPath: tempDir.path);

        final int saveExitCode = await runAdkCli(<String>[
          'run',
          tempDir.path,
          '--message',
          'hello',
          '--session-id',
          'snapshot_session',
          '--save_session',
        ]);
        expect(saveExitCode, 0);

        final File snapshot = File(
          '${tempDir.path}${Platform.pathSeparator}snapshot_session.session.json',
        );
        expect(await snapshot.exists(), isTrue);

        final int resumeExitCode = await runAdkCli(<String>[
          'run',
          tempDir.path,
          '--message',
          'resume hello',
          '--resume',
          snapshot.path,
        ]);
        expect(resumeExitCode, 0);
      },
    );

    test(
      'run command resolves dot project path from current directory',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_cli_run_dot_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
        final Directory originalCwd = Directory.current;
        addTearDown(() {
          Directory.current = originalCwd;
        });

        await createDevProject(projectDirPath: tempDir.path);
        Directory.current = tempDir;

        final _CapturedSink outCapture = _CapturedSink();
        final _CapturedSink errCapture = _CapturedSink();
        final int exitCode = await runAdkCli(
          <String>['run', '.', '--message', 'hello'],
          outSink: outCapture.sink,
          errSink: errCapture.sink,
        );
        final String stdoutText = await outCapture.closeAndRead();
        final String stderrText = await errCapture.closeAndRead();

        expect(exitCode, 0);
        expect(stdoutText, contains('stub response'));
        expect(stderrText, isEmpty);
      },
    );

    test('run command fails when project directory does not exist', () async {
      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();
      final String missingPath =
          '${Directory.systemTemp.path}${Platform.pathSeparator}'
          'adk_cli_missing_${DateTime.now().microsecondsSinceEpoch}';

      final int exitCode = await runAdkCli(
        <String>['run', missingPath],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 1);
      expect(stdoutText, isEmpty);
      expect(stderrText, contains('Project directory does not exist.'));
    });

    test('run command applies feature overrides from CLI options', () async {
      resetFeatureRegistryForTest();
      addTearDown(resetFeatureRegistryForTest);

      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();
      final String missingPath =
          '${Directory.systemTemp.path}${Platform.pathSeparator}'
          'adk_cli_missing_${DateTime.now().microsecondsSinceEpoch}';

      final int exitCode = await runAdkCli(
        <String>[
          'run',
          missingPath,
          '--enable_features',
          'JSON_SCHEMA_FOR_FUNC_DECL',
          '--disable_features',
          'JSON_SCHEMA_FOR_FUNC_DECL',
        ],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 1);
      expect(stdoutText, isEmpty);
      expect(stderrText, contains('Project directory does not exist.'));
      expect(getFeatureOverrides()[FeatureName.jsonSchemaForFuncDecl], isFalse);
    });

    test(
      'run command warns on unknown feature names from CLI options',
      () async {
        resetFeatureRegistryForTest();
        addTearDown(resetFeatureRegistryForTest);

        final _CapturedSink outCapture = _CapturedSink();
        final _CapturedSink errCapture = _CapturedSink();
        final String missingPath =
            '${Directory.systemTemp.path}${Platform.pathSeparator}'
            'adk_cli_missing_${DateTime.now().microsecondsSinceEpoch}';

        final int exitCode = await runAdkCli(
          <String>['run', missingPath, '--enable_features', 'UNKNOWN_FEATURE'],
          outSink: outCapture.sink,
          errSink: errCapture.sink,
        );

        final String stdoutText = await outCapture.closeAndRead();
        final String stderrText = await errCapture.closeAndRead();

        expect(exitCode, 1);
        expect(stdoutText, isEmpty);
        expect(
          stderrText,
          contains("WARNING: Unknown feature name 'UNKNOWN_FEATURE'."),
        );
        expect(stderrText, contains('Project directory does not exist.'));
        expect(getFeatureOverrides(), isEmpty);
      },
    );

    test('run command fails when no root agent is found', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_missing_agent_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final _CapturedSink outCapture = _CapturedSink();
      final _CapturedSink errCapture = _CapturedSink();

      final int exitCode = await runAdkCli(
        <String>['run', tempDir.path],
        outSink: outCapture.sink,
        errSink: errCapture.sink,
      );

      final String stdoutText = await outCapture.closeAndRead();
      final String stderrText = await errCapture.closeAndRead();

      expect(exitCode, 1);
      expect(stdoutText, isEmpty);
      expect(stderrText, contains('No root agent found for'));
    });

    test('run command replays state and queries from input file', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'adk_cli_replay_test_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      await createDevProject(projectDirPath: tempDir.path);
      final File replay = File(
        '${tempDir.path}${Platform.pathSeparator}replay_input.json',
      );
      await replay.writeAsString('''
{
  "state": {"foo": "bar"},
  "queries": ["hello", "What time is it in Seoul?"]
}
''');

      final int exitCode = await runAdkCli(<String>[
        'run',
        tempDir.path,
        '--replay',
        replay.path,
      ]);
      expect(exitCode, 0);
    });

    test('runs version and doctor/diag commands', () async {
      for (final String flag in const <String>[
        '--version',
        '-V',
        '-v',
        'version',
      ]) {
        final _CapturedSink versionOut = _CapturedSink();
        final _CapturedSink versionErr = _CapturedSink();
        final int versionExit = await runAdkCli(
          <String>[flag],
          outSink: versionOut.sink,
          errSink: versionErr.sink,
        );
        expect(versionExit, 0);
        expect(await versionOut.closeAndRead(), isNotEmpty);
        expect(await versionErr.closeAndRead(), isEmpty);
      }

      for (final String cmd in const <String>['doctor', 'diag']) {
        final _CapturedSink doctorOut = _CapturedSink();
        final _CapturedSink doctorErr = _CapturedSink();
        final int doctorExit = await runAdkCli(
          <String>[cmd],
          outSink: doctorOut.sink,
          errSink: doctorErr.sink,
        );
        expect(doctorExit, 0);
        final String doctorText = await doctorOut.closeAndRead();
        expect(doctorText, contains('ADK Dart CLI Environment Diagnostics'));
        expect(await doctorErr.closeAndRead(), isEmpty);
      }
    });

    test(
      'create command supports --model, --api_key, --project, --region, and --type=CONFIG/WORKFLOW',
      () async {
        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_cli_create_parity_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });

        final String configAgentDir =
            '${tempDir.path}${Platform.pathSeparator}config_agent';
        final int configExit = await runAdkCli(<String>[
          'create',
          configAgentDir,
          '--model',
          'gemini-2.5-pro',
          '--api_key',
          'test-api-key',
          '--type=CONFIG',
        ]);
        expect(configExit, 0);
        final File rootYaml = File(
          '$configAgentDir${Platform.pathSeparator}root_agent.yaml',
        );
        final File envFile = File('$configAgentDir${Platform.pathSeparator}.env');
        expect(await rootYaml.exists(), isTrue);
        expect(await rootYaml.readAsString(), contains('gemini-2.5-pro'));
        expect(await envFile.exists(), isTrue);
        final String envText = await envFile.readAsString();
        expect(envText, contains('GOOGLE_GENAI_USE_VERTEXAI=0'));
        expect(envText, contains('GOOGLE_API_KEY=test-api-key'));

        final String workflowAgentDir =
            '${tempDir.path}${Platform.pathSeparator}workflow_agent';
        final int workflowExit = await runAdkCli(<String>[
          'create',
          workflowAgentDir,
          '--project',
          'my-gcp-proj',
          '--region',
          'us-central1',
          '--type',
          'workflow',
        ]);
        expect(workflowExit, 0);
        expect(
          await File(
            '$workflowAgentDir${Platform.pathSeparator}root_agent.yaml',
          ).exists(),
          isTrue,
        );
        expect(
          await File(
            '$workflowAgentDir${Platform.pathSeparator}sub_agent_1.yaml',
          ).exists(),
          isTrue,
        );
        expect(
          await File(
            '$workflowAgentDir${Platform.pathSeparator}sub_agent_2.yaml',
          ).exists(),
          isTrue,
        );
        final String workflowEnv = await File(
          '$workflowAgentDir${Platform.pathSeparator}.env',
        ).readAsString();
        expect(workflowEnv, contains('GOOGLE_GENAI_USE_VERTEXAI=1'));
        expect(workflowEnv, contains('GOOGLE_CLOUD_PROJECT=my-gcp-proj'));
        expect(workflowEnv, contains('GOOGLE_CLOUD_LOCATION=us-central1'));
      },
    );

    test(
      'run command supports positional query, --timeout, --in_memory, --jsonl, --default_llm_model, and mutual-exclusivity rules',
      () async {
        final ParsedAdkCommand parsed = parseAdkCliArgs(<String>[
          'run',
          'my_agent',
          'What is the weather?',
          '--timeout=5m',
          '--in_memory',
          '--jsonl',
          '--default_llm_model',
          'gemini-2.5-flash',
          '--no-save_session',
          '-v',
        ]);
        expect(parsed.projectDir, 'my_agent');
        expect(parsed.message, 'What is the weather?');
        expect(parsed.timeout, 300);
        expect(parsed.inMemory, isTrue);
        expect(parsed.jsonl, isTrue);
        expect(parsed.defaultLlmModel, 'gemini-2.5-flash');
        expect(parsed.saveSession, isFalse);
        expect(parsed.logLevel, 'DEBUG');

        expect(
          () => parseAdkCliArgs(<String>[
            'run',
            'my_agent',
            'query1',
            '--message',
            'query2',
          ]),
          throwsA(isA<CliUsageError>()),
        );
        expect(
          () => parseAdkCliArgs(<String>[
            'run',
            'my_agent',
            '--in_memory',
            '--session_service_uri',
            'sqlite:///tmp/a.db',
          ]),
          throwsA(isA<CliUsageError>()),
        );
        expect(
          () => parseAdkCliArgs(<String>[
            'run',
            'my_agent',
            '--in_memory',
            '--save_session',
          ]),
          throwsA(isA<CliUsageError>()),
        );

        final Directory tempDir = await Directory.systemTemp.createTemp(
          'adk_cli_run_jsonl_',
        );
        addTearDown(() async {
          if (await tempDir.exists()) {
            await tempDir.delete(recursive: true);
          }
        });
        await createDevProject(projectDirPath: tempDir.path);

        final _CapturedSink outCapture = _CapturedSink();
        final _CapturedSink errCapture = _CapturedSink();
        final int exitCode = await runAdkCli(
          <String>[
            'run',
            tempDir.path,
            'hello from positional query',
            '--in_memory',
            '--jsonl',
            '--timeout',
            '30s',
          ],
          outSink: outCapture.sink,
          errSink: errCapture.sink,
        );
        final String stdoutText = await outCapture.closeAndRead();
        final String stderrText = await errCapture.closeAndRead();
        expect(exitCode, 0);
        expect(stderrText, isEmpty);
        final List<String> lines = stdoutText
            .split('\n')
            .map((String l) => l.trim())
            .where((String l) => l.isNotEmpty)
            .toList();
        expect(lines, isNotEmpty);
        final Map<String, Object?> eventJson =
            (jsonDecode(lines.last) as Map).cast<String, Object?>();
        expect(eventJson['author'], isNotNull);
        expect(eventJson['session_id'], isNotNull);
      },
    );

    test(
      'parses web and api_server parity options and validates express_mode and trigger OIDC',
      () {
        final ParsedAdkCommand webCmd = parseAdkCliArgs(<String>[
          'web',
          '--avatar_config',
          'root_agent=/avatar.png,helper:https://example.com/h.png',
          '--max_llm_calls=250',
          '--default_llm_model',
          'gemini-2.5-pro',
          '--trigger_sources',
          'pubsub,eventarc',
          '--trigger_oidc_audience',
          'https://service.example.com',
          '--trigger_oidc_service_accounts=sa1@proj.iam.gserviceaccount.com,sa2@proj.iam.gserviceaccount.com',
          '--gemini_enterprise_app_name',
          'projects/p/locations/l/collections/c/engines/e',
          '--express_mode',
          '--host',
          '0.0.0.0',
        ]);
        expect(webCmd.avatarConfig, <String, String>{
          'root_agent': '/avatar.png',
          'helper': 'https://example.com/h.png',
        });
        expect(webCmd.maxLlmCalls, 250);
        expect(webCmd.defaultLlmModel, 'gemini-2.5-pro');
        expect(webCmd.triggerOidcAudience, 'https://service.example.com');
        expect(webCmd.triggerOidcServiceAccounts, <String>[
          'sa1@proj.iam.gserviceaccount.com',
          'sa2@proj.iam.gserviceaccount.com',
        ]);
        expect(
          webCmd.geminiEnterpriseAppName,
          'projects/p/locations/l/collections/c/engines/e',
        );
        expect(webCmd.expressMode, isTrue);

        final ParsedAdkCommand apiWithUi = parseAdkCliArgs(<String>[
          'api_server',
          '--with_ui',
        ]);
        expect(apiWithUi.enableWebUi, isTrue);

        expect(
          () => parseAdkCliArgs(<String>['web', '--express_mode']),
          throwsA(isA<CliUsageError>()),
        );

        expect(
          () => parseAdkCliArgs(<String>[
            'web',
            '--host',
            '0.0.0.0',
            '--trigger_sources',
            'pubsub',
          ]),
          throwsA(isA<CliUsageError>()),
        );
      },
    );
  });
}
