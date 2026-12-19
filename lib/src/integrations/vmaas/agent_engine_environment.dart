/// Vertex AI Agent Engine (VMaaS) sandbox execution environment and computer-use integration.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../agents/context.dart';
import '../../tools/_google_access_token.dart';
import '../../tools/computer_use/base_computer.dart';
import '../../tools/environment/base_environment.dart';
import '../../tools/tool_context.dart';
import '../../utils/vertex_ai_lro_utils.dart';

/// Exception thrown when an Agent Engine sandbox API call fails.
class AgentEngineSandboxApiException implements Exception {
  /// Creates an Agent Engine sandbox API exception.
  const AgentEngineSandboxApiException({
    this.code,
    this.status,
    required this.message,
  });

  /// Optional HTTP or RPC status code.
  final int? code;

  /// Optional status string (for example, `'FAILED_PRECONDITION'`, `'UNAVAILABLE'`, `'DEADLINE_EXCEEDED'`).
  final String? status;

  /// Human-readable error message.
  final String message;

  @override
  String toString() =>
      'AgentEngineSandboxApiException(code: $code, status: $status, message: $message)';
}

/// Client interface for interacting with a Vertex AI Agent Engine code execution sandbox.
abstract class AgentEngineEnvironmentClient {
  /// Creates a new sandbox inside [agentEngineResourceName] and returns its resource name.
  Future<String> createSandbox({
    required String agentEngineResourceName,
    String? sandboxConfig,
    Duration? ttl,
  });

  /// Executes [command] inside [sandboxResourceName].
  Future<EnvironmentExecutionResult> execute({
    required String sandboxResourceName,
    required String command,
    String? workingDir,
    Duration? timeout,
    Map<String, String>? envVars,
  });

  /// Reads a file at [path] inside [sandboxResourceName].
  Future<Uint8List> readFile({
    required String sandboxResourceName,
    required String path,
  });

  /// Writes [bytes] to [path] inside [sandboxResourceName].
  Future<void> writeFile({
    required String sandboxResourceName,
    required String path,
    required List<int> bytes,
  });

  /// Deletes the sandbox identified by [sandboxResourceName].
  Future<void> deleteSandbox(String sandboxResourceName);

  /// Returns the lifecycle state of [sandboxResourceName] (defaults to `'STATE_RUNNING'`).
  Future<String> getSandboxState(String sandboxResourceName) async =>
      'STATE_RUNNING';

  /// Waits until [sandboxResourceName] transitions to `'STATE_RUNNING'`.
  Future<void> waitUntilRunning(String sandboxResourceName) async {}

  /// Pauses [sandboxResourceName] when closing without deletion.
  Future<void> pauseSandbox(String sandboxResourceName) async {}

  /// Resumes a paused [sandboxResourceName].
  Future<void> resumeSandbox(String sandboxResourceName) async {}
}

