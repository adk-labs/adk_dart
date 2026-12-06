/// Discovery and subprocess execution bridge for Dart `agent.dart` files.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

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

/// Walks upward from [startDirPath] to locate the nearest
/// `.dart_tool/package_config.json` file.
File? findNearestPackageConfig(String startDirPath) {
  Directory current = Directory(startDirPath).absolute;
  while (true) {
    final File candidate = File(
      '${current.path}${Platform.pathSeparator}.dart_tool'
      '${Platform.pathSeparator}package_config.json',
    );
    if (candidate.existsSync()) {
      return candidate;
    }
    final Directory parent = current.parent;
    if (parent.path == current.path) {
      break;
    }
    current = parent;
  }
  return null;
}

/// Returns whether [packageConfigFile] declares a package named [packageName].
bool packageConfigContainsPackage(
  File packageConfigFile, {
  String packageName = 'adk',
}) {
  if (!packageConfigFile.existsSync()) {
    return false;
  }
  try {
    final Object? decoded = jsonDecode(packageConfigFile.readAsStringSync());
    if (decoded is Map<String, Object?>) {
      final Object? rawPackages = decoded['packages'];
      if (rawPackages is List) {
        return rawPackages.any(
          (Object? pkg) => pkg is Map && pkg['name'] == packageName,
        );
      }
    }
  } on Object {
    // Ignore malformed package_config.json files.
  }
  return false;
}

/// Walks upward from [startDirPath] to locate `.dart_tool/package_config.json`
/// containing the `adk` package.
File? findPackageConfigWithAdk(String startDirPath) {
  Directory current = Directory(startDirPath).absolute;
  while (true) {
    final File? candidate = findNearestPackageConfig(current.path);
    if (candidate == null) {
      return null;
    }
    if (packageConfigContainsPackage(candidate, packageName: 'adk')) {
      return candidate;
    }
    final Directory packageRoot = candidate.parent.parent;
    final Directory parent = packageRoot.parent;
    if (parent.path == packageRoot.path) {
      break;
    }
    current = parent;
  }
  return null;
}

/// Resolves the active CLI isolate's `package_config.json` when it contains
/// the `adk` package.
Future<File?> resolveCliPackageConfigWithAdk({
  Future<Uri?> Function()? isolatePackageConfigProvider,
}) async {
  final Uri? uri = await (isolatePackageConfigProvider != null
      ? isolatePackageConfigProvider()
      : Isolate.packageConfig);
  if (uri == null || uri.scheme != 'file') {
    return null;
  }
  final File candidate = File.fromUri(uri);
  if (!packageConfigContainsPackage(candidate, packageName: 'adk')) {
    return null;
  }
  return candidate;
}

/// Merges [primary] and [fallback] `package_config.json` files, keeping
/// [primary] package entries first and rewriting relative `rootUri` values to
/// absolute `file://` URIs so the merged file can live in a temporary directory.
String mergePackageConfigs({
  required File primary,
  required File fallback,
}) {
  final Map<String, Object?> primaryDecoded =
      jsonDecode(primary.readAsStringSync()) as Map<String, Object?>;
  final Map<String, Object?> fallbackDecoded =
      jsonDecode(fallback.readAsStringSync()) as Map<String, Object?>;

  final List<Map<String, Object?>> mergedPackages = <Map<String, Object?>>[];
  final Set<String> seenNames = <String>{};

  void addPackagesFrom(File sourceFile, Map<String, Object?> decoded) {
    final Object? rawPackages = decoded['packages'];
    if (rawPackages is! List) {
      return;
    }
    final Uri baseUri = sourceFile.parent.uri;
    for (final Object? rawPkg in rawPackages) {
      if (rawPkg is! Map) {
        continue;
      }
      final Object? nameObj = rawPkg['name'];
      if (nameObj is! String || !seenNames.add(nameObj)) {
        continue;
      }
      final Map<String, Object?> entry = <String, Object?>{};
      for (final MapEntry<Object?, Object?> kv in rawPkg.entries) {
        if (kv.key is String) {
          entry[kv.key as String] = kv.value;
        }
      }
      final Object? rawRootUri = entry['rootUri'];
      if (rawRootUri is String && rawRootUri.isNotEmpty) {
        entry['rootUri'] = baseUri.resolve(rawRootUri).toString();
      }
      mergedPackages.add(entry);
    }
  }

  addPackagesFrom(primary, primaryDecoded);
  addPackagesFrom(fallback, fallbackDecoded);

  final Map<String, Object?> result = <String, Object?>{
    'configVersion': primaryDecoded['configVersion'] ?? 2,
    'packages': mergedPackages,
  };
  return const JsonEncoder.withIndent('  ').convert(result);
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
  Future<Uri?> Function()? isolatePackageConfigProvider,
}) async {
  final Map<String, String> effectiveEnv = environment ?? Platform.environment;
  if (effectiveEnv[adkDartAgentBridgeActiveEnv] == '1') {
    return null;
  }

  final List<DartAgentTarget> targets = discoverDartAgentTargets(targetDirPath);
  if (targets.isEmpty) {
    return null;
  }

  final Directory bridgeTempDir = await Directory.systemTemp.createTemp(
    'adk_agent_bridge_',
  );

  try {
    File? packageConfig =
        packageConfigOverride ??
        findPackageConfigWithAdk(targetDirPath) ??
        findPackageConfigWithAdk(Directory.current.path);

    if (packageConfig == null) {
      final File? cliPackageConfig = await resolveCliPackageConfigWithAdk(
        isolatePackageConfigProvider: isolatePackageConfigProvider,
      );
      if (cliPackageConfig != null) {
        final File? targetProjectConfig =
            findNearestPackageConfig(targetDirPath) ??
            findNearestPackageConfig(Directory.current.path);
        if (targetProjectConfig != null &&
            targetProjectConfig.path != cliPackageConfig.path) {
          final File mergedConfigFile = File(
            '${bridgeTempDir.path}${Platform.pathSeparator}'
            'package_config.json',
          );
          await mergedConfigFile.writeAsString(
            mergePackageConfigs(
              primary: targetProjectConfig,
              fallback: cliPackageConfig,
            ),
          );
          packageConfig = mergedConfigFile;
        } else {
          packageConfig = cliPackageConfig;
        }
      }
    }

    if (packageConfig == null) {
      (errSink ?? stderr).writeln(
        'Warning: Found Dart agent target(s) under "$targetDirPath", '
        'but could not locate a package_config.json with package:adk. '
        'Skipping Dart agent bridge.',
      );
      return null;
    }

    final File launcherFile = File(
      '${bridgeTempDir.path}${Platform.pathSeparator}'
      'adk_agent_bridge_${DateTime.now().microsecondsSinceEpoch}_$pid.dart',
    );
    await launcherFile.writeAsString(buildDartAgentLauncherSource(targets));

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
    if (await bridgeTempDir.exists()) {
      await bridgeTempDir.delete(recursive: true);
    }
  }
}
