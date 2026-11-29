/// OpenSandbox execution environment implementation for agent tools.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../agents/context.dart';
import '../../tools/environment/base_environment.dart';

/// Client interface for communicating with an OpenSandbox instance.
abstract class OpenSandboxClient {
  /// Starts or attaches to an OpenSandbox instance and returns its sandbox ID.
  Future<String> createOrAttachSandbox({
    required String image,
    Duration? timeout,
    Map<String, String>? envVars,
  });

  /// Executes [command] inside [sandboxId].
  Future<EnvironmentExecutionResult> execute({
    required String sandboxId,
    required String command,
    String? workingDir,
    Duration? timeout,
    Map<String, String>? envVars,
  });

  /// Reads raw bytes from [path] inside [sandboxId].
  Future<Uint8List> readFile({
    required String sandboxId,
    required String path,
  });

  /// Writes [bytes] to [path] inside [sandboxId].
  Future<void> writeFile({
    required String sandboxId,
    required String path,
    required List<int> bytes,
  });

  /// Destroys or detaches from [sandboxId].
  Future<void> closeSandbox(String sandboxId);
}

/// HTTP-backed [OpenSandboxClient] speaking the OpenSandbox REST API.
class HttpOpenSandboxClient implements OpenSandboxClient {
  /// Creates an HTTP client targeting [endpoint].
  HttpOpenSandboxClient({
    required this.endpoint,
    this.apiKey,
    HttpClient? httpClient,
  }) : _httpClient = httpClient ?? HttpClient(),
       _ownsHttpClient = httpClient == null;

  /// Base URL of the OpenSandbox server.
  final Uri endpoint;

  /// Optional bearer or API key token for authentication.
  final String? apiKey;

  final HttpClient _httpClient;
  final bool _ownsHttpClient;

  @override
  Future<String> createOrAttachSandbox({
    required String image,
    Duration? timeout,
    Map<String, String>? envVars,
    String? snapshotId,
    Duration? readyTimeout,
    Map<String, String>? metadata,
    Map<String, Object?>? networkPolicy,
    bool secureAccess = false,
  }) async {
    final Map<String, Object?> response = await _postJson(
      '/v1/sandboxes',
      <String, Object?>{
        'image': image,
        if (timeout != null) 'timeout_seconds': timeout.inSeconds,
        if (envVars != null && envVars.isNotEmpty) 'env': envVars,
        if (snapshotId != null && snapshotId.isNotEmpty)
          'snapshot_id': snapshotId,
        if (readyTimeout != null)
          'ready_timeout_seconds': readyTimeout.inSeconds,
        if (metadata != null && metadata.isNotEmpty) 'metadata': metadata,
        if (networkPolicy != null && networkPolicy.isNotEmpty)
          'network_policy': networkPolicy,
        if (secureAccess) 'secure_access': true,
      },
    );
    final Object? id = response['sandbox_id'] ?? response['id'];
    if (id is String && id.isNotEmpty) {
      return id;
    }
    throw StateError('OpenSandbox server did not return a sandbox_id.');
  }

  @override
  Future<EnvironmentExecutionResult> execute({
    required String sandboxId,
    required String command,
    String? workingDir,
    Duration? timeout,
    Map<String, String>? envVars,
  }) async {
    final Map<String, Object?> response = await _postJson(
      '/v1/sandboxes/$sandboxId/commands',
      <String, Object?>{
        'command': command,
        'working_dir': ?workingDir,
        if (timeout != null) 'timeout_seconds': timeout.inSeconds,
        if (envVars != null && envVars.isNotEmpty) 'env': envVars,
      },
    );
    return EnvironmentExecutionResult(
      exitCode: (response['exit_code'] as num?)?.toInt() ?? 0,
      stdout: '${response['stdout'] ?? ''}',
      stderr: '${response['stderr'] ?? ''}',
      timedOut: response['timed_out'] == true,
    );
  }

  @override
  Future<Uint8List> readFile({
    required String sandboxId,
    required String path,
  }) async {
    final Map<String, Object?> response = await _postJson(
      '/v1/sandboxes/$sandboxId/files/read',
      <String, Object?>{'path': path},
    );
    if (response['content_b64'] is String) {
      return Uint8List.fromList(
        base64Decode(response['content_b64'] as String),
      );
    }
    return Uint8List.fromList(utf8.encode('${response['content'] ?? ''}'));
  }

  @override
  Future<void> writeFile({
    required String sandboxId,
    required String path,
    required List<int> bytes,
  }) async {
    await _postJson(
      '/v1/sandboxes/$sandboxId/files/write',
      <String, Object?>{
        'path': path,
        'content_b64': base64Encode(bytes),
      },
    );
  }