/// Live Vertex AI `v1beta1` REST implementation of [AgentEngineEnvironmentClient].
class HttpAgentEngineEnvironmentClient implements AgentEngineEnvironmentClient {
  /// Creates an [HttpAgentEngineEnvironmentClient].
  HttpAgentEngineEnvironmentClient({
    this.accessToken,
    HttpClient Function()? httpClientFactory,
    this.lroPollInterval = const Duration(milliseconds: 500),
    this.lroTimeout = const Duration(seconds: 120),
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  /// Optional OAuth2 access token override (defaults to ADC).
  final String? accessToken;
  final HttpClient Function() _httpClientFactory;

  /// Interval between Vertex AI LRO status polls.
  final Duration lroPollInterval;

  /// Maximum duration to wait for a Vertex AI LRO to complete.
  final Duration lroTimeout;

  late final ShellBackedAgentEngineSandboxClient _shellHelper =
      ShellBackedAgentEngineSandboxClient(commandRunner: execute);

  static Uri _v1beta1Uri(String resourcePath, {String? suffix}) =>
      buildVertexV1Beta1Uri(resourcePath, suffix: suffix);

  Future<Map<String, Object?>> _requestJson(
    String method,
    Uri uri, {
    Map<String, Object?>? body,
  }) async {
    final String token = (accessToken != null && accessToken!.isNotEmpty)
        ? accessToken!
        : await resolveDefaultGoogleAccessToken(
            scopes: const <String>[
              'https://www.googleapis.com/auth/cloud-platform',
            ],
          );
    final HttpClient httpClient = _httpClientFactory();
    try {
      final HttpClientRequest request = await httpClient.openUrl(
        method.toUpperCase(),
        uri,
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final HttpClientResponse response = await request.close();
      final String text = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw AgentEngineSandboxApiException(
          code: response.statusCode,
          message: 'Vertex AI Agent Engine API error: $text',
        );
      }
      if (text.trim().isEmpty) {
        return const <String, Object?>{};
      }
      final Object? decoded = jsonDecode(text);
      if (decoded is Map) {
        return decoded.map(
          (Object? k, Object? v) => MapEntry('$k', v),
        );
      }
      return const <String, Object?>{};
    } finally {
      httpClient.close(force: false);
    }
  }

  Future<Map<String, Object?>> _pollLro(Map<String, Object?> op) {
    return pollVertexLro(
      initialOperation: op,
      getOperation: (Uri uri) => _requestJson('GET', uri),
      pollInterval: lroPollInterval,
      timeout: lroTimeout,
      errorBuilder: (String message) =>
          AgentEngineSandboxApiException(message: message),
    );
  }

  @override
  Future<String> createSandbox({
    required String agentEngineResourceName,
    String? sandboxConfig,
    Duration? ttl,
  }) async {
    final Map<String, Object?> body = <String, Object?>{
      if (sandboxConfig != null && sandboxConfig.isNotEmpty)
        'spec': <String, Object?>{'template': sandboxConfig},
      if (ttl != null) 'ttl': '${ttl.inSeconds}s',
    };
    final Map<String, Object?> initialOp = await _requestJson(
      'POST',
      _v1beta1Uri(agentEngineResourceName, suffix: '/sandboxEnvironments'),
      body: body,
    );
    final Map<String, Object?> op = await _pollLro(initialOp);
    final Object? response = op['response'];
    if (response is Map && response['name'] is String) {
      return response['name'] as String;
    }
    if (op['name'] is String && !(op['name'] as String).contains('/operations/')) {
      return op['name'] as String;
    }
    throw const AgentEngineSandboxApiException(
      message: 'Vertex AI createSandbox response missing resource name.',
    );
  }

  @override
  Future<EnvironmentExecutionResult> execute({
    required String sandboxResourceName,
    required String command,
    String? workingDir,
    Duration? timeout,
    Map<String, String>? envVars,
  }) async {
    final Map<String, Object?> response = await _requestJson(
      'POST',
      _v1beta1Uri(sandboxResourceName, suffix: ':executeCode'),
      body: <String, Object?>{
        'inputs': <String, Object?>{
          'command': command,
          'workingDirectory': ?workingDir,
          if (timeout != null) 'timeoutSeconds': timeout.inSeconds,
          if (envVars != null && envVars.isNotEmpty) 'env': envVars,
        },
      },
    );
    return EnvironmentExecutionResult(
      exitCode: (response['exitCode'] as num?)?.toInt() ?? 0,
      stdout: '${response['stdout'] ?? ''}',
      stderr: '${response['stderr'] ?? ''}',
      timedOut: response['timedOut'] == true,
    );
  }

  @override
  Future<Uint8List> readFile({
    required String sandboxResourceName,
    required String path,
  }) => _shellHelper.readFile(
    sandboxResourceName: sandboxResourceName,
    path: path,
  );

  @override
  Future<void> writeFile({
    required String sandboxResourceName,
    required String path,
    required List<int> bytes,
  }) => _shellHelper.writeFile(
    sandboxResourceName: sandboxResourceName,
    path: path,
    bytes: bytes,
  );

  @override
  Future<void> deleteSandbox(String sandboxResourceName) async {
    final Map<String, Object?> op = await _requestJson(
      'DELETE',
      _v1beta1Uri(sandboxResourceName),
    );
    await _pollLro(op);
  }

  @override
  Future<String> getSandboxState(String sandboxResourceName) async {
    final Map<String, Object?> payload = await _requestJson(
      'GET',
      _v1beta1Uri(sandboxResourceName),
    );
    return '${payload['state'] ?? AgentEngineEnvironment.sandboxStateRunning}';
  }

  @override
  Future<void> waitUntilRunning(String sandboxResourceName) async {
    for (int i = 0; i < 60; i += 1) {
      final String state = await getSandboxState(sandboxResourceName);
      if (state == AgentEngineEnvironment.sandboxStateRunning) {
        return;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    throw TimeoutException(
      'Timed out waiting for sandbox $sandboxResourceName to reach STATE_RUNNING.',
    );
  }

  @override
  Future<void> pauseSandbox(String sandboxResourceName) async {
    final Map<String, Object?> op = await _requestJson(
      'POST',
      _v1beta1Uri(sandboxResourceName, suffix: ':pause'),
      body: const <String, Object?>{},
    );
    await _pollLro(op);
  }

  @override
  Future<void> resumeSandbox(String sandboxResourceName) async {
    final Map<String, Object?> op = await _requestJson(
      'POST',
      _v1beta1Uri(sandboxResourceName, suffix: ':resume'),
      body: const <String, Object?>{},
    );
    await _pollLro(op);
  }
}

/// Command-based [AgentEngineEnvironmentClient] that delegates file I/O over shell commands when direct file APIs are unavailable.
class ShellBackedAgentEngineSandboxClient
    implements AgentEngineEnvironmentClient {
  /// Creates a shell-backed Agent Engine sandbox client using [commandRunner].
  ShellBackedAgentEngineSandboxClient({
    required this.commandRunner,
    Future<String> Function({
      required String agentEngineResourceName,
      String? sandboxConfig,
      Duration? ttl,
    })?
    createSandboxFn,
    Future<void> Function(String sandboxResourceName)? deleteSandboxFn,
    Future<String> Function(String sandboxResourceName)? getSandboxStateFn,
    Future<void> Function(String sandboxResourceName)? waitUntilRunningFn,
    Future<void> Function(String sandboxResourceName)? pauseSandboxFn,
    Future<void> Function(String sandboxResourceName)? resumeSandboxFn,
  }) : _createSandboxFn = createSandboxFn,
       _deleteSandboxFn = deleteSandboxFn,
       _getSandboxStateFn = getSandboxStateFn,
       _waitUntilRunningFn = waitUntilRunningFn,
       _pauseSandboxFn = pauseSandboxFn,
       _resumeSandboxFn = resumeSandboxFn;

  /// Callback that executes a shell command in the remote Agent Engine sandbox.
  final Future<EnvironmentExecutionResult> Function({
    required String sandboxResourceName,
    required String command,
    String? workingDir,
    Duration? timeout,
    Map<String, String>? envVars,
  })
  commandRunner;

  final Future<String> Function({
    required String agentEngineResourceName,
    String? sandboxConfig,
    Duration? ttl,
  })?
  _createSandboxFn;

  final Future<void> Function(String sandboxResourceName)? _deleteSandboxFn;
  final Future<String> Function(String sandboxResourceName)? _getSandboxStateFn;
  final Future<void> Function(String sandboxResourceName)? _waitUntilRunningFn;
  final Future<void> Function(String sandboxResourceName)? _pauseSandboxFn;
  final Future<void> Function(String sandboxResourceName)? _resumeSandboxFn;

  @override
  Future<String> createSandbox({
    required String agentEngineResourceName,
    String? sandboxConfig,
    Duration? ttl,
  }) async {
    if (_createSandboxFn != null) {
      return _createSandboxFn(
        agentEngineResourceName: agentEngineResourceName,
        sandboxConfig: sandboxConfig,
        ttl: ttl,
      );
    }
    return '$agentEngineResourceName/sandboxes/default';
  }

  @override
  Future<EnvironmentExecutionResult> execute({
    required String sandboxResourceName,
    required String command,
    String? workingDir,
    Duration? timeout,
    Map<String, String>? envVars,
  }) {
    return commandRunner(
      sandboxResourceName: sandboxResourceName,
      command: command,
      workingDir: workingDir,
      timeout: timeout,
      envVars: envVars,
    );
  }

  @override
  Future<Uint8List> readFile({
    required String sandboxResourceName,
    required String path,
  }) async {
    final String quoted = _shellQuote(path);
    final String sizeCommand =
        'if [ ! -e $quoted ]; then exit 66; fi; '
        'size=\$(stat -L -c %s -- $quoted) || exit \$?; '
        'if [ "\$size" -gt ${AgentEngineEnvironment.maxReadFileBytes} ]; then '
        'echo "\$size"; exit 67; fi; '
        'echo "\$size"';
    final EnvironmentExecutionResult sizeResult = await execute(
      sandboxResourceName: sandboxResourceName,
      command: sizeCommand,
    );
    if (sizeResult.exitCode == 66) {
      throw StateError('File not found: $path');
    }
    if (sizeResult.exitCode == 67) {
      final int? totalSize = int.tryParse(sizeResult.stdout.trim());
      if (totalSize == null || totalSize < 0) {
        throw StateError(
          "Failed to read '$path' from Agent Engine sandbox: "
          'invalid file size "${sizeResult.stdout.trim()}".',
        );
      }
      if (totalSize == 0) {
        return Uint8List(0);
      }
      return _readFileInSlices(
        sandboxResourceName: sandboxResourceName,
        path: path,
        quoted: quoted,
        totalSize: totalSize,
      );
    }
    if (sizeResult.exitCode != 0) {
      throw StateError(
        "Failed to read '$path' from Agent Engine sandbox: ${sizeResult.stderr}",
      );
    }
    final int? totalSize = int.tryParse(sizeResult.stdout.trim());
    if (totalSize == null) {
      final EnvironmentExecutionResult res = await execute(
        sandboxResourceName: sandboxResourceName,
        command: 'base64 < $quoted',
      );
      if (res.exitCode != 0) {
        throw StateError(
          "Failed to read '$path' from Agent Engine sandbox: ${res.stderr}",
        );
      }
      final String cleaned = res.stdout.replaceAll(RegExp(r'\s+'), '');
      return Uint8List.fromList(base64Decode(cleaned));
    }
    if (totalSize == 0) {
      return Uint8List(0);
    }
    return _readFileInSlices(
      sandboxResourceName: sandboxResourceName,
      path: path,
      quoted: quoted,
      totalSize: totalSize,
    );
  }

  Future<Uint8List> _readFileInSlices({
    required String sandboxResourceName,
    required String path,
    required String quoted,
    required int totalSize,
  }) async {
    final BytesBuilder builder = BytesBuilder(copy: false);
    final int sliceSize = AgentEngineEnvironment.readSliceBytes;
    final int sliceCount = (totalSize + sliceSize - 1) ~/ sliceSize;
    for (int index = 0; index < sliceCount; index += 1) {
      final EnvironmentExecutionResult sliceResult = await execute(
        sandboxResourceName: sandboxResourceName,
        command:
            'dd if=$quoted bs=$sliceSize skip=$index count=1 iflag=fullblock status=none | base64',
      );
      if (sliceResult.exitCode != 0) {
        throw StateError(
          "Failed to read '$path' from Agent Engine sandbox: ${sliceResult.stderr}",
        );
      }
      final String cleaned = sliceResult.stdout.replaceAll(RegExp(r'\s+'), '');
      if (cleaned.isNotEmpty) {
        builder.add(base64Decode(cleaned));
      }
    }
    final Uint8List collected = builder.takeBytes();
    if (collected.length != totalSize) {
      throw StateError(
        'File "$path" changed while reading '
        '(expected $totalSize bytes, got ${collected.length} bytes).',
      );
    }
    return collected;
  }

  @override
  Future<void> writeFile({
    required String sandboxResourceName,
    required String path,
    required List<int> bytes,
  }) async {
    if (bytes.length > AgentEngineEnvironment.maxWriteFileBytes) {
      throw ArgumentError(
        'Content size (${bytes.length} bytes) exceeds the 64 MiB write limit '
        '(${AgentEngineEnvironment.maxWriteFileBytes} bytes).',
      );
    }
    final String parentDir = _parentDirectory(path);
    final String quotedPath = _shellQuote(path);
    final String quotedDir = _shellQuote(parentDir);
    final String encoded = base64Encode(bytes);
    if (encoded.length <= AgentEngineEnvironment.writeChunkBase64Chars) {
      final String command =
          'set -o pipefail && mkdir -p -- $quotedDir && '
          'printf %s ${_shellQuote(encoded)} | base64 -d > $quotedPath';
      final EnvironmentExecutionResult res = await execute(
        sandboxResourceName: sandboxResourceName,
        command: command,
      );
      if (res.exitCode != 0) {
        throw StateError(
          "Failed to write '$path' in Agent Engine sandbox: ${res.stderr}",
        );
      }
      return;
    }

    final String tempTemplate =
        '${parentDir == '/' ? '' : parentDir}/.adk_stage.XXXXXX';
    final EnvironmentExecutionResult mktempRes = await execute(
      sandboxResourceName: sandboxResourceName,
      command:
          'set -o pipefail && mkdir -p -- $quotedDir && mktemp -- ${_shellQuote(tempTemplate)}',
    );
    if (mktempRes.exitCode != 0 || mktempRes.stdout.trim().isEmpty) {
      throw StateError(
        "Failed to create staging file for '$path' in Agent Engine sandbox: ${mktempRes.stderr}",
      );
    }
    final String tempPath = mktempRes.stdout.trim();
    final String tempNewPath = '$tempPath.new';
    final String quotedTemp = _shellQuote(tempPath);
    final String quotedTempNew = _shellQuote(tempNewPath);
    try {
      const int chunkSize = AgentEngineEnvironment.writeChunkBase64Chars;
      for (int offset = 0; offset < encoded.length; offset += chunkSize) {
        final int end = offset + chunkSize < encoded.length
            ? offset + chunkSize
            : encoded.length;
        final String chunk = encoded.substring(offset, end);
        final EnvironmentExecutionResult chunkRes = await execute(
          sandboxResourceName: sandboxResourceName,
          command: 'printf %s ${_shellQuote(chunk)} >> $quotedTemp',
        );
        if (chunkRes.exitCode != 0) {
          throw StateError(
            "Failed to stage chunk for '$path' in Agent Engine sandbox: ${chunkRes.stderr}",
          );
        }
      }
      final String finalizeCommand =
          'set -o pipefail && base64 -d < $quotedTemp > $quotedTempNew && '
          'if [ -e $quotedPath ]; then chmod --reference=$quotedPath -- $quotedTempNew; fi && '
          'mv -fT -- $quotedTempNew $quotedPath && '
          'rm -f -- $quotedTemp';
      final EnvironmentExecutionResult finalizeRes = await execute(
        sandboxResourceName: sandboxResourceName,
        command: finalizeCommand,
      );
      if (finalizeRes.exitCode != 0) {
        throw StateError(
          "Failed to finalize '$path' in Agent Engine sandbox: ${finalizeRes.stderr}",
        );
      }
    } catch (_) {
      await execute(
        sandboxResourceName: sandboxResourceName,
        command: 'rm -f -- $quotedTemp $quotedTempNew',
      );
      rethrow;
    }
  }

  @override
  Future<void> deleteSandbox(String sandboxResourceName) async {
    if (_deleteSandboxFn != null) {
      await _deleteSandboxFn(sandboxResourceName);
    }
  }

  @override
  Future<String> getSandboxState(String sandboxResourceName) async {
    if (_getSandboxStateFn != null) {
      return _getSandboxStateFn(sandboxResourceName);
    }
    return AgentEngineEnvironment.sandboxStateRunning;
  }

  @override
  Future<void> waitUntilRunning(String sandboxResourceName) async {
    if (_waitUntilRunningFn != null) {
      await _waitUntilRunningFn(sandboxResourceName);
    }
  }

  @override
  Future<void> pauseSandbox(String sandboxResourceName) async {
    if (_pauseSandboxFn != null) {
      await _pauseSandboxFn(sandboxResourceName);
    }
  }

  @override
  Future<void> resumeSandbox(String sandboxResourceName) async {
    if (_resumeSandboxFn != null) {
      await _resumeSandboxFn(sandboxResourceName);
    }
  }
}

/// Default workspace directory inside Agent Engine sandboxes.
const String agentEngineSandboxWorkspace = '/workspace';

Directory _coerceAgentEngineWorkingDir(
  Object? workingDir, {
  required Directory fallback,
}) {
  if (workingDir == null) {
    return fallback;
  }
  if (workingDir is Directory) {
    return workingDir;
  }
  if (workingDir is String) {
    return Directory(workingDir);
  }
  throw ArgumentError.value(
    workingDir,
    'workingDir',
    'Expected Directory or String.',
  );
}

/// Execution environment backed by a Vertex AI Agent Engine (VMaaS) sandbox.
///
/// ```dart
/// final env = AgentEngineEnvironment(
///   agentEngineResourceName:
///       'projects/my-proj/locations/us-central1/reasoningEngines/123',
/// );
/// ```
class _AsyncLock {
  Future<void> _chain = Future<void>.value();

  Future<T> synchronized<T>(Future<T> Function() action) {
    final Completer<T> completer = Completer<T>();
    _chain = _chain.then((_) async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }
}

class _AsyncEvent {
  _AsyncEvent({bool isSet = false}) : _isSet = isSet {
    if (_isSet) {
      _completer = null;
    } else {
      _completer = Completer<void>();
    }
  }

  bool _isSet;
  Completer<void>? _completer;

  bool get isSet => _isSet;

  void set() {
    if (_isSet) {
      return;
    }
    _isSet = true;
    final Completer<void>? completer = _completer;
    _completer = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }

  void clear() {
    if (!_isSet) {
      return;
    }
    _isSet = false;
    _completer = Completer<void>();
  }

  Future<void> wait() {
    if (_isSet) {
      return Future<void>.value();
    }
    return _completer!.future;
  }
}

class _ScheduledPauseHandle {
  bool cancelled = false;
  Timer? _timer;
  Completer<void>? _sleepCompleter;

  Future<void> sleep(Duration duration) {
    if (cancelled || duration <= Duration.zero) {
      return Future<void>.value();
    }
    final Completer<void> completer = Completer<void>();
    _sleepCompleter = completer;
    _timer = Timer(duration, () {
      _timer = null;
      _sleepCompleter = null;
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    return completer.future;
  }

  void cancel() {
    cancelled = true;
    _timer?.cancel();
    _timer = null;
    final Completer<void>? completer = _sleepCompleter;
    _sleepCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }
}

/// Execution environment backed by Vertex AI Agent Engine sandboxes.
class AgentEngineEnvironment extends BaseEnvironment {
  /// Creates an Agent Engine execution environment.
  AgentEngineEnvironment({
    this.projectId,
    this.location = 'us-central1',
    this.agentEngineResourceName,
    this.sandboxResourceName,
    Object? workingDir,
    this.ttl,
    this.sandboxConfig,
    this.deleteOnClose = false,
    this.idlePauseSeconds,
    this.maxUnreachableRetries = defaultMaxUnreachableRetries,
    this.unreachableRetryDelay = const Duration(seconds: 2),
    this.unreachableRetryTimeout = const Duration(seconds: 60),
    AgentEngineEnvironmentClient? client,
    SandboxManager? sandboxManager,
    Directory? workingDirectory,
  }) : _workingDir = _coerceAgentEngineWorkingDir(
         workingDir,
         fallback: workingDirectory ?? Directory(agentEngineSandboxWorkspace),
       ),
       _client = client,
       _sandboxManager = sandboxManager,
       super(
         workingDirectory: _coerceAgentEngineWorkingDir(
           workingDir,
           fallback: workingDirectory ?? Directory(agentEngineSandboxWorkspace),
         ),
       ) {
    if (idlePauseSeconds != null &&
        (!idlePauseSeconds!.isFinite || idlePauseSeconds! < 0)) {
      throw ArgumentError.value(
        idlePauseSeconds,
        'idlePauseSeconds',
        'idle_pause_seconds must be a finite non-negative number.',
      );
    }
    final bool hasEngine =
        agentEngineResourceName != null &&
        agentEngineResourceName!.trim().isNotEmpty;
    final bool hasSandbox =
        sandboxResourceName != null && sandboxResourceName!.trim().isNotEmpty;
    final bool hasProject = projectId != null && projectId!.trim().isNotEmpty;
    if (!hasEngine && !hasSandbox && !hasProject) {
      throw ArgumentError(
        'One of projectId, agentEngineResourceName, or sandboxResourceName '
        'must be provided.',
      );
    }
  }

  /// Optional idle duration in seconds after which the sandbox is paused.
  final double? idlePauseSeconds;

  /// Running lifecycle state constant returned by Agent Engine sandboxes.
  static const String sandboxStateRunning = 'STATE_RUNNING';

  /// Default maximum number of retries when a sandbox is temporarily unreachable.
  static const int defaultMaxUnreachableRetries = 5;

  /// Maximum execution timeout allowed by the Agent Engine sandbox service (570s).
  static const Duration maxExecutionTimeout = Duration(seconds: 570);

  /// Maximum file size allowed for [readFile] (1 MiB).
  static const int maxReadFileBytes = 1024 * 1024;

  /// Slice size used when reading files via `dd` (1 MiB).
  static const int readSliceBytes = 1024 * 1024;

  /// Maximum file size allowed for [writeFile] / [writeBytes] (64 MiB).
  static const int maxWriteFileBytes = 64 * 1024 * 1024;

  /// Base64 chunk size used when staging large file writes (96 KiB).
  static const int writeChunkBase64Chars = 96 * 1024;

  /// Optional Google Cloud project ID for auto-provisioning via [SandboxManager].
  final String? projectId;

  /// Google Cloud region for auto-provisioning (defaults to `'us-central1'`).
  final String location;

  /// Resource name of the parent Vertex AI Agent Engine (`reasoningEngines/*`).
  final String? agentEngineResourceName;

  /// Optional resource name of an existing Agent Engine sandbox.
  final String? sandboxResourceName;

  final Directory _workingDir;

  /// Default working directory inside the sandbox (`/workspace` by default).
  ///
  /// A fixed path in every sandbox, known before [initialize] starts one.
  @override
  Directory get workingDir => _workingDir;

  /// Optional time-to-live for newly created sandboxes.
  final Duration? ttl;

  /// Optional sandbox configuration identifier or template.
  final String? sandboxConfig;

  /// Whether a created sandbox should be deleted when [close] is called.
  final bool deleteOnClose;

  /// Maximum number of retries when the sandbox service reports an unreachable sandbox.
  final int maxUnreachableRetries;

  /// Delay between unreachable sandbox retry attempts.
  final Duration unreachableRetryDelay;

  /// Wall-clock deadline for retrying unreachable sandbox errors (default 60s).
  final Duration unreachableRetryTimeout;

  final AgentEngineEnvironmentClient? _client;
  final SandboxManager? _sandboxManager;
  late final AgentEngineEnvironmentClient _effectiveClient =
      _client ?? HttpAgentEngineEnvironmentClient();
  late final SandboxManager? _effectiveManager = _sandboxManager ??
      ((projectId != null && projectId!.trim().isNotEmpty)
          ? SandboxManager(projectId: projectId!.trim(), location: location)
          : null);
  String? _activeSandboxResourceName;
  bool _createdSandbox = false;
  bool _initialized = false;
  bool _paused = false;
  final _AsyncLock _lifecycleLock = _AsyncLock();
  final _AsyncLock _pauseLock = _AsyncLock();
  final _AsyncEvent _commandsIdle = _AsyncEvent(isSet: true);
  final _AsyncEvent _commandsAllowed = _AsyncEvent(isSet: true);
  int _activeCommands = 0;
  int _pendingPauses = 0;
  _ScheduledPauseHandle? _scheduledPause;
  final Stopwatch _clock = Stopwatch()..start();
  int _lastUsedMicros = 0;

  Future<T> _withLifecycleLock<T>(Future<T> Function() action) =>
      _lifecycleLock.synchronized(action);

  void _cancelScheduledPause() {
    final _ScheduledPauseHandle? scheduled = _scheduledPause;
    _scheduledPause = null;
    scheduled?.cancel();
  }

  void _schedulePause(double idleSeconds) {
    _cancelScheduledPause();
    final _ScheduledPauseHandle handle = _ScheduledPauseHandle();
    _scheduledPause = handle;
    unawaited(_pauseWhenUnused(idleSeconds, handle));
  }

  Future<bool> _pauseActiveSandbox(String sandboxName) async {
    if (_sandboxManager != null && _client == null) {
      return _sandboxManager.pauseSandbox(sandboxName);
    }
    final String state = await _effectiveClient.getSandboxState(sandboxName);
    if (state == 'STATE_PAUSED' || state == 'STATE_PAUSING') {
      return false;
    }
    await _effectiveClient.pauseSandbox(sandboxName);
    return true;
  }

  Future<void> _pauseWhenUnused(
    double idleSeconds,
    _ScheduledPauseHandle handle,
  ) async {
    final int idleMicros = (idleSeconds * Duration.microsecondsPerSecond)
        .round();
    while (!handle.cancelled) {
      await _commandsIdle.wait();
      if (handle.cancelled) {
        return;
      }
      final int remainingMicros =
          _lastUsedMicros + idleMicros - _clock.elapsedMicroseconds;
      if (remainingMicros > 0) {
        await handle.sleep(Duration(microseconds: remainingMicros));
        continue;
      }

      _pendingPauses += 1;
      _commandsAllowed.clear();
      try {
        final bool paused = await _pauseLock.synchronized<bool>(() async {
          if (handle.cancelled) {
            return false;
          }
          await _commandsIdle.wait();
          if (handle.cancelled) {
            return false;
          }
          if (_activeCommands > 0) {
            return false;
          }
          final int stillRemaining =
              _lastUsedMicros + idleMicros - _clock.elapsedMicroseconds;
          if (stillRemaining > 0) {
            return false;
          }
          return _withLifecycleLock<bool>(() async {
            if (handle.cancelled) {
              return false;
            }
            final String? sandboxName = _activeSandboxResourceName;
            if (!_initialized || sandboxName == null) {
              return false;
            }
            if (identical(_scheduledPause, handle)) {
              _scheduledPause = null;
            }
            try {
              await _pauseActiveSandbox(sandboxName);
              _paused = true;
            } catch (error, stackTrace) {
              developer.log(
                'Scheduled pause of the sandbox failed: $error',
                name: 'adk_dart.agent_engine_environment',
                level: 900,
                error: error,
                stackTrace: stackTrace,
              );
            }
            return true;
          });
        });
        if (paused) {
          return;
        }
      } finally {
        _pendingPauses -= 1;
        if (_pendingPauses == 0) {
          _commandsAllowed.set();
        }
      }
    }
  }

  Future<T> _inUse<T>(Future<T> Function() action) async {
    _cancelScheduledPause();
    while (!_commandsAllowed.isSet) {
      await _commandsAllowed.wait();
    }
    _activeCommands += 1;
    _commandsIdle.clear();
    try {
      return await action();
    } finally {
      _activeCommands -= 1;
      _lastUsedMicros = _clock.elapsedMicroseconds;
      if (_activeCommands == 0) {
        _commandsIdle.set();
        if (idlePauseSeconds != null &&
            _pendingPauses == 0 &&
            _initialized &&
            _activeSandboxResourceName != null) {
          _schedulePause(idlePauseSeconds!);
        }
      }
    }
  }

  /// Pauses the running sandbox while keeping this environment initialized.
  ///
  /// Waits for in-flight commands to finish and blocks newly arriving commands
  /// until the pause completes. Returns `true` if a pause transition occurred,
  /// or `false` if the sandbox was already paused or pausing.
  Future<bool> pause() async {
    if (!_initialized || _activeSandboxResourceName == null) {
      throw StateError('Sandbox is not started. Call initialize() first.');
    }
    _cancelScheduledPause();
    _pendingPauses += 1;
    _commandsAllowed.clear();
    try {
      return await _pauseLock.synchronized<bool>(() async {
        await _commandsIdle.wait();
        return _withLifecycleLock<bool>(() async {
          final String? sandboxName = _activeSandboxResourceName;
          if (!_initialized || sandboxName == null) {
            throw StateError(
              'Sandbox is not started. Call initialize() first.',
            );
          }
          final bool paused = await _pauseActiveSandbox(sandboxName);
          _paused = true;
          return paused;
        });
      });
    } finally {
      _pendingPauses -= 1;
      if (_pendingPauses == 0) {
        _commandsAllowed.set();
      }
    }
  }

  /// Active sandbox resource name once initialized.
  String? get activeSandboxResourceName => _activeSandboxResourceName;

  /// Returns a serializable state snapshot matching Python's `__getstate__`.
  ///
  /// Throws an [UnsupportedError] when an explicit `client` was passed, since
  /// live transport clients cannot be serialized. A sandbox created by this
  /// environment is omitted so a restored copy creates its own sandbox; an
  /// explicitly supplied [sandboxResourceName] is preserved.
  Map<String, Object?> toSerializableState() {
    if (_client != null) {
      throw UnsupportedError(
        'An AgentEngineEnvironment given a client cannot be serialized, since '
        'an Agent Platform client cannot be. Pass agentEngineResourceName or '
        'sandboxResourceName instead of a client.',
      );
    }
    return <String, Object?>{
      'projectId': projectId,
      'location': location,
      'agentEngineResourceName': agentEngineResourceName,
      'sandboxResourceName': _createdSandbox ? null : sandboxResourceName,
      'workingDir': _workingDir.path,
      'ttlMicroseconds': ttl?.inMicroseconds,
      'sandboxConfig': sandboxConfig,
      'deleteOnClose': deleteOnClose,
      'idlePauseSeconds': idlePauseSeconds,
      'maxUnreachableRetries': maxUnreachableRetries,
      'unreachableRetryDelayMicroseconds':
          unreachableRetryDelay.inMicroseconds,
      'unreachableRetryTimeoutMicroseconds':
          unreachableRetryTimeout.inMicroseconds,
      'createdSandbox': false,
    };
  }

  /// Restores an [AgentEngineEnvironment] from [state] produced by
  /// [toSerializableState], matching Python's `__setstate__`.
  ///
  /// Resets [isInitialized] to `false` so the next [initialize] call verifies
  /// any named sandbox again.
  static AgentEngineEnvironment fromSerializableState(
    Map<String, Object?> state,
  ) {
    final int? ttlMicros = state['ttlMicroseconds'] as int?;
    final int? retryDelayMicros =
        state['unreachableRetryDelayMicroseconds'] as int?;
    final int? retryTimeoutMicros =
        state['unreachableRetryTimeoutMicroseconds'] as int?;
    final AgentEngineEnvironment env = AgentEngineEnvironment(
      projectId: state['projectId'] as String?,
      location: (state['location'] as String?) ?? 'us-central1',
      agentEngineResourceName: state['agentEngineResourceName'] as String?,
      sandboxResourceName: state['sandboxResourceName'] as String?,
      workingDir: state['workingDir'] as String?,
      ttl: ttlMicros == null ? null : Duration(microseconds: ttlMicros),
      sandboxConfig: state['sandboxConfig'] as String?,
      deleteOnClose: (state['deleteOnClose'] as bool?) ?? false,
      idlePauseSeconds: (state['idlePauseSeconds'] as num?)?.toDouble(),
      maxUnreachableRetries:
          (state['maxUnreachableRetries'] as int?) ??
          defaultMaxUnreachableRetries,
      unreachableRetryDelay: retryDelayMicros == null
          ? const Duration(seconds: 2)
          : Duration(microseconds: retryDelayMicros),
      unreachableRetryTimeout: retryTimeoutMicros == null
          ? const Duration(seconds: 60)
          : Duration(microseconds: retryTimeoutMicros),
    );
    env._initialized = false;
    env._createdSandbox = false;
    return env;
  }

  /// Whether this environment has been initialized.
  @override
  bool get isInitialized => _initialized;

  @override
  set isInitialized(bool value) {
    _initialized = value;
    super.isInitialized = value;
  }

  Future<bool> _sandboxExists(String sandboxName) async {
    if (_effectiveManager != null && _client == null) {
      return _effectiveManager.sandboxExists(sandboxName);
    }
    try {
      final String state = await _effectiveClient.getSandboxState(sandboxName);
      return state != 'STATE_TERMINATED' &&
          state != 'STATE_DELETING' &&
          state != 'STATE_DELETED';
    } on AgentEngineSandboxApiException catch (error) {
      if (error.code == 404) {
        return false;
      }
      rethrow;
    }
  }

  @override
  Future<void> initialize({Context? ctx}) {
    return _withLifecycleLock<void>(() async {
      if (_initialized) {
        return;
      }
      String? candidateName = _activeSandboxResourceName;
      if (candidateName == null &&
          sandboxResourceName != null &&
          sandboxResourceName!.trim().isNotEmpty) {
        candidateName = sandboxResourceName!.trim();
        _createdSandbox = false;
      }

      if (candidateName != null) {
        final bool exists = await _sandboxExists(candidateName);
        if (!exists) {
          if (!_createdSandbox) {
            throw StateError('Sandbox $candidateName does not exist.');
          }
          candidateName = null;
          _activeSandboxResourceName = null;
        }
      }

      if (candidateName != null) {
        _activeSandboxResourceName = candidateName;
        if (_paused) {
          try {
            if (_effectiveManager != null && _client == null) {
              await _effectiveManager.resumeSandboxIfPaused(candidateName);
            } else {
              await _effectiveClient.resumeSandbox(candidateName);
            }
          } catch (_) {
            await _effectiveClient.waitUntilRunning(candidateName);
          }
        }
        _paused = false;
        _initialized = true;
        super.isInitialized = true;
        return;
      }

      if (_effectiveManager != null &&
          _client == null &&
          (agentEngineResourceName == null ||
              agentEngineResourceName!.trim().isEmpty)) {
        final String templateName =
            (sandboxConfig != null && sandboxConfig!.isNotEmpty)
            ? sandboxConfig!
            : await _effectiveManager.getShellTemplateName(
                await _effectiveManager.getAgentEngineName(),
              );
        _activeSandboxResourceName = await _effectiveManager.createSandbox(
          sandboxTemplateName: templateName,
          ttlSeconds: ttl?.inSeconds ?? 3600,
          useShell: true,
        );
      } else {
        _activeSandboxResourceName = await _effectiveClient.createSandbox(
          agentEngineResourceName: agentEngineResourceName!.trim(),
          sandboxConfig: sandboxConfig,
          ttl: ttl,
        );
      }
      _createdSandbox = true;
      _paused = false;
      _initialized = true;
      super.isInitialized = true;
    });
  }

  void _requireInitialized() {
    if (!_initialized || _activeSandboxResourceName == null) {
      throw StateError(
        'AgentEngineEnvironment is not initialized. Call initialize() first.',
      );
    }
  }

  @override
  Future<EnvironmentExecutionResult> execute(
    String command, {
    Duration? timeout,
    String? workingDir,
    Map<String, String>? envVars,
    Context? ctx,
  }) {
    return _inUse<EnvironmentExecutionResult>(() async {
      _requireInitialized();
      final Duration? effectiveTimeout = timeout == null
          ? null
          : (timeout > maxExecutionTimeout ? maxExecutionTimeout : timeout);
      final String effectiveWorkingDir = workingDir ?? this.workingDir.path;
      final String wrappedCommand = _wrapCommandWithEnvAndWorkingDir(
        command: command,
        workingDir: effectiveWorkingDir,
        envVars: envVars,
      );
      return _runWithRetry<EnvironmentExecutionResult>(
        sandboxName: _activeSandboxResourceName!,
        onTimeout: () => const EnvironmentExecutionResult(
          exitCode: -1,
          timedOut: true,
        ),
        action: () => _effectiveClient.execute(
          sandboxResourceName: _activeSandboxResourceName!,
          command: wrappedCommand,
          workingDir: effectiveWorkingDir,
          timeout: effectiveTimeout,
          envVars: envVars,
        ),
      );
    });
  }

  Future<T> _runWithRetry<T>({
    required String sandboxName,
    required Future<T> Function() action,
    T Function()? onTimeout,
  }) async {
    bool resumed = false;
    int unreachableRetries = 0;
    Stopwatch? unreachableStopwatch;
    while (true) {
      try {
        return await action();
      } catch (error) {
        if (onTimeout != null && _isTimeoutError(error)) {
          return onTimeout();
        }
        if (_isUnreachableError(error)) {
          if (unreachableRetryDelay > Duration.zero) {
            unreachableStopwatch ??= Stopwatch()..start();
            if (unreachableStopwatch.elapsed < unreachableRetryTimeout) {
              await Future<void>.delayed(unreachableRetryDelay);
              continue;
            }
          } else if (unreachableRetries < maxUnreachableRetries) {
            unreachableRetries += 1;
            continue;
          }
          rethrow;
        }
        if (resumed || _isTimeoutError(error) || !_isPausedOrResumingError(error)) {
          rethrow;
        }
        final String state = await _effectiveClient.getSandboxState(sandboxName);
        if (state == sandboxStateRunning) {
          rethrow;
        }
        if (state == 'STATE_PAUSED' || state == 'STATE_PAUSING') {
          if (_sandboxManager != null && _client == null) {
            await _sandboxManager.resumeSandboxIfPaused(sandboxName);
          } else {
            await _effectiveClient.resumeSandbox(sandboxName);
            await _effectiveClient.waitUntilRunning(sandboxName);
          }
          _paused = false;
        } else {
          await _effectiveClient.waitUntilRunning(sandboxName);
        }
        resumed = true;
        unreachableRetries = 0;
        unreachableStopwatch = null;
      }
    }
  }

  @override
  Future<List<int>> readFile(Object path, {Context? ctx}) {
    return _inUse<List<int>>(() async {
      final String resolved = _resolvePath(path);
      _requireInitialized();
      final String sandboxName = _activeSandboxResourceName!;
      return _runWithRetry<List<int>>(
        sandboxName: sandboxName,
        action: () => _effectiveClient.readFile(
          sandboxResourceName: sandboxName,
          path: resolved,
        ),
      );
    });
  }

  @override
  Future<void> writeFile(Object path, Object content, {Context? ctx}) async {
    await writeBytes(path, encodeWriteFileContent(content), ctx: ctx);
  }

  /// Writes raw [bytes] to [path] inside the Agent Engine sandbox.
  Future<void> writeBytes(Object path, List<int> bytes, {Context? ctx}) {
    return _inUse<void>(() async {
      if (bytes.length > maxWriteFileBytes) {
        throw ArgumentError(
          'Content size (${bytes.length} bytes) exceeds the 64 MiB write limit '
          '($maxWriteFileBytes bytes).',
        );
      }
      final String resolved = _resolvePath(path);
      _requireInitialized();
      final String sandboxName = _activeSandboxResourceName!;
      await _runWithRetry<void>(
        sandboxName: sandboxName,
        action: () => _effectiveClient.writeFile(
          sandboxResourceName: sandboxName,
          path: resolved,
          bytes: bytes,
        ),
      );
    });
  }

  @override
  Future<void> close() {
    _cancelScheduledPause();
    return _withLifecycleLock<void>(() async {
      if (!_initialized) {
        _cancelScheduledPause();
        return;
      }
      final String? active = _activeSandboxResourceName;
      final bool shouldDelete = deleteOnClose && _createdSandbox;
      _initialized = false;
      super.isInitialized = false;
      _cancelScheduledPause();
      if (shouldDelete) {
        _activeSandboxResourceName = null;
        _createdSandbox = false;
        _paused = false;
        if (active != null) {
          await _effectiveClient.deleteSandbox(active);
        }
      } else if (active != null) {
        _paused = true;
        try {
          await _effectiveClient.pauseSandbox(active);
        } catch (_) {
          // Best-effort pause when closing without deletion.
        }
      }
    });
  }

  String _resolvePath(Object path) {
    final Object normalizedInput = path is String
        ? path.replaceAll(r'\', '/')
        : path;
    return resolveSandboxPath(normalizedInput, workspaceRoot: workingDir.path);
  }

  static final RegExp _envVarKeyPattern = RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$');

  String _wrapCommandWithEnvAndWorkingDir({
    required String command,
    required String workingDir,
    Map<String, String>? envVars,
  }) {
    final List<String> prefixes = <String>['set -o pipefail'];
    if (workingDir.isNotEmpty) {
      prefixes.add(
        'mkdir -p -- ${_shellQuote(workingDir)} && cd -- ${_shellQuote(workingDir)}',
      );
    }
    if (envVars != null && envVars.isNotEmpty) {
      for (final String key in envVars.keys) {
        if (!_envVarKeyPattern.hasMatch(key)) {
          throw ArgumentError.value(
            key,
            'envVars',
            'Invalid environment variable name: must match ^[A-Za-z_][A-Za-z0-9_]*\$',
          );
        }
      }
      final String exports = envVars.entries
          .map(
            (MapEntry<String, String> e) =>
                'export ${e.key}=${_shellQuote(e.value)}',
          )
          .join(' && ');
      prefixes.add(exports);
    }
    return '${prefixes.join(' && ')} && $command';
  }
}

String _shellQuote(String value) {
  return "'${value.replaceAll("'", r"'\''")}'";
}

String _parentDirectory(String path) {
  final String normalized = path.replaceAll(r'\', '/');
  final int idx = normalized.lastIndexOf('/');
  if (idx <= 0) {
    return '/';
  }
  return normalized.substring(0, idx);
}

bool _isTimeoutError(Object error) {
  if (error is TimeoutException) {
    return true;
  }
  if (error is AgentEngineSandboxApiException) {
    return error.code == 504 ||
        error.status == 'DEADLINE_EXCEEDED' ||
        error.message.contains('DEADLINE_EXCEEDED');
  }
  final String text = '$error';
  return text.contains('DEADLINE_EXCEEDED');
}

bool _isUnreachableError(Object error) {
  final String message = error is AgentEngineSandboxApiException
      ? error.message
      : '$error';
  return message.contains('Unable to reach the sandbox environment');
}

bool _isPausedOrResumingError(Object error) {
  if (error is AgentEngineSandboxApiException) {
    return error.code == 503 ||
        error.status == 'UNAVAILABLE' ||
        error.status == 'FAILED_PRECONDITION' ||
        error.message.contains('UNAVAILABLE') ||
        error.message.contains('FAILED_PRECONDITION');
  }
  final String text = '$error';
  return text.contains('UNAVAILABLE') ||
      text.contains('FAILED_PRECONDITION') ||
      text.contains('503');
}

// ============================================================================
// VMaaS Computer Use: SandboxClient, SandboxManager, AgentEngineSandboxComputer
// ============================================================================

/// Session state key used by [AgentEngineSandboxComputer] to persist the sandbox resource name.
const String vmaasSandboxStateKey = '_adk_vmaas_sandbox_name';

/// Chrome DevTools Protocol (CDP) special key definitions keyed by lowercase name.
const Map<String, Map<String, Object>> cdpSpecialKeys =
    <String, Map<String, Object>>{
      'enter': <String, Object>{
        'key': 'Enter',
        'code': 'Enter',
        'windowsVirtualKeyCode': 13,
      },
      'return': <String, Object>{
        'key': 'Enter',
        'code': 'Enter',
        'windowsVirtualKeyCode': 13,
      },
      'backspace': <String, Object>{
        'key': 'Backspace',
        'code': 'Backspace',
        'windowsVirtualKeyCode': 8,
      },
      'tab': <String, Object>{
        'key': 'Tab',
        'code': 'Tab',
        'windowsVirtualKeyCode': 9,
      },
      'space': <String, Object>{
        'key': ' ',
        'code': 'Space',
        'windowsVirtualKeyCode': 32,
      },
      ' ': <String, Object>{
        'key': ' ',
        'code': 'Space',
        'windowsVirtualKeyCode': 32,
      },
      'escape': <String, Object>{
        'key': 'Escape',
        'code': 'Escape',
        'windowsVirtualKeyCode': 27,
      },
      'esc': <String, Object>{
        'key': 'Escape',
        'code': 'Escape',
        'windowsVirtualKeyCode': 27,
      },
      'delete': <String, Object>{
        'key': 'Delete',
        'code': 'Delete',
        'windowsVirtualKeyCode': 46,
      },
      'arrowup': <String, Object>{
        'key': 'ArrowUp',
        'code': 'ArrowUp',
        'windowsVirtualKeyCode': 38,
      },
      'up': <String, Object>{
        'key': 'ArrowUp',
        'code': 'ArrowUp',
        'windowsVirtualKeyCode': 38,
      },
      'arrowdown': <String, Object>{
        'key': 'ArrowDown',
        'code': 'ArrowDown',
        'windowsVirtualKeyCode': 40,
      },
      'down': <String, Object>{
        'key': 'ArrowDown',
        'code': 'ArrowDown',
        'windowsVirtualKeyCode': 40,
      },
      'arrowleft': <String, Object>{
        'key': 'ArrowLeft',
        'code': 'ArrowLeft',
        'windowsVirtualKeyCode': 37,
      },
      'left': <String, Object>{
        'key': 'ArrowLeft',
        'code': 'ArrowLeft',
        'windowsVirtualKeyCode': 37,
      },
      'arrowright': <String, Object>{
        'key': 'ArrowRight',
        'code': 'ArrowRight',
        'windowsVirtualKeyCode': 39,
      },
      'right': <String, Object>{
        'key': 'ArrowRight',
        'code': 'ArrowRight',
        'windowsVirtualKeyCode': 39,
      },
      'home': <String, Object>{
        'key': 'Home',
        'code': 'Home',
        'windowsVirtualKeyCode': 36,
      },
      'end': <String, Object>{
        'key': 'End',
        'code': 'End',
        'windowsVirtualKeyCode': 35,
      },
      'pageup': <String, Object>{
        'key': 'PageUp',
        'code': 'PageUp',
        'windowsVirtualKeyCode': 33,
      },
      'pagedown': <String, Object>{
        'key': 'PageDown',
        'code': 'PageDown',
        'windowsVirtualKeyCode': 34,
      },
      'control': <String, Object>{
        'key': 'Control',
        'code': 'ControlLeft',
        'windowsVirtualKeyCode': 17,
      },
      'ctrl': <String, Object>{
        'key': 'Control',
        'code': 'ControlLeft',
        'windowsVirtualKeyCode': 17,
      },
      'alt': <String, Object>{
        'key': 'Alt',
        'code': 'AltLeft',
        'windowsVirtualKeyCode': 18,
      },
      'shift': <String, Object>{
        'key': 'Shift',
        'code': 'ShiftLeft',
        'windowsVirtualKeyCode': 16,
      },
      'meta': <String, Object>{
        'key': 'Meta',
        'code': 'MetaLeft',
        'windowsVirtualKeyCode': 91,
      },
      'command': <String, Object>{
        'key': 'Meta',
        'code': 'MetaLeft',
        'windowsVirtualKeyCode': 91,
      },
      'cmd': <String, Object>{
        'key': 'Meta',
        'code': 'MetaLeft',
        'windowsVirtualKeyCode': 91,
      },
      'f1': <String, Object>{
        'key': 'F1',
        'code': 'F1',
        'windowsVirtualKeyCode': 112,
      },
      'f2': <String, Object>{
        'key': 'F2',
        'code': 'F2',
        'windowsVirtualKeyCode': 113,
      },
      'f3': <String, Object>{
        'key': 'F3',
        'code': 'F3',
        'windowsVirtualKeyCode': 114,
      },
      'f4': <String, Object>{
        'key': 'F4',
        'code': 'F4',
        'windowsVirtualKeyCode': 115,
      },
      'f5': <String, Object>{
        'key': 'F5',
        'code': 'F5',
        'windowsVirtualKeyCode': 116,
      },
      'f6': <String, Object>{
        'key': 'F6',
        'code': 'F6',
        'windowsVirtualKeyCode': 117,
      },
      'f7': <String, Object>{
        'key': 'F7',
        'code': 'F7',
        'windowsVirtualKeyCode': 118,
      },
      'f8': <String, Object>{
        'key': 'F8',
        'code': 'F8',
        'windowsVirtualKeyCode': 119,
      },
      'f9': <String, Object>{
        'key': 'F9',
        'code': 'F9',
        'windowsVirtualKeyCode': 120,
      },
      'f10': <String, Object>{
        'key': 'F10',
        'code': 'F10',
        'windowsVirtualKeyCode': 121,
      },
      'f11': <String, Object>{
        'key': 'F11',
        'code': 'F11',
        'windowsVirtualKeyCode': 122,
      },
      'f12': <String, Object>{
        'key': 'F12',
        'code': 'F12',
        'windowsVirtualKeyCode': 123,
      },
    };

/// CDP modifier bitflags (`Alt=1`, `Ctrl=2`, `Meta=4`, `Shift=8`).
const Map<String, int> cdpModifierBitflags = <String, int>{
  'alt': 1,
  'control': 2,
  'ctrl': 2,
  'meta': 4,
  'command': 4,
  'cmd': 4,
  'shift': 8,
};

/// Client for communicating with a Vertex AI Agent Engine browser sandbox via
/// Chrome DevTools Protocol (CDP) over the `ExecuteSandboxEnvironment` endpoint.
///
/// ```dart
/// final client = SandboxClient(
///   accessToken: 'ya29.example',
///   endpoint: 'https://us-central1-aiplatform.googleapis.com',
/// );
/// await client.navigate(sandboxName, 'https://www.google.com');
/// ```
class SandboxClient {
  /// Creates a [SandboxClient].
  SandboxClient({
    required String accessToken,
    String endpoint = 'https://us-central1-aiplatform.googleapis.com',
    this.actionWaitDelay = Duration.zero,
    Future<List<Map<String, Object?>>> Function({
      required String sandboxName,
      required List<Map<String, Object?>> commands,
      required String accessToken,
      required String baseUrl,
    })?
    cdpTransport,
    HttpClient Function()? httpClientFactory,
  }) : _accessToken = accessToken,
       baseUrl = endpoint.startsWith('https://')
           ? endpoint
           : 'https://$endpoint',
       _cdpTransport = cdpTransport,
       _httpClientFactory = httpClientFactory ?? HttpClient.new;

  String _accessToken;

  /// Normalized `https://` base URL for the Vertex AI regional endpoint.
  final String baseUrl;

  /// Optional delay waited after browser navigation/interaction commands.
  final Duration actionWaitDelay;

  final Future<List<Map<String, Object?>>> Function({
    required String sandboxName,
    required List<Map<String, Object?>> commands,
    required String accessToken,
    required String baseUrl,
  })?
  _cdpTransport;

  final HttpClient Function() _httpClientFactory;

  /// Recorded CDP command batches dispatched through this client.
  final List<({String sandboxName, List<Map<String, Object?>> commands})>
  recordedBatches =
      <({String sandboxName, List<Map<String, Object?>> commands})>[];

  /// Current bearer access token.
  String get accessToken => _accessToken;

  /// Updates the bearer access token used for subsequent requests.
  void updateAccessToken(String newToken) {
    _accessToken = newToken;
  }

  /// Sends a single CDP command (`method` + `params`) to [sandboxName].
  Future<Map<String, Object?>> makeCdpRequest(
    String sandboxName,
    String method, [
    Map<String, Object?>? params,
  ]) async {
    final List<Map<String, Object?>> results = await makeCdpBatchRequest(
      sandboxName,
      <Map<String, Object?>>[
        <String, Object?>{
          'method': method,
          'params': params ?? <String, Object?>{},
        },
      ],
    );
    return results.isNotEmpty ? results.first : <String, Object?>{};
  }

  /// Sends a batch of CDP [commands] in a single `execute` request to [sandboxName].
  ///
  /// Falls back to sequential [makeCdpRequest] execution when the batch
  /// endpoint is unavailable or fails.
  Future<List<Map<String, Object?>>> makeCdpBatchRequest(
    String sandboxName,
    List<Map<String, Object?>> commands, {
    bool stopOnError = true,
  }) async {
    recordedBatches.add((
      sandboxName: sandboxName,
      commands: List<Map<String, Object?>>.from(commands),
    ));

    if (_cdpTransport != null) {
      return _cdpTransport(
        sandboxName: sandboxName,
        commands: commands,
        accessToken: _accessToken,
        baseUrl: baseUrl,
      );
    }

    final List<Map<String, Object?>> payloadCommands = <Map<String, Object?>>[];
    for (int i = 0; i < commands.length; i++) {
      final Map<String, Object?> cmd = commands[i];
      payloadCommands.add(<String, Object?>{
        'id': i + 1,
        'method': cmd['method'],
        'params': cmd['params'] ?? <String, Object?>{},
      });
    }

    final Map<String, Object?> cdpBatchJson = <String, Object?>{
      'commands': payloadCommands,
      'stopOnError': stopOnError,
    };
    final String b64Data = base64Encode(utf8.encode(jsonEncode(cdpBatchJson)));
    final Map<String, Object?> requestBody = <String, Object?>{
      'inputs': <Map<String, Object?>>[
        <String, Object?>{
          'mimeType': 'application/json;type=cdp',
          'data': b64Data,
        },
      ],
    };

    try {
      final HttpClient httpClient = _httpClientFactory();
      try {
        final Uri uri = Uri.parse('$baseUrl/v1beta1/$sandboxName:execute');
        final HttpClientRequest request = await httpClient.postUrl(uri);
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Bearer $_accessToken',
        );
        request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
        request.add(utf8.encode(jsonEncode(requestBody)));
        final HttpClientResponse response = await request.close();
        final String responseText = await utf8.decoder.bind(response).join();
        if (response.statusCode < 200 || response.statusCode >= 300) {
          throw HttpException(
            'ExecuteSandboxEnvironment failed (${response.statusCode}): $responseText',
            uri: uri,
          );
        }
        if (responseText.trim().isEmpty) {
          return <Map<String, Object?>>[];
        }
        final Object? decoded = jsonDecode(responseText);
        if (decoded is! Map) {
          return <Map<String, Object?>>[];
        }
        final Object? outputs = decoded['outputs'];
        if (outputs is List && outputs.isNotEmpty) {
          final Object? firstOutput = outputs.first;
          if (firstOutput is Map && firstOutput['data'] is String) {
            final String decodedOutput = utf8.decode(
              base64Decode(firstOutput['data'] as String),
            );
            final Object? parsed = jsonDecode(decodedOutput);
            if (parsed is Map && parsed['responses'] is List) {
              return (parsed['responses'] as List)
                  .whereType<Map<Object?, Object?>>()
                  .map(
                    (Map<Object?, Object?> item) =>
                        item.map((Object? k, Object? v) => MapEntry('$k', v)),
                  )
                  .toList();
            }
            if (parsed is Map) {
              return <Map<String, Object?>>[
                parsed.map((Object? k, Object? v) => MapEntry('$k', v)),
              ];
            }
          }
        }
        return <Map<String, Object?>>[];
      } finally {
        httpClient.close(force: false);
      }
    } catch (_) {
      if (commands.length <= 1) {
        rethrow;
      }
      final List<Map<String, Object?>> results = <Map<String, Object?>>[];
      for (final Map<String, Object?> cmd in commands) {
        try {
          final Map<String, Object?> result = await makeCdpRequest(
            sandboxName,
            '${cmd['method'] ?? cmd['command'] ?? ''}',
            (cmd['params'] as Map?)?.cast<String, Object?>(),
          );
          results.add(<String, Object?>{'status': 'success', 'result': result});
        } catch (error) {
          results.add(<String, Object?>{
            'status': 'error',
            'error': '$error',
          });
          if (stopOnError) {
            break;
          }
        }
      }
      return results;
    }
  }

  static bool _isTransientNavigationError(Object error) {
    final String lower = '$error'.toLowerCase();
    return lower.contains('context was destroyed') ||
        lower.contains('navigation');
  }

  /// Captures a PNG screenshot from [sandboxName] via `Page.captureScreenshot`.
  Future<Uint8List?> getScreenshot(
    String sandboxName, {
    int maxRetries = 3,
  }) async {
    Object? lastError;
    for (int attempt = 0; attempt < maxRetries; attempt++) {
      try {
        final Map<String, Object?> res = await makeCdpRequest(
          sandboxName,
          'Page.captureScreenshot',
          <String, Object?>{'format': 'png'},
        );
        final Object? result = res['result'];
        if (result is Map && result['data'] is String) {
          return Uint8List.fromList(base64Decode(result['data'] as String));
        }
        return null;
      } catch (error) {
        lastError = error;
        if (_isTransientNavigationError(error) && attempt < maxRetries - 1) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
        rethrow;
      }
    }
    if (lastError != null) {
      throw lastError;
    }
    return null;
  }

  /// Retrieves the current `window.location.href` from [sandboxName].
  Future<String?> getCurrentUrl(
    String sandboxName, {
    int maxRetries = 3,
  }) async {
    Object? lastError;
    for (int attempt = 0; attempt < maxRetries; attempt++) {
      try {
        final Map<String, Object?> res = await makeCdpRequest(
          sandboxName,
          'Runtime.evaluate',
          <String, Object?>{
            'expression': 'window.location.href',
            'returnByValue': true,
          },
        );
        final Object? outerResult = res['result'];
        if (outerResult is Map) {
          final Object? innerResult = outerResult['result'];
          if (innerResult is Map && innerResult['value'] is String) {
            final String value = innerResult['value'] as String;
            return value.isEmpty ? null : value;
          }
        }
        return null;
      } catch (error) {
        lastError = error;
        if (_isTransientNavigationError(error) && attempt < maxRetries - 1) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          continue;
        }
        rethrow;
      }
    }
    if (lastError != null) {
      throw lastError;
    }
    return null;
  }

  /// Navigates [sandboxName] to [url], prepending `https://` when no scheme is present.
  Future<void> navigate(String sandboxName, String url) async {
    final String normalizedUrl =
        (url.startsWith('http://') || url.startsWith('https://'))
        ? url
        : 'https://$url';
    await makeCdpRequest(
      sandboxName,
      'Page.navigate',
      <String, Object?>{'url': normalizedUrl},
    );
    if (actionWaitDelay > Duration.zero) {
      await Future<void>.delayed(actionWaitDelay);
    }
  }

  /// Performs a left mouse click at `(x, y)`.
  Future<void> clickAt(String sandboxName, int x, int y) async {
    await makeCdpBatchRequest(sandboxName, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseMoved',
          'x': x,
          'y': y,
          'button': 'none',
          'buttons': 0,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mousePressed',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 1,
          'clickCount': 1,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseReleased',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 0,
          'clickCount': 1,
        },
      },
    ]);
    if (actionWaitDelay > Duration.zero) {
      await Future<void>.delayed(actionWaitDelay);
    }
  }

  /// Moves the mouse cursor to `(x, y)` without clicking.
  Future<void> hoverAt(String sandboxName, int x, int y) async {
    await makeCdpRequest(
      sandboxName,
      'Input.dispatchMouseEvent',
      <String, Object?>{'type': 'mouseMoved', 'x': x, 'y': y},
    );
  }

  /// Moves the mouse cursor to `(x, y)`.
  Future<void> move(String sandboxName, int x, int y) =>
      hoverAt(sandboxName, x, y);

  /// Presses and holds the left mouse button at `(x, y)`.
  Future<void> mouseDown(String sandboxName, int x, int y) async {
    await makeCdpBatchRequest(sandboxName, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseMoved',
          'x': x,
          'y': y,
          'button': 'none',
          'buttons': 0,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mousePressed',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 1,
          'clickCount': 1,
        },
      },
    ]);
  }

  /// Releases the left mouse button at `(x, y)`.
  Future<void> mouseUp(String sandboxName, int x, int y) async {
    await makeCdpRequest(
      sandboxName,
      'Input.dispatchMouseEvent',
      <String, Object?>{
        'type': 'mouseReleased',
        'x': x,
        'y': y,
        'button': 'left',
        'buttons': 0,
        'clickCount': 1,
      },
    );
  }

  /// Performs a right-click (context click) at `(x, y)`.
  Future<void> contextClick(String sandboxName, int x, int y) async {
    await makeCdpBatchRequest(sandboxName, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseMoved',
          'x': x,
          'y': y,
          'button': 'none',
          'buttons': 0,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mousePressed',
          'x': x,
          'y': y,
          'button': 'right',
          'buttons': 2,
          'clickCount': 1,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseReleased',
          'x': x,
          'y': y,
          'button': 'right',
          'buttons': 0,
          'clickCount': 1,
        },
      },
    ]);
  }

  /// Performs a double-click at `(x, y)`.
  Future<void> doubleClick(String sandboxName, int x, int y) async {
    await makeCdpBatchRequest(sandboxName, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseMoved',
          'x': x,
          'y': y,
          'button': 'none',
          'buttons': 0,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mousePressed',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 1,
          'clickCount': 1,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseReleased',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 0,
          'clickCount': 1,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mousePressed',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 1,
          'clickCount': 2,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseReleased',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 0,
          'clickCount': 2,
        },
      },
    ]);
  }

  /// Performs a triple-click at `(x, y)`.
  Future<void> tripleClick(String sandboxName, int x, int y) async {
    await makeCdpBatchRequest(sandboxName, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseMoved',
          'x': x,
          'y': y,
          'button': 'none',
          'buttons': 0,
        },
      },
      for (int count = 1; count <= 3; count++) ...<Map<String, Object?>>[
        <String, Object?>{
          'method': 'Input.dispatchMouseEvent',
          'params': <String, Object?>{
            'type': 'mousePressed',
            'x': x,
            'y': y,
            'button': 'left',
            'buttons': 1,
            'clickCount': count,
          },
        },
        <String, Object?>{
          'method': 'Input.dispatchMouseEvent',
          'params': <String, Object?>{
            'type': 'mouseReleased',
            'x': x,
            'y': y,
            'button': 'left',
            'buttons': 0,
            'clickCount': count,
          },
        },
      ],
    ]);
  }

  /// Performs a middle mouse button click at `(x, y)`.
  Future<void> middleClick(String sandboxName, int x, int y) async {
    await makeCdpBatchRequest(sandboxName, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseMoved',
          'x': x,
          'y': y,
          'button': 'none',
          'buttons': 0,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mousePressed',
          'x': x,
          'y': y,
          'button': 'middle',
          'buttons': 4,
          'clickCount': 1,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseReleased',
          'x': x,
          'y': y,
          'button': 'middle',
          'buttons': 0,
          'clickCount': 1,
        },
      },
    ]);
  }

  /// Types [text] into the currently focused element in [sandboxName].
  Future<void> typeText(
    String sandboxName,
    String text, {
    bool pressEnter = false,
    bool clearBeforeTyping = false,
  }) async {
    final List<Map<String, Object?>> commands = <Map<String, Object?>>[];
    if (clearBeforeTyping) {
      final Map<String, Object> backSpec = cdpSpecialKeys['backspace']!;
      commands.addAll(<Map<String, Object?>>[
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{
            'type': 'keyDown',
            'modifiers': 2,
            'key': 'a',
            'code': 'KeyA',
            'windowsVirtualKeyCode': 65,
          },
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{
            'type': 'keyUp',
            'modifiers': 0,
            'key': 'a',
            'code': 'KeyA',
            'windowsVirtualKeyCode': 65,
          },
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyDown', ...backSpec},
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyUp', ...backSpec},
        },
      ]);
    }
    commands.add(<String, Object?>{
      'method': 'Input.insertText',
      'params': <String, Object?>{'text': text},
    });
    if (pressEnter) {
      final Map<String, Object> enterSpec = cdpSpecialKeys['enter']!;
      commands.addAll(<Map<String, Object?>>[
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyDown', ...enterSpec},
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyUp', ...enterSpec},
        },
      ]);
    }
    await makeCdpBatchRequest(sandboxName, commands);
  }

  /// Clicks at `(x, y)`, optionally clears existing input, and types [text].
  Future<void> typeTextAt(
    String sandboxName,
    int x,
    int y,
    String text, {
    bool pressEnter = true,
    bool clearBeforeTyping = true,
  }) async {
    await clickAt(sandboxName, x, y);
    final List<Map<String, Object?>> commands = <Map<String, Object?>>[];
    if (clearBeforeTyping) {
      final Map<String, Object> backSpec = cdpSpecialKeys['backspace']!;
      commands.addAll(<Map<String, Object?>>[
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{
            'type': 'keyDown',
            'modifiers': 2,
            'key': 'a',
            'code': 'KeyA',
            'windowsVirtualKeyCode': 65,
          },
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{
            'type': 'keyUp',
            'modifiers': 0,
            'key': 'a',
            'code': 'KeyA',
            'windowsVirtualKeyCode': 65,
          },
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyDown', ...backSpec},
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyUp', ...backSpec},
        },
      ]);
    }
    commands.add(<String, Object?>{
      'method': 'Input.insertText',
      'params': <String, Object?>{'text': text},
    });
    if (pressEnter) {
      final Map<String, Object> enterSpec = cdpSpecialKeys['enter']!;
      commands.addAll(<Map<String, Object?>>[
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyDown', ...enterSpec},
        },
        <String, Object?>{
          'method': 'Input.dispatchKeyEvent',
          'params': <String, Object?>{'type': 'keyUp', ...enterSpec},
        },
      ]);
    }
    await makeCdpBatchRequest(sandboxName, commands);
  }

  Map<String, Object?> _buildKeyParams(
    String key,
    String eventType, {
    int modifiers = 0,
  }) {
    final String kLower = key.toLowerCase();
    final Map<String, Object?> params = <String, Object?>{
      'type': eventType,
      'modifiers': modifiers,
    };
    if (cdpSpecialKeys.containsKey(kLower)) {
      params.addAll(cdpSpecialKeys[kLower]!);
    } else if (key.length == 1) {
      params['key'] = key;
      if (eventType == 'keyDown' && modifiers == 0) {
        params['text'] = key;
      }
      if (RegExp(r'^[a-zA-Z]$').hasMatch(key)) {
        params['code'] = 'Key${key.toUpperCase()}';
        params['windowsVirtualKeyCode'] = key.toUpperCase().codeUnitAt(0);
      } else if (RegExp(r'^[0-9]$').hasMatch(key)) {
        params['code'] = 'Digit$key';
        params['windowsVirtualKeyCode'] = key.codeUnitAt(0);
      }
    } else {
      params['key'] = key;
    }
    return params;
  }

  /// Presses and releases a single [key].
  Future<void> pressKey(String sandboxName, String key) async {
    await makeCdpBatchRequest(sandboxName, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchKeyEvent',
        'params': _buildKeyParams(key, 'keyDown'),
      },
      <String, Object?>{
        'method': 'Input.dispatchKeyEvent',
        'params': _buildKeyParams(key, 'keyUp'),
      },
    ]);
  }

  /// Presses and holds a single [key].
  Future<void> keyDown(String sandboxName, String key) async {
    await makeCdpRequest(
      sandboxName,
      'Input.dispatchKeyEvent',
      _buildKeyParams(key, 'keyDown'),
    );
  }

  /// Releases a single [key].
  Future<void> keyUp(String sandboxName, String key) async {
    await makeCdpRequest(
      sandboxName,
      'Input.dispatchKeyEvent',
      _buildKeyParams(key, 'keyUp'),
    );
  }

  /// Scrolls at `(x, y)` in [direction] (`up`, `down`, `left`, `right`) by [magnitude].
  Future<void> scrollAt(
    String sandboxName,
    int x,
    int y,
    String direction,
    int magnitude,
  ) async {
    int dx = 0;
    int dy = 0;
    switch (direction.toLowerCase()) {
      case 'down':
        dy = magnitude;
      case 'up':
        dy = -magnitude;
      case 'right':
        dx = magnitude;
      case 'left':
        dx = -magnitude;
    }
    await makeCdpRequest(
      sandboxName,
      'Input.dispatchMouseEvent',
      <String, Object?>{
        'type': 'mouseWheel',
        'x': x,
        'y': y,
        'deltaX': dx,
        'deltaY': dy,
      },
    );
  }

  /// Navigates one step back in the browser history.
  ///
  /// Returns `true` if navigation occurred, or `false` if already at the start.
  Future<bool> goBack(String sandboxName) async {
    final Map<String, Object?> historyRes = await makeCdpRequest(
      sandboxName,
      'Page.getNavigationHistory',
    );
    final Object? result = historyRes['result'];
    if (result is! Map) {
      return false;
    }
    final int currentIndex = (result['currentIndex'] as num?)?.toInt() ?? 0;
    final Object? entries = result['entries'];
    if (entries is! List || currentIndex <= 0 || currentIndex >= entries.length) {
      return false;
    }
    final Object? targetEntry = entries[currentIndex - 1];
    if (targetEntry is! Map || targetEntry['id'] == null) {
      return false;
    }
    await makeCdpRequest(
      sandboxName,
      'Page.navigateToHistoryEntry',
      <String, Object?>{'entryId': targetEntry['id']},
    );
    return true;
  }

  /// Navigates one step forward in the browser history.
  ///
  /// Returns `true` if navigation occurred, or `false` if already at the end.
  Future<bool> goForward(String sandboxName) async {
    final Map<String, Object?> historyRes = await makeCdpRequest(
      sandboxName,
      'Page.getNavigationHistory',
    );
    final Object? result = historyRes['result'];
    if (result is! Map) {
      return false;
    }
    final int currentIndex = (result['currentIndex'] as num?)?.toInt() ?? 0;
    final Object? entries = result['entries'];
    if (entries is! List || currentIndex + 1 >= entries.length) {
      return false;
    }
    final Object? targetEntry = entries[currentIndex + 1];
    if (targetEntry is! Map || targetEntry['id'] == null) {
      return false;
    }
    await makeCdpRequest(
      sandboxName,
      'Page.navigateToHistoryEntry',
      <String, Object?>{'entryId': targetEntry['id']},
    );
    return true;
  }

  /// Dispatches a chord of [keys] (e.g. `['Control', 'c']`).
  Future<void> keyCombination(String sandboxName, List<String> keys) async {
    int currentModifiers = 0;
    final List<Map<String, Object?>> downEvents = <Map<String, Object?>>[];
    final List<Map<String, Object?>> upEvents = <Map<String, Object?>>[];

    for (final String k in keys) {
      final String kLower = k.toLowerCase();
      final int modBit = cdpModifierBitflags[kLower] ?? 0;
      final Map<String, Object?> downParams = _buildKeyParams(
        k,
        'keyDown',
        modifiers: currentModifiers,
      );
      currentModifiers |= modBit;
      downEvents.add(<String, Object?>{
        'method': 'Input.dispatchKeyEvent',
        'params': downParams,
      });

      final Map<String, Object?> upParams = _buildKeyParams(
        k,
        'keyUp',
        modifiers: currentModifiers & ~modBit,
      );
      upEvents.insert(0, <String, Object?>{
        'method': 'Input.dispatchKeyEvent',
        'params': upParams,
      });
    }

    final List<Map<String, Object?>> allEvents = <Map<String, Object?>>[
      ...downEvents,
      ...upEvents,
    ];
    if (allEvents.isNotEmpty) {
      await makeCdpBatchRequest(sandboxName, allEvents);
    }
  }

  /// Drags from `(x, y)` to `(destinationX, destinationY)`.
  Future<void> dragAndDrop(
    String sandboxName,
    int x,
    int y,
    int destinationX,
    int destinationY,
  ) async {
    const int steps = 10;
    final List<Map<String, Object?>> commands = <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseMoved',
          'x': x,
          'y': y,
          'button': 'none',
          'buttons': 0,
        },
      },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mousePressed',
          'x': x,
          'y': y,
          'button': 'left',
          'buttons': 1,
          'clickCount': 1,
        },
      },
      for (int i = 1; i <= steps; i++)
        <String, Object?>{
          'method': 'Input.dispatchMouseEvent',
          'params': <String, Object?>{
            'type': 'mouseMoved',
            'x': (x + (destinationX - x) * i / steps).toInt(),
            'y': (y + (destinationY - y) * i / steps).toInt(),
            'button': 'left',
            'buttons': 1,
          },
        },
      <String, Object?>{
        'method': 'Input.dispatchMouseEvent',
        'params': <String, Object?>{
          'type': 'mouseReleased',
          'x': destinationX,
          'y': destinationY,
          'button': 'left',
          'buttons': 0,
          'clickCount': 1,
        },
      },
    ];
    await makeCdpBatchRequest(sandboxName, commands);
  }

  /// Performs a browser health check on [sandboxName].
  Future<bool> healthCheck(String sandboxName) async {
    try {
      final Map<String, Object?> res = await makeCdpRequest(
        sandboxName,
        'Browser.getVersion',
      );
      return res['result'] is Map;
    } on Object {
      return false;
    }
  }
}

