/// Container-based code execution implementations.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../agents/invocation_context.dart';
import 'base_code_executor.dart';
import 'code_execution_utils.dart';

/// Default image tag used by [ContainerCodeExecutor].
const String defaultContainerImageTag = 'adk-code-executor:latest';

/// Exit code reported by the container-side timeout supervisor.
const int _timeoutExitCode = 124;

/// Container-side process-group timeout supervisor script.
const String _timeoutWrapper = '''
import os, signal, sys

_timeout = int(sys.argv[1])
_source = sys.argv[2]
del sys.argv[1:]

_pid = os.fork()
if _pid == 0:
  try:
    os.setpgid(0, 0)
  except OSError:
    pass
  exec(compile(_source, '<adk_code>', 'exec'), {'__name__': '__main__'})
else:

  def _sweep_group():
    try:
      os.killpg(_pid, signal.SIGKILL)
    except OSError:
      pass

  def _expire(_signum, _frame):
    _sweep_group()
    try:
      os.kill(_pid, signal.SIGKILL)
    except OSError:
      pass
    os._exit($_timeoutExitCode)

  try:
    os.setpgid(_pid, _pid)
  except OSError:
    pass
  signal.signal(signal.SIGALRM, _expire)
  signal.alarm(_timeout)
  _status = os.waitpid(_pid, 0)[1]
  signal.alarm(0)
  _sweep_group()
  os._exit(
      128 + os.WTERMSIG(_status)
      if os.WIFSIGNALED(_status)
      else os.WEXITSTATUS(_status)
  )
''';

/// Result of executing a command inside a container runtime.
class DockerExecResult {
  /// Creates a container exec result.
  DockerExecResult({
    required this.exitCode,
    this.stdout = '',
    this.stderr = '',
  });

  /// Command exit code.
  final int exitCode;

  /// Captured stdout.
  final String stdout;

  /// Captured stderr.
  final String stderr;
}

/// Runtime abstraction for container lifecycle and exec operations.
abstract class ContainerRuntimeClient {
  /// Builds an image from [dockerPath] tagged as [imageTag].
  Future<void> buildImage({
    required String dockerPath,
    required String imageTag,
  });

  /// Starts a container and returns its container ID.
  Future<String> startContainer({
    required String imageTag,
    bool networkEnabled = false,
  });

  /// Executes [command] inside [containerId].
  Future<DockerExecResult> exec({
    required String containerId,
    required List<String> command,
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    List<int>? stdinBytes,
  });

  /// Stops [containerId].
  Future<void> stopContainer({required String containerId});

  /// Returns whether runtime tooling is available.
  Future<bool> isAvailable();
}

/// Process runner signature used by [ProcessContainerRuntimeClient].
typedef DockerProcessRunner =
    Future<ProcessResult> Function(String executable, List<String> arguments);

/// Docker CLI-backed container runtime client.
class ProcessContainerRuntimeClient implements ContainerRuntimeClient {
  /// Creates a process-based container runtime client.
  ProcessContainerRuntimeClient({
    this.dockerBinary = 'docker',
    this.host,
    DockerProcessRunner? processRunner,
  }) : _customProcessRunner = processRunner,
       _processRunner =
           processRunner ??
           ((String executable, List<String> arguments) {
             return Process.run(executable, arguments);
           });

  /// Docker CLI binary used for runtime commands.
  final String dockerBinary;

  /// Optional Docker host passed as `-H`.
  final String? host;
  final DockerProcessRunner? _customProcessRunner;
  final DockerProcessRunner _processRunner;

  List<String> _withHost(List<String> args) {
    final String? hostValue = host;
    if (hostValue == null || hostValue.trim().isEmpty) {
      return List<String>.from(args);
    }
    return <String>['-H', hostValue, ...args];
  }

  @override
  Future<void> buildImage({
    required String dockerPath,
    required String imageTag,
  }) async {
    final List<String> args = _withHost(<String>[
      'build',
      '-t',
      imageTag,
      dockerPath,
    ]);
    final ProcessResult result = await _processRunner(dockerBinary, args);
    if (result.exitCode != 0) {
      throw ProcessException(
        dockerBinary,
        args,
        '${result.stderr}'.trim(),
        result.exitCode,
      );
    }
  }

