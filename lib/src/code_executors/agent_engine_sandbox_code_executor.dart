/// Agent Engine sandbox-backed code execution implementation.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../agents/invocation_context.dart';
import 'base_code_executor.dart';
import 'code_execution_utils.dart';

const String _contextKey = '_code_execution_context';

/// Exception thrown when an Agent Engine sandbox resource is not found (404).
class AgentEngineSandboxNotFoundException implements Exception {
  /// Creates a not-found exception for [sandboxResourceName].
  AgentEngineSandboxNotFoundException(this.sandboxResourceName);

  /// The missing sandbox resource name.
  final String sandboxResourceName;

  @override
  String toString() =>
      'AgentEngineSandboxNotFoundException: Sandbox not found: '
      '$sandboxResourceName';
}

/// One output payload emitted by agent engine sandbox execution.
class AgentEngineSandboxOutput {
  /// Creates a sandbox output payload.
  AgentEngineSandboxOutput({this.mimeType, required this.data, this.metadata});

  /// Output MIME type.
  final String? mimeType;

  /// Output data payload.
  final Object data;

  /// Optional output metadata.
  final Map<String, Object?>? metadata;
}

/// Response payload returned by sandbox execution.
class AgentEngineSandboxExecutionResponse {
  /// Creates a sandbox execution response.
  AgentEngineSandboxExecutionResponse({List<AgentEngineSandboxOutput>? outputs})
    : outputs = outputs ?? <AgentEngineSandboxOutput>[];

  /// Emitted outputs.
  final List<AgentEngineSandboxOutput> outputs;
}

/// Client interface for Agent Engine sandbox APIs.
abstract class AgentEngineSandboxClient {
  /// Creates a sandbox resource for [agentEngineResourceName].
  Future<String> createSandbox({required String agentEngineResourceName});

  /// Executes code inside a sandbox and returns outputs.
  Future<AgentEngineSandboxExecutionResponse> executeCode({
    required String sandboxResourceName,
    required Map<String, Object?> inputData,
  });
}

/// Optional lifecycle extension for [AgentEngineSandboxClient] supporting
/// auto-creating Agent Engines and querying sandbox state.
abstract class AgentEngineSandboxLifecycleClient
    implements AgentEngineSandboxClient {
  /// Creates a new Agent Engine in [projectId] and [location] and returns its
  /// resource name.
  Future<String> createAgentEngine({
    required String projectId,
    required String location,
  });

  /// Returns the state string (e.g. `'STATE_RUNNING'`) for
  /// [sandboxResourceName], or `null` if unavailable.
  ///
  /// Implementations may throw [AgentEngineSandboxNotFoundException] on 404.
  Future<String?> getSandboxState({required String sandboxResourceName});
}

/// Code executor backed by Agent Engine sandbox APIs.
class AgentEngineSandboxCodeExecutor extends BaseCodeExecutor {
  /// Creates an Agent Engine sandbox code executor.
  AgentEngineSandboxCodeExecutor({
    this.sandboxResourceName,
    String? agentEngineResourceName,
    AgentEngineSandboxClient? sandboxClient,
    Map<String, String>? environment,
    super.optimizeDataFile = false,
    super.stateful = false,
    super.errorRetryAttempts = 2,
    super.codeBlockDelimiters,
    super.executionResultDelimiters,
    super.timeoutSeconds,
  }) : _sandboxClient = sandboxClient {
    const String sandboxPattern =
        r'^projects/([a-zA-Z0-9-_]+)/locations/([a-zA-Z0-9-_]+)/reasoningEngines/(\d+)/sandboxEnvironments/(\d+)$';
    const String agentEnginePattern =
        r'^projects/([a-zA-Z0-9-_]+)/locations/([a-zA-Z0-9-_]+)/reasoningEngines/(\d+)$';

    if (sandboxResourceName != null) {
      final (
        String projectId,
        String location,
      ) = _getProjectIdAndLocationFromResourceName(
        sandboxResourceName!,
        sandboxPattern,
      );
      _projectId = projectId;
      _location = location;
      return;
    }

    if (agentEngineResourceName == null) {
      final Map<String, String> env = environment ?? Platform.environment;
      _projectId = env['GOOGLE_CLOUD_PROJECT'] ?? '';
      _location = env['GOOGLE_CLOUD_LOCATION'] ?? 'us-central1';
      this.agentEngineResourceName = null;
      return;
    }

    final (
      String projectId,
      String location,
    ) = _getProjectIdAndLocationFromResourceName(
      agentEngineResourceName,
      agentEnginePattern,
    );
    _projectId = projectId;
    _location = location;
    this.agentEngineResourceName = agentEngineResourceName;
  }

