/// Local filesystem-backed execution environment.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../agents/context.dart';
import 'base_environment.dart';

const int _streamChunkSize = 64 * 1024;
const Duration _killDrainGracePeriod = Duration(seconds: 5);

/// Local environment that executes commands and accesses files on disk.
///
/// When [workingDirectory] (or [workingDir]) is not specified, a temporary
/// directory is created on [initialize] and removed on [close].
class LocalEnvironment extends BaseEnvironment {
  /// Creates a local environment optionally rooted at [workingDirectory] (or [workingDir]).
  LocalEnvironment({
    Directory? workingDirectory,
    Directory? workingDir,
    Map<String, String>? envVars,
  }) : _workingDir = (workingDir ?? workingDirectory)?.absolute,
       envVars = envVars == null
           ? null
           : Map<String, String>.unmodifiable(envVars);

  /// Extra environment variables merged into the subprocess environment.
  final Map<String, String>? envVars;

  Directory? _workingDir;
  bool _autoCreated = false;

  @override
  Directory? get workingDir => _workingDir;

  @override
  Future<void> initialize({Context? ctx}) async {
    if (_workingDir == null) {
      final Directory created = await Directory.systemTemp.createTemp(
        'adk_workspace_',
      );
      _workingDir = created.absolute;
      _autoCreated = true;
    } else if (!await _workingDir!.exists()) {
      await _workingDir!.create(recursive: true);
    }
    isInitialized = true;
  }

  @override
  Future<void> close() async {
    if (_autoCreated && _workingDir != null) {
      final Directory dir = _workingDir!;
      _workingDir = null;
      _autoCreated = false;
      try {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } on FileSystemException {
        // Ignore cleanup errors, matching upstream shutil.rmtree(..., ignore_errors=True).
      }
    }
    isInitialized = false;
  }

  @override
  Future<EnvironmentExecutionResult> execute(
    String command, {
    Duration? timeout,
    Context? ctx,
  }) async {
    final Directory dir = _requireWorkingDir();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final String shell = Platform.isWindows ? 'cmd' : '/bin/sh';
    final List<String> shellArgs = Platform.isWindows
        ? <String>['/C', command]
        : <String>['-c', command];

    final Process process = await Process.start(
      shell,
      shellArgs,
      workingDirectory: dir.path,
      environment: envVars,
    );
    final Future<String> stdoutFuture = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final Future<String> stderrFuture = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();

    try {
      final int exitCode = timeout == null
          ? await process.exitCode
          : await process.exitCode.timeout(timeout);
      return EnvironmentExecutionResult(
        exitCode: exitCode,
        stdout: await stdoutFuture,
        stderr: await stderrFuture,
      );
    } on TimeoutException {
      if (!Platform.isWindows) {
        try {
          Process.runSync('kill', <String>['-9', '-${process.pid}']);
        } catch (_) {}
      }
      process.kill(ProcessSignal.sigkill);
      final String out = await stdoutFuture.timeout(
        _killDrainGracePeriod,
        onTimeout: () => '',
      );
      final String err = await stderrFuture.timeout(
        _killDrainGracePeriod,
        onTimeout: () => '',
      );
      return EnvironmentExecutionResult(
        exitCode: -1,
        stdout: out,
        stderr: err,
        timedOut: true,
      );
    }
  }

  @override
  Future<List<int>> readFile(Object path, {Context? ctx}) async {
    return _resolveFile(path).readAsBytes();
  }

  @override
  Stream<List<int>> readFileStream(Object path, {Context? ctx}) async* {
    final File file = _resolveFile(path);
    final RandomAccessFile raf = await file.open(mode: FileMode.read);
    try {
      while (true) {
        final Uint8List chunk = await raf.read(_streamChunkSize);
        if (chunk.isEmpty) {
          break;
        }
        yield chunk;
      }
    } finally {
      await raf.close();
    }
  }

  @override
  Future<void> writeFile(Object path, Object content, {Context? ctx}) async {
    _requireWorkingDir();
    final Uint8List data = encodeWriteFileContent(content);
    final File file = _resolveFile(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(data, flush: true);
  }

  Directory _requireWorkingDir() {
    final Directory? dir = _workingDir;
    if (dir == null) {
      throw StateError('`working_dir` is not set. Call initialize() first.');
    }
    return dir;
  }

  File _resolveFile(Object path) {
    final Directory dir = _requireWorkingDir();
    final String input = _stringifyPath(path).trim();
    if (input.isEmpty) {
      throw ArgumentError('Path is required.');
    }

    final String rootRealPath = dir.existsSync()
        ? dir.resolveSymbolicLinksSync()
        : dir.absolute.path;
    final Uri rootUri = Directory(rootRealPath).uri;
    final String normalizedInput = input.replaceAll('\\', '/');
    final Uri candidateUri = _looksLikeAbsolutePath(input)
        ? Uri.file(input)
        : rootUri.resolve(normalizedInput);
    final String candidatePath = File.fromUri(candidateUri).absolute.path;
    final String resolvedPath = _resolveRealPath(candidatePath);

    final String rootPrefix = rootRealPath.endsWith(Platform.pathSeparator)
        ? rootRealPath
        : '$rootRealPath${Platform.pathSeparator}';
    if (resolvedPath != rootRealPath && !resolvedPath.startsWith(rootPrefix)) {
      throw FileSystemException(
        'Path escapes working directory.',
        input,
      );
    }

    return File(resolvedPath);
  }

  String _resolveRealPath(String path) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(
      path,
      followLinks: false,
    );
    if (type != FileSystemEntityType.notFound) {
      return File(path).resolveSymbolicLinksSync();
    }

    final List<String> trailing = <String>[];
    final String leaf = _baseName(path);
    if (leaf.isNotEmpty) {
      trailing.add(leaf);
    }
    Directory current = File(path).parent;
    while (true) {
      final String currentPath = current.path;
      if (current.existsSync()) {
        final String resolvedBase = current.resolveSymbolicLinksSync();
        if (trailing.isEmpty) {
          return resolvedBase;
        }
        return <String>[
          resolvedBase,
          ...trailing.reversed,
        ].join(Platform.pathSeparator);
      }
      final Directory parent = current.parent;
      if (parent.path == currentPath) {
        return path;
      }
      final String segment = _baseName(currentPath);
      if (segment.isNotEmpty) {
        trailing.add(segment);
      }
      current = parent;
    }
  }

  String _baseName(String path) {
    final String sep = Platform.pathSeparator;
    final String trimmed = path.endsWith(sep) && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    final int idx = trimmed.lastIndexOf(sep);
    if (idx < 0) {
      return trimmed;
    }
    return trimmed.substring(idx + 1);
  }

  bool _looksLikeAbsolutePath(String path) {
    return path.startsWith(Platform.pathSeparator) ||
        RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);
  }

  String _stringifyPath(Object path) {
    if (path is String) {
      return path;
    }
    if (path is Uri) {
      if (!path.hasScheme || path.scheme == 'file') {
        return File.fromUri(path).path;
      }
      return path.toString();
    }
    if (path is FileSystemEntity) {
      return path.path;
    }
    return '$path';
  }
}
