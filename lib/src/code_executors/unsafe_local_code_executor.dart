/// Local process-based code executor (unsafe for untrusted code).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../agents/invocation_context.dart';
import 'base_code_executor.dart';
import 'code_execution_utils.dart';

const Duration _killDrainGracePeriod = Duration(seconds: 5);

/// Executes code locally via shell, Python, Dart, or Node processes.
class UnsafeLocalCodeExecutor extends BaseCodeExecutor {
  /// Creates an unsafe local code executor.
  UnsafeLocalCodeExecutor({
    this.defaultTimeout,
    super.timeoutSeconds = 300,
    this.executable = 'python3',
    this.dartCommandPath,
    this.pythonCommandPath = 'python3',
    this.nodeCommandPath = 'node',
    this.shellCommandPath,
    bool stateful = false,
    bool optimizeDataFile = false,
    super.errorRetryAttempts = 2,
    super.codeBlockDelimiters,
    super.executionResultDelimiters,
  }) : super(stateful: stateful, optimizeDataFile: optimizeDataFile) {
    if (stateful) {
      throw ArgumentError(
        'Cannot set `stateful=true` in UnsafeLocalCodeExecutor.',
      );
    }
    if (optimizeDataFile) {
      throw ArgumentError(
        'Cannot set `optimizeDataFile=true` in UnsafeLocalCodeExecutor.',
      );
    }
  }

  /// Optional explicit execution timeout override.
  final Duration? defaultTimeout;

  Duration? get _effectiveTimeout {
    if (defaultTimeout != null) {
      return defaultTimeout;
    }
    if (timeoutSeconds != null) {
      return Duration(seconds: timeoutSeconds!);
    }
    return null;
  }

  /// Program or runtime executable to run (e.g. `'python3'`, `'dart'`, `'node'`).
  final String executable;

  /// Custom path to Dart executable.
  ///
  /// Defaults to [Platform.resolvedExecutable].
  final String? dartCommandPath;

  /// Custom path to Python executable.
  ///
  /// Defaults to `'python3'`.
  final String pythonCommandPath;

  /// Custom path to Node.js executable.
  ///
  /// Defaults to `'node'`.
  final String nodeCommandPath;

  /// Custom path to shell executable.
  ///
  /// Defaults to `cmd.exe` on Windows and `/bin/sh` on Unix.
  final String? shellCommandPath;

  /// Executes a raw command using the local shell.
  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    final String shell = shellCommandPath ?? _shellProgram();
    final Process process = await Process.start(
      shell,
      _shellArgs(request.command),
      workingDirectory: request.workingDirectory,
      environment: request.environment,
      runInShell: false,
    );

    if (request.stdin != null) {
      process.stdin.write(request.stdin);
      await process.stdin.close();
    }

    final Future<String> stdoutFuture = process.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();
    final Future<String> stderrFuture = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .join();

    final Duration? timeout = request.timeout ?? _effectiveTimeout;
    bool timedOut = false;

    late int exitCode;
    try {
      exitCode = timeout == null
          ? await process.exitCode
          : await process.exitCode.timeout(timeout);
    } on TimeoutException {
      timedOut = true;
      if (!Platform.isWindows) {
        try {
          Process.runSync('kill', <String>['-9', '-${process.pid}']);
        } catch (_) {}
      }
      process.kill(ProcessSignal.sigkill);
      exitCode = -1;
    }

    final String out = await _drainStream(stdoutFuture, timedOut: timedOut);
    String err = await _drainStream(stderrFuture, timedOut: timedOut);

    if (timedOut) {
      final int secs = timeout?.inSeconds ?? 0;
      final String note = 'Code execution timed out after $secs seconds.';
      err = err.isNotEmpty ? '$err\n$note' : note;
    } else if (exitCode == 0) {
      err = '';
    } else if (err.isEmpty) {
      err = 'Code execution exited with status $exitCode.';
    }