  /// Sandbox resource name used for execution requests.
  String? sandboxResourceName;

  /// Agent Engine resource name used to create sandboxes.
  String? agentEngineResourceName;

  final AgentEngineSandboxClient? _sandboxClient;
  late String _projectId;
  late String _location;
  Object _agentEngineCreationLock = Object();
  Future<void> _engineCreationFutureLock = Future<void>.value();

  /// Internal lock object used to serialize Agent Engine creation.
  Object get agentEngineCreationLock => _agentEngineCreationLock;

  /// Creates a deep copy of this executor with a fresh creation lock.
  AgentEngineSandboxCodeExecutor clone() {
    final AgentEngineSandboxCodeExecutor copy = AgentEngineSandboxCodeExecutor(
      sandboxResourceName: sandboxResourceName,
      agentEngineResourceName: agentEngineResourceName,
      sandboxClient: _sandboxClient,
      optimizeDataFile: optimizeDataFile,
      stateful: stateful,
      errorRetryAttempts: errorRetryAttempts,
      codeBlockDelimiters: codeBlockDelimiters,
      executionResultDelimiters: executionResultDelimiters,
      timeoutSeconds: timeoutSeconds,
    );
    copy.agentEngineResourceName = agentEngineResourceName;
    copy._projectId = _projectId;
    copy._location = _location;
    copy._agentEngineCreationLock = Object();
    return copy;
  }

  /// Serializes executor state while excluding the non-serializable creation lock.
  Map<String, Object?> getState() {
    return <String, Object?>{
      'sandbox_resource_name': sandboxResourceName,
      'agent_engine_resource_name': agentEngineResourceName,
      '__pydantic_private__': <String, Object?>{
        '_project_id': _projectId,
        '_location': _location,
      },
    };
  }

  /// Restores executor state and reinitializes the creation lock.
  void setState(Map<String, Object?> state) {
    if (state.containsKey('sandbox_resource_name')) {
      sandboxResourceName = state['sandbox_resource_name'] as String?;
    }
    if (state.containsKey('agent_engine_resource_name')) {
      agentEngineResourceName = state['agent_engine_resource_name'] as String?;
    }
    final Object? privateState = state['__pydantic_private__'];
    if (privateState is Map) {
      if (privateState['_project_id'] is String) {
        _projectId = privateState['_project_id'] as String;
      }
      if (privateState['_location'] is String) {
        _location = privateState['_location'] as String;
      }
    }
    _agentEngineCreationLock = Object();
  }