  @override
  Future<String> startContainer({
    required String imageTag,
    bool networkEnabled = false,
  }) async {
    final List<String> args = _withHost(<String>[
      'run',
      '-d',
      '--rm',
      '-t',
      if (!networkEnabled) '--network=none',
      '--cap-drop=ALL',
      '--security-opt=no-new-privileges',
      imageTag,
      'tail',
      '-f',
      '/dev/null',
    ]);
    final ProcessResult result = await _processRunner(dockerBinary, args);
    if (result.exitCode != 0) {
      throw ProcessException(
        dockerBinary,
        args,
        '${result.stderr}'.trim(),
        result.exitCode,
      );
    }

    final String containerId = '${result.stdout}'.trim();
    if (containerId.isEmpty) {
      throw StateError('Container started but no container ID was returned.');
    }
    return containerId;
  }

  @override
  Future<DockerExecResult> exec({
    required String containerId,
    required List<String> command,
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    List<int>? stdinBytes,
  }) async {
    final List<String> args = _withHost(<String>[
      'exec',
      if (stdinBytes != null) '-i',
    ]);
    if (workingDirectory != null && workingDirectory.isNotEmpty) {
      args
        ..add('-w')
        ..add(workingDirectory);
    }
    if (environment != null) {
      environment.forEach((String key, String value) {
        args
          ..add('-e')
          ..add('$key=$value');
      });
    }
    args
      ..add(containerId)
      ..addAll(command);

    if (stdinBytes != null && _customProcessRunner == null) {
      final Process process = await Process.start(dockerBinary, args);
      process.stdin.add(stdinBytes);
      await process.stdin.close();
      final Future<String> stdoutFuture = process.stdout
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final Future<String> stderrFuture = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final int exitCode = timeout == null
          ? await process.exitCode
          : await process.exitCode.timeout(timeout);
      return DockerExecResult(
        exitCode: exitCode,
        stdout: await stdoutFuture,
        stderr: await stderrFuture,
      );
    }

    final Future<ProcessResult> runFuture = _processRunner(dockerBinary, args);
    final ProcessResult result = timeout == null
        ? await runFuture
        : await runFuture.timeout(timeout);

    return DockerExecResult(
      exitCode: result.exitCode,
      stdout: '${result.stdout}',
      stderr: '${result.stderr}',
    );
  }

  @override
  Future<void> stopContainer({required String containerId}) async {
    await _processRunner(
      dockerBinary,
      _withHost(<String>['stop', containerId]),
    );
  }

