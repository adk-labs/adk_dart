/// Remote workspace sandbox execution environment backed by Daytona.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../../agents/context.dart';
import '../../environment/base_environment.dart';
import '../../features/_feature_registry.dart';

/// Default home directory inside Daytona sandboxes.
const String daytonaSandboxHome = '/workspaces';

/// A persistent remote workspace sandbox backed by Daytona.
///
/// Provides isolated remote shell execution and file CRUD operations in the cloud.
class DaytonaEnvironment extends BaseEnvironment {
  /// Creates a Daytona execution environment.
  DaytonaEnvironment({
    this.apiKey,
    this.apiUrl,
    this.image,
    this.timeout = const Duration(seconds: 300),
    this.envVars,
    Directory? workingDir,
    Directory? workingDirectory,
    http.Client? httpClient,
  }) : _httpClient = httpClient,
       _workingDir =
           workingDir ?? workingDirectory ?? Directory(daytonaSandboxHome),
       super(
         workingDirectory:
             workingDir ?? workingDirectory ?? Directory(daytonaSandboxHome),
       );

  /// Daytona API key. If null, resolved from `DAYTONA_API_KEY` env var.
  final String? apiKey;

  /// Daytona API URL endpoint. Defaults to `https://app.daytona.io/api`.
  final String? apiUrl;

  /// Sandbox image or template identifier.
  final String? image;

  /// Sandbox execution timeout.
  final Duration timeout;

  /// Environment variables configured inside the sandbox.
  final Map<String, String>? envVars;

  final http.Client? _httpClient;
  final Directory _workingDir;
  String? _sandboxId;

  /// Returns the sandbox working directory (`/workspaces` by default).
  ///
  /// A fixed path in every sandbox, known before [initialize] starts one.
  @override
  Directory get workingDir => _workingDir;

  /// Active Daytona sandbox identifier, if initialized.
  String? get sandboxId => _sandboxId;

  String get _effectiveApiKey =>
      apiKey ?? Platform.environment['DAYTONA_API_KEY'] ?? '';

  String get _effectiveApiUrl =>
      apiUrl ??
      Platform.environment['DAYTONA_SERVER_URL'] ??
      'https://app.daytona.io/api';

  Map<String, String> get _headers => <String, String>{
    'Content-Type': 'application/json',
    if (_effectiveApiKey.isNotEmpty)
      'Authorization': 'Bearer $_effectiveApiKey',
  };

  @override
  Future<void> initialize({Context? ctx}) async {
    isFeatureEnabled(FeatureName.daytonaEnvironment);
    if (isInitialized && _sandboxId != null) {
      return;
    }

    final http.Client client = _httpClient ?? http.Client();
    try {
      final Map<String, dynamic> payload = <String, dynamic>{
        if (image != null) 'image': image,
        if (envVars != null) 'env': envVars,
      };

      final Uri uri = Uri.parse('$_effectiveApiUrl/sandbox');
      final http.Response response = await client.post(
        uri,
        headers: _headers,
        body: jsonEncode(payload),
      );

      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Failed to create Daytona sandbox (${response.statusCode}): '
          '${response.body}',
          uri: uri,
        );
      }

      final dynamic data = jsonDecode(response.body);
      if (data is! Map || data['id'] == null || '${data['id']}'.isEmpty) {
        throw StateError(
          'Daytona sandbox creation response is missing a valid id.',
        );
      }
      _sandboxId = '${data['id']}';
      isInitialized = true;
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  void _requireInitialized() {
    if (!isInitialized || _sandboxId == null) {
      throw StateError(
        'DaytonaEnvironment is not initialized. Call initialize() first.',
      );
    }
  }