/// Idiomatic alias for [SandboxClient].
typedef VmaasSandboxClient = SandboxClient;

/// Interface for Vertex AI Agent Engine control-plane operations used by [SandboxManager].
abstract interface class VmaasVertexAiControlClient {
  /// Lists existing Agent Engines (`reasoningEngines`).
  Future<List<Map<String, Object?>>> listAgentEngines();

  /// Creates an Agent Engine with [displayName] and returns its resource name.
  Future<String> createAgentEngine({required String displayName});

  /// Lists sandbox environment templates under [agentEngineName].
  Future<List<Map<String, Object?>>> listSandboxTemplates(
    String agentEngineName,
  );

  /// Creates a sandbox environment template under [agentEngineName].
  Future<String> createSandboxTemplate({
    required String agentEngineName,
    required String displayName,
    required Map<String, Object?> config,
  });

  /// Creates a sandbox environment under [agentEngineName].
  Future<String> createSandbox({
    required String agentEngineName,
    required String displayName,
    required Map<String, Object?> spec,
    String? serviceAccountEmail,
    Duration? ttl,
  });

  /// Returns the metadata map for [sandboxName] (including `'state'`).
  Future<Map<String, Object?>> getSandbox(String sandboxName);

  /// Pauses [sandboxName].
  Future<void> pauseSandbox(String sandboxName);

