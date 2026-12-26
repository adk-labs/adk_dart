import 'dart:io';

const List<String> _allSkills = <String>[
  'adk-dart-setup',
  'adk-dart-agent-builder',
  'adk-dart-architecture',
  'adk-dart-debug',
  'flutter-adk-ui-builder',
];

const Map<String, String> _skillMirrors = <String, String>{
  'adk-dart-setup': 'skills/adk-dart-setup',
  'adk-dart-agent-builder': 'skills/adk-dart-agent-builder',
  'adk-dart-architecture': 'skills/adk-dart-architecture',
  'adk-dart-debug': 'skills/adk-dart-debug',
  'flutter-adk-ui-builder': 'packages/flutter_adk/skills/flutter-adk-ui-builder',
};

void main() {
  final String rootText = _readRequired('pubspec.yaml');
  final String mcpText = _readRequired('packages/adk_mcp/pubspec.yaml');
  final String adkText = _readRequired('packages/adk/pubspec.yaml');
  final String litertText = _readRequired('packages/adk_litertlm/pubspec.yaml');
  final String flutterText = _readRequired('packages/flutter_adk/pubspec.yaml');

  _expectPackageName(rootText, 'adk_dart', 'pubspec.yaml');
  _expectPackageName(mcpText, 'adk_mcp', 'packages/adk_mcp/pubspec.yaml');
  _expectPackageName(adkText, 'adk', 'packages/adk/pubspec.yaml');
  _expectPackageName(
    litertText,
    'adk_litertlm',
    'packages/adk_litertlm/pubspec.yaml',
  );
  _expectPackageName(
    flutterText,
    'flutter_adk',
    'packages/flutter_adk/pubspec.yaml',
  );

  final String rootVersion = _extractScalar(rootText, 'version', 'pubspec.yaml');
  final String mcpVersion = _extractScalar(
    mcpText,
    'version',
    'packages/adk_mcp/pubspec.yaml',
  );
  final String adkVersion = _extractScalar(
    adkText,
    'version',
    'packages/adk/pubspec.yaml',
  );
  final String litertVersion = _extractScalar(
    litertText,
    'version',
    'packages/adk_litertlm/pubspec.yaml',
  );
  final String flutterVersion = _extractScalar(
    flutterText,
    'version',
    'packages/flutter_adk/pubspec.yaml',
  );

  _expectVersionMatch('packages/adk_mcp', mcpVersion, rootVersion);
  _expectVersionMatch('packages/adk', adkVersion, rootVersion);
  _expectVersionMatch('packages/adk_litertlm', litertVersion, rootVersion);
  _expectVersionMatch(
    'packages/flutter_adk',
    flutterVersion,
    rootVersion,
    allowBuildMetadata: true,
  );

  final String rootVersionConst = _extractDartStringConst(
    _readRequired('lib/src/version.dart'),
    'adkPackageVersion',
    'lib/src/version.dart',
  );
  final String adkVersionConst = _extractDartStringConst(
    _readRequired('packages/adk/lib/src/version.dart'),
    'adkPackageVersion',
    'packages/adk/lib/src/version.dart',
  );
  if (rootVersionConst != rootVersion) {
    _fail(
      'lib/src/version.dart adkPackageVersion=$rootVersionConst does not match '
      'pubspec.yaml version=$rootVersion. '
      'Run `dart run tool/sync_facade_versions.dart`.',
    );
  }
  if (adkVersionConst != rootVersion) {
    _fail(
      'packages/adk/lib/src/version.dart adkPackageVersion=$adkVersionConst '
      'does not match pubspec.yaml version=$rootVersion. '
      'Run `dart run tool/sync_facade_versions.dart`.',
    );
  }

  final String rootMcpDep = _extractDependencyVersion(
    rootText,
    'adk_mcp',
    'pubspec.yaml',
  );
  final String adkDartDep = _extractDependencyVersion(
    adkText,
    'adk_dart',
    'packages/adk/pubspec.yaml',
  );
  final String litertDartDep = _extractDependencyVersion(
    litertText,
    'adk_dart',
    'packages/adk_litertlm/pubspec.yaml',
  );
  final String flutterDartDep = _extractDependencyVersion(
    flutterText,
    'adk_dart',
    'packages/flutter_adk/pubspec.yaml',
  );

  _expectDependencyCompatible(
    'pubspec.yaml',
    'adk_mcp',
    rootMcpDep,
    rootVersion,
  );
  _expectDependencyCompatible(
    'packages/adk/pubspec.yaml',
    'adk_dart',
    adkDartDep,
    rootVersion,
  );
  _expectDependencyCompatible(
    'packages/adk_litertlm/pubspec.yaml',
    'adk_dart',
    litertDartDep,
    rootVersion,
  );
  _expectDependencyCompatible(
    'packages/flutter_adk/pubspec.yaml',
    'adk_dart',
    flutterDartDep,
    rootVersion,
  );

  _checkFacadeExports();
  _checkSkillMirrors();

  stdout.writeln('Package sync check passed.');
  stdout.writeln('root: adk_dart@$rootVersion -> adk_mcp:$rootMcpDep');
  stdout.writeln('adk_mcp: adk_mcp@$mcpVersion');
  stdout.writeln('adk: adk@$adkVersion -> adk_dart:$adkDartDep');
  stdout.writeln(
    'adk_litertlm: adk_litertlm@$litertVersion -> adk_dart:$litertDartDep',
  );
  stdout.writeln(
    'flutter_adk: flutter_adk@$flutterVersion -> adk_dart:$flutterDartDep',
  );
  stdout.writeln(
    'version.dart: root=$rootVersionConst, packages/adk=$adkVersionConst',
  );
  stdout.writeln('skills: ${_allSkills.length} mirrors in sync.');
}