  @override
  Future<bool> isAvailable() async {
    try {
      final ProcessResult probe = await _processRunner(
        dockerBinary,
        _withHost(<String>['--version']),
      );
      return probe.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}

/// Default input directory inside the container for staged input files.
const String defaultContainerInputDir = '/tmp/inputs';

/// Default output directory inside the container for execution working directory.
const String defaultContainerOutputDir = '/tmp/outputs';

/// Maximum total byte size (100 MiB) of collected output files.
const int maxContainerOutputTotalBytes = 100 * 1024 * 1024;

/// Container-backed code executor that runs snippets in Docker.
class ContainerCodeExecutor extends BaseCodeExecutor {
  /// Creates a container-backed code executor.
  ContainerCodeExecutor({
    this.baseUrl,
    String? image,
    this.dockerPath,
    this.networkEnabled = false,
    this.inputDir = defaultContainerInputDir,
    this.outputDir = defaultContainerOutputDir,
    int timeoutSeconds = 300,
    bool stateful = false,
    bool optimizeDataFile = false,
    super.errorRetryAttempts = 2,
    super.codeBlockDelimiters,
    super.executionResultDelimiters,
    ContainerRuntimeClient? runtimeClient,
  }) : image = image ?? defaultContainerImageTag,
       _runtimeClient =
           runtimeClient ?? ProcessContainerRuntimeClient(host: baseUrl),
       super(
         stateful: stateful,
         optimizeDataFile: optimizeDataFile,
         timeoutSeconds: timeoutSeconds,
       ) {
    if ((image == null || image.trim().isEmpty) &&
        (dockerPath == null || dockerPath!.trim().isEmpty)) {
      throw ArgumentError(
        'Either image or dockerPath must be set for ContainerCodeExecutor.',
      );
    }
    if (timeoutSeconds <= 0) {
      throw ArgumentError.value(
        timeoutSeconds,
        'timeoutSeconds',
        'Must be greater than 0.',
      );
    }
    if (stateful) {
      throw ArgumentError(
        'Cannot set `stateful=true` in ContainerCodeExecutor.',
      );
    }
    if (optimizeDataFile) {
      throw ArgumentError(
        'Cannot set `optimizeDataFile=true` in ContainerCodeExecutor.',
      );
    }
    final String normInput = _normalizePosixPath(inputDir);
    final String normOutput = _normalizePosixPath(outputDir);
    if (_pathsOverlapOrNested(normInput, normOutput)) {
      throw ArgumentError(
        'inputDir and outputDir must not be the same or nested in each other.',
      );
    }
  }

  /// Optional Docker host URL passed to the runtime client.
  final String? baseUrl;

  /// Docker image tag used for code execution.
  final String image;

  /// Optional Docker build context path for custom images.
  final String? dockerPath;

  /// Whether to start the container with networking enabled.
  final bool networkEnabled;

  /// Container directory where input files are staged before execution.
  final String inputDir;

  /// Container working directory where code executes and output files are collected.
  final String outputDir;
  final ContainerRuntimeClient _runtimeClient;

  String? _containerId;
  bool _imageBuilt = false;
  Future<void> _executionLock = Future<void>.value();

  Future<T> _withExecutionLock<T>(Future<T> Function() action) {
    final Completer<void> next = Completer<void>();
    final Future<void> prev = _executionLock;
    _executionLock = next.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!next.isCompleted) {
        next.complete();
      }
    });
  }

  Future<void> _ensureContainerReady() async {
    if (_containerId != null && _containerId!.isNotEmpty) {
      return;
    }

    final bool dockerAvailable = await _runtimeClient.isAvailable();
    if (!dockerAvailable) {
      throw ProcessException(
        'docker',
        const <String>['--version'],
        'Docker is not available in this runtime.',
        127,
      );
    }

    if (!_imageBuilt && dockerPath != null && dockerPath!.trim().isNotEmpty) {
      final Directory dockerDirectory = Directory(dockerPath!);
      if (!await dockerDirectory.exists()) {
        throw FileSystemException(
          'Invalid Docker path: $dockerPath',
          dockerPath,
        );
      }
      await _runtimeClient.buildImage(dockerPath: dockerPath!, imageTag: image);
      _imageBuilt = true;
    }

    _containerId = await _runtimeClient.startContainer(
      imageTag: image,
      networkEnabled: networkEnabled,
    );
    final DockerExecResult verify = await _runtimeClient.exec(
      containerId: _containerId!,
      command: const <String>['which', 'python3'],
      timeout: const Duration(seconds: 10),
    );
    if (verify.exitCode != 0) {
      await closeContainer();
      throw StateError('python3 is not installed in the container.');
    }
  }

  /// Stops and clears the currently running container, if present.
  Future<void> closeContainer() async {
    final String? containerId = _containerId;
    _containerId = null;
    if (containerId == null || containerId.isEmpty) {
      return;
    }
    await _runtimeClient.stopContainer(containerId: containerId);
  }

  /// Executes a raw command inside the container runtime.
  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    final int boundSeconds =
        request.timeout?.inSeconds ?? timeoutSeconds ?? 300;
    final Duration hostTimeout =
        (request.timeout ?? Duration(seconds: boundSeconds)) +
        const Duration(seconds: 10);
    try {
      await _ensureContainerReady();
      final DockerExecResult result = await _runtimeClient.exec(
        containerId: _containerId!,
        command: <String>[
          'python3',
          '-c',
          _timeoutWrapper,
          '$boundSeconds',
          request.command,
        ],
        workingDirectory: request.workingDirectory,
        environment: request.environment,
        timeout: hostTimeout,
      );

      String stderr = result.stderr;
      final bool timedOut = result.exitCode == _timeoutExitCode;
      if (timedOut) {
        final String note =
            'Code execution timed out after $boundSeconds seconds.';
        stderr = stderr.isNotEmpty ? '$stderr\n$note' : note;
      } else if (result.exitCode != 0 && stderr.isEmpty) {
        stderr = 'Code execution exited with status ${result.exitCode}.';
      }

      return CodeExecutionResult(
        exitCode: result.exitCode,
        stdout: result.stdout,
        stderr: stderr,
        timedOut: timedOut,
      );
    } on TimeoutException {
      return CodeExecutionResult(
        exitCode: -1,
        stderr: 'Docker code execution timed out.',
        timedOut: true,
      );
    } on ProcessException catch (error) {
      return CodeExecutionResult(
        exitCode: -1,
        stderr: 'Docker invocation failed: ${error.message}',
      );
    } on FileSystemException catch (error) {
      return CodeExecutionResult(exitCode: -1, stderr: error.message);
    } on StateError catch (error) {
      return CodeExecutionResult(exitCode: -1, stderr: '$error');
    }
  }

  /// Executes code with container input file staging and output file collection.
  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) {
    return _withExecutionLock(() async {
      final List<({String name, List<int> bytes})> stagedFiles;
      try {
        stagedFiles = _validateAndDecodeInputFiles(
          codeExecutionInput.inputFiles,
        );
      } on ArgumentError catch (error) {
        return CodeExecutionResult(exitCode: -1, stderr: '$error');
      }

      await _ensureContainerReady();
      final String containerId = _containerId!;
      final String normInputDir = _normalizePosixPath(inputDir);
      final String normOutputDir = _normalizePosixPath(outputDir);

      await _prepareDirectories(containerId, normInputDir, normOutputDir);
      await _stageInputFiles(containerId, normInputDir, stagedFiles);

      final CodeExecutionResult execResult = await execute(
        CodeExecutionRequest(command: codeExecutionInput.code),
      );
      final List<CodeExecutionFile> collectedOutputs =
          await _collectOutputFiles(containerId, normOutputDir);
      return CodeExecutionResult(
        exitCode: execResult.exitCode,
        stdout: execResult.stdout,
        stderr: execResult.stderr,
        timedOut: execResult.timedOut,
        outputFiles: collectedOutputs,
      );
    });
  }

  Future<void> _prepareDirectories(
    String containerId,
    String normInputDir,
    String normOutputDir,
  ) async {
    final String qInput = _shellQuote(normInputDir);
    final String qOutput = _shellQuote(normOutputDir);
    final DockerExecResult result = await _runtimeClient.exec(
      containerId: containerId,
      command: <String>[
        'sh',
        '-c',
        'rm -rf $qInput $qOutput && mkdir -p $qInput $qOutput',
      ],
    );
    if (result.exitCode != 0) {
      throw StateError(
        'Failed to prepare container directories $normInputDir and $normOutputDir: ${result.stderr}',
      );
    }
  }

  Future<void> _stageInputFiles(
    String containerId,
    String normInputDir,
    List<({String name, List<int> bytes})> stagedFiles,
  ) async {
    if (stagedFiles.isEmpty) {
      return;
    }
    final List<int> tarBytes = _buildTarArchive(stagedFiles);
    final DockerExecResult result = await _runtimeClient.exec(
      containerId: containerId,
      command: <String>[
        'python3',
        '-c',
        'import io, sys, tarfile; '
            'tarfile.open(fileobj=io.BytesIO(sys.stdin.buffer.read()), mode="r:*")'
            '.extractall(sys.argv[1])',
        normInputDir,
      ],
      stdinBytes: tarBytes,
    );
    if (result.exitCode != 0) {
      throw StateError(
        'Failed to stage input files into $normInputDir: ${result.stderr}',
      );
    }
  }

  Future<List<CodeExecutionFile>> _collectOutputFiles(
    String containerId,
    String normOutputDir,
  ) async {
    final String qOutput = _shellQuote(normOutputDir);
    final String script =
        'import base64, json, os, sys; '
        'root = $qOutput; '
        'items = []; total = 0; limit = $maxContainerOutputTotalBytes; '
        'for dirpath, dirnames, filenames in os.walk(root, followlinks=False): '
        '  dirnames[:] = [d for d in sorted(dirnames) if not os.path.islink(os.path.join(dirpath, d))]; '
        '  for fn in sorted(filenames): '
        '    full = os.path.join(dirpath, fn); '
        '    if os.path.islink(full) or not os.path.isfile(full): continue; '
        '    sz = os.path.getsize(full); '
        '    total += sz; '
        '    if total > limit: sys.stderr.write("Total output files size exceeds limit"); sys.exit(67); '
        '    rel = os.path.relpath(full, root).replace("\\\\", "/"); '
        '    with open(full, "rb") as f: data = base64.b64encode(f.read()).decode("ascii"); '
        '    items.append({"name": rel, "size": sz, "content": data}); '
        'print(json.dumps(items))';
    final DockerExecResult result = await _runtimeClient.exec(
      containerId: containerId,
      command: <String>['sh', '-c', 'python3 -c ${_shellQuote(script)}'],
    );
    if (result.exitCode != 0) {
      throw StateError(
        'Failed to collect output files from $normOutputDir: ${result.stderr}',
      );
    }

    final String trimmed = result.stdout.trim();
    if (trimmed.isEmpty || !trimmed.startsWith('[')) {
      return <CodeExecutionFile>[];
    }

    final Object? decoded = jsonDecode(trimmed);
    if (decoded is! List) {
      return <CodeExecutionFile>[];
    }

    int totalBytes = 0;
    final List<CodeExecutionFile> files = <CodeExecutionFile>[];
    for (final Object? entry in decoded) {
      if (entry is! Map) {
        continue;
      }
      final String rawRel = '${entry['name'] ?? ''}'.replaceAll('\\', '/');
      final String relPath = rawRel
          .replaceFirst(RegExp(r'^(?:\./|/)+'), '')
          .trim();
      if (relPath.isEmpty || relPath == '.' || relPath == '..') {
        continue;
      }
      if (relPath.startsWith('user:')) {
        throw StateError(
          "Output file path '$relPath' starts with reserved prefix 'user:'.",
        );
      }

      final Object? rawContent = entry['content'];
      final List<int> fileBytes = rawContent == null
          ? const <int>[]
          : _toBytes(rawContent);
      final int declaredSize = entry['size'] is num
          ? (entry['size'] as num).toInt()
          : fileBytes.length;
      final int effectiveSize = declaredSize > fileBytes.length
          ? declaredSize
          : fileBytes.length;
      totalBytes += effectiveSize;
      if (totalBytes > maxContainerOutputTotalBytes) {
        throw StateError(
          'Total output files size ($totalBytes bytes) exceeds the '
          '${maxContainerOutputTotalBytes ~/ (1024 * 1024)} MiB limit.',
        );
      }

      final String? explicitMime = entry['mime_type'] as String?;
      files.add(
        CodeExecutionFile(
          name: relPath,
          content: base64Encode(fileBytes),
          mimeType: (explicitMime != null && explicitMime.isNotEmpty)
              ? explicitMime
              : _guessMimeType(relPath),
        ),
      );
    }
    return files;
  }
}