  /// Resumes [sandboxName].
  Future<void> resumeSandbox(String sandboxName);

  /// Deletes [sandboxName].
  Future<void> deleteSandbox(String sandboxName);

  /// Executes a bash command inside [sandboxName].
  Future<({String stdout, String stderr})> executeBash({
    required String sandboxName,
    required String command,
  });
}

/// Default in-memory implementation of [VmaasVertexAiControlClient].
class InMemoryVmaasVertexAiControlClient implements VmaasVertexAiControlClient {
  /// Creates an [InMemoryVmaasVertexAiControlClient].
  InMemoryVmaasVertexAiControlClient({
    this.projectId = 'test-project',
    this.location = 'us-central1',
  });

  /// Google Cloud project ID.
  final String projectId;

  /// Google Cloud region.
  final String location;

  final List<Map<String, Object?>> _engines = <Map<String, Object?>>[];
  final Map<String, List<Map<String, Object?>>> _templatesByEngine =
      <String, List<Map<String, Object?>>>{};
  final Map<String, Map<String, Object?>> _sandboxes =
      <String, Map<String, Object?>>{};
  int _counter = 0;

  @override
  Future<List<Map<String, Object?>>> listAgentEngines() async =>
      List<Map<String, Object?>>.from(_engines);

  @override
  Future<String> createAgentEngine({required String displayName}) async {
    _counter += 1;
    final String name =
        'projects/$projectId/locations/$location/reasoningEngines/engine_$_counter';
    _engines.add(<String, Object?>{'name': name, 'displayName': displayName});
    return name;
  }

