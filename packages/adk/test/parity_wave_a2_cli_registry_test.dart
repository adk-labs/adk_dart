import 'dart:convert';
import 'dart:io';

import 'package:adk/cli.dart';
import 'package:adk_dart/adk_dart.dart';
import 'package:test/test.dart';

class _FakeTaskStore extends InMemoryA2aTaskStore {}

void main() {
  group('Wave A2 CLI, ServiceRegistry, agent_test_runner & Dart Dockerfile parity', () {
    test('excludedEventFields includes all 14 volatile fields', () {
      expect(
        excludedEventFields,
        containsAll(<String>[
          'id',
          'timestamp',
          'start_time',
          'end_time',
          'invocation_id',
          'model_version',
          'finish_reason',
          'usage_metadata',
          'avg_logprobs',
          'cache_metadata',
          'logprobs_result',
          'citation_metadata',
          'interaction_id',
          'turn_complete',
        ]),
      );
    });

    test('ServiceRegistry supports sqlite memory service, DB task stores, and YAML task_store', () {
      resetServiceRegistryForTest();
      final ServiceRegistry registry = getServiceRegistry();
      expect(
        registry.createMemoryService('sqlite:///:memory:'),
        isA<SqliteMemoryService>(),
      );
      expect(
        registry.createMemoryService('sqlite:///'),
        isA<InMemoryMemoryService>(),
      );
      expect(
        registry.createTaskStoreService('sqlite:///tmp/tasks.db'),
        isA<BoundedA2aTaskStore>(),
      );
      expect(
        registry.createTaskStoreService('postgresql://localhost/db'),
        isA<BoundedA2aTaskStore>(),
      );
      expect(
        registry.createTaskStoreService('mysql://localhost/db'),
        isA<BoundedA2aTaskStore>(),
      );

      registerServiceClassFactory('test.CustomTaskStore', (
        String uri, {
        Map<String, Object?>? kwargs,
      }) {
        return _FakeTaskStore();
      });
      final Directory temp = Directory.systemTemp.createTempSync(
        'adk_wave_a2_yaml_',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      File('${temp.path}${Platform.pathSeparator}services.yaml')
          .writeAsStringSync('''
services:
  - scheme: customts
    type: task_store
    class: test.CustomTaskStore
''');
      loadServicesModule(temp.path);
      expect(
        registry.createTaskStoreService('customts://store'),
        isA<_FakeTaskStore>(),
      );
    });

    test('renderDockerfile emits multi-stage Dart Dockerfile when runtime is dart', () {
      final String dockerfile = renderDockerfile(
        appName: 'my_dart_agent',
        port: 8080,
        runtime: 'dart',
        cmdArgs: <String>['dart', 'run', 'adk', 'api_server', '--port', '8080'],
      );
      expect(dockerfile, contains('FROM dart:stable AS build'));
      expect(dockerfile, contains('RUN dart pub get'));
      expect(dockerfile, contains('EXPOSE 8080'));
      expect(dockerfile, isNot(contains('pip install google-adk')));
    });

    test('eval_set generate_eval_cases accepts --user_simulation_config_file', () async {
      final Directory temp = Directory.systemTemp.createTempSync(
        'adk_wave_a2_gen_',
      );
      addTearDown(() => temp.deleteSync(recursive: true));
      final Directory agentDir = Directory(
        '${temp.path}${Platform.pathSeparator}demo_agent',
      )..createSync();
      File('${agentDir.path}${Platform.pathSeparator}root_agent.yaml')
          .writeAsStringSync('''
name: demo_agent
description: Demo agent
instruction: Help users
model: gemini-2.5-flash
''');
      final File simConfig = File(
        '${temp.path}${Platform.pathSeparator}sim.json',
      )..writeAsStringSync(
        jsonEncode(<String, Object?>{
          'count': 2,
          'generation_instruction': 'Test order cancellations',
        }),
      );
      final File outFile = File(
        '${temp.path}${Platform.pathSeparator}cli_out.txt',
      );
      final IOSink outSink = outFile.openWrite();
      final int code = await runAdkCli(
        <String>[
          'eval_set',
          'generate_eval_cases',
          agentDir.path,
          'sim_set',
          '--user_simulation_config_file',
          simConfig.path,
        ],
        outSink: outSink,
      );
      await outSink.close();
      expect(code, 0);
      expect(
        outFile.readAsStringSync(),
        contains("added to eval set 'sim_set'"),
      );
    });
  });
}