  Future<T> _withEngineCreationLock<T>(Future<T> Function() action) {
    final Completer<void> next = Completer<void>();
    final Future<void> prev = _engineCreationFutureLock;
    _engineCreationFutureLock = next.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!next.isCompleted) {
        next.complete();
      }
    });
  }

  Future<String> _resolveSandboxName(
    AgentEngineSandboxClient client,
    InvocationContext invocationContext,
  ) async {
    if (sandboxResourceName == null && agentEngineResourceName == null) {
      await _withEngineCreationLock(() async {
        if (agentEngineResourceName == null) {
          if (client is! AgentEngineSandboxLifecycleClient) {
            throw StateError(
              'No agentEngineResourceName provided and configured '
              'AgentEngineSandboxClient does not support auto-creating an '
              'Agent Engine.',
            );
          }
          agentEngineResourceName = await client.createAgentEngine(
            projectId: _projectId,
            location: _location,
          );
        }
      });
    }

    if (sandboxResourceName != null) {
      return sandboxResourceName!;
    }

    final Map<String, Object?> state = invocationContext.session.state;
    String? sandboxName = state['sandbox_name'] as String?;
    if (sandboxName == null || sandboxName.isEmpty) {
      final Object? rawCtx = state[_contextKey];
      if (rawCtx is Map) {
        final Object? ctxSandbox = rawCtx['sandbox_name'];
        if (ctxSandbox is String && ctxSandbox.isNotEmpty) {
          sandboxName = ctxSandbox;
          state['sandbox_name'] = sandboxName;
        }
      }
    }

    bool createNewSandbox = false;
    if (sandboxName == null || sandboxName.isEmpty) {
      createNewSandbox = true;
    } else if (client is AgentEngineSandboxLifecycleClient) {
      try {
        final String? sandboxState = await client.getSandboxState(
          sandboxResourceName: sandboxName,
        );
        if (sandboxState != 'STATE_RUNNING') {
          createNewSandbox = true;
        }
      } on AgentEngineSandboxNotFoundException {
        createNewSandbox = true;
      }
    }

    if (createNewSandbox) {
      final String? engineName = agentEngineResourceName;
      if (engineName == null || engineName.isEmpty) {
        throw StateError('Agent Engine resource name is not initialized.');
      }
      sandboxName = await client.createSandbox(
        agentEngineResourceName: engineName,
      );
    }

    state['sandbox_name'] = sandboxName!;
    final Object? existingCtx = state[_contextKey];
    if (existingCtx is Map<String, Object?>) {
      existingCtx['sandbox_name'] = sandboxName;
    } else if (existingCtx is Map) {
      final Map<String, Object?> copied = existingCtx.map(
        (Object? key, Object? value) =>
            MapEntry<String, Object?>('$key', value),
      );
      copied['sandbox_name'] = sandboxName;
      state[_contextKey] = copied;
    } else {
      state[_contextKey] = <String, Object?>{'sandbox_name': sandboxName};
    }

    return sandboxName;
  }

  /// Executes a raw command through the configured sandbox client.
  @override
  Future<CodeExecutionResult> execute(CodeExecutionRequest request) async {
    final AgentEngineSandboxClient? client = _sandboxClient;
    if (client == null) {
      throw StateError(
        'AgentEngineSandboxClient is not configured for '
        'AgentEngineSandboxCodeExecutor.',
      );
    }
    String? targetSandbox = sandboxResourceName;
    if (targetSandbox == null || targetSandbox.isEmpty) {
      final String? engineName = agentEngineResourceName;
      if (engineName == null || engineName.isEmpty) {
        throw StateError(
          'Either sandboxResourceName or agentEngineResourceName must be '
          'configured to call execute().',
        );
      }
      targetSandbox = await client.createSandbox(
        agentEngineResourceName: engineName,
      );
    }
    final AgentEngineSandboxExecutionResponse response = await client
        .executeCode(
          sandboxResourceName: targetSandbox,
          inputData: <String, Object?>{'code': request.command},
        );
    return _parseExecutionResponse(response);
  }

  /// Executes code through Agent Engine sandbox APIs.
  @override
  Future<CodeExecutionResult> executeCode(
    InvocationContext invocationContext,
    CodeExecutionInput codeExecutionInput,
  ) async {
    final AgentEngineSandboxClient? client = _sandboxClient;
    if (client == null) {
      throw StateError(
        'AgentEngineSandboxClient is not configured for '
        'AgentEngineSandboxCodeExecutor.',
      );
    }

    for (final CodeExecutionFile file in codeExecutionInput.inputFiles) {
      _validateRelativeFileName(file.name);
    }

    final String sandboxName = await _resolveSandboxName(
      client,
      invocationContext,
    );

    final Map<String, Object?> inputData = <String, Object?>{
      'code': codeExecutionInput.code,
    };

    if (codeExecutionInput.inputFiles.isNotEmpty) {
      inputData['files'] = codeExecutionInput.inputFiles
          .map(
            (CodeExecutionFile file) => <String, Object?>{
              'name': file.name,
              'content': file.content,
              'mime_type': file.mimeType,
            },
          )
          .toList();
    }

    final AgentEngineSandboxExecutionResponse response = await client.executeCode(
      sandboxResourceName: sandboxName,
      inputData: inputData,
    );
    return _parseExecutionResponse(response);
  }

  CodeExecutionResult _parseExecutionResponse(
    AgentEngineSandboxExecutionResponse response,
  ) {
    String stdout = '';
    String stderr = '';
    final List<CodeExecutionFile> savedFiles = <CodeExecutionFile>[];

    for (final AgentEngineSandboxOutput output in response.outputs) {
      final bool jsonPayload = output.mimeType == 'application/json';
      final String? fileName = _getOutputFileName(output.metadata);
      if (jsonPayload && (fileName == null || fileName.isEmpty)) {
        final Map<String, Object?> jsonOutput = _decodeJsonPayload(output.data);
        stdout = _readJsonStreamField(
          jsonOutput,
          preferredKey: 'msg_out',
          fallbackKey: 'stdout',
        );
        stderr = _readJsonStreamField(
          jsonOutput,
          preferredKey: 'msg_err',
          fallbackKey: 'stderr',
        );
        continue;
      }

      final String resolvedFileName = fileName ?? '';
      savedFiles.add(
        CodeExecutionFile(
          name: resolvedFileName,
          content: _toBytes(output.data),
          mimeType: output.mimeType ?? _detectMimeType(resolvedFileName),
        ),
      );
    }

    return CodeExecutionResult(
      stdout: stdout,
      stderr: stderr,
      outputFiles: savedFiles,
    );
  }

  (String, String) _getProjectIdAndLocationFromResourceName(
    String resourceName,
    String pattern,
  ) {
    final RegExp regExp = RegExp(pattern);
    final RegExpMatch? match = regExp.firstMatch(resourceName);
    if (match == null || match.groupCount < 2) {
      throw ArgumentError('resource name $resourceName is not valid.');
    }
    return (match.group(1)!, match.group(2)!);
  }
}