  @override
  Future<List<Map<String, Object?>>> listSandboxTemplates(
    String agentEngineName,
  ) async {
    return List<Map<String, Object?>>.from(
      _templatesByEngine[agentEngineName] ?? const <Map<String, Object?>>[],
    );
  }

  @override
  Future<String> createSandboxTemplate({
    required String agentEngineName,
    required String displayName,
    required Map<String, Object?> config,
  }) async {
    _counter += 1;
    final String name =
        '$agentEngineName/sandboxEnvironmentTemplates/tmpl_$_counter';
    _templatesByEngine
        .putIfAbsent(agentEngineName, () => <Map<String, Object?>>[])
        .add(<String, Object?>{
          'name': name,
          'displayName': displayName,
          'state': 'ACTIVE',
          'config': config,
        });
    return name;
  }

  @override
  Future<String> createSandbox({
    required String agentEngineName,
    required String displayName,
    required Map<String, Object?> spec,
    String? serviceAccountEmail,
    Duration? ttl,
  }) async {
    _counter += 1;
    final String name = '$agentEngineName/sandboxEnvironments/sbx_$_counter';
    _sandboxes[name] = <String, Object?>{
      'name': name,
      'displayName': displayName,
      'state': 'STATE_RUNNING',
      'spec': spec,
      'serviceAccountEmail': ?serviceAccountEmail,
      if (ttl != null) 'ttlSeconds': ttl.inSeconds,
    };
    return name;
  }

