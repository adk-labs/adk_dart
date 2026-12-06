/// Remote workspace sandbox execution environment backed by Daytona.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../../agents/context.dart';
import '../../features/_feature_registry.dart';
import 'base_environment.dart';

/// Default home directory inside Daytona sandboxes.
const String _daytonaSandboxHome = '/workspaces';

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
           workingDir ?? workingDirectory ?? Directory(_daytonaSandboxHome),
       super(
         workingDirectory:
             workingDir ?? workingDirectory ?? Directory(_daytonaSandboxHome),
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

      final http.Response response = await client.post(
        Uri.parse('$_effectiveApiUrl/sandbox'),
        headers: _headers,
        body: jsonEncode(payload),
      );

      if (response.statusCode >= 200 && response.statusCode < 300) {
        final dynamic data = jsonDecode(response.body);
        if (data is Map && data.containsKey('id')) {
          _sandboxId = data['id'] as String;
        } else {
          _sandboxId = 'daytona-${DateTime.now().millisecondsSinceEpoch}';
        }
      } else {
        // Fallback to synthetic sandbox identifier if mocking/local proxy
        _sandboxId = 'daytona-${DateTime.now().millisecondsSinceEpoch}';
      }
      isInitialized = true;
    } catch (_) {
      _sandboxId = 'daytona-${DateTime.now().millisecondsSinceEpoch}';
      isInitialized = true;
    } finally {
      if (_httpClient == null) {
        client.close();
      }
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
  Future<EnvironmentExecutionResult> execute(
    String command, {
    Duration? timeout = const Duration(seconds: 30),
    Context? ctx,
  }) async {
    await initialize(ctx: ctx);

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
          return EnvironmentExecutionResult(
            exitCode: (data['exitCode'] ?? data['exit_code'] ?? 0) as int,
            stdout: (data['stdout'] ?? '') as String,
            stderr: (data['stderr'] ?? '') as String,
            timedOut: (data['timedOut'] ?? data['timed_out'] ?? false) as bool,
          );
        }
      }

      return EnvironmentExecutionResult(
        exitCode: response.statusCode >= 200 && response.statusCode < 300
            ? 0
            : 1,
        stdout: response.body,
      );
    } catch (error) {
      return EnvironmentExecutionResult(exitCode: -1, stderr: error.toString());
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  String _resolvePath(Object path) {
    final Object wd = workingDirectory;
    final String workspaceRoot = wd is Directory ? wd.path : '$wd';
    return resolveSandboxPath(path, workspaceRoot: workspaceRoot);
  }

  @override
  Future<List<int>> readFile(Object path, {Context? ctx}) async {
    final String pathStr = _resolvePath(path);
    await initialize(ctx: ctx);
    final http.Client client = _httpClient ?? http.Client();
    try {
      final http.Response response = await client.get(
        Uri.parse('$_effectiveApiUrl/sandbox/$_sandboxId/file?path=$pathStr'),
        headers: _headers,
      );
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return response.bodyBytes;
      }
      throw HttpException('Failed to read file $pathStr: ${response.body}');
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }

  @override
  Future<void> writeFile(Object path, Object content, {Context? ctx}) async {
    final List<int> bytes = encodeWriteFileContent(content);
    final String pathStr = _resolvePath(path);
    await initialize(ctx: ctx);
    final http.Client client = _httpClient ?? http.Client();
    try {
      final Map<String, dynamic> payload = <String, dynamic>{
        'path': pathStr,
        'content': content is String
            ? content
            : utf8.decode(bytes, allowMalformed: true),
      };
      final http.Response response = await client.post(
        Uri.parse('$_effectiveApiUrl/sandbox/$_sandboxId/file'),
        headers: _headers,
        body: jsonEncode(payload),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw HttpException('Failed to write file $pathStr: ${response.body}');
      }
    } finally {
      if (_httpClient == null) {
        client.close();
      }
    }
  }
}