void _checkFacadeExports() {
  final String adkLib = _readRequired('packages/adk/lib/adk.dart');
  if (!adkLib.contains("export 'package:adk_dart/adk_dart.dart'") ||
      !adkLib.contains("export 'cli.dart'")) {
    _fail(
      'packages/adk/lib/adk.dart must export package:adk_dart/adk_dart.dart '
      'and cli.dart.',
    );
  }

  final String adkCli = _readRequired('packages/adk/lib/cli.dart');
  if (!adkCli.contains("export 'src/dev/cli.dart'") ||
      !adkCli.contains("export 'src/cli/cli_tools_click.dart'")) {
    _fail(
      'packages/adk/lib/cli.dart must export src/dev/cli.dart and '
      'src/cli/cli_tools_click.dart.',
    );
  }

  final String flutterLib = _readRequired(
    'packages/flutter_adk/lib/flutter_adk.dart',
  );
  if (!flutterLib.contains("export 'package:adk_dart/adk_core.dart'")) {
    _fail(
      'packages/flutter_adk/lib/flutter_adk.dart must export '
      'package:adk_dart/adk_core.dart.',
    );
  }
}

void _checkSkillMirrors() {
  for (final String skill in _allSkills) {
    final File claudeSkill = File('.claude/skills/$skill/SKILL.md');
    if (!claudeSkill.existsSync()) {
      _fail(
        'Missing .claude/skills/$skill/SKILL.md (expected symlink to '
        '.agents/skills).',
      );
    }
  }

  for (final MapEntry<String, String> entry in _skillMirrors.entries) {
    final String sourcePath = '.agents/skills/${entry.key}';
    final String mirrorPath = entry.value;
    final Directory sourceDir = Directory(sourcePath);
    final Directory mirrorDir = Directory(mirrorPath);

    if (!sourceDir.existsSync()) {
      _fail('Missing source skill directory: $sourcePath');
    }
    if (!mirrorDir.existsSync()) {
      _fail('Missing mirror skill directory: $mirrorPath');
    }

    final Map<String, List<int>> sourceFiles = _readDirBytes(sourceDir);
    final Map<String, List<int>> mirrorFiles = _readDirBytes(mirrorDir);

    final Set<String> sourceKeys = sourceFiles.keys.toSet();
    final Set<String> mirrorKeys = mirrorFiles.keys.toSet();
    if (!_setsEqual(sourceKeys, mirrorKeys)) {
      final List<String> missingInMirror =
          (sourceKeys.difference(mirrorKeys).toList()..sort());
      final List<String> extraInMirror =
          (mirrorKeys.difference(sourceKeys).toList()..sort());
      _fail(
        'Skill mirror file mismatch for ${entry.key} ($sourcePath vs $mirrorPath). '
        'Missing: $missingInMirror, Extra: $extraInMirror.',
      );
    }

    for (final String rel in sourceKeys) {
      if (!_bytesEqual(sourceFiles[rel]!, mirrorFiles[rel]!)) {
        _fail(
          'Skill mirror content drift: $mirrorPath/$rel differs from '
          '$sourcePath/$rel.',
        );
      }
    }
  }
}