  @override
  Future<Map<String, Object?>> getSandbox(String sandboxName) async {
    final Map<String, Object?>? sbx = _sandboxes[sandboxName];
    if (sbx == null) {
      throw AgentEngineSandboxApiException(
        code: 404,
        message: 'Sandbox not found: $sandboxName',
      );
    }
    return Map<String, Object?>.from(sbx);
  }

  @override
  Future<void> pauseSandbox(String sandboxName) async {
    final Map<String, Object?> sbx = await getSandbox(sandboxName);
    sbx['state'] = 'STATE_PAUSED';
    _sandboxes[sandboxName] = sbx;
  }

  @override
  Future<void> resumeSandbox(String sandboxName) async {
    final Map<String, Object?> sbx = await getSandbox(sandboxName);
    sbx['state'] = 'STATE_RUNNING';
    _sandboxes[sandboxName] = sbx;
  }

  @override
  Future<void> deleteSandbox(String sandboxName) async {
    _sandboxes.remove(sandboxName);
  }

  @override
  Future<({String stdout, String stderr})> executeBash({
    required String sandboxName,
    required String command,
  }) async {
    await getSandbox(sandboxName);
    return (stdout: '', stderr: '');
  }
}

/// Live Vertex AI `v1beta1` REST implementation of [VmaasVertexAiControlClient].
class HttpVmaasVertexAiControlClient implements VmaasVertexAiControlClient {
  /// Creates an [HttpVmaasVertexAiControlClient].
  HttpVmaasVertexAiControlClient({
    required this.projectId,
    this.location = 'us-central1',
    this.accessToken,
    HttpClient Function()? httpClientFactory,
    this.lroPollInterval = const Duration(milliseconds: 500),
    this.lroTimeout = const Duration(seconds: 120),
  }) : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  /// Google Cloud project ID.
  final String projectId;

  /// Google Cloud location.
  final String location;

  /// Optional OAuth2 access token override (defaults to ADC).
  final String? accessToken;
  final HttpClient Function() _httpClientFactory;

  /// Interval between Vertex AI LRO status polls.
  final Duration lroPollInterval;

  /// Maximum duration to wait for a Vertex AI LRO to complete.
  final Duration lroTimeout;

  String get _baseUrl => 'https://$location-aiplatform.googleapis.com/v1beta1';

  Uri _uri(String path) {
    final String clean = path.startsWith('/') ? path.substring(1) : path;
    return Uri.parse('$_baseUrl/$clean');
  }

  Future<Map<String, Object?>> _requestJson(
    String method,
    Uri uri, {
    Map<String, Object?>? body,
  }) async {
    final String token = (accessToken != null && accessToken!.isNotEmpty)
        ? accessToken!
        : await resolveDefaultGoogleAccessToken(
            scopes: const <String>[
              'https://www.googleapis.com/auth/cloud-platform',
            ],
          );
    final HttpClient httpClient = _httpClientFactory();
    try {
      final HttpClientRequest request = await httpClient.openUrl(
        method.toUpperCase(),
        uri,
      );
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
      }
      final HttpClientResponse response = await request.close();
      final String text = await utf8.decoder.bind(response).join();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw AgentEngineSandboxApiException(
          code: response.statusCode,
          message: 'Vertex AI VMaaS control API error: $text',
        );
      }
      if (text.trim().isEmpty) {
        return const <String, Object?>{};
      }
      final Object? decoded = jsonDecode(text);
      if (decoded is Map) {
        return decoded.map(
          (Object? k, Object? v) => MapEntry('$k', v),
        );
      }
      return const <String, Object?>{};
    } finally {
      httpClient.close(force: false);
    }
  }

  Future<Map<String, Object?>> _pollLro(Map<String, Object?> op) async {
    if (op['error'] != null) {
      throw AgentEngineSandboxApiException(
        message: 'Vertex AI LRO failed: ${op['error']}',
      );
    }
    if (op['done'] == true) {
      return op;
    }
    final Object? opName = op['name'];
    if (opName is! String || !opName.contains('/operations/')) {
      return op;
    }
    final Stopwatch stopwatch = Stopwatch()..start();
    while (stopwatch.elapsed < lroTimeout) {
      if (lroPollInterval > Duration.zero) {
        await Future<void>.delayed(lroPollInterval);
      }
      final Map<String, Object?> current = await _requestJson(
        'GET',
        _uri(opName),
      );
      if (current['error'] != null) {
        throw AgentEngineSandboxApiException(
          message: 'Vertex AI LRO failed: ${current['error']}',
        );
      }
      if (current['done'] == true) {
        return current;
      }
    }
    throw TimeoutException(
      'Timed out waiting for Vertex AI operation $opName.',
      lroTimeout,
    );
  }

  @override
  Future<List<Map<String, Object?>>> listAgentEngines() async {
    final Map<String, Object?> payload = await _requestJson(
      'GET',
      _uri('projects/$projectId/locations/$location/reasoningEngines'),
    );
    final Object? raw = payload['reasoningEngines'];
    if (raw is! List) {
      return const <Map<String, Object?>>[];
    }
    return raw
        .whereType<Map>()
        .map(
          (Map item) => item.map((Object? k, Object? v) => MapEntry('$k', v)),
        )
        .toList();
  }

  @override
  Future<String> createAgentEngine({required String displayName}) async {
    final Map<String, Object?> initialOp = await _requestJson(
      'POST',
      _uri('projects/$projectId/locations/$location/reasoningEngines'),
      body: <String, Object?>{'displayName': displayName},
    );
    final Map<String, Object?> op = await _pollLro(initialOp);
    final Object? response = op['response'];
    if (response is Map) {
      final Object? rawName = response['name'];
      final Object? state = response['state'];
      if (rawName is String &&
          rawName.isNotEmpty &&
          (state == null || state == 'ACTIVE')) {
        return rawName;
      }
    }
    throw AgentEngineSandboxApiException(
      message:
          'Failed to create sandbox template $displayName: ${op['error']}',
    );
  }

  @override
  Future<List<Map<String, Object?>>> listSandboxTemplates(
    String agentEngineName,
  ) async {
    final Map<String, Object?> payload = await _requestJson(
      'GET',
      _uri('$agentEngineName/sandboxEnvironmentTemplates'),
    );
    final Object? raw = payload['sandboxEnvironmentTemplates'];
    if (raw is! List) {
      return const <Map<String, Object?>>[];
    }
    return raw
        .whereType<Map>()
        .map(
          (Map item) => item.map((Object? k, Object? v) => MapEntry('$k', v)),
        )
        .toList();
  }

  @override
  Future<String> createSandboxTemplate({
    required String agentEngineName,
    required String displayName,
    required Map<String, Object?> config,
  }) async {
    final Map<String, Object?> initialOp = await _requestJson(
      'POST',
      _uri('$agentEngineName/sandboxEnvironmentTemplates'),
      body: <String, Object?>{
        'displayName': displayName,
        ...config,
      },
    );
    final Map<String, Object?> op = await _pollLro(initialOp);
    final Object? response = op['response'];
    if (response is Map) {
      final Object? rawName = response['name'];
      final Object? state = response['state'];
      if (rawName is String &&
          rawName.isNotEmpty &&
          (state == null || state == 'ACTIVE')) {
        return rawName;
      }
    }
    throw AgentEngineSandboxApiException(
      message:
          'Failed to create sandbox template $displayName: ${op['error']}',
    );
  }

  @override
  Future<String> createSandbox({
    required String agentEngineName,
    required String displayName,
    required Map<String, Object?> spec,
    String? serviceAccountEmail,
    Duration? ttl,
  }) async {
    final Map<String, Object?> initialOp = await _requestJson(
      'POST',
      _uri('$agentEngineName/sandboxEnvironments'),
      body: <String, Object?>{
        'displayName': displayName,
        ...spec,
        if (serviceAccountEmail != null && serviceAccountEmail.isNotEmpty)
          'serviceAccountEmail': serviceAccountEmail,
        if (ttl != null) 'ttl': '${ttl.inSeconds}s',
      },
    );
    final Map<String, Object?> op = await _pollLro(initialOp);
    final Object? response = op['response'];
    if (response is Map) {
      final Object? rawName = response['name'];
      final Object? state = response['state'];
      if (rawName is String &&
          rawName.isNotEmpty &&
          (state == null || state == 'ACTIVE')) {
        return rawName;
      }
    }
    throw AgentEngineSandboxApiException(
      message:
          'Failed to create sandbox template $displayName: ${op['error']}',
    );
  }

  @override
  Future<Map<String, Object?>> getSandbox(String sandboxName) {
    return _requestJson('GET', _uri(sandboxName));
  }

  @override
  Future<void> pauseSandbox(String sandboxName) async {
    final Map<String, Object?> op = await _requestJson(
      'POST',
      _uri('$sandboxName:pause'),
      body: const <String, Object?>{},
    );
    await _pollLro(op);
  }

  @override
  Future<void> resumeSandbox(String sandboxName) async {
    final Map<String, Object?> op = await _requestJson(
      'POST',
      _uri('$sandboxName:resume'),
      body: const <String, Object?>{},
    );
    await _pollLro(op);
  }

  @override
  Future<void> deleteSandbox(String sandboxName) async {
    final Map<String, Object?> op = await _requestJson(
      'DELETE',
      _uri(sandboxName),
    );
    await _pollLro(op);
  }

  @override
  Future<({String stdout, String stderr})> executeBash({
    required String sandboxName,
    required String command,
  }) async {
    final Map<String, Object?> response = await _requestJson(
      'POST',
      _uri('$sandboxName:executeCode'),
      body: <String, Object?>{
        'inputs': <String, Object?>{'command': command},
      },
    );
    if (response.containsKey('stdout') || response.containsKey('stderr')) {
      return (
        stdout: '${response['stdout'] ?? ''}',
        stderr: '${response['stderr'] ?? ''}',
      );
    }
    final Object? outputs = response['outputs'];
    if (outputs is List && outputs.isNotEmpty) {
      final Object? first = outputs.first;
      if (first is Map && first['data'] is String) {
        try {
          final Object? parsed = jsonDecode(
            utf8.decode(base64Decode(first['data'] as String)),
          );
          if (parsed is Map) {
            return (
              stdout: '${parsed['stdout'] ?? ''}',
              stderr: '${parsed['stderr'] ?? ''}',
            );
          }
        } catch (_) {
          // Fall through to raw empty strings.
        }
      }
    }
    return const (stdout: '', stderr: '');
  }
}

