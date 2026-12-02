import 'dart:io';

import 'package:adk/cli.dart';
import 'package:test/test.dart';

void main() {
  group('dart_agent_launcher', () {
    test('detectDartAgentExportSymbol detects app, rootAgent, and ignores comments', () {
      expect(
        detectDartAgentExportSymbol('''
// final Agent rootAgent = Agent(name: 'ignored');
/* final App app = ...; */
final Agent rootAgent = Agent(name: 'real');
'''),
        equals('rootAgent'),
      );

      expect(
        detectDartAgentExportSymbol('''
final Agent rootAgent = Agent(name: 'agent');
final App app = App(name: 'my_app', rootAgent: rootAgent);
'''),
        equals('app'),
      );

      expect(
        detectDartAgentExportSymbol('''
void main() {
  print('no top-level agent');
}
'''),
        isNull,
      );
    });

    test('discoverDartAgentTargets discovers single and multi-agent directories', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'dart_agent_discover_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final Directory singleDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}single_app',
      )..createSync();
      File(
        '${singleDir.path}${Platform.pathSeparator}agent.dart',
      ).writeAsStringSync("final Agent rootAgent = Agent(name: 'single');\n");

      final List<DartAgentTarget> singleTargets = discoverDartAgentTargets(
        singleDir.path,
      );
      expect(singleTargets, hasLength(1));
      expect(singleTargets.first.appName, equals('single_app'));
      expect(singleTargets.first.symbolName, equals('rootAgent'));

      final Directory multiRoot = Directory(
        '${tempDir.path}${Platform.pathSeparator}multi_root',
      )..createSync();
      final Directory appA = Directory(
        '${multiRoot.path}${Platform.pathSeparator}alpha',
      )..createSync();
      File(
        '${appA.path}${Platform.pathSeparator}agent.dart',
      ).writeAsStringSync("final App app = App(name: 'alpha', rootAgent: a);\n");
      final Directory appB = Directory(
        '${multiRoot.path}${Platform.pathSeparator}beta',
      )..createSync();
      File(
        '${appB.path}${Platform.pathSeparator}agent.dart',
      ).writeAsStringSync("final Agent rootAgent = Agent(name: 'beta');\n");
      final Directory hidden = Directory(
        '${multiRoot.path}${Platform.pathSeparator}.hidden',
      )..createSync();
      File(
        '${hidden.path}${Platform.pathSeparator}agent.dart',
      ).writeAsStringSync("final Agent rootAgent = Agent(name: 'hidden');\n");

      final List<DartAgentTarget> multiTargets = discoverDartAgentTargets(
        multiRoot.path,
      );
      expect(
        multiTargets.map((DartAgentTarget t) => t.appName).toList(),
        equals(<String>['alpha', 'beta']),
      );
      expect(
        multiTargets.map((DartAgentTarget t) => t.symbolName).toList(),
        equals(<String>['app', 'rootAgent']),
      );
    });

    test('buildDartAgentLauncherSource generates runnable factory map', () {
      final String src = buildDartAgentLauncherSource(<DartAgentTarget>[
        const DartAgentTarget(
          appName: 'weather_app',
          agentFilePath: '/tmp/weather_app/agent.dart',
          symbolName: 'rootAgent',
        ),
      ]);

      expect(src, contains("import 'package:adk/adk.dart';"));
      expect(src, contains("as agent_0;"));
      expect(src, contains('runAdkCliWithAgentFactories('));
      expect(
        src,
        contains('"weather_app": (String _, String __) => agent_0.rootAgent,'),
      );
    });

    test('tryLaunchDartAgentCli executes real agent.dart with FunctionTool reflection', () async {
      final File? pkgConfig = findPackageConfigWithAdk(Directory.current.path);
      expect(pkgConfig, isNotNull);

      final Directory tempDir = await Directory.systemTemp.createTemp(
        'dart_agent_bridge_e2e_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final Directory agentDir = Directory(
        '${tempDir.path}${Platform.pathSeparator}weather_bot',
      )..createSync();
      File('${agentDir.path}${Platform.pathSeparator}agent.dart').writeAsStringSync('''
import 'dart:convert';
import 'package:adk/adk.dart';

Map<String, Object?> getCityTemp({required String city}) {
  return <String, Object?>{'city': city, 'temp_c': 19};
}

class _BridgeStubLlm extends BaseLlm {
  _BridgeStubLlm() : super(model: 'bridge-stub');

  int _turn = 0;

  @override
  Stream<LlmResponse> generateContent(
    LlmRequest request, {
    bool stream = false,
  }) async* {
    _turn += 1;
    if (_turn == 1) {
      yield LlmResponse(
        content: Content(
          role: 'model',
          parts: <Part>[
            Part.fromFunctionCall(
              name: 'getCityTemp',
              args: <String, dynamic>{'city': 'Seoul'},
              id: 'call_1',
            ),
          ],
        ),
      );
      return;
    }
    final FunctionResponse? fr = request.contents.last.parts
        .where((Part p) => p.functionResponse != null)
        .map((Part p) => p.functionResponse!)
        .firstOrNull;
    yield LlmResponse(
      content: Content.modelText('BRIDGE_OK:\${jsonEncode(fr?.response)}'),
    );
  }
}

final Agent rootAgent = Agent(
  name: 'weather_bot',
  model: _BridgeStubLlm(),
  tools: <Object>[
    FunctionTool(func: getCityTemp, description: 'Get city temp.'),
  ],
);
''');

      final File outFile = File(
        '${tempDir.path}${Platform.pathSeparator}stdout.txt',
      );
      final File errFile = File(
        '${tempDir.path}${Platform.pathSeparator}stderr.txt',
      );
      final IOSink outSink = outFile.openWrite();
      final IOSink errSink = errFile.openWrite();

      final int? exitCode = await tryLaunchDartAgentCli(
        args: <String>[
          'run',
          '--in_memory',
          '--message',
          'check Seoul',
          agentDir.path,
        ],
        targetDirPath: agentDir.path,
        outSink: outSink,
        errSink: errSink,
        inheritStdio: false,
        packageConfigOverride: pkgConfig,
      );
      await outSink.close();
      await errSink.close();

      final String stdoutText = await outFile.readAsString();
      final String stderrText = await errFile.readAsString();
      expect(exitCode, equals(0), reason: 'stderr: $stderrText');
      expect(stdoutText, contains('BRIDGE_OK:{"city":"Seoul","temp_c":19}'));
    });
  });
}
