import 'dart:io';

const List<String> _supportedMermaidDirectives = <String>[
  'flowchart ',
  'graph ',
  'sequenceDiagram',
  'stateDiagram',
  'classDiagram',
  'erDiagram',
  'xychart-beta',
];

final RegExp _asciiDiagramPattern = RegExp(
  r'(\+---|[┌┐└┘├┤┬┴┼─│▼▲►◄])',
);

final RegExp _markdownLinkPattern = RegExp(r'\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)');

void main() {
  final Set<String> files = <String>{
    ..._listMatchingFiles('.', (String p) => p == 'AGENTS.md'),
    ..._listMatchingFiles('.', (String p) => RegExp(r'^README[^/]*\.md$').hasMatch(p)),
    ..._listMatchingFiles('docs/architecture', (String p) => p.endsWith('.md')),
    ..._listMatchingFiles('docs/knowledge', (String p) => p.endsWith('.md')),
    ..._listMatchingFiles(
      'packages',
      (String p) => RegExp(r'^packages/[^/]+/README[^/]*\.md$').hasMatch(p),
    ),
    ..._listMatchingFiles(
      'packages/flutter_adk/docs',
      (String p) => p.endsWith('.md'),
    ),
    ..._listMatchingFiles(
      '.agents/skills',
      (String p) => p.endsWith('.md'),
      recursive: true,
    ),
  };

  final List<String> sortedFiles = files.toList()..sort();
  final List<String> errors = <String>[];
  int mermaidBlockCount = 0;

  for (final String path in sortedFiles) {
    final String content = File(path).readAsStringSync();
    final List<String> lines = content.split('\n');
    final bool checkRelativeLinks =
        path == 'AGENTS.md' || path.startsWith('.agents/skills/');

    bool inFence = false;
    String fenceLang = '';
    int fenceStartLine = 0;
    final List<String> fenceBody = <String>[];

    for (int i = 0; i < lines.length; i += 1) {
      final int lineNo = i + 1;
      final String line = lines[i];
      final String trimmed = line.trimLeft();

      if (trimmed.startsWith('```')) {
        if (!inFence) {
          inFence = true;
          fenceLang = trimmed.substring(3).trim();
          fenceStartLine = lineNo;
          fenceBody.clear();
        } else {
          if (fenceLang == 'mermaid') {
            mermaidBlockCount += 1;
            _validateMermaidBlock(path, fenceStartLine, fenceBody, errors);
          } else if (fenceLang.isEmpty ||
              fenceLang == 'text' ||
              fenceLang == 'ascii' ||
              fenceLang == 'plaintext') {
            _validateNoAsciiDiagram(path, fenceStartLine, fenceLang, fenceBody, errors);
          }
          inFence = false;
          fenceLang = '';
          fenceBody.clear();
        }
        continue;
      }

      if (inFence) {
        fenceBody.add(line);
        continue;
      }

      if (checkRelativeLinks) {
        _validateRelativeLinks(path, lineNo, line, errors);
      }
    }

    if (inFence) {
      errors.add(
        '$path:$fenceStartLine: unclosed code fence (```$fenceLang).',
      );
    }
  }

  if (errors.isNotEmpty) {
    stderr.writeln('Docs & Mermaid check failed (${errors.length} issue(s)):');
    for (final String error in errors) {
      stderr.writeln('  - $error');
    }
    exit(1);
  }

  stdout.writeln(
    'Docs & Mermaid check passed. '
    '(${sortedFiles.length} files checked, $mermaidBlockCount Mermaid blocks verified.)',
  );
}

void _validateMermaidBlock(
  String path,
  int startLine,
  List<String> body,
  List<String> errors,
) {
  String? directive;
  for (final String rawLine in body) {
    final String line = rawLine.trim();
    if (line.isEmpty || line.startsWith('%%')) {
      continue;
    }
    directive = line;
    break;
  }

  if (directive == null) {
    errors.add('$path:$startLine: empty Mermaid diagram block.');
    return;
  }

  final bool supported = _supportedMermaidDirectives.any(
    (String prefix) => directive!.startsWith(prefix),
  );
  if (!supported) {
    errors.add(
      '$path:$startLine: unsupported Mermaid directive "$directive". '
      'Expected one of: ${_supportedMermaidDirectives.join(', ')}.',
    );
  }
}

void _validateNoAsciiDiagram(
  String path,
  int startLine,
  String lang,
  List<String> body,
  List<String> errors,
) {
  final String joined = body.join('\n');
  if (_asciiDiagramPattern.hasMatch(joined)) {
    final String label = lang.isEmpty ? 'plain' : lang;
    errors.add(
      '$path:$startLine: ASCII box/diagram detected in ```$label block; '
      'convert to Mermaid.',
    );
  }
}

void _validateRelativeLinks(
  String path,
  int lineNo,
  String line,
  List<String> errors,
) {
  final String withoutInlineCode = line.replaceAll(RegExp(r'`[^`]*`'), '');
  final Directory parentDir = File(path).parent;

  for (final Match match in _markdownLinkPattern.allMatches(withoutInlineCode)) {
    final String rawTarget = match.group(1)!.trim();
    if (rawTarget.isEmpty ||
        rawTarget.startsWith('#') ||
        rawTarget.startsWith('http://') ||
        rawTarget.startsWith('https://') ||
        rawTarget.startsWith('mailto:') ||
        rawTarget.startsWith('file://')) {
      continue;
    }

    final int hashIdx = rawTarget.indexOf('#');
    final int queryIdx = rawTarget.indexOf('?');
    int cutIdx = rawTarget.length;
    if (hashIdx >= 0 && hashIdx < cutIdx) {
      cutIdx = hashIdx;
    }
    if (queryIdx >= 0 && queryIdx < cutIdx) {
      cutIdx = queryIdx;
    }
    final String targetPath = Uri.decodeFull(rawTarget.substring(0, cutIdx));
    if (targetPath.isEmpty) {
      continue;
    }

    final String resolved = _normalizePath('${parentDir.path}/$targetPath');
    final bool exists =
        File(resolved).existsSync() || Directory(resolved).existsSync();
    if (!exists) {
      errors.add(
        '$path:$lineNo: broken relative link "$rawTarget" (resolved: $resolved).',
      );
    }
  }
}

String _normalizePath(String raw) {
  final List<String> parts = raw.split('/');
  final List<String> stack = <String>[];
  for (final String part in parts) {
    if (part.isEmpty || part == '.') {
      continue;
    }
    if (part == '..') {
      if (stack.isNotEmpty) {
        stack.removeLast();
      }
      continue;
    }
    stack.add(part);
  }
  return stack.join('/');
}

List<String> _listMatchingFiles(
  String dirPath,
  bool Function(String relativePath) predicate, {
  bool recursive = false,
}) {
  final Directory dir = Directory(dirPath);
  if (!dir.existsSync()) {
    return const <String>[];
  }
  final List<String> results = <String>[];
  for (final FileSystemEntity entity in dir.listSync(
    recursive: recursive,
    followLinks: false,
  )) {
    if (entity is! File) {
      continue;
    }
    String normalized = entity.path.replaceAll('\\', '/');
    if (normalized.startsWith('./')) {
      normalized = normalized.substring(2);
    }
    if (predicate(normalized)) {
      results.add(normalized);
    }
  }
  return results;
}