/// Manages the lifecycle of Vertex AI Agent Engine sandboxes, templates, and
/// parent engines for computer-use and container workloads.
///
/// ```dart
/// final manager = SandboxManager(
///   projectId: 'my-project',
///   location: 'us-central1',
/// );
/// final sandboxName = await manager.createSandbox();
/// ```
class SandboxManager {
  /// Creates a [SandboxManager].
  SandboxManager({
    this.projectId,
    this.location = 'us-central1',
    this.serviceAccountEmail,
    this.agentEngineName = 'computer_use_engine',
    this.shellTemplateName = 'shell_template',
    this.customContainerTemplateName = 'computer_use_template',
    this.imageUri,
    VmaasVertexAiControlClient? controlClient,
  }) : _ownsClient = controlClient == null,
       _controlClient =
           controlClient ??
           HttpVmaasVertexAiControlClient(
             projectId: projectId ?? 'default-project',
             location: location,
           );

  /// Google Cloud project ID.
  final String? projectId;

  /// Google Cloud region.
  final String location;

  /// Optional service account email attached to created sandboxes.
  final String? serviceAccountEmail;

  /// Display name of the default parent Agent Engine.
  final String agentEngineName;

  /// Display name of the default shell template.
  final String shellTemplateName;

  /// Display name of the default custom container template.
  final String customContainerTemplateName;

  /// Optional custom container image URI.
  final String? imageUri;

  final bool _ownsClient;
  final VmaasVertexAiControlClient _controlClient;

  /// Underlying [VmaasVertexAiControlClient].
  VmaasVertexAiControlClient get controlClient => _controlClient;

  /// Returns a serializable state snapshot matching Python's `__getstate__`.
  ///
  /// Throws an [UnsupportedError] if this manager was constructed with an
  /// external [controlClient], since live clients cannot be serialized.
  Map<String, Object?> toSerializableState() {
    if (!_ownsClient) {
      throw UnsupportedError(
        'A SandboxManager given a client, such as the one of an '
        'AgentEngineEnvironment given vertexai_client, cannot be serialized, '
        'since an Agent Platform client cannot be. Pass projectId and '
        'location instead of a client, for example to deploy the agent.',
      );
    }
    return <String, Object?>{
      'projectId': projectId,
      'location': location,
      'serviceAccountEmail': serviceAccountEmail,
      'agentEngineName': agentEngineName,
      'shellTemplateName': shellTemplateName,
      'customContainerTemplateName': customContainerTemplateName,
      'imageUri': imageUri,
    };
  }

  /// Restores a [SandboxManager] from [state] produced by
  /// [toSerializableState], creating a fresh local control client.
  static SandboxManager fromSerializableState(Map<String, Object?> state) {
    return SandboxManager(
      projectId: state['projectId'] as String?,
      location: (state['location'] as String?) ?? 'us-central1',
      serviceAccountEmail: state['serviceAccountEmail'] as String?,
      agentEngineName:
          (state['agentEngineName'] as String?) ?? 'computer_use_engine',
      shellTemplateName:
          (state['shellTemplateName'] as String?) ?? 'shell_template',
      customContainerTemplateName:
          (state['customContainerTemplateName'] as String?) ??
          'computer_use_template',
      imageUri: state['imageUri'] as String?,
    );
  }

  static Object? _canonicalizeJson(Object? value) {
    if (value is Map) {
      final List<String> keys = value.keys.map((Object? k) => '$k').toList()
        ..sort();
      return <String, Object?>{
        for (final String k in keys) k: _canonicalizeJson(value[k]),
      };
    }
    if (value is List) {
      return value.map(_canonicalizeJson).toList();
    }
    return value;
  }

  static String _templateDisplayName(
    String prefix,
    Map<String, Object?> config,
  ) {
    final String canonical = jsonEncode(_canonicalizeJson(config));
    final String digest = sha256
        .convert(utf8.encode(canonical))
        .toString()
        .substring(0, 12);
    return '$prefix-$digest';
  }

  static String _parentAgentEngineName(String resourceName) {
    final int idx = resourceName.indexOf('/sandboxEnvironment');
    if (idx < 0) {
      throw ArgumentError.value(
        resourceName,
        'resourceName',
        '$resourceName is not an Agent Engine sandbox template or snapshot name.',
      );
    }
    final String engineName = resourceName.substring(0, idx);
    if (!engineName.contains('/reasoningEngines/')) {
      throw ArgumentError.value(
        resourceName,
        'resourceName',
        '$resourceName is not an Agent Engine sandbox template or snapshot name.',
      );
    }
    return engineName;
  }

  /// Finds or creates an Agent Engine matching [agentEngineName].
  Future<String> getAgentEngineName() async {
    final List<Map<String, Object?>> engines = await _controlClient
        .listAgentEngines();
    for (final Map<String, Object?> engine in engines) {
      if (engine['displayName'] == agentEngineName &&
          engine['name'] is String) {
        return engine['name'] as String;
      }
    }
    return _controlClient.createAgentEngine(displayName: agentEngineName);
  }

  /// Finds or creates a shell sandbox template under [engineName].
  Future<String> getShellTemplateName(String engineName) async {
    final Map<String, Object?> config = <String, Object?>{
      'default_container_environment': <String, Object?>{
        'default_container_category': 'SHELL',
      },
    };
    final String displayName = _templateDisplayName(shellTemplateName, config);
    final List<Map<String, Object?>> templates = await _controlClient
        .listSandboxTemplates(engineName);
    for (final Map<String, Object?> tmpl in templates) {
      if (tmpl['displayName'] == displayName &&
          tmpl['state'] == 'ACTIVE' &&
          tmpl['name'] is String &&
          (tmpl['name'] as String).isNotEmpty) {
        return tmpl['name'] as String;
      }
    }
    return _controlClient.createSandboxTemplate(
      agentEngineName: engineName,
      displayName: displayName,
      config: config,
    );
  }

  /// Finds or creates a custom container sandbox template under [engineName].
  Future<String> getCustomContainerTemplateName(String engineName) async {
    if (imageUri == null || imageUri!.isEmpty) {
      throw ArgumentError(
        'Cannot create a new CustomContainerTemplate without an imageUri. '
        'Either provide an existing sandboxTemplateName or specify an imageUri.',
      );
    }
    final Map<String, Object?> config = <String, Object?>{
      'custom_container_environment': <String, Object?>{
        'custom_container_spec': <String, Object?>{'image_uri': imageUri},
      },
    };
    final String displayName = _templateDisplayName(
      customContainerTemplateName,
      config,
    );
    final List<Map<String, Object?>> templates = await _controlClient
        .listSandboxTemplates(engineName);
    for (final Map<String, Object?> tmpl in templates) {
      if (tmpl['displayName'] == displayName &&
          tmpl['state'] == 'ACTIVE' &&
          tmpl['name'] is String &&
          (tmpl['name'] as String).isNotEmpty) {
        return tmpl['name'] as String;
      }
    }
    return _controlClient.createSandboxTemplate(
      agentEngineName: engineName,
      displayName: displayName,
      config: config,
    );
  }

  /// Creates a new sandbox and returns its resource name.
  Future<String> createSandbox({
    String? sandboxTemplateName,
    String? sandboxSnapshotName,
    int ttlSeconds = 3600,
    bool useShell = false,
  }) async {
    final bool hasTemplate =
        sandboxTemplateName != null && sandboxTemplateName.isNotEmpty;
    final bool hasSnapshot =
        sandboxSnapshotName != null && sandboxSnapshotName.isNotEmpty;
    if (hasTemplate && hasSnapshot) {
      throw ArgumentError(
        'Exactly one of sandboxTemplateName and sandboxSnapshotName must be set.',
      );
    }

    final String engineName;
    final Map<String, Object?> spec;
    if (hasTemplate) {
      engineName = _parentAgentEngineName(sandboxTemplateName);
      spec = <String, Object?>{
        'sandbox_environment_template': sandboxTemplateName,
      };
    } else if (hasSnapshot) {
      engineName = _parentAgentEngineName(sandboxSnapshotName);
      spec = <String, Object?>{
        'sandbox_environment_snapshot': sandboxSnapshotName,
      };
    } else {
      engineName = await getAgentEngineName();
      final String templateName = useShell
          ? await getShellTemplateName(engineName)
          : await getCustomContainerTemplateName(engineName);
      spec = <String, Object?>{
        'sandbox_environment_template': templateName,
      };
    }

    return _controlClient.createSandbox(
      agentEngineName: engineName,
      displayName: useShell ? 'shell_sandbox' : 'computer_use_sandbox',
      spec: spec,
      serviceAccountEmail: serviceAccountEmail,
      ttl: Duration(seconds: ttlSeconds),
    );
  }

  /// Returns the current lifecycle state of [sandboxName] (e.g. `'STATE_RUNNING'`).
  Future<String> getSandboxState(String sandboxName) async {
    final Map<String, Object?> sandbox = await _controlClient.getSandbox(
      sandboxName,
    );
    return (sandbox['state'] as String?) ?? 'STATE_UNSPECIFIED';
  }

  /// Pauses [sandboxName], returning `true` if paused or `false` if already
  /// paused/pausing.
  Future<bool> pauseSandbox(String sandboxName) async {
    final String state = await getSandboxState(sandboxName);
    if (state == 'STATE_PAUSED' || state == 'STATE_PAUSING') {
      return false;
    }
    await _controlClient.pauseSandbox(sandboxName);
    return true;
  }

  /// Resumes [sandboxName] if it is currently paused, waiting until it reaches `'STATE_RUNNING'`.
  Future<bool> resumeSandboxIfPaused(String sandboxName) async {
    try {
      final String state = await getSandboxState(sandboxName);
      if (state == 'STATE_RUNNING') {
        return true;
      }
      if (state == 'STATE_PAUSED' || state == 'STATE_PAUSING') {
        if (state == 'STATE_PAUSING') {
          await waitUntilState(sandboxName, 'STATE_PAUSED');
        }
        await _controlClient.resumeSandbox(sandboxName);
        return await waitUntilRunning(sandboxName);
      }
      if (state == 'STATE_RESUMING') {
        return await waitUntilRunning(sandboxName);
      }
      return false;
    } on Object {
      return false;
    }
  }

  /// Deletes [sandboxName].
  Future<void> deleteSandbox(String sandboxName) =>
      _controlClient.deleteSandbox(sandboxName);

  static const Set<String> _goneStates = <String>{
    'STATE_TERMINATED',
    'STATE_DELETING',
    'STATE_DELETED',
  };

  /// Returns `true` if [sandboxName] exists and has not terminated.
  Future<bool> sandboxExists(String sandboxName) async {
    try {
      final String state = await getSandboxState(sandboxName);
      return !_goneStates.contains(state);
    } on AgentEngineSandboxApiException catch (error) {
      if (error.code == 404) {
        return false;
      }
      rethrow;
    }
  }