List<int> _buildTarArchive(List<({String name, List<int> bytes})> files) {
  final BytesBuilder builder = BytesBuilder(copy: false);
  for (final ({String name, List<int> bytes}) file in files) {
    final List<int> nameBytes = utf8.encode(file.name);
    if (nameBytes.length > 100) {
      throw ArgumentError('Input file name exceeds 100 bytes: "${file.name}".');
    }
    final Uint8List header = Uint8List(512);
    header.setRange(0, nameBytes.length, nameBytes);
    _writeOctalField(header, 100, 8, 0x1a4); // 0644
    _writeOctalField(header, 108, 8, 0);
    _writeOctalField(header, 116, 8, 0);
    _writeOctalField(header, 124, 12, file.bytes.length);
    _writeOctalField(header, 136, 12, 0);
    for (int i = 148; i < 156; i++) {
      header[i] = 0x20;
    }
    header[156] = 0x30; // '0' regular file
    final List<int> ustar = utf8.encode('ustar\u0000');
    header.setRange(257, 257 + ustar.length, ustar);
    header[263] = 0x30;
    header[264] = 0x30;

    int checksum = 0;
    for (final int b in header) {
      checksum += b;
    }
    _writeOctalField(header, 148, 8, checksum);
    builder.add(header);
    builder.add(file.bytes);
    final int remainder = file.bytes.length % 512;
    if (remainder != 0) {
      builder.add(Uint8List(512 - remainder));
    }
  }
  builder.add(Uint8List(1024)); // End-of-archive two 512-byte zero blocks.
  return builder.takeBytes();
}