  @override
  Future<void> closeSandbox(String sandboxId) async {
    await _postJson(
      '/v1/sandboxes/$sandboxId/close',
      const <String, Object?>{},
    );
  }

  /// Renews the sandbox TTL to [timeout].
  Future<void> renewSandbox(String sandboxId, Duration timeout) async {
    await _postJson(
      '/v1/sandboxes/$sandboxId/renew-expiration',
      <String, Object?>{'timeout_seconds': timeout.inSeconds},
    );
  }

  /// Releases any owned HTTP client resources.
  Future<void> dispose() async {
    if (_ownsHttpClient) {
      _httpClient.close(force: true);
    }
  }

  Future<Map<String, Object?>> _postJson(
    String path,
    Map<String, Object?> body,
  ) async {
    final Uri uri = endpoint.resolve(path);
    final HttpClientRequest request = await _httpClient.postUrl(uri);
    request.headers.contentType = ContentType.json;
    if (apiKey != null && apiKey!.isNotEmpty) {
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
    }
    request.write(jsonEncode(body));
    final HttpClientResponse response = await request.close();
    final String responseBody = await utf8.decodeStream(response);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpException(
        'OpenSandbox request failed (${response.statusCode}): $responseBody',
        uri: uri,
      );
    }
    if (responseBody.trim().isEmpty) {
      return const <String, Object?>{};
    }
    final Object? decoded = jsonDecode(responseBody);
    if (decoded is Map) {
      return decoded.map(
        (Object? key, Object? value) => MapEntry('$key', value),
      );
    }
    return const <String, Object?>{};
  }
}

/// Default working directory inside OpenSandbox containers.
const String openSandboxHome = '/workspace';