  @override
  Future<void> close() async {
    if (_sandboxId == null) {
      isInitialized = false;
      return;
    }

    final http.Client client = _httpClient ?? http.Client();
    try {
      await client.delete(
        Uri.parse('$_effectiveApiUrl/sandbox/$_sandboxId'),
        headers: _headers,
      );
    } catch (_) {
    } finally {
      _sandboxId = null;
      isInitialized = false;
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  @override
  Future<ExecutionResult> execute(
    String command, {
    Duration? timeout = const Duration(seconds: 30),
    Context? ctx,
  }) async {
    _requireInitialized();

    final http.Client client = _httpClient ?? http.Client();
    try {
      final Map<String, dynamic> payload = <String, dynamic>{
        'command': command,
        'timeout': (timeout ?? const Duration(seconds: 30)).inSeconds,
      };

      final http.Response response = await client.post(
        Uri.parse('$_effectiveApiUrl/sandbox/$_sandboxId/execute'),
        headers: _headers,
        body: jsonEncode(payload),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final dynamic data = jsonDecode(response.body);
        if (data is Map) {
          return ExecutionResult(
            exitCode: (data['exitCode'] ?? data['exit_code'] ?? 0) as int,
            stdout: (data['stdout'] ?? '') as String,
            stderr: (data['stderr'] ?? '') as String,
            timedOut: (data['timedOut'] ?? data['timed_out'] ?? false) as bool,
          );
        }
      }

      return ExecutionResult(
        exitCode: response.statusCode >= 200 && response.statusCode < 300
            ? 0
            : 1,
        stdout: response.body,
      );
    } catch (error) {
      return ExecutionResult(exitCode: -1, stderr: error.toString());
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  @override
  Future<Uint8List> readFile(Object path, {Context? ctx}) async {
    _requireInitialized();
    final String pathStr = _resolvePath(path);
    final http.Client client = _httpClient ?? http.Client();
    try {
      final Uri uri = Uri.parse(
        '$_effectiveApiUrl/sandbox/$_sandboxId/file',
      ).replace(queryParameters: <String, String>{'path': pathStr});
      final http.Response response = await client.get(uri, headers: _headers);
      if (response.statusCode >= 200 && response.statusCode < 300) {
        await _refreshActivity(client);
        return response.bodyBytes;
      }
      throw HttpException(
        'Failed to read file $pathStr (${response.statusCode}): '
        '${response.body}',
        uri: uri,
      );
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  @override
  Future<void> writeFile(Object path, Object content, {Context? ctx}) async {
    if (content is! String && content is! List<int>) {
      throw ArgumentError(
        'content must be str or bytes, got ${content.runtimeType}',
      );
    }
    _requireInitialized();
    final Uint8List data = encodeWriteFileContent(content);
    final String pathStr = _resolvePath(path);
    final http.Client client = _httpClient ?? http.Client();
    try {
      await _ensureParentDirs(client, pathStr);
      final Uri uri = Uri.parse(
        '$_effectiveApiUrl/sandbox/$_sandboxId/file',
      ).replace(queryParameters: <String, String>{'path': pathStr});
      final Map<String, String> uploadHeaders = <String, String>{
        if (_effectiveApiKey.isNotEmpty)
          'Authorization': 'Bearer $_effectiveApiKey',
        'Content-Type': 'application/octet-stream',
      };
      final http.Response response = await client.post(
        uri,
        headers: uploadHeaders,
        body: data,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException(
          'Failed to write file $pathStr (${response.statusCode}): '
          '${response.body}',
          uri: uri,
        );
      }
      await _refreshActivity(client);
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  Future<void> _ensureParentDirs(http.Client client, String pathStr) async {
    final int lastSlash = pathStr.lastIndexOf('/');
    if (lastSlash <= 0) {
      return;
    }
    final String parentDir = pathStr.substring(0, lastSlash);
    if (parentDir.isEmpty || parentDir == '/') {
      return;
    }
    try {
      final Uri uri = Uri.parse(
        '$_effectiveApiUrl/sandbox/$_sandboxId/folder',
      ).replace(
        queryParameters: <String, String>{'path': parentDir, 'mode': '755'},
      );
      await client.post(uri, headers: _headers);
    } catch (_) {
      // Best-effort parent directory creation.
    }
  }

  Future<void> _refreshActivity(http.Client client) async {
    if (_sandboxId == null) {
      return;
    }
    try {
      await client.post(
        Uri.parse('$_effectiveApiUrl/sandbox/$_sandboxId/start'),
        headers: _headers,
      );
    } catch (_) {
      // Best-effort activity refresh.
    }
  }

  String _resolvePath(Object path) {
    final String raw = path is FileSystemEntity ? path.path : path.toString();
    if (raw.startsWith('/')) {
      return raw;
    }
    final String root = workingDirectory.path.endsWith('/')
        ? workingDirectory.path.substring(0, workingDirectory.path.length - 1)
        : workingDirectory.path;
    return '$root/$raw';
  }
}