void _writeOctalField(Uint8List header, int offset, int length, int value) {
  final String octal = value.toRadixString(8).padLeft(length - 1, '0');
  final List<int> bytes = utf8.encode(octal);
  final int start = offset + (length - 1) - bytes.length;
  for (int i = 0; i < bytes.length && start + i < offset + length - 1; i++) {
    header[start + i] = bytes[i];
  }
}

List<({String name, List<int> bytes})> _validateAndDecodeInputFiles(
  List<CodeExecutionFile> inputFiles,
) {
  final List<({String name, List<int> bytes})> staged =
      <({String name, List<int> bytes})>[];
  final Set<String> seenNames = <String>{};
  for (final CodeExecutionFile file in inputFiles) {
    final String fileName = _extractInputFileBasename(file.name);
    if (!seenNames.add(fileName)) {
      throw ArgumentError(
        'Duplicate input file name after path normalization: "$fileName".',
      );
    }
    staged.add((name: fileName, bytes: _toBytes(file.content)));
  }
  return staged;
}

List<int> _toBytes(Object value) {
  if (value is List<int>) {
    return value;
  }
  if (value is String) {
    final String normalized = value.replaceAll(RegExp(r'\s+'), '');
    if (normalized.isEmpty) {
      return const <int>[];
    }
    try {
      return base64Decode(normalized);
    } on FormatException {
      return utf8.encode(value);
    }
  }
  return utf8.encode('$value');
}