Directory _coerceOpenSandboxWorkingDir(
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

/// Execution environment backed by an OpenSandbox container instance.
///
/// ```dart
/// final env = OpenSandboxEnvironment(
///   image: 'ubuntu:22.04',
///   endpoint: Uri.parse('http://localhost:8080'),
/// );
/// await env.initialize();
/// ```
class OpenSandboxEnvironment extends BaseEnvironment {
  /// Creates an OpenSandbox execution environment.
  OpenSandboxEnvironment({
    this.image = 'python:3.11',
    Object? workingDir,
    this.sandboxId,
    this.snapshotId,
    this.timeout = const Duration(seconds: 300),
    this.readyTimeout = const Duration(seconds: 60),
    this.envVars = const <String, String>{},
    this.metadata,
    this.networkPolicy,
    this.secureAccess = false,
    Uri? endpoint,
    String? apiKey,
    OpenSandboxClient? client,
    Directory? workingDirectory,
  }) : _workingDir = _coerceOpenSandboxWorkingDir(
         workingDir,
         fallback: workingDirectory ?? Directory(openSandboxHome),
       ),
       _client =
           client ??
           HttpOpenSandboxClient(
             endpoint: endpoint ?? _resolveOpenSandboxEndpoint(),
             apiKey: apiKey ?? Platform.environment['OPEN_SANDBOX_API_KEY'],
           ),
       super(
         workingDirectory: _coerceOpenSandboxWorkingDir(
           workingDir,
           fallback: workingDirectory ?? Directory(openSandboxHome),
         ),
       ) {
    if (timeout < const Duration(seconds: 60)) {
      throw ArgumentError.value(
        timeout,
        'timeout',
        'OpenSandbox timeout must be >= 60 seconds.',
      );
    }
    if (sandboxId != null &&
        sandboxId!.isNotEmpty &&
        ((snapshotId != null && snapshotId!.isNotEmpty) ||
            metadata != null ||
            networkPolicy != null)) {
      throw ArgumentError(
        'Cannot specify sandboxId together with snapshotId, metadata, or networkPolicy.',
      );
    }
  }

  static Uri _resolveOpenSandboxEndpoint() {
    final String domain =
        Platform.environment['OPEN_SANDBOX_DOMAIN']?.trim() ?? '';
    if (domain.isNotEmpty) {
      final String protocol =
          Platform.environment['OPEN_SANDBOX_PROTOCOL']?.trim() ?? 'https';
      return Uri.parse('$protocol://$domain');
    }
    return Uri.parse('http://localhost:8080');
  }

  /// Container image used when creating a new sandbox.
  final String image;

  /// Optional snapshot ID to restore when creating a sandbox.
  final String? snapshotId;

  /// Timeout waiting for the sandbox to become ready.
  final Duration readyTimeout;

  /// Optional metadata labels attached to the sandbox.
  final Map<String, String>? metadata;

  /// Optional network policy configuration for the sandbox.
  final Map<String, Object?>? networkPolicy;

  /// Whether to enable secure access mode for the sandbox.
  final bool secureAccess;

  final Directory _workingDir;

  /// Default working directory inside the sandbox (`/workspace` by default).
  ///
  /// A fixed path in every sandbox, known before [initialize] starts one.
  @override
  Directory get workingDir => _workingDir;

  /// Optional pre-existing sandbox identifier to attach to.
  final String? sandboxId;

  /// Default sandbox lifecycle timeout.
  final Duration timeout;

  /// Default environment variables injected into the sandbox.
  final Map<String, String> envVars;

  final OpenSandboxClient _client;
  String? _activeSandboxId;
  bool _initialized = false;

  /// Currently active sandbox ID after [initialize] has completed.
  String? get activeSandboxId => _activeSandboxId;

  /// Whether this environment has been initialized.
  @override
  bool get isInitialized => _initialized;

  @override
  set isInitialized(bool value) {
    _initialized = value;
    super.isInitialized = value;
  }

  @override
  Future<void> initialize({Context? ctx}) async {
    if (_initialized) {
      return;
    }
    if (sandboxId != null) {
      _activeSandboxId = sandboxId;
    } else if (_client is HttpOpenSandboxClient) {
      _activeSandboxId = await _client.createOrAttachSandbox(
        image: image,
        timeout: timeout,
        envVars: envVars,
        snapshotId: snapshotId,
        readyTimeout: readyTimeout,
        metadata: metadata,
        networkPolicy: networkPolicy,
        secureAccess: secureAccess,
      );
    } else {
      _activeSandboxId = await _client.createOrAttachSandbox(
        image: image,
        timeout: timeout,
        envVars: envVars,
      );
    }
    _initialized = true;
    super.isInitialized = true;
  }

  Future<T> _withSandboxRenewal<T>(
    Future<T> Function(String sandboxId) action, {
    Context? ctx,
  }) async {
    await initialize(ctx: ctx);
    final OpenSandboxClient client = _client;
    if (client is HttpOpenSandboxClient) {
      try {
        await client.renewSandbox(_activeSandboxId!, timeout);
      } catch (_) {
        // Best-effort TTL renewal.
      }
    }
    try {
      return await action(_activeSandboxId!);
    } on HttpException catch (error) {
      if (sandboxId == null && error.message.contains('404')) {
        _initialized = false;
        super.isInitialized = false;
        _activeSandboxId = null;
        await initialize(ctx: ctx);
        return await action(_activeSandboxId!);
      }
      rethrow;
    }
  }

  @override
  Future<EnvironmentExecutionResult> execute(
    String command, {
    Duration? timeout = const Duration(seconds: 30),
    String? workingDir,
    Map<String, String>? envVars,
    Context? ctx,
  }) async {
    final Map<String, String> mergedEnv = <String, String>{
      ...this.envVars,
      ...?envVars,
    };
    return _withSandboxRenewal(
      (String id) => _client.execute(
        sandboxId: id,
        command: command,
        workingDir: workingDir ?? this.workingDir.path,
        timeout: timeout,
        envVars: mergedEnv.isEmpty ? null : mergedEnv,
      ),
      ctx: ctx,
    );
  }

  @override
  Future<List<int>> readFile(Object path, {Context? ctx}) async {
    final String resolved = _resolvePath(path);
    return _withSandboxRenewal(
      (String id) => _client.readFile(sandboxId: id, path: resolved),
      ctx: ctx,
    );
  }

  @override
  Future<void> writeFile(Object path, Object content, {Context? ctx}) async {
    await writeBytes(path, encodeWriteFileContent(content), ctx: ctx);
  }

  /// Writes raw [bytes] to [path] inside the sandbox.
  Future<void> writeBytes(Object path, List<int> bytes, {Context? ctx}) async {
    final String resolved = _resolvePath(path);
    await _withSandboxRenewal(
      (String id) =>
          _client.writeFile(sandboxId: id, path: resolved, bytes: bytes),
      ctx: ctx,
    );
  }

  @override
  Future<void> close() async {
    try {
      if (_initialized) {
        final String? id = _activeSandboxId;
        _initialized = false;
        super.isInitialized = false;
        _activeSandboxId = null;
        if (id != null && sandboxId == null) {
          await _client.closeSandbox(id);
        }
      }
    } finally {
      final OpenSandboxClient client = _client;
      if (client is HttpOpenSandboxClient) {
        await client.dispose();
      }
    }
  }

  String _resolvePath(Object path) {
    final String raw = path is FileSystemEntity ? path.path : '$path';
    final String normalized = raw.replaceAll(r'\', '/');
    if (normalized.startsWith('/')) {
      return normalized;
    }
    final String base = workingDir.path.replaceAll(RegExp(r'/+$'), '');
    return '$base/$normalized';
  }
}
