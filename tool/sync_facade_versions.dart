import 'dart:io';

void main() {
  final File rootPubspec = File('pubspec.yaml');
  if (!rootPubspec.existsSync()) {
    _fail('Missing root pubspec.yaml');
  }

  String rootText = rootPubspec.readAsStringSync();
  final String rootVersion = _extractScalar(
    rootText,
    'version',
    'pubspec.yaml',
  );
  final String caretConstraint = '^${_stripBuildMetadata(rootVersion)}';

  // 1. Update packages/adk_mcp/pubspec.yaml version
  _updateFile(
    'packages/adk_mcp/pubspec.yaml',
    (String text) => _replaceScalar(
      text,
      'version',
      rootVersion,
      'packages/adk_mcp/pubspec.yaml',
    ),
  );

  // 2. Update root pubspec.yaml adk_mcp dependency
  rootText = _replaceDependency(
    rootText,
    'adk_mcp',
    caretConstraint,
    'pubspec.yaml',
  );
  rootPubspec.writeAsStringSync(rootText);

  // 3. Update downstream packages version and adk_dart dependency
  for (final String path in const <String>[
    'packages/adk/pubspec.yaml',
    'packages/adk_litertlm/pubspec.yaml',
    'packages/flutter_adk/pubspec.yaml',
  ]) {
    _updateFile(path, (String text) {
      String updated = _replaceScalar(text, 'version', rootVersion, path);
      updated = _replaceDependency(updated, 'adk_dart', caretConstraint, path);
      return updated;
    });
  }

  // 4. Update version.dart constants in root and packages/adk
  for (final String path in const <String>[
    'lib/src/version.dart',
    'packages/adk/lib/src/version.dart',
  ]) {
    _updateFile(
      path,
      (String text) =>
          _replaceDartStringConst(text, 'adkPackageVersion', rootVersion, path),
    );
  }

  stdout.writeln(
    'Synchronized all 5 packages and version.dart constants to '
    '$rootVersion (internal deps: $caretConstraint).',
  );
}

void _updateFile(String path, String Function(String) transform) {
  final File file = File(path);
  if (!file.existsSync()) {
    _fail('Missing file: $path');
  }
  file.writeAsStringSync(transform(file.readAsStringSync()));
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

String _replaceScalar(String text, String key, String value, String path) {
  final RegExp exp = RegExp('^($key\\s*:\\s*)([^\\n#]+)', multiLine: true);
  if (!exp.hasMatch(text)) {
    _fail('Missing `$key` in $path.');
  }
  return text.replaceFirstMapped(
    exp,
    (Match match) => '${match.group(1)}$value',
  );
}

String _replaceDependency(
  String text,
  String dependencyName,
  String version,
  String path,
) {
  final RegExp exp = RegExp(
    '^([ \\t]*$dependencyName\\s*:\\s*)([^\\n#]+)',
    multiLine: true,
  );
  if (!exp.hasMatch(text)) {
    _fail('Missing dependency `$dependencyName` in $path.');
  }
  return text.replaceFirstMapped(
    exp,
    (Match match) => '${match.group(1)}$version',
  );
}

String _replaceDartStringConst(
  String text,
  String name,
  String value,
  String path,
) {
  final RegExp exp = RegExp(
    '(const\\s+String\\s+$name\\s*=\\s*)[\'"][^\'"]+[\'"](\\s*;)',
  );
  if (!exp.hasMatch(text)) {
    _fail('Missing `const String $name` in $path.');
  }
  return text.replaceFirstMapped(
    exp,
    (Match match) => "${match.group(1)}'$value'${match.group(2)}",
  );
}

Never _fail(String message) {
  stderr.writeln('Sync failed: $message');
  exit(1);
}