String _extractInputFileBasename(String rawName) {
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
  return segments.last;
}

String _normalizePosixPath(String rawPath) {
  final String trimmed = rawPath.trim().replaceAll('\\', '/');
  if (trimmed.isEmpty) {
    return '.';
  }
  final bool isAbsolute = trimmed.startsWith('/');
  final List<String> stack = <String>[];
  for (final String part in trimmed.split('/')) {
    if (part.isEmpty || part == '.') {
      continue;
    }
    if (part == '..') {
      if (stack.isNotEmpty && stack.last != '..') {
        stack.removeLast();
      } else if (!isAbsolute) {
        stack.add('..');
      }
      continue;
    }
    stack.add(part);
  }
  final String joined = stack.join('/');
  if (isAbsolute) {
    return '/$joined';
  }
  return joined.isEmpty ? '.' : joined;
}

bool _pathsOverlapOrNested(String first, String second) {
  if (first == second) {
    return true;
  }
  if (first == '/' || second == '/') {
    return first.startsWith('/') && second.startsWith('/');
  }
  return first.startsWith('$second/') || second.startsWith('$first/');
}

String _shellQuote(String value) {
  return "'${value.replaceAll("'", "'\"'\"'")}'";
}

String _guessMimeType(String fileName) {
  final int dot = fileName.lastIndexOf('.');
  if (dot < 0 || dot == fileName.length - 1) {
    return 'application/octet-stream';
  }
  final String ext = fileName.substring(dot + 1).toLowerCase();
  switch (ext) {
    case 'txt':
    case 'log':
      return 'text/plain';
    case 'csv':
      return 'text/csv';
    case 'tsv':
      return 'text/tab-separated-values';
    case 'json':
      return 'application/json';
    case 'html':
    case 'htm':
      return 'text/html';
    case 'md':
    case 'markdown':
      return 'text/markdown';
    case 'xml':
      return 'application/xml';
    case 'yaml':
    case 'yml':
      return 'application/x-yaml';
    case 'py':
      return 'text/x-python';
    case 'png':
      return 'image/png';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'gif':
      return 'image/gif';
    case 'svg':
      return 'image/svg+xml';
    case 'webp':
      return 'image/webp';
    case 'pdf':
      return 'application/pdf';
    case 'zip':
      return 'application/zip';
    default:
      return 'application/octet-stream';
  }
}
