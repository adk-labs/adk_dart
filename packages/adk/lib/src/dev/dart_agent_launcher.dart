/// Discovery and subprocess execution bridge for Dart `agent.dart` files.
library;

import 'dart:convert';
import 'dart:io';

import 'project.dart' show projectDirName;

/// Environment flag set in bridged child processes to prevent recursion.
const String adkDartAgentBridgeActiveEnv = 'ADK_DART_AGENT_BRIDGE_ACTIVE';

/// One discovered Dart agent entrypoint exporting `app` or `rootAgent`.
class DartAgentTarget {
  /// Creates a discovered Dart agent target.
  const DartAgentTarget({
    required this.appName,
    required this.agentFilePath,
    required this.symbolName,
  });

  /// Logical application/folder name used for CLI routing.
  final String appName;

  /// Absolute filesystem path to `agent.dart`.
  final String agentFilePath;

  /// Top-level exported Dart symbol (`'app'` or `'rootAgent'`).
  final String symbolName;
}

/// Detects whether [source] declares a top-level `app` or `rootAgent` symbol.
///
/// Prefers `'app'` when both are present, or returns `null` when neither is
/// declared at top level.
String? detectDartAgentExportSymbol(String source) {
  final String stripped = _stripDartComments(source);
  final RegExp appPattern = RegExp(
    r'^(?:final|const|var|App)\b[^\n;]*?\bapp\s*(?:=|;|$)|^App\s+get\s+app\b',
    multiLine: true,
  );
  if (appPattern.hasMatch(stripped)) {
    return 'app';
  }
  final RegExp rootAgentPattern = RegExp(
    r'^(?:final|const|var|BaseAgent|LlmAgent|Agent|SequentialAgent|ParallelAgent|LoopAgent|Workflow)\b[^\n;]*?\brootAgent\s*(?:=|;|$)|^(?:BaseAgent|LlmAgent|Agent|SequentialAgent|ParallelAgent|LoopAgent|Workflow)\s+get\s+rootAgent\b',
    multiLine: true,
  );
  if (rootAgentPattern.hasMatch(stripped)) {
    return 'rootAgent';
  }
  return null;
}

String _stripDartComments(String source) {
  final String withoutBlock = source.replaceAll(
    RegExp(r'/\*[\s\S]*?\*/'),
    ' ',
  );
  return withoutBlock.replaceAll(RegExp(r'//[^\n]*'), '');
}

/// Discovers runnable `agent.dart` targets under [targetDirPath].
///
/// Checks [targetDirPath] directly as a single-agent directory first; otherwise
/// scans immediate non-hidden subdirectories for `<subdir>/agent.dart`.
List<DartAgentTarget> discoverDartAgentTargets(String targetDirPath) {
  final Directory dir = Directory(targetDirPath).absolute;
  if (!dir.existsSync()) {
    return const <DartAgentTarget>[];
  }

  final File directAgentFile = File(
    '${dir.path}${Platform.pathSeparator}agent.dart',
  );
  if (directAgentFile.existsSync()) {
    final String? symbol = detectDartAgentExportSymbol(
      directAgentFile.readAsStringSync(),
    );
    if (symbol != null) {
      return <DartAgentTarget>[
        DartAgentTarget(
          appName: projectDirName(dir.path),
          agentFilePath: directAgentFile.absolute.path,
          symbolName: symbol,
        ),
      ];
    }
    return const <DartAgentTarget>[];
  }

  final List<DartAgentTarget> targets = <DartAgentTarget>[];
  for (final FileSystemEntity entity in dir.listSync(followLinks: false)) {
    if (entity is! Directory) {
      continue;
    }
    final String name = projectDirName(entity.path);
    if (name.isEmpty || name.startsWith('.') || name == '__pycache__') {
      continue;
    }
    final File subAgentFile = File(
      '${entity.path}${Platform.pathSeparator}agent.dart',
    );
    if (!subAgentFile.existsSync()) {
      continue;
    }
    final String? symbol = detectDartAgentExportSymbol(
      subAgentFile.readAsStringSync(),
    );
    if (symbol != null) {
      targets.add(
        DartAgentTarget(
          appName: name,
          agentFilePath: subAgentFile.absolute.path,
          symbolName: symbol,
        ),
      );
    }
  }
  targets.sort(
    (DartAgentTarget a, DartAgentTarget b) => a.appName.compareTo(b.appName),
  );
  return targets;
}