    return CodeExecutionResult(
      exitCode: exitCode,
      stdout: out,
      stderr: err,
      timedOut: timedOut,
    );
  }

  /// Executes code in an isolated temporary directory.
  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) async {
    final List<({String relativePath, List<int> bytes})> stagedFiles =
        <({String relativePath, List<int> bytes})>[];
    for (final CodeExecutionFile file in codeExecutionInput.inputFiles) {
      final String sanitized = _sanitizeRelativeFilePath(file.name);
      stagedFiles.add((
        relativePath: sanitized,
        bytes: _fileContentToBytes(file.content),
      ));
    }

    final Directory tempDirectory = await Directory.systemTemp.createTemp(
      'adk_code_exec_',
    );

    try {
      for (final ({String relativePath, List<int> bytes}) file in stagedFiles) {
        final File output = File(
          '${tempDirectory.path}${Platform.pathSeparator}'
          '${file.relativePath.replaceAll('/', Platform.pathSeparator)}',
        );
        await output.parent.create(recursive: true);
        await output.writeAsBytes(file.bytes);
      }

      final Process process;
      if (executable == 'dart') {
        final File entryFile = File('${tempDirectory.path}/main.dart');
        await entryFile.writeAsString(codeExecutionInput.code);
        process = await Process.start(
          dartCommandPath ?? Platform.resolvedExecutable,
          <String>['run', 'main.dart'],
          workingDirectory: tempDirectory.path,
          runInShell: false,
        );
      } else if (executable == 'node') {
        final File entryFile = File('${tempDirectory.path}/main.js');
        await entryFile.writeAsString(codeExecutionInput.code);
        process = await Process.start(
          nodeCommandPath,
          <String>['main.js'],
          workingDirectory: tempDirectory.path,
          runInShell: false,
        );
      } else {
        process = await Process.start(
          pythonCommandPath.isNotEmpty ? pythonCommandPath : executable,
          <String>['-c', codeExecutionInput.code],
          workingDirectory: tempDirectory.path,
          runInShell: false,
        );
      }

      final Future<String> stdoutFuture = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final Future<String> stderrFuture = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();

      final Duration? timeout = _effectiveTimeout;
      bool timedOut = false;
      late int exitCode;
      try {
        exitCode = timeout == null
            ? await process.exitCode
            : await process.exitCode.timeout(timeout);
      } on TimeoutException {
        timedOut = true;
        process.kill(ProcessSignal.sigkill);
        exitCode = -1;
      }

      final String out = await _drainStream(stdoutFuture, timedOut: timedOut);
      String err = await _drainStream(stderrFuture, timedOut: timedOut);

      if (timedOut) {
        final int secs = timeout?.inSeconds ?? 0;
        final String note = 'Code execution timed out after $secs seconds.';
        err = err.isNotEmpty ? '$err\n$note' : note;
      } else if (exitCode == 0) {
        err = '';
      } else if (err.isEmpty) {
        err = 'Code execution exited with status $exitCode.';
      }

      return CodeExecutionResult(
        exitCode: exitCode,
        stdout: out,
        stderr: err,
        timedOut: timedOut,
      );
    } catch (error) {
      return CodeExecutionResult(exitCode: -1, stderr: '$error');
    } finally {
      await tempDirectory.delete(recursive: true);
    }
  }
}

Future<String> _drainStream(
  Future<String> future, {
  required bool timedOut,
}) async {
  if (!timedOut) {
    return future;
  }
  try {
    return await future.timeout(_killDrainGracePeriod);
  } on TimeoutException {
    return '';
  }
}

String _sanitizeRelativeFilePath(String rawName) {
  final String normalized = rawName.replaceAll('\\', '/').trim();
  if (normalized.isEmpty ||
      normalized.contains('\u0000') ||
      normalized.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:([/\\]|$)').hasMatch(normalized)) {
    throw ArgumentError('Invalid input file name: "$rawName".');
  }
  final List<String> segments = normalized.split('/');
  for (final String segment in segments) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw ArgumentError('Invalid input file name: "$rawName".');
    }
  }
  return segments.join('/');
}

String _shellProgram() => Platform.isWindows ? 'cmd.exe' : '/bin/sh';

List<String> _shellArgs(String command) {
  if (Platform.isWindows) {
    return <String>['/C', command];
  }
  return <String>['-lc', command];
}

List<int> _fileContentToBytes(Object content) {
  if (content is List<int>) {
    return content;
  }
  if (content is String) {
    try {
      final List<int> decoded = base64Decode(content);
      if (base64Encode(decoded) == content) {
        return decoded;
      }
    } catch (_) {
      // Keep original text when base64 decoding fails.
    }
    return utf8.encode(content);
  }
  return utf8.encode('$content');
}