  /// Polls until [sandboxName] reaches `'STATE_RUNNING'`.
  Future<bool> waitUntilRunning(
    String sandboxName, {
    Duration timeout = const Duration(seconds: 60),
    Duration pollInterval = const Duration(seconds: 1),
  }) async {
    final Stopwatch stopwatch = Stopwatch()..start();
    while (stopwatch.elapsed < timeout) {
      final String state = await getSandboxState(sandboxName);
      if (state == 'STATE_RUNNING') {
        return true;
      }
      if (_goneStates.contains(state)) {
        throw StateError('Sandbox $sandboxName is $state.');
      }
      if (state == 'STATE_PAUSED') {
        await resumeSandboxIfPaused(sandboxName);
        continue;
      }
      if (pollInterval > Duration.zero) {
        await Future<void>.delayed(pollInterval);
      }
    }
    return false;
  }

  /// Polls until [sandboxName] reaches [targetState].
  Future<bool> waitUntilState(
    String sandboxName,
    String targetState, {
    Duration timeout = const Duration(seconds: 60),
    Duration pollInterval = const Duration(seconds: 1),
  }) async {
    final Stopwatch stopwatch = Stopwatch()..start();
    while (stopwatch.elapsed < timeout) {
      final String state = await getSandboxState(sandboxName);
      if (state == targetState) {
        return true;
      }
      if (pollInterval > Duration.zero) {
        await Future<void>.delayed(pollInterval);
      }
    }
    return false;
  }

  /// Executes [command] inside [sandboxName] and returns `(stdout, stderr)`.
  Future<({String stdout, String stderr})> executeBash(
    String sandboxName,
    String command,
  ) {
    return _controlClient.executeBash(
      sandboxName: sandboxName,
      command: command,
    );
  }
}

/// Idiomatic alias for [SandboxManager].
typedef VmaasSandboxManager = SandboxManager;

/// [BaseComputer] implementation backed by a Vertex AI Agent Engine (VMaaS)
/// browser sandbox via Chrome DevTools Protocol (CDP).
///
/// ```dart
/// final computer = AgentEngineSandboxComputer(
///   projectId: 'my-project',
///   sandboxName:
///       'projects/my-project/locations/us-central1/reasoningEngines/1/sandboxEnvironments/2',
/// );
/// ```
class AgentEngineSandboxComputer extends BaseComputer {
  static const int _maxRememberedSessions = 1024;
  static const Duration _defaultTokenTimeout = Duration(seconds: 3600);
  static const Duration _tokenRefreshBuffer = Duration(seconds: 60);
  static final Object _boundResourcesZoneKey = Object();

  /// Runs [action] in a [Zone] with an isolated session-resource binding slot.
  static Future<T> runWithSessionScope<T>(Future<T> Function() action) {
    final List<Map<String, String>?> box = <Map<String, String>?>[null];
    return runZoned(
      action,
      zoneValues: <Object, Object?>{_boundResourcesZoneKey: box},
    );
  }

  /// Creates an [AgentEngineSandboxComputer].
  AgentEngineSandboxComputer({
    this.projectId,
    this.location = 'us-central1',
    this.serviceAccountEmail,
    String? agentEngineName,
    String? sandboxName,
    this.sandboxTemplateName,
    this.sandboxSnapshotName,
    this.sandboxTtlSeconds = 3600,
    this.searchEngineUrl = 'https://www.google.com',
    this.viewportSize = (1280, 720),
    SandboxManager? sandboxManager,
    SandboxClient? sandboxClient,
    Future<String> Function()? accessTokenProvider,
    DateTime Function()? clock,
  }) : _agentEngineName =
           agentEngineName ??
           _extractParentEngineName(sandboxName) ??
           _extractParentEngineName(sandboxTemplateName) ??
           _extractParentEngineName(sandboxSnapshotName),
       _sandboxName = sandboxName,
       _sandboxManager =
           sandboxManager ??
           SandboxManager(
             projectId: projectId,
             location: location,
             serviceAccountEmail: serviceAccountEmail,
           ),
       _suppliedSandboxClient = sandboxClient,
       _sandboxClient =
           sandboxClient ??
           SandboxClient(
             accessToken: '',
             endpoint: 'https://$location-aiplatform.googleapis.com',
           ),
       _accessTokenProvider = accessTokenProvider,
       _clock = clock ?? DateTime.now;

  static String? _extractParentEngineName(String? resourceName) {
    if (resourceName == null || resourceName.isEmpty) {
      return null;
    }
    final int idx = resourceName.indexOf('/sandboxEnvironment');
    if (idx < 0) {
      return null;
    }
    final String prefix = resourceName.substring(0, idx);
    return prefix.contains('/reasoningEngines/') ? prefix : null;
  }

  /// Google Cloud project ID.
  final String? projectId;

  /// Google Cloud region.
  final String location;

  /// Optional service account email for sandbox creation.
  final String? serviceAccountEmail;

  /// Optional sandbox template resource name.
  final String? sandboxTemplateName;

  /// Optional sandbox snapshot resource name.
  final String? sandboxSnapshotName;

  /// Sandbox TTL in seconds when creating new sandboxes.
  final int sandboxTtlSeconds;

  /// URL navigated to when [search] or [openWebBrowser] is invoked.
  final String searchEngineUrl;

  /// Screen viewport dimensions `(width, height)`.
  final (int, int) viewportSize;

  final String? _agentEngineName;
  final String? _sandboxName;
  final SandboxManager _sandboxManager;
  final SandboxClient? _suppliedSandboxClient;
  final SandboxClient _sandboxClient;
  final Future<String> Function()? _accessTokenProvider;
  final DateTime Function() _clock;

  final LinkedHashMap<(String, String, String), Map<String, String>>
  _resourcesBySession =
      LinkedHashMap<(String, String, String), Map<String, String>>();
  Map<String, String>? _lastPreparedResources;

  String? _cachedAccessToken;
  DateTime? _tokenExpiry;

  /// Active sandbox resource name, if initialized or bound.
  String? get sandboxName =>
      _sandboxName ?? _boundResources['sandboxName'];

  /// Underlying [SandboxManager].
  SandboxManager get sandboxManager => _sandboxManager;

  /// Underlying [SandboxClient].
  SandboxClient get sandboxClient => _sandboxClient;

  Map<String, String> get _boundResources {
    final Object? zoneBox = Zone.current[_boundResourcesZoneKey];
    if (zoneBox is List<Map<String, String>?> &&
        zoneBox.isNotEmpty &&
        zoneBox[0] != null) {
      return zoneBox[0]!;
    }
    return _lastPreparedResources ??= <String, String>{};
  }

  @override
  Future<void> prepare(ToolContext toolContext) async {
    final (String, String, String) key = (
      toolContext.session.appName,
      toolContext.session.userId,
      toolContext.session.id,
    );
    final Map<String, String>? existing = _resourcesBySession.remove(key);
    final Map<String, String> resources = existing ?? <String, String>{};
    _resourcesBySession[key] = resources;
    while (_resourcesBySession.length > _maxRememberedSessions) {
      _resourcesBySession.remove(_resourcesBySession.keys.first);
    }
    _lastPreparedResources = resources;
    final Object? zoneBox = Zone.current[_boundResourcesZoneKey];
    if (zoneBox is List<Map<String, String>?> && zoneBox.isNotEmpty) {
      zoneBox[0] = resources;
    }
  }

  Future<String> _getOrRefreshAccessToken() async {
    final DateTime now = _clock();
    if (_cachedAccessToken != null &&
        _tokenExpiry != null &&
        now.isBefore(_tokenExpiry!.subtract(_tokenRefreshBuffer))) {
      return _cachedAccessToken!;
    }
    final String token = _accessTokenProvider != null
        ? await _accessTokenProvider()
        : await resolveDefaultGoogleAccessToken(
            scopes: const <String>[
              'https://www.googleapis.com/auth/cloud-platform',
            ],
          );
    _cachedAccessToken = token;
    _tokenExpiry = now.add(_defaultTokenTimeout);
    return token;
  }

  Future<SandboxClient> _getSandboxClient() async {
    if (_suppliedSandboxClient == null) {
      try {
        final String token = await _getOrRefreshAccessToken();
        _sandboxClient.updateAccessToken(token);
      } catch (_) {
        _cachedAccessToken = null;
        _tokenExpiry = null;
        final String token = await _getOrRefreshAccessToken();
        _sandboxClient.updateAccessToken(token);
      }
    }
    return _sandboxClient;
  }

  Future<String> _createComputerUseSandbox() async {
    if (sandboxTemplateName != null && sandboxTemplateName!.isNotEmpty) {
      return _sandboxManager.createSandbox(
        sandboxTemplateName: sandboxTemplateName,
        ttlSeconds: sandboxTtlSeconds,
      );
    }
    if (sandboxSnapshotName != null && sandboxSnapshotName!.isNotEmpty) {
      return _sandboxManager.createSandbox(
        sandboxSnapshotName: sandboxSnapshotName,
        ttlSeconds: sandboxTtlSeconds,
      );
    }
    final String engineName =
        _agentEngineName ?? await _sandboxManager.getAgentEngineName();
    return _sandboxManager.controlClient.createSandbox(
      agentEngineName: engineName,
      displayName: 'adk_computer_use_sandbox',
      spec: const <String, Object?>{
        'computer_use_environment': <String, Object?>{},
      },
      serviceAccountEmail: serviceAccountEmail,
      ttl: Duration(seconds: sandboxTtlSeconds),
    );
  }

  @override
  Future<void> initialize() async {
    await _ensureSandbox();
  }

  Future<String> _ensureSandbox() async {
    if (_sandboxName != null && _sandboxName.isNotEmpty) {
      await _sandboxManager.resumeSandboxIfPaused(_sandboxName);
      return _sandboxName;
    }
    final Map<String, String> resources = _boundResources;
    final String? sessionSandbox = resources['sandboxName'];
    if (sessionSandbox != null && sessionSandbox.isNotEmpty) {
      await _sandboxManager.resumeSandboxIfPaused(sessionSandbox);
      return sessionSandbox;
    }
    final String created = await _createComputerUseSandbox();
    resources['sandboxName'] = created;
    return created;
  }

  @override
  Future<(int, int)> screenSize() async => viewportSize;

  @override
  Future<ComputerEnvironment> environment() async =>
      ComputerEnvironment.environmentBrowser;

  @override
  Future<ComputerState> currentState() async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    final Uint8List? screenshotBytes = await client.getScreenshot(sbx);
    final String? url = await client.getCurrentUrl(sbx);
    return ComputerState(screenshot: screenshotBytes, url: url ?? '');
  }

  /// Captures a raw PNG screenshot from the browser sandbox.
  Future<Uint8List?> takeScreenshot() async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    return client.getScreenshot(sbx);
  }

  @override
  Future<ComputerState> openWebBrowser() async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    final String? url = await client.getCurrentUrl(sbx);
    if (url == null || url.isEmpty || url == 'about:blank') {
      await client.navigate(sbx, searchEngineUrl);
    }
    return currentState();
  }

  @override
  Future<ComputerState> clickAt(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.clickAt(sbx, x, y);
    return currentState();
  }

  @override
  Future<ComputerState> hoverAt(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.hoverAt(sbx, x, y);
    return currentState();
  }

  /// Moves the mouse cursor to `(x, y)` and returns the updated [ComputerState].
  Future<ComputerState> move(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.move(sbx, x, y);
    return currentState();
  }

  /// Presses and holds the left mouse button at `(x, y)`.
  Future<ComputerState> mouseDown(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.mouseDown(sbx, x, y);
    return currentState();
  }

  /// Releases the left mouse button at `(x, y)`.
  Future<ComputerState> mouseUp(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.mouseUp(sbx, x, y);
    return currentState();
  }

  /// Performs a right-click (context click) at `(x, y)`.
  Future<ComputerState> contextClick(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.contextClick(sbx, x, y);
    return currentState();
  }

  /// Performs a double-click at `(x, y)`.
  Future<ComputerState> doubleClick(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.doubleClick(sbx, x, y);
    return currentState();
  }

  /// Performs a triple-click at `(x, y)`.
  Future<ComputerState> tripleClick(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.tripleClick(sbx, x, y);
    return currentState();
  }

  /// Performs a middle-click at `(x, y)`.
  Future<ComputerState> middleClick(int x, int y) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.middleClick(sbx, x, y);
    return currentState();
  }

  @override
  Future<ComputerState> dragAndDrop(
    int x,
    int y,
    int destinationX,
    int destinationY,
  ) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.dragAndDrop(sbx, x, y, destinationX, destinationY);
    return currentState();
  }

  @override
  Future<ComputerState> scrollDocument(String direction) {
    final (int width, int height) = viewportSize;
    return scrollAt(width ~/ 2, height ~/ 2, direction, 400);
  }

  @override
  Future<ComputerState> scrollAt(
    int x,
    int y,
    String direction,
    int magnitude,
  ) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.scrollAt(sbx, x, y, direction, magnitude);
    return currentState();
  }

  @override
  Future<ComputerState> typeText(String text, {bool pressEnter = false}) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.typeText(sbx, text, pressEnter: pressEnter);
    return currentState();
  }

  @override
  Future<ComputerState> typeTextAt(
    int x,
    int y,
    String text, {
    bool pressEnter = true,
    bool clearBeforeTyping = true,
  }) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.typeTextAt(
      sbx,
      x,
      y,
      text,
      pressEnter: pressEnter,
      clearBeforeTyping: clearBeforeTyping,
    );
    return currentState();
  }

  /// Presses and releases [key].
  Future<ComputerState> pressKey(String key) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.pressKey(sbx, key);
    return currentState();
  }

  /// Presses and holds [key].
  Future<ComputerState> keyDown(String key) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.keyDown(sbx, key);
    return currentState();
  }

  /// Releases [key].
  Future<ComputerState> keyUp(String key) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.keyUp(sbx, key);
    return currentState();
  }

  @override
  Future<ComputerState> wait(int seconds) async {
    if (seconds > 0) {
      await Future<void>.delayed(Duration(seconds: seconds));
    }
    return currentState();
  }

  @override
  Future<ComputerState> keyCombination(List<String> keys) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.keyCombination(sbx, keys);
    return currentState();
  }

  @override
  Future<ComputerState> navigate(String url) async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.navigate(sbx, url);
    return currentState();
  }

  @override
  Future<ComputerState> goBack() async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.goBack(sbx);
    return currentState();
  }

  @override
  Future<ComputerState> goForward() async {
    final String sbx = await _ensureSandbox();
    final SandboxClient client = await _getSandboxClient();
    await client.goForward(sbx);
    return currentState();
  }

  @override
  Future<ComputerState> search() => navigate(searchEngineUrl);

  @override
  Future<void> close() async {}
}

/// Idiomatic alias for [AgentEngineSandboxComputer].
typedef VmaasSandboxComputer = AgentEngineSandboxComputer;