/// Walks upward from [startDirPath] to locate `.dart_tool/package_config.json`
/// containing the `adk` package.
File? findPackageConfigWithAdk(String startDirPath) {
  Directory current = Directory(startDirPath).absolute;
  while (true) {
    final File candidate = File(
      '${current.path}${Platform.pathSeparator}.dart_tool'
      '${Platform.pathSeparator}package_config.json',
    );
    if (candidate.existsSync()) {
      try {
        final Object? decoded = jsonDecode(candidate.readAsStringSync());
        if (decoded is Map<String, Object?>) {
          final Object? rawPackages = decoded['packages'];
          if (rawPackages is List) {
            final bool hasAdk = rawPackages.any(
              (Object? pkg) => pkg is Map && pkg['name'] == 'adk',
            );
            if (hasAdk) {
              return candidate;
            }
          }
        }
      } on Object {
        // Ignore malformed package_config.json files while walking upward.
      }
    }
    final Directory parent = current.parent;
    if (parent.path == current.path) {
      break;
    }
    current = parent;
  }
  return null;
}

/// Builds a temporary Dart launcher script wiring [targets] into
/// `runAdkCliWithAgentFactories`.
String buildDartAgentLauncherSource(List<DartAgentTarget> targets) {
  final StringBuffer buf = StringBuffer()
    ..writeln("import 'dart:io';")
    ..writeln("import 'package:adk/adk.dart';");
  for (int i = 0; i < targets.length; i += 1) {
    final String uriLiteral = jsonEncode(
      Uri.file(targets[i].agentFilePath).toString(),
    );
    buf.writeln('import $uriLiteral as agent_$i;');
  }
  buf
    ..writeln()
    ..writeln('Future<void> main(List<String> args) async {')
    ..writeln('  final int code = await runAdkCliWithAgentFactories(')
    ..writeln('    args,')
    ..writeln('    agentFactories: <String, AgentFactory>{');
  for (int i = 0; i < targets.length; i += 1) {
    final DartAgentTarget target = targets[i];
    final String appNameLiteral = jsonEncode(target.appName);
    buf.writeln(
      '      $appNameLiteral: (String _, String __) => agent_$i.${target.symbolName},',
    );
  }
  buf
    ..writeln('    },')
    ..writeln('  );')
    ..writeln('  exit(code);')
    ..writeln('}');
  return buf.toString();
}

/// Launches a bridged `dart run` subprocess for `agent.dart` targets discovered
/// under [targetDirPath], or returns `null` when bridging does not apply.
Future<int?> tryLaunchDartAgentCli({
  required List<String> args,
  required String targetDirPath,
  IOSink? outSink,
  IOSink? errSink,
  Map<String, String>? environment,
  bool inheritStdio = true,
  File? packageConfigOverride,
}) async {
  final Map<String, String> effectiveEnv = environment ?? Platform.environment;
  if (effectiveEnv[adkDartAgentBridgeActiveEnv] == '1') {
    return null;
  }

  final List<DartAgentTarget> targets = discoverDartAgentTargets(targetDirPath);
  if (targets.isEmpty) {
    return null;
  }

  final File? packageConfig =
      packageConfigOverride ??
      findPackageConfigWithAdk(targetDirPath) ??
      findPackageConfigWithAdk(Directory.current.path);
  if (packageConfig == null) {
    return null;
  }

  final Directory dartToolDir = packageConfig.parent;
  final File launcherFile = File(
    '${dartToolDir.path}${Platform.pathSeparator}'
    'adk_agent_bridge_${DateTime.now().microsecondsSinceEpoch}_$pid.dart',
  );
  await launcherFile.writeAsString(buildDartAgentLauncherSource(targets));

  try {
    final Map<String, String> childEnv = <String, String>{
      ...effectiveEnv,
      adkDartAgentBridgeActiveEnv: '1',
    };
    final Process process = await Process.start(
      Platform.resolvedExecutable,
      <String>[
        'run',
        '--packages=${packageConfig.path}',
        launcherFile.path,
        ...args,
      ],
      workingDirectory: Directory.current.path,
      environment: childEnv,
      mode: inheritStdio ? ProcessStartMode.inheritStdio : ProcessStartMode.normal,
    );
    if (!inheritStdio) {
      final Future<void> outForward = process.stdout.forEach(
        (List<int> chunk) => (outSink ?? stdout).add(chunk),
      );
      final Future<void> errForward = process.stderr.forEach(
        (List<int> chunk) => (errSink ?? stderr).add(chunk),
      );
      final int exitCode = await process.exitCode;
      await Future.wait(<Future<void>>[outForward, errForward]);
      return exitCode;
    }
    return await process.exitCode;
  } finally {
    if (await launcherFile.exists()) {
      await launcherFile.delete();
    }
  }
}