void _validateRelativeFileName(String rawName) {
  final String normalized = rawName.replaceAll('\\', '/').trim();
  if (normalized.isEmpty ||
      normalized.contains('\u0000') ||
      normalized.startsWith('/') ||
      RegExp(r'^[a-zA-Z]:([/\\]|$)').hasMatch(normalized)) {
    throw ArgumentError('Invalid input file name: "$rawName".');
  }
  for (final String segment in normalized.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') {
      throw ArgumentError('Invalid input file name: "$rawName".');
    }
  }
}

Map<String, Object?> _decodeJsonPayload(Object value) {
  try {
    final String rawText = _asString(value);
    final Object? decoded = jsonDecode(rawText);
    if (decoded is Map) {
      return decoded.map(
        (Object? key, Object? item) =>
            MapEntry<String, Object?>(key.toString(), item),
      );
    }
  } catch (_) {
    // Ignore parsing errors; return empty map.
  }
  return <String, Object?>{};
}

String _readJsonStreamField(
  Map<String, Object?> payload, {
  required String preferredKey,
  required String fallbackKey,
}) {
  if (payload.containsKey(preferredKey)) {
    return _asString(payload[preferredKey]);
  }
  return _asString(payload[fallbackKey]);
}

String? _getOutputFileName(Map<String, Object?>? metadata) {
  if (metadata == null) {
    return null;
  }

  final Map<String, Object?> attributes = metadata['attributes'] is Map
      ? _asMap(metadata['attributes'])
      : metadata;
  final Object? rawFileName = attributes['file_name'];
  if (rawFileName == null) {
    return null;
  }
  if (rawFileName is List<int>) {
    return utf8.decode(rawFileName, allowMalformed: true);
  }
  return rawFileName.toString();
}

String _detectMimeType(String fileName) {
  final String extension = fileName.contains('.')
      ? fileName.split('.').last.toLowerCase()
      : '';
  if (extension == 'png' || extension == 'jpg' || extension == 'jpeg') {
    return 'image/$extension';
  }
  if (extension == 'csv') {
    return 'text/csv';
  }
  if (extension == 'json') {
    return 'application/json';
  }
  if (extension == 'txt') {
    return 'text/plain';
  }
  return 'application/octet-stream';
}

Map<String, Object?> _asMap(Object? value) {
  if (value is Map<String, Object?>) {
    return Map<String, Object?>.from(value);
  }
  if (value is Map) {
    return value.map(
      (Object? key, Object? item) =>
          MapEntry<String, Object?>(key.toString(), item),
    );
  }
  return <String, Object?>{};
}

String _asString(Object? value) {
  if (value == null) {
    return '';
  }
  if (value is String) {
    return value;
  }
  if (value is List<int>) {
    return utf8.decode(value, allowMalformed: true);
  }
  return '$value';
}

List<int> _toBytes(Object value) {
  if (value is List<int>) {
    return value;
  }
  if (value is String) {
    try {
      return base64Decode(value);
    } catch (_) {
      return utf8.encode(value);
    }
  }
  return utf8.encode('$value');
}