Map<String, List<int>> _readDirBytes(Directory dir) {
  final Map<String, List<int>> result = <String, List<int>>{};
  final String prefix = dir.path.endsWith('/') ? dir.path : '${dir.path}/';
  for (final FileSystemEntity entity in dir.listSync(recursive: true)) {
    if (entity is File && !entity.path.endsWith('.DS_Store')) {
      final String rel = entity.path.substring(prefix.length);
      result[rel] = entity.readAsBytesSync();
    }
  }
  return result;
}

bool _setsEqual<T>(Set<T> a, Set<T> b) {
  return a.length == b.length && a.containsAll(b);
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) {
    return false;
  }
  for (int i = 0; i < a.length; i += 1) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

String _readRequired(String path) {
  final File file = File(path);
  if (!file.existsSync()) {
    _fail('Missing required file: $path');
  }
  return file.readAsStringSync();
}

void _expectPackageName(String pubspecText, String expected, String path) {
  final String actual = _extractScalar(pubspecText, 'name', path);
  if (actual != expected) {
    _fail('Package name in $path must be $expected. Found: $actual');
  }
}

void _expectVersionMatch(
  String packagePath,
  String actual,
  String rootVersion, {
  bool allowBuildMetadata = false,
}) {
  final bool matches = allowBuildMetadata
      ? _stripBuildMetadata(actual) == _stripBuildMetadata(rootVersion)
      : actual == rootVersion;
  if (!matches) {
    _fail(
      'Version mismatch: root=$rootVersion $packagePath=$actual. '
      'Run `dart run tool/sync_facade_versions.dart`.',
    );
  }
}

void _expectDependencyCompatible(
  String path,
  String dependencyName,
  String actualConstraint,
  String rootVersion,
) {
  final String normalized = actualConstraint.replaceAll(' ', '');
  final String stripped = _stripBuildMetadata(rootVersion);
  final bool compatible =
      normalized == rootVersion ||
      normalized == '^$rootVersion' ||
      normalized == '^$stripped';
  if (!compatible) {
    _fail(
      'Dependency mismatch: $path depends on $dependencyName:$actualConstraint '
      'but root version is $rootVersion. '
      'Allowed: exact root version or ^$stripped.',
    );
  }
}

String _stripBuildMetadata(String version) {
  final int index = version.indexOf('+');
  return index < 0 ? version : version.substring(0, index);
}

String _extractScalar(String text, String key, String path) {
  final RegExp exp = RegExp('^$key\\s*:\\s*([^\\n#]+)', multiLine: true);
  final Match? match = exp.firstMatch(text);
  if (match == null) {
    _fail('Missing `$key` in $path.');
  }
  return match.group(1)!.trim();
}

String _extractDartStringConst(String text, String name, String path) {
  final RegExp exp = RegExp(
    'const\\s+String\\s+$name\\s*=\\s*[\'"]([^\'"]+)[\'"]\\s*;',
  );
  final Match? match = exp.firstMatch(text);
  if (match == null) {
    _fail('Missing `const String $name` in $path.');
  }
  return match.group(1)!.trim();
}

String _extractDependencyVersion(
  String text,
  String dependencyName,
  String path,
) {
  final RegExp depsSection = RegExp(
    r'^dependencies:\s*\n((?:^[ \t]+.*\n?)*)',
    multiLine: true,
  );
  final Match? section = depsSection.firstMatch(text);
  if (section == null) {
    _fail('Missing `dependencies:` section in $path.');
  }
  final String depsBody = section.group(1)!;
  final RegExp depLine = RegExp(
    '^\\s*$dependencyName\\s*:\\s*([^\\n#]+)',
    multiLine: true,
  );
  final Match? dep = depLine.firstMatch(depsBody);
  if (dep == null) {
    _fail('Missing dependency `$dependencyName` in $path.');
  }
  return dep.group(1)!.trim();
}

Never _fail(String message) {
  stderr.writeln('Sync check failed: $message');
  exit(1);
}
